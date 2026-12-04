package dev.chauveau.sotto.ime

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.inputmethodservice.InputMethodService
import android.text.InputType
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
    private var currentPackageName: String? = null
    private var isPasswordField = false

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
    }

    override fun onCreateInputView(): View {
        imeLifecycle.attachToDecorView(window?.window?.decorView)
        return ComposeView(this).apply {
            setViewCompositionStrategy(ViewCompositionStrategy.DisposeOnViewTreeLifecycleDestroyed)
            setContent {
                SottoTheme {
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
                        onEnter = ::sendEnter,
                        onSwitchKeyboard = ::switchToPreviousKeyboard,
                        onOpenSettings = ::openSettingsApp,
                    )
                }
            }
        }
    }

    override fun onStartInputView(editorInfo: EditorInfo?, restarting: Boolean) {
        super.onStartInputView(editorInfo, restarting)
        imeLifecycle.attachToDecorView(window?.window?.decorView)
        imeLifecycle.onStart()

        currentPackageName = editorInfo?.packageName
        isPasswordField = isPasswordInputType(editorInfo?.inputType ?: 0)
        lastCommittedLength = 0

        val hasMic = hasMicPermission()
        uiState.update {
            it.copy(
                phase = if (hasMic) ImePhase.IDLE else ImePhase.NO_PERMISSION,
                statusLine = if (hasMic) "Tap to talk or hold" else "Grant Microphone in Sotto",
                isPasswordField = isPasswordField,
                canUndo = false,
            )
        }

        if (hasMic) {
            serviceScope.launch {
                runCatching { app.engineManager.warmupAsr() }
            }
        }
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        super.onFinishInputView(finishingInput)
        app.engineManager.cancelListening()
        imeLifecycle.onStop()
    }

    override fun onDestroy() {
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
                uiState.update {
                    it.copy(
                        phase = ImePhase.ERROR,
                        statusLine = "Microphone unavailable",
                    )
                }
                return@launch
            }
            uiState.update {
                it.copy(
                    phase = if (handsFree) ImePhase.LISTENING_HANDS_FREE else ImePhase.LISTENING_HOLD,
                    statusLine = if (handsFree) "Listening... tap to stop" else "Listening... release to send",
                )
            }
        }
    }

    private fun finishDictation() {
        val phase = uiState.value.phase
        if (phase != ImePhase.LISTENING_HANDS_FREE && phase != ImePhase.LISTENING_HOLD) return

        uiState.update { it.copy(phase = ImePhase.PROCESSING, statusLine = "Transcribing...") }

        serviceScope.launch {
            val beforeCursor = currentInputConnection?.getTextBeforeCursor(32, 0)?.toString().orEmpty()
            val context = DictationContext(
                textBeforeCursor = beforeCursor,
                packageName = currentPackageName,
                isPasswordField = isPasswordField,
                tone = latestSettings.toneForPackage(currentPackageName),
            )

            val outcome = runCatching {
                app.engineManager.stopAndTranscribe(context) { stage ->
                    uiState.update { it.copy(statusLine = stage) }
                }
            }.getOrElse { err ->
                uiState.update {
                    it.copy(
                        phase = ImePhase.ERROR,
                        statusLine = err.message ?: "Transcription failed",
                    )
                }
                return@launch
            }

            if (outcome.text.isNotEmpty()) {
                currentInputConnection?.commitText(outcome.text, 1)
                lastCommittedLength = outcome.text.length
                val timing = buildString {
                    append("${outcome.asrMs} ms")
                    if (outcome.usedSmartLlm) append(" + ${outcome.cleanupMs} ms LLM")
                }
                uiState.update {
                    it.copy(
                        phase = ImePhase.IDLE,
                        statusLine = "Tap to talk or hold",
                        canUndo = true,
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
        app.engineManager.cancelListening()
        uiState.update {
            it.copy(
                phase = ImePhase.IDLE,
                statusLine = "Cancelled",
            )
        }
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
        currentInputConnection?.deleteSurroundingText(lastCommittedLength, 0)
        lastCommittedLength = 0
        uiState.update { it.copy(canUndo = false, statusLine = "Undid last dictation") }
    }

    private fun sendBackspace() {
        currentInputConnection?.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DEL))
        currentInputConnection?.sendKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_DEL))
        lastCommittedLength = 0
        uiState.update { it.copy(canUndo = false) }
    }

    private fun sendEnter() {
        currentInputConnection?.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER))
        currentInputConnection?.sendKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER))
        lastCommittedLength = 0
        uiState.update { it.copy(canUndo = false) }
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
