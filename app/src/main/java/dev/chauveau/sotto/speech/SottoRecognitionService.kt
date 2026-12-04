package dev.chauveau.sotto.speech

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.speech.RecognitionService
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.core.content.ContextCompat
import dev.chauveau.sotto.SottoApplication
import dev.chauveau.sotto.cleanup.DictationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * Android system-wide Speech RecognitionService backed by Sotto's local pipeline.
 * Allows GrapheneOS / HeliBoard / FlorisBoard / Vanadium / OsmAnd to select Sotto as
 * the default on-device Voice Input service (Settings -> System -> Languages -> Voice input).
 */
class SottoRecognitionService : RecognitionService() {
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var rmsJob: Job? = null
    private var activeCallback: Callback? = null
    private var isFinishing = false

    private val app: SottoApplication
        get() = application as SottoApplication

    override fun onStartListening(recognizerIntent: Intent?, listener: Callback?) {
        if (listener == null) return
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            runCatching { listener.error(SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) }
            return
        }

        activeCallback = listener
        isFinishing = false
        val callingPkg = recognizerIntent?.getStringExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE)

        serviceScope.launch {
            val started = app.engineManager.startListening(
                scope = serviceScope,
                handsFree = true,
                onAutoStop = {
                    serviceScope.launch { finishAndDeliver(listener, callingPkg) }
                },
            )
            if (!started) {
                runCatching { listener.error(SpeechRecognizer.ERROR_AUDIO) }
                activeCallback = null
                return@launch
            }

            runCatching {
                listener.readyForSpeech(Bundle())
                listener.beginningOfSpeech()
            }

            rmsJob?.cancel()
            rmsJob = serviceScope.launch {
                app.engineManager.amplitude.collect { amp ->
                    // Map [0, 1] amplitude to Android SpeechRecognizer's [-2, 10] dB RMS range
                    val rmsDb = -2f + amp * 12f
                    runCatching { listener.rmsChanged(rmsDb) }
                }
            }
        }
    }

    override fun onStopListening(listener: Callback?) {
        val cb = listener ?: activeCallback ?: return
        serviceScope.launch { finishAndDeliver(cb, callingPackage = null) }
    }

    override fun onCancel(listener: Callback?) {
        rmsJob?.cancel()
        rmsJob = null
        activeCallback = null
        isFinishing = false
        app.engineManager.cancelListening()
    }

    override fun onDestroy() {
        rmsJob?.cancel()
        app.engineManager.cancelListening()
        serviceScope.cancel()
        super.onDestroy()
    }

    private suspend fun finishAndDeliver(listener: Callback, callingPackage: String?) {
        if (isFinishing) return
        isFinishing = true
        rmsJob?.cancel()
        rmsJob = null

        runCatching { listener.endOfSpeech() }

        val settings = app.preferences.currentSettings()
        val context = DictationContext(
            packageName = callingPackage,
            tone = settings.toneForPackage(callingPackage),
        )

        val outcome = runCatching {
            app.engineManager.stopAndTranscribe(context)
        }.getOrElse {
            runCatching { listener.error(SpeechRecognizer.ERROR_CLIENT) }
            activeCallback = null
            isFinishing = false
            return
        }

        if (outcome.text.isBlank()) {
            runCatching { listener.error(SpeechRecognizer.ERROR_NO_MATCH) }
        } else {
            val results = Bundle().apply {
                putStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION, arrayListOf(outcome.text))
                putFloatArray(SpeechRecognizer.CONFIDENCE_SCORES, floatArrayOf(1.0f))
            }
            runCatching { listener.results(results) }
        }
        activeCallback = null
        isFinishing = false
    }
}
