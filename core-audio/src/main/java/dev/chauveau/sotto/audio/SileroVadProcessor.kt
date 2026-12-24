package dev.chauveau.sotto.audio

import android.content.res.AssetManager
import com.k2fsa.sherpa.onnx.SileroVadModelConfig
import com.k2fsa.sherpa.onnx.Vad
import com.k2fsa.sherpa.onnx.VadModelConfig

internal interface NativeVadHandle {
    fun acceptWaveform(samples: FloatArray)
    fun isSpeechDetected(): Boolean
    fun flush()
    fun empty(): Boolean
    fun frontSamples(): FloatArray
    fun pop()
    fun reset()
    fun clear()
    fun release()
}

private class SherpaVadHandle(
    private val vad: Vad,
) : NativeVadHandle {
    override fun acceptWaveform(samples: FloatArray) = vad.acceptWaveform(samples)
    override fun isSpeechDetected(): Boolean = vad.isSpeechDetected()
    override fun flush() = vad.flush()
    override fun empty(): Boolean = vad.empty()
    override fun frontSamples(): FloatArray = vad.front().samples
    override fun pop() = vad.pop()
    override fun reset() = vad.reset()
    override fun clear() = vad.clear()
    override fun release() = vad.release()
}

/**
 * Wraps sherpa-onnx's Silero VAD v5 for speech segmentation, silence trimming,
 * and hands-free auto-endpointing.
 *
 * All native calls are serialized under [lock] and guarded by [released] because
 * sherpa-onnx's [Vad] JNI wrapper holds an unsynchronized raw native pointer whose
 * release()/finalize() calls C++ delete before clearing the pointer.
 */
class SileroVadProcessor internal constructor(
    private val vad: NativeVadHandle,
    private val windowSize: Int = 512,
) {
    private val lock = Any()
    @Volatile
    private var released = false

    private val residual = FloatArray(windowSize)
    private var residualCount = 0

    constructor(
        assetManager: AssetManager,
        modelAssetPath: String = "models/silero_vad_v5.onnx",
        minSilenceDurationSec: Float = 1.1f,
    ) : this(
        vad = SherpaVadHandle(
            Vad(
                assetManager,
                VadModelConfig(
                    sileroVadModelConfig = SileroVadModelConfig(
                        model = modelAssetPath,
                        threshold = 0.32f,
                        minSilenceDuration = minSilenceDurationSec,
                        minSpeechDuration = 0.12f,
                        windowSize = 512,
                        maxSpeechDuration = 30.0f,
                    ),
                    sampleRate = AudioCaptureController.SAMPLE_RATE,
                    numThreads = 1,
                    provider = "cpu",
                    debug = false,
                ),
            ),
        ),
        windowSize = 512,
    )

    val isReleased: Boolean
        get() = released

    /**
     * Feeds 16 kHz normalized [-1, 1] PCM audio into Silero VAD.
     * Returns true while speech is currently detected.
     */
    fun acceptSamples(samples: FloatArray, count: Int = samples.size): Boolean = synchronized(lock) {
        if (released) return false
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
    fun flushAndCollectSegments(): List<FloatArray> = synchronized(lock) {
        if (released) return emptyList()
        vad.flush()
        val segments = mutableListOf<FloatArray>()
        while (!vad.empty()) {
            val seg = vad.frontSamples()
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

    fun hasCompletedSegment(): Boolean = synchronized(lock) {
        !released && !vad.empty()
    }

    fun reset() = synchronized(lock) {
        if (released) return
        residualCount = 0
        vad.reset()
        vad.clear()
    }

    fun release() = synchronized(lock) {
        if (released) return
        released = true
        residualCount = 0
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
