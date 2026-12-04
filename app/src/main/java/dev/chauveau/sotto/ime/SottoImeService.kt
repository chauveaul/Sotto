package dev.chauveau.sotto.ime

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.inputmethodservice.InputMethodService
import android.os.Build
import android.text.InputType
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.ViewCompositionStrategy
import androidx.core.content.ContextCompat
import dev.chauveau.sotto.MainActivity
import dev.chauveau.sotto.SottoApplication
import dev.chauveau.sotto.cleanup.DictationContext
import dev.chauveau.sotto.storage.CleanupMode
import dev.chauveau.sotto.storage.SottoSettings
import dev.chauveau.sotto.ui.theme.SottoTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/**
 * Android Voice InputMethodService for Sotto.
 * Types cleaned on-device dictation directly via InputConnection without Accessibility
 * or Overlay permissions, and respects password fields via EditorInfo.inputType.
 */
class SottoImeService : InputMethodService() {
    private val imeLifecycle = ImeLifecycleOwner()
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val uiState = MutableStateFlow(ImeUiState())
    private var latestSettings = SottoSettings()
    private var lastCommittedLength = 0
    private var lastUndoRestoreText: String? = null
    private var currentPackageName: String? = null
    private var isPasswordField = false
    private var currentImeActionId = EditorInfo.IME_ACTION_NONE
    private var currentIsMultiLine = false
    private var listeningStartedAtMs = 0L
    private var timerJob: kotlinx.coroutines.Job? = null

    private val app: SottoApplication
        get() = application as SottoApplication

    override fun onCreate() {
        super.onCreate()
        imeLifecycle.onCreate()
        serviceScope.launch {
            app.preferences.settingsFlow.collect { settings ->
                latestSettings = settings
                uiState.update {
                    it.copy(
                        modelLabel = settings.activeAsrModel().displayName,
                        cleanupMode = settings.cleanupMode,
                        hasSmartModel = settings.activeLlmModel() != null,
                    )
                }
            }
        }
        serviceScope.launch {
            app.engineManager.micSilentWarning.collect { silent ->
                uiState.update { it.copy(micSilentWarning = silent) }
            }
        }
        serviceScope.launch {
            app.engineManager.activeInputLabel.collect { label ->
                uiState.update { it.copy(activeInputLabel = label) }
            }
        }
    }

    override fun onCreateInputView(): View {
        imeLifecycle.attachToDecorView(window?.window?.decorView)
        return ComposeView(this).apply {
            setViewCompositionStrategy(ViewCompositionStrategy.DisposeOnViewTreeLifecycleDestroyed)
            setContent {
                val settings by app.preferences.settingsFlow.collectAsState(initial = latestSettings)
                SottoTheme(themePreference = settings.themePreference) {
                    val state by uiState.collectAsState()
                    val amplitude by app.engineManager.amplitude.collectAsState()
                    VoiceImeSheet(
                        state = state,
                        amplitude = amplitude,
                        onTapMic = ::handleTapMic,
                        onHoldStart = ::handleHoldStart,
                        onHoldRelease = ::finishDictation,
                        onCancel = ::cancelDictation,
                        onToggleCleanupMode = ::toggleCleanupMode,
                        onUndo = ::undoLastDictation,
                        onBackspace = ::sendBackspace,
                        onInsertQuickText = ::insertQuickText,
                        onImeAction = ::performImeAction,
                        onSwitchKeyboard = ::switchToPreviousKeyboard,
                        onOpenSettings = ::openSettingsApp,
                    )
                }
            }
        }
    }

    override fun onUpdateSelection(
        oldSelStart: Int,
        oldSelEnd: Int,
        newSelStart: Int,
        newSelEnd: Int,
        candidatesStart: Int,
        candidatesEnd: Int,
    ) {
        super.onUpdateSelection(oldSelStart, oldSelEnd, newSelStart, newSelEnd, candidatesStart, candidatesEnd)
        val hasSel = newSelEnd > newSelStart
        uiState.update { it.copy(hasSelection = hasSel) }
    }

    override fun onStartInputView(editorInfo: EditorInfo?, restarting: Boolean) {
        super.onStartInputView(editorInfo, restarting)
        imeLifecycle.attachToDecorView(window?.window?.decorView)
        imeLifecycle.onStart()

        currentPackageName = editorInfo?.packageName
        val inputType = editorInfo?.inputType ?: 0
        isPasswordField = isPasswordInputType(inputType)
        currentIsMultiLine = (inputType and InputType.TYPE_TEXT_FLAG_MULTI_LINE) != 0
        val imeOpts = editorInfo?.imeOptions ?: 0
        val noEnterAction = (imeOpts and EditorInfo.IME_FLAG_NO_ENTER_ACTION) != 0
        val rawAction = imeOpts and EditorInfo.IME_MASK_ACTION
        currentImeActionId = if (noEnterAction) EditorInfo.IME_ACTION_NONE else rawAction
        val actionKind = resolveActionKind(currentImeActionId)
        lastCommittedLength = 0
        lastUndoRestoreText = null
        val selected = currentInputConnection?.getSelectedText(0)?.toString().orEmpty()

        val hasMic = hasMicPermission()
        uiState.update {
            it.copy(
                phase = if (hasMic) ImePhase.IDLE else ImePhase.NO_PERMISSION,
                statusLine = if (hasMic) "Tap to talk or hold" else "Grant Microphone in Sotto",
                isPasswordField = isPasswordField,
                imeAction = actionKind,
                hasSelection = selected.isNotEmpty(),
                elapsedSec = 0,
                canUndo = false,
            )
        }

        if (hasMic) {
            serviceScope.launch {
                runCatching { app.engineManager.warmupAsr() }
            }
            if (!restarting && latestSettings.autoStartListening) {
                startDictation(handsFree = true)
            }
        }
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        super.onFinishInputView(finishingInput)
        stopTimer()
        app.engineManager.cancelListening()
        imeLifecycle.onStop()
    }

    override fun onDestroy() {
        stopTimer()
        app.engineManager.cancelListening()
        serviceScope.cancel()
        imeLifecycle.onDestroy()
        super.onDestroy()
    }

    private fun handleTapMic() {
        when (uiState.value.phase) {
            ImePhase.NO_PERMISSION -> openSettingsApp()
            ImePhase.LISTENING_HANDS_FREE, ImePhase.LISTENING_HOLD -> finishDictation()
            ImePhase.IDLE, ImePhase.ERROR -> startDictation(handsFree = true)
            ImePhase.PROCESSING -> Unit
        }
    }

    private fun handleHoldStart() {
        if (!hasMicPermission()) {
            openSettingsApp()
            return
        }
        startDictation(handsFree = false)
    }

    private fun startDictation(handsFree: Boolean) {
        serviceScope.launch {
            val started = app.engineManager.startListening(
                scope = serviceScope,
                handsFree = handsFree,
                onAutoStop = {
                    serviceScope.launch { finishDictation() }
                },
            )
            if (!started) {
                hapticReject()
                uiState.update {
                    it.copy(
                        phase = ImePhase.ERROR,
                        statusLine = "Microphone unavailable",
                    )
                }
                return@launch
            }
            hapticTap()
            startTimer()
            val rewriteReady = uiState.value.hasSelection && latestSettings.activeLlmModel() != null && !isPasswordField
            uiState.update {
                it.copy(
                    phase = if (handsFree) ImePhase.LISTENING_HANDS_FREE else ImePhase.LISTENING_HOLD,
                    statusLine = when {
                        rewriteReady -> "Speak edit instruction..."
                        handsFree -> "Listening... tap to stop"
                        else -> "Listening... release to send"
                    },
                )
            }
        }
    }

    private fun finishDictation() {
        val phase = uiState.value.phase
        if (phase != ImePhase.LISTENING_HANDS_FREE && phase != ImePhase.LISTENING_HOLD) return
        stopTimer()

        uiState.update { it.copy(phase = ImePhase.PROCESSING, statusLine = "Transcribing...") }

        serviceScope.launch {
            val ic = currentInputConnection
            val selectedText = ic?.getSelectedText(0)?.toString().orEmpty().ifBlank { null }
            val beforeCursor = ic?.getTextBeforeCursor(32, 0)?.toString().orEmpty()
            val context = DictationContext(
                textBeforeCursor = beforeCursor,
                packageName = currentPackageName,
                isPasswordField = isPasswordField,
                tone = latestSettings.toneForPackage(currentPackageName),
            )

            val outcome = runCatching {
                app.engineManager.stopAndTranscribe(
                    context = context,
                    selectedText = selectedText,
                ) { stage ->
                    uiState.update { it.copy(statusLine = stage) }
                }
            }.getOrElse { err ->
                hapticReject()
                uiState.update {
                    it.copy(
                        phase = ImePhase.ERROR,
                        statusLine = err.message ?: "Transcription failed",
                    )
                }
                return@launch
            }

            // Hands-free "delete that" / "undo that" voice command
            if (selectedText == null && lastCommittedLength > 0 && isVoiceUndoCommand(outcome.rawTranscript)) {
                undoLastDictation()
                hapticConfirm()
                uiState.update { it.copy(phase = ImePhase.IDLE) }
                return@launch
            }

            if (outcome.text.isNotEmpty()) {
                ic?.commitText(outcome.text, 1)
                hapticConfirm()
                lastCommittedLength = outcome.text.length
                lastUndoRestoreText = if (outcome.wasSelectionRewrite) selectedText else null
                val timing = buildString {
                    append("${outcome.asrMs} ms")
                    if (outcome.usedSmartLlm) append(" + ${outcome.cleanupMs} ms LLM")
                }
                uiState.update {
                    it.copy(
                        phase = ImePhase.IDLE,
                        statusLine = if (outcome.wasSelectionRewrite) "Rewrote selection" else "Tap to talk or hold",
                        canUndo = true,
                        hasSelection = false,
                        lastTimingBadge = timing,
                    )
                }
                if (latestSettings.autoReturnToPreviousIme) {
                    switchToPreviousKeyboard()
                }
            } else {
                uiState.update {
                    it.copy(
                        phase = ImePhase.IDLE,
                        statusLine = "No speech detected",
                    )
                }
            }
        }
    }

    private fun cancelDictation() {
        stopTimer()
        app.engineManager.cancelListening()
        hapticReject()
        uiState.update {
            it.copy(
                phase = ImePhase.IDLE,
                statusLine = "Cancelled",
            )
        }
    }

    private fun startTimer() {
        stopTimer()
        listeningStartedAtMs = System.currentTimeMillis()
        uiState.update { it.copy(elapsedSec = 0) }
        timerJob = serviceScope.launch {
            while (true) {
                kotlinx.coroutines.delay(250L)
                val sec = ((System.currentTimeMillis() - listeningStartedAtMs) / 1000L).toInt().coerceAtLeast(0)
                uiState.update { it.copy(elapsedSec = sec) }
            }
        }
    }

    private fun stopTimer() {
        timerJob?.cancel()
        timerJob = null
        uiState.update { it.copy(elapsedSec = 0) }
    }

    private fun isVoiceUndoCommand(raw: String): Boolean {
        val normalized = raw.trim().lowercase().replace(Regex("[^a-z\\s]"), "").replace(Regex("\\s+"), " ")
        return normalized in setOf("delete that", "undo that", "scratch last", "undo last")
    }

    private fun toggleCleanupMode() {
        if (latestSettings.activeLlmModel() == null) {
            openSettingsApp()
            return
        }
        val next = if (latestSettings.cleanupMode == CleanupMode.SMART) CleanupMode.FAST else CleanupMode.SMART
        serviceScope.launch { app.preferences.setCleanupMode(next) }
    }

    private fun undoLastDictation() {
        if (lastCommittedLength <= 0) return
        val ic = currentInputConnection
        ic?.deleteSurroundingText(lastCommittedLength, 0)
        val restore = lastUndoRestoreText
        if (!restore.isNullOrEmpty()) {
            ic?.commitText(restore, 1)
        }
        lastCommittedLength = 0
        lastUndoRestoreText = null
        uiState.update {
            it.copy(
                canUndo = false,
                statusLine = if (restore != null) "Restored original selection" else "Undid last dictation",
            )
        }
    }

    private fun sendBackspace() {
        hapticTap()
        currentInputConnection?.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DEL))
        currentInputConnection?.sendKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_DEL))
        lastCommittedLength = 0
        uiState.update { it.copy(canUndo = false) }
    }

    private fun insertQuickText(token: String) {
        hapticTap()
        val ic = currentInputConnection ?: return
        if (token in setOf(".", ",", "?", "!")) {
            val before = ic.getTextBeforeCursor(2, 0)?.toString().orEmpty()
            if (before.endsWith(" ")) {
                ic.deleteSurroundingText(1, 0)
            }
            ic.commitText("$token ", 1)
        } else {
            ic.commitText(token, 1)
        }
        lastCommittedLength = 0
        uiState.update { it.copy(canUndo = false) }
    }

    private fun performImeAction() {
        hapticTap()
        val ic = currentInputConnection
        val handled = when (currentImeActionId) {
            EditorInfo.IME_ACTION_SEND,
            EditorInfo.IME_ACTION_SEARCH,
            EditorInfo.IME_ACTION_GO,
            EditorInfo.IME_ACTION_NEXT,
            EditorInfo.IME_ACTION_DONE,
            -> ic?.performEditorAction(currentImeActionId) == true
            else -> false
        }
        if (!handled) {
            ic?.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER))
            ic?.sendKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER))
        }
        lastCommittedLength = 0
        uiState.update { it.copy(canUndo = false) }
    }

    private fun resolveActionKind(actionId: Int): ImeActionKind = when (actionId) {
        EditorInfo.IME_ACTION_SEND -> ImeActionKind.SEND
        EditorInfo.IME_ACTION_SEARCH -> ImeActionKind.SEARCH
        EditorInfo.IME_ACTION_GO -> ImeActionKind.GO
        EditorInfo.IME_ACTION_NEXT -> ImeActionKind.NEXT
        EditorInfo.IME_ACTION_DONE -> ImeActionKind.DONE
        else -> ImeActionKind.ENTER
    }

    private fun hapticTap() {
        if (!latestSettings.hapticFeedback) return
        window?.window?.decorView?.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
    }

    private fun hapticConfirm() {
        if (!latestSettings.hapticFeedback) return
        val constant = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            HapticFeedbackConstants.CONFIRM
        } else {
            HapticFeedbackConstants.KEYBOARD_TAP
        }
        window?.window?.decorView?.performHapticFeedback(constant)
    }

    private fun hapticReject() {
        if (!latestSettings.hapticFeedback) return
        val constant = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            HapticFeedbackConstants.REJECT
        } else {
            HapticFeedbackConstants.LONG_PRESS
        }
        window?.window?.decorView?.performHapticFeedback(constant)
    }

    private fun switchToPreviousKeyboard() {
        val switched = switchToPreviousInputMethod()
        if (!switched) {
            val imm = getSystemService(InputMethodManager::class.java)
            imm?.showInputMethodPicker()
        }
    }

    private fun openSettingsApp() {
        val intent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
    }

    private fun hasMicPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun isPasswordInputType(inputType: Int): Boolean {
        val variation = inputType and InputType.TYPE_MASK_VARIATION
        return variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
            variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
            variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD ||
            variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD
    }
}
