package dev.chauveau.sotto.audio

import android.content.res.AssetManager
import com.k2fsa.sherpa.onnx.SileroVadModelConfig
import com.k2fsa.sherpa.onnx.Vad
import com.k2fsa.sherpa.onnx.VadModelConfig

/**
 * Wraps sherpa-onnx's Silero VAD v5 for speech segmentation, silence trimming,
 * and hands-free auto-endpointing.
 */
class SileroVadProcessor(
    assetManager: AssetManager,
    modelAssetPath: String = "models/silero_vad_v5.onnx",
    minSilenceDurationSec: Float = 1.1f,
) {
    private val windowSize = 512 // 32 ms at 16 kHz
    private val vad: Vad

    private val residual = FloatArray(windowSize)
    private var residualCount = 0

    init {
        val silero = SileroVadModelConfig(
            model = modelAssetPath,
            threshold = 0.45f,
            minSilenceDuration = minSilenceDurationSec,
            minSpeechDuration = 0.2f,
            windowSize = windowSize,
            maxSpeechDuration = 30.0f,
        )
        val config = VadModelConfig(
            sileroVadModelConfig = silero,
            sampleRate = AudioCaptureController.SAMPLE_RATE,
            numThreads = 1,
            provider = "cpu",
            debug = false,
        )
        vad = Vad(assetManager, config)
    }

    /**
     * Feeds 16 kHz normalized [-1, 1] PCM audio into Silero VAD.
     * Returns true while speech is currently detected.
     */
    fun acceptSamples(samples: FloatArray, count: Int = samples.size): Boolean {
        var offset = 0
        while (offset < count) {
            val need = windowSize - residualCount
            val take = minOf(need, count - offset)
            System.arraycopy(samples, offset, residual, residualCount, take)
            residualCount += take
            offset += take
            if (residualCount == windowSize) {
                vad.acceptWaveform(residual)
                residualCount = 0
            }
        }
        return vad.isSpeechDetected()
    }

    /**
     * Flushes any trailing speech and drains all detected speech segments
     * into a single contiguous float buffer suitable for ASR.
     */
    fun flushAndCollectSpeech(): FloatArray {
        vad.flush()
        val segments = mutableListOf<FloatArray>()
        var total = 0
        while (!vad.empty()) {
            val seg = vad.front().samples
            vad.pop()
            if (seg.isNotEmpty()) {
                segments += seg
                total += seg.size
            }
        }
        if (total == 0) return FloatArray(0)

        // Insert a short 120 ms pause between separate VAD segments so ASR preserves boundaries
        val gap = (AudioCaptureController.SAMPLE_RATE * 0.12f).toInt()
        val out = FloatArray(total + gap * (segments.size - 1))
        var pos = 0
        segments.forEachIndexed { i, seg ->
            System.arraycopy(seg, 0, out, pos, seg.size)
            pos += seg.size
            if (i < segments.lastIndex) pos += gap
        }
        return out
    }

    fun hasCompletedSegment(): Boolean = !vad.empty()

    fun reset() {
        residualCount = 0
        vad.reset()
        vad.clear()
    }

    fun release() {
        vad.release()
    }
}
