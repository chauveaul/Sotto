package dev.chauveau.sotto.audio

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.sqrt

data class RecordedAudio(
    val samples: FloatArray,
    val chunks: List<FloatArray>,
    val durationMs: Long,
    val vadTrimmed: Boolean,
)

/**
 * Captures 16 kHz mono PCM16 audio via [MediaRecorder.AudioSource.VOICE_RECOGNITION],
 * tracks live RMS amplitude for the waveform UI, and optionally uses [SileroVadProcessor]
 * to trim silence and auto-stop in hands-free mode.
 */
class AudioCaptureController(context: Context) {
    private val appContext = context.applicationContext
    private val audioManager = appContext.getSystemService(AudioManager::class.java)

    private val _amplitude = MutableStateFlow(0f)
    val amplitude: StateFlow<Float> = _amplitude.asStateFlow()

    private val _isRecording = MutableStateFlow(false)
    val isRecording: StateFlow<Boolean> = _isRecording.asStateFlow()

    private val _micSilentWarning = MutableStateFlow(false)
    val micSilentWarning: StateFlow<Boolean> = _micSilentWarning.asStateFlow()

    private val _activeInputLabel = MutableStateFlow<String?>(null)
    val activeInputLabel: StateFlow<String?> = _activeInputLabel.asStateFlow()

    private val stateLock = Any()
    private var recordJob: Job? = null
    private var lastRecordJob: Job? = null
    private var audioRecord: AudioRecord? = null
    private var focusRequest: AudioFocusRequest? = null
    private var usedCommunicationDevice = false

    private val rawLock = Any()
    private var rawChunks = ArrayList<FloatArray>(64)
    private var rawTotalSamples = 0
    private var activeVad: SileroVadProcessor? = null
    private var startedAtMs = 0L

    @SuppressLint("MissingPermission")
    fun start(
        scope: CoroutineScope,
        vad: SileroVadProcessor?,
        autoStopOnSilence: Boolean,
        silenceTimeoutMs: Int,
        preferBluetoothMic: Boolean = true,
        onAutoStop: () -> Unit = {},
    ): Boolean {
        if (_isRecording.value) return true

        val minBufBytes = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        ).coerceAtLeast(FRAME_SAMPLES * 2)

        val recorder = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minBufBytes * 4,
            )
        } catch (_: SecurityException) {
            return false
        }

        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            return false
        }

        synchronized(rawLock) {
            rawChunks.clear()
            rawTotalSamples = 0
        }
        vad?.reset()

        val recorderReleased = AtomicBoolean(false)
        fun releaseRecorderOnce() {
            if (recorderReleased.compareAndSet(false, true)) {
                runCatching { recorder.stop() }
                runCatching { recorder.release() }
            }
        }

        synchronized(stateLock) {
            if (_isRecording.value) {
                releaseRecorderOnce()
                return true
            }
            activeVad = vad
            audioRecord = recorder
            startedAtMs = System.currentTimeMillis()
            _micSilentWarning.value = false

            configurePreferredMic(recorder, preferBluetoothMic)
            requestTransientAudioFocus()
            recorder.startRecording()
            _isRecording.value = true

            val job = scope.launch(Dispatchers.IO) {
                try {
                    val pcmBuf = ShortArray(FRAME_SAMPLES)
                    var heardSpeech = false
                    var heardAnySignal = false
                    var lastSpeechMs = System.currentTimeMillis()
                    var autoStopFired = false

                    while (isActive && _isRecording.value) {
                        val read = recorder.read(pcmBuf, 0, pcmBuf.size)
                        if (read <= 0) continue

                        val floats = FloatArray(read)
                        var sumSq = 0.0
                        var maxAbs = 0
                        for (i in 0 until read) {
                            val rawSample = pcmBuf[i].toInt()
                            val absRaw = if (rawSample < 0) -rawSample else rawSample
                            if (absRaw > maxAbs) maxAbs = absRaw
                            val v = pcmBuf[i] / 32768.0f
                            floats[i] = v
                            sumSq += v * v
                        }

                        if (maxAbs > 2) {
                            heardAnySignal = true
                            if (_micSilentWarning.value) _micSilentWarning.value = false
                        } else if (!heardAnySignal && System.currentTimeMillis() - startedAtMs >= 1800L) {
                            _micSilentWarning.value = true
                        }

                        val rms = sqrt(sumSq / read).toFloat()
                        // Smooth perceptual gain for waveform bars
                        val normalized = (rms * 5.5f).coerceIn(0f, 1f)
                        _amplitude.value = normalized

                        synchronized(rawLock) {
                            if (rawTotalSamples + read <= MAX_RECORDING_SAMPLES) {
                                rawChunks.add(floats)
                                rawTotalSamples += read
                            }
                        }

                        val now = System.currentTimeMillis()
                        val speechNow = if (vad != null) {
                            vad.acceptSamples(floats, read)
                        } else {
                            rms > 0.015f
                        }

                        if (speechNow) {
                            heardSpeech = true
                            lastSpeechMs = now
                        } else if (autoStopOnSilence && heardSpeech && !autoStopFired) {
                            val silentFor = now - lastSpeechMs
                            if (silentFor >= silenceTimeoutMs) {
                                autoStopFired = true
                                onAutoStop()
                                break
                            }
                        }
                    }
                } finally {
                    // Release native AudioRecord ONLY after the sole reader thread has exited read().
                    releaseRecorderOnce()
                }
            }
            // Fallback in case the scope was already cancelled before the coroutine body entered try/finally.
            job.invokeOnCompletion { releaseRecorderOnce() }
            recordJob = job
            lastRecordJob = job
        }
        return true
    }

    suspend fun stopAndCollect(): RecordedAudio {
        _isRecording.value = false
        _amplitude.value = 0f
        _micSilentWarning.value = false
        _activeInputLabel.value = null

        val job: Job?
        val rec: AudioRecord?
        val vad: SileroVadProcessor?
        synchronized(stateLock) {
            job = recordJob
            recordJob = null
            rec = audioRecord
            audioRecord = null
            vad = activeVad
            activeVad = null
        }

        // Stop unblocks recorder.read(); recordJob's finally releases native AudioRecord after read() returns.
        runCatching { rec?.stop() }
        withContext(NonCancellable) {
            job?.join()
        }
        clearCommunicationDeviceIfNeeded()
        abandonAudioFocus()

        val durationMs = (System.currentTimeMillis() - startedAtMs).coerceAtLeast(0L)
        val vadSegments = vad?.flushAndCollectSegments().orEmpty()
        val vadTotalSamples = vadSegments.sumOf { it.size }
        if (vadTotalSamples >= MIN_SPEECH_SAMPLES) {
            val chunks = SileroVadProcessor.packSegmentsIntoChunks(vadSegments)
                .map { normalizeQuietSpeech(it) }
            val joined = if (chunks.size == 1) chunks[0] else concatArrays(chunks)
            return RecordedAudio(
                samples = joined,
                chunks = chunks,
                durationMs = durationMs,
                vadTrimmed = true,
            )
        }

        // Fallback to raw capture if VAD filtered out very short utterances
        val raw = synchronized(rawLock) {
            val out = FloatArray(rawTotalSamples)
            var pos = 0
            for (chunk in rawChunks) {
                System.arraycopy(chunk, 0, out, pos, chunk.size)
                pos += chunk.size
            }
            rawChunks.clear()
            rawTotalSamples = 0
            out
        }
        if (raw.isEmpty()) {
            return RecordedAudio(
                samples = FloatArray(0),
                chunks = emptyList(),
                durationMs = durationMs,
                vadTrimmed = false,
            )
        }
        val chunks = SileroVadProcessor.packSegmentsIntoChunks(listOf(raw))
            .map { normalizeQuietSpeech(it) }
        val joined = if (chunks.size == 1) chunks[0] else concatArrays(chunks)
        return RecordedAudio(
            samples = joined,
            chunks = chunks,
            durationMs = durationMs,
            vadTrimmed = false,
        )
    }

    fun cancel() {
        _isRecording.value = false
        _amplitude.value = 0f
        _micSilentWarning.value = false
        _activeInputLabel.value = null

        val job: Job?
        val rec: AudioRecord?
        val vad: SileroVadProcessor?
        synchronized(stateLock) {
            job = recordJob
            recordJob = null
            rec = audioRecord
            audioRecord = null
            vad = activeVad
            activeVad = null
        }

        job?.cancel()
        // Only stop() here to unblock read(); recordJob's finally releases native AudioRecord safely.
        runCatching { rec?.stop() }
        clearCommunicationDeviceIfNeeded()
        abandonAudioFocus()
        synchronized(rawLock) {
            rawChunks.clear()
            rawTotalSamples = 0
        }
        if (vad != null) {
            if (job != null) {
                job.invokeOnCompletion { vad.reset() }
            } else {
                vad.reset()
            }
        }
    }

    /**
     * Cancels any active capture and waits (uncancellably) until the IO read loop has
     * exited and released its native AudioRecord handle.
     */
    suspend fun cancelAndJoin() {
        cancel()
        awaitPendingStop()
    }

    /**
     * Waits for any previously cancelled recording job to finish exiting native read() / VAD calls.
     */
    suspend fun awaitPendingStop() {
        val pending = synchronized(stateLock) { lastRecordJob }
        if (pending != null) {
            withContext(NonCancellable) {
                pending.join()
            }
        }
    }

    /**
     * Prefers connected Bluetooth (LE Audio / SCO) or wired/USB headset mics when available,
     * using AudioManager input enumeration (requires zero Bluetooth permissions).
     */
    private fun configurePreferredMic(recorder: AudioRecord, preferBluetooth: Boolean) {
        _activeInputLabel.value = null
        if (!preferBluetooth) return
        val am = audioManager ?: return

        runCatching {
            val inputs = am.getDevices(AudioManager.GET_DEVICES_INPUTS)
            val btTypes = buildList {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    add(AudioDeviceInfo.TYPE_BLE_HEADSET)
                }
                add(AudioDeviceInfo.TYPE_BLUETOOTH_SCO)
            }
            val wiredTypes = listOf(
                AudioDeviceInfo.TYPE_USB_HEADSET,
                AudioDeviceInfo.TYPE_WIRED_HEADSET,
                AudioDeviceInfo.TYPE_USB_DEVICE,
            )

            val preferred = inputs.firstOrNull { it.type in btTypes }
                ?: inputs.firstOrNull { it.type in wiredTypes }
                ?: return

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && preferred.type in btTypes) {
                val commMatch = am.availableCommunicationDevices.firstOrNull {
                    it.type == preferred.type && it.id == preferred.id
                } ?: am.availableCommunicationDevices.firstOrNull { it.type in btTypes }
                if (commMatch != null && am.setCommunicationDevice(commMatch)) {
                    usedCommunicationDevice = true
                }
            }

            if (recorder.setPreferredDevice(preferred)) {
                _activeInputLabel.value = when (preferred.type) {
                    AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "BT Mic"
                    AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_DEVICE -> "USB Mic"
                    AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Headset"
                    else -> "BT LE Mic"
                }
            }
        }
    }

    private fun clearCommunicationDeviceIfNeeded() {
        val shouldClear = synchronized(stateLock) {
            if (!usedCommunicationDevice) return
            usedCommunicationDevice = false
            true
        }
        if (shouldClear && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            runCatching { audioManager?.clearCommunicationDevice() }
        }
    }

    private fun requestTransientAudioFocus() {
        val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANT)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
            )
            .build()
        synchronized(stateLock) {
            focusRequest = req
        }
        audioManager?.requestAudioFocus(req)
    }

    private fun abandonAudioFocus() {
        val req = synchronized(stateLock) {
            focusRequest.also { focusRequest = null }
        }
        req?.let { audioManager?.abandonAudioFocusRequest(it) }
    }

    companion object {
        const val SAMPLE_RATE = 16_000
        const val FRAME_SAMPLES = 512 // 32 ms
        private const val MIN_SPEECH_SAMPLES = SAMPLE_RATE / 5 // 200 ms
        private const val MAX_RECORDING_SAMPLES = SAMPLE_RATE * 120 // 2 min cap

        /**
         * VOICE_RECOGNITION disables Android's AGC, so quiet speech can sit around 0.03-0.08 peak.
         * Gently normalize toward 0.85 peak (capped at +18 dB / 8x) so ASR gets crisp dynamics
         * without blowing up background hiss on empty clips.
         */
        internal fun concatArrays(parts: List<FloatArray>): FloatArray {
            val total = parts.sumOf { it.size }
            val out = FloatArray(total)
            var pos = 0
            for (p in parts) {
                System.arraycopy(p, 0, out, pos, p.size)
                pos += p.size
            }
            return out
        }

        internal fun normalizeQuietSpeech(samples: FloatArray): FloatArray {
            if (samples.isEmpty()) return samples
            var peak = 0f
            for (s in samples) {
                val a = abs(s)
                if (a > peak) peak = a
            }
            // Ignore near-silence so we don't amplify pure mic floor noise
            if (peak < 0.008f || peak >= 0.80f) return samples
            val gain = (0.85f / peak).coerceAtMost(8.0f)
            val out = FloatArray(samples.size)
            for (i in samples.indices) {
                out[i] = (samples[i] * gain).coerceIn(-0.98f, 0.98f)
            }
            return out
        }
    }
}
