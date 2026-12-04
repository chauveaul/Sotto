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
            threshold = 0.32f,
            minSilenceDuration = minSilenceDurationSec,
            minSpeechDuration = 0.12f,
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
     * Flushes any trailing speech and drains all detected speech segments.
     */
    fun flushAndCollectSegments(): List<FloatArray> {
        vad.flush()
        val segments = mutableListOf<FloatArray>()
        while (!vad.empty()) {
            val seg = vad.front().samples
            vad.pop()
            if (seg.isNotEmpty()) {
                segments += seg
            }
        }
        return segments
    }

    /**
     * Flushes any trailing speech and drains all detected speech segments
     * into a single contiguous float buffer suitable for short ASR clips.
     */
    fun flushAndCollectSpeech(): FloatArray {
        val segments = flushAndCollectSegments()
        if (segments.isEmpty()) return FloatArray(0)
        return joinSegmentsWithPadding(segments)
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

    companion object {
        const val MAX_CHUNK_SAMPLES = AudioCaptureController.SAMPLE_RATE * 24 // 24 s ceiling (< 30 s ASR limit)
        private const val EDGE_PAD_SAMPLES = (AudioCaptureController.SAMPLE_RATE * 0.20f).toInt()
        private const val GAP_SAMPLES = (AudioCaptureController.SAMPLE_RATE * 0.16f).toInt()

        /**
         * Packs VAD speech segments into ASR-safe chunks <= [maxChunkSamples] each.
         * Oversized unbroken segments are sliced at [maxChunkSamples] boundaries.
         */
        fun packSegmentsIntoChunks(
            segments: List<FloatArray>,
            maxChunkSamples: Int = MAX_CHUNK_SAMPLES,
        ): List<FloatArray> {
            if (segments.isEmpty()) return emptyList()
            val normalizedSegments = mutableListOf<FloatArray>()
            for (seg in segments) {
                if (seg.size <= maxChunkSamples) {
                    normalizedSegments += seg
                } else {
                    var offset = 0
                    while (offset < seg.size) {
                        val end = minOf(offset + maxChunkSamples, seg.size)
                        normalizedSegments += seg.copyOfRange(offset, end)
                        offset = end
                    }
                }
            }

            val chunks = mutableListOf<FloatArray>()
            val currentGroup = mutableListOf<FloatArray>()
            var currentSamples = 0
            for (seg in normalizedSegments) {
                val extra = if (currentGroup.isEmpty()) seg.size else GAP_SAMPLES + seg.size
                if (currentGroup.isNotEmpty() && currentSamples + extra > maxChunkSamples) {
                    chunks += joinSegmentsWithPadding(currentGroup)
                    currentGroup.clear()
                    currentSamples = 0
                }
                currentGroup += seg
                currentSamples += if (currentGroup.size == 1) seg.size else GAP_SAMPLES + seg.size
            }
            if (currentGroup.isNotEmpty()) {
                chunks += joinSegmentsWithPadding(currentGroup)
            }
            return chunks
        }

        private fun joinSegmentsWithPadding(segments: List<FloatArray>): FloatArray {
            val total = segments.sumOf { it.size }
            if (total == 0) return FloatArray(0)
            val out = FloatArray(EDGE_PAD_SAMPLES * 2 + total + GAP_SAMPLES * (segments.size - 1))
            var pos = EDGE_PAD_SAMPLES
            segments.forEachIndexed { i, seg ->
                System.arraycopy(seg, 0, out, pos, seg.size)
                pos += seg.size
                if (i < segments.lastIndex) pos += GAP_SAMPLES
            }
            return out
        }
    }
}
