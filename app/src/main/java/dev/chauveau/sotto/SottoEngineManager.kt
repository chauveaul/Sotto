package dev.chauveau.sotto

import android.content.Context
import android.net.Uri
import dev.chauveau.sotto.asr.SherpaAsrEngine
import dev.chauveau.sotto.audio.AudioCaptureController
import dev.chauveau.sotto.audio.AudioFileDecoder
import dev.chauveau.sotto.audio.SileroVadProcessor
import dev.chauveau.sotto.cleanup.DictationContext
import dev.chauveau.sotto.cleanup.SmartCleanupEngine
import dev.chauveau.sotto.storage.SottoPreferencesStore
import dev.chauveau.sotto.storage.SottoSettings
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

data class DictationOutcome(
    val text: String,
    val rawTranscript: String,
    val asrMs: Long,
    val cleanupMs: Long,
    val usedSmartLlm: Boolean,
    val wasSelectionRewrite: Boolean = false,
)

/**
 * Coordinates the full local dictation pipeline:
 * AudioCapture + Silero VAD -> sherpa-onnx ASR -> Fast/Smart Cleanup,
 * plus automatic idle unloading of heavy native models to stay friendly to Android's LMK.
 */
class SottoEngineManager(
    context: Context,
    private val preferences: SottoPreferencesStore,
    private val appScope: CoroutineScope,
) {
    private val appContext = context.applicationContext
    val audioCapture = AudioCaptureController(appContext)
    private val asrEngine = SherpaAsrEngine(appContext)
    private val cleanupEngine = SmartCleanupEngine()

    private var vad: SileroVadProcessor? = null
    private var vadSilenceMsLoaded = -1
    private var llmIdleJob: Job? = null
    private var asrIdleJob: Job? = null

    val amplitude: StateFlow<Float> get() = audioCapture.amplitude
    val isRecording: StateFlow<Boolean> get() = audioCapture.isRecording
    val micSilentWarning: StateFlow<Boolean> get() = audioCapture.micSilentWarning
    val activeInputLabel: StateFlow<String?> get() = audioCapture.activeInputLabel

    suspend fun warmupAsr() {
        val settings = preferences.currentSettings()
        asrEngine.ensureLoaded(settings.activeAsrModel())
        scheduleIdleUnloads()
    }

    suspend fun startListening(
        scope: CoroutineScope,
        handsFree: Boolean,
        onAutoStop: () -> Unit,
    ): Boolean {
        val settings = preferences.currentSettings()
        val vadProcessor = getOrInitVad(settings.vadSilenceMs)
        // Warm up ASR in the background while the user speaks
        appScope.launch {
            runCatching { asrEngine.ensureLoaded(settings.activeAsrModel()) }
        }
        cancelIdleTimers()
        return audioCapture.start(
            scope = scope,
            vad = vadProcessor,
            autoStopOnSilence = handsFree && settings.handsFreeAutoStop,
            silenceTimeoutMs = settings.vadSilenceMs,
            preferBluetoothMic = settings.preferBluetoothMic,
            onAutoStop = onAutoStop,
        )
    }

    suspend fun stopAndTranscribe(
        context: DictationContext,
        selectedText: String? = null,
        onStageChange: (String) -> Unit = {},
    ): DictationOutcome {
        val recorded = audioCapture.stopAndCollect()
        if (recorded.chunks.isEmpty()) {
            scheduleIdleUnloads()
            return DictationOutcome("", "", 0L, 0L, false)
        }

        val settings = preferences.currentSettings()
        onStageChange("Transcribing...")
        asrEngine.ensureLoaded(settings.activeAsrModel())
        val asr = asrEngine.transcribeChunks(
            chunks = recorded.chunks,
            sampleRate = AudioCaptureController.SAMPLE_RATE,
            onChunkProgress = { idx, total ->
                onStageChange("Transcribing ($idx/$total)...")
            },
        )
        if (asr.text.isBlank()) {
            scheduleIdleUnloads()
            return DictationOutcome("", "", asr.inferenceMs, 0L, false)
        }

        // Select-to-rewrite mode when text is highlighted and a Smart LLM is installed
        if (!selectedText.isNullOrBlank() && !context.isPasswordField && settings.activeLlmModel() != null) {
            onStageChange("Rewriting selection...")
            val rewritten = cleanupEngine.rewriteSelection(
                selectedText = selectedText,
                instruction = asr.text,
                settings = settings,
                context = context,
            )
            if (rewritten != null) {
                scheduleIdleUnloads()
                return DictationOutcome(
                    text = rewritten.text,
                    rawTranscript = asr.text,
                    asrMs = asr.inferenceMs,
                    cleanupMs = rewritten.cleanupMs,
                    usedSmartLlm = true,
                    wasSelectionRewrite = true,
                )
            }
        }

        onStageChange("Cleaning up...")
        val cleaned = cleanupEngine.clean(asr.text, settings, context)
        scheduleIdleUnloads()
        return DictationOutcome(
            text = cleaned.text,
            rawTranscript = asr.text,
            asrMs = asr.inferenceMs,
            cleanupMs = cleaned.cleanupMs,
            usedSmartLlm = cleaned.usedSmartLlm,
        )
    }

    suspend fun transcribeAudioUri(
        uri: Uri,
        onStageChange: (String) -> Unit = {},
    ): DictationOutcome {
        cancelIdleTimers()
        onStageChange("Decoding audio...")
        val decoded = AudioFileDecoder.decodeToChunks(appContext, uri)
        if (decoded.chunks.isEmpty()) {
            scheduleIdleUnloads()
            return DictationOutcome("", "", 0L, 0L, false)
        }

        val settings = preferences.currentSettings()
        onStageChange("Loading speech model...")
        asrEngine.ensureLoaded(settings.activeAsrModel())
        onStageChange("Transcribing...")
        val asr = asrEngine.transcribeChunks(
            chunks = decoded.chunks,
            sampleRate = AudioCaptureController.SAMPLE_RATE,
            onChunkProgress = { idx, total ->
                onStageChange("Transcribing ($idx/$total)...")
            },
        )
        if (asr.text.isBlank()) {
            scheduleIdleUnloads()
            return DictationOutcome("", "", asr.inferenceMs, 0L, false)
        }

        onStageChange("Cleaning up...")
        val cleaned = cleanupEngine.clean(
            rawTranscript = asr.text,
            settings = settings,
            context = DictationContext(tone = settings.defaultTone),
        )
        scheduleIdleUnloads()
        return DictationOutcome(
            text = cleaned.text,
            rawTranscript = asr.text,
            asrMs = asr.inferenceMs,
            cleanupMs = cleaned.cleanupMs,
            usedSmartLlm = cleaned.usedSmartLlm,
        )
    }

    fun cancelListening() {
        audioCapture.cancel()
        scheduleIdleUnloads()
    }

    suspend fun releaseLlmForMemoryPressure() {
        llmIdleJob?.cancel()
        cleanupEngine.unloadLlm()
    }

    suspend fun releaseAll() {
        cancelIdleTimers()
        audioCapture.cancel()
        cleanupEngine.unloadLlm()
        asrEngine.unload()
        vad?.release()
        vad = null
        vadSilenceMsLoaded = -1
    }

    private fun getOrInitVad(silenceMs: Int): SileroVadProcessor? {
        if (vad != null && vadSilenceMsLoaded == silenceMs) return vad
        vad?.release()
        vad = runCatching {
            SileroVadProcessor(
                assetManager = appContext.assets,
                modelAssetPath = SottoSettings.BUNDLED_SILERO_VAD_ASSET,
                minSilenceDurationSec = silenceMs / 1000f,
            )
        }.getOrNull()
        vadSilenceMsLoaded = silenceMs
        return vad
    }

    private fun cancelIdleTimers() {
        llmIdleJob?.cancel()
        asrIdleJob?.cancel()
    }

    private fun scheduleIdleUnloads() {
        llmIdleJob?.cancel()
        llmIdleJob = appScope.launch {
            delay(LLM_IDLE_UNLOAD_MS)
            cleanupEngine.unloadLlm()
        }
        asrIdleJob?.cancel()
        asrIdleJob = appScope.launch {
            delay(ASR_IDLE_UNLOAD_MS)
            asrEngine.unload()
        }
    }

    companion object {
        private const val LLM_IDLE_UNLOAD_MS = 60_000L
        private const val ASR_IDLE_UNLOAD_MS = 5 * 60_000L
    }
}
