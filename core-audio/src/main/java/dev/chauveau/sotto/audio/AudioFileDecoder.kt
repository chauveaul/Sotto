package dev.chauveau.sotto.audio

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.nio.ByteOrder

data class DecodedAudioFile(
    val chunks: List<FloatArray>,
    val durationMs: Long,
)

/**
 * Decodes local/shared voice notes (.ogg/Opus, .m4a/AAC, .mp3, .wav, .flac, .amr)
 * to 16 kHz mono normalized FloatArray chunks using Android's built-in MediaExtractor + MediaCodec.
 * Runs 100% offline with zero network or external codec dependencies.
 */
object AudioFileDecoder {
    private const val TARGET_RATE = AudioCaptureController.SAMPLE_RATE
    private const val MAX_DURATION_SEC = 600 // 10-minute cap to keep memory bounded

    suspend fun decodeToChunks(
        context: Context,
        uri: Uri,
    ): DecodedAudioFile = withContext(Dispatchers.IO) {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(context, uri, null)
            val audioTrack = (0 until extractor.trackCount).firstOrNull { idx ->
                val mime = extractor.getTrackFormat(idx).getString(MediaFormat.KEY_MIME).orEmpty()
                mime.startsWith("audio/")
            } ?: error("No audio track found in shared file.")

            extractor.selectTrack(audioTrack)
            val format = extractor.getTrackFormat(audioTrack)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: error("Missing audio MIME type.")
            var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channelCount = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)

            codec = MediaCodec.createDecoderByType(mime).apply {
                configure(format, null, null, 0)
                start()
            }

            val monoChunks = ArrayList<FloatArray>(64)
            var totalMonoSamples = 0
            val maxSourceSamples = sampleRate * MAX_DURATION_SEC

            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false

            while (!outputDone) {
                if (!inputDone) {
                    val inIdx = codec.dequeueInputBuffer(10_000L)
                    if (inIdx >= 0) {
                        val inBuf = codec.getInputBuffer(inIdx)
                        if (inBuf != null) {
                            val sampleSize = extractor.readSampleData(inBuf, 0)
                            if (sampleSize < 0) {
                                codec.queueInputBuffer(inIdx, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                codec.queueInputBuffer(inIdx, 0, sampleSize, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                        }
                    }
                }

                val outIdx = codec.dequeueOutputBuffer(info, 10_000L)
                when {
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val outFmt = codec.outputFormat
                        if (outFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sampleRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (outFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            channelCount = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
                        }
                    }
                    outIdx >= 0 -> {
                        val outBuf = codec.getOutputBuffer(outIdx)
                        if (outBuf != null && info.size > 0 && totalMonoSamples < maxSourceSamples) {
                            outBuf.position(info.offset)
                            outBuf.limit(info.offset + info.size)
                            val shortBuf = outBuf.slice().order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                            val frames = shortBuf.remaining() / channelCount
                            if (frames > 0) {
                                val mono = FloatArray(frames)
                                for (f in 0 until frames) {
                                    var sum = 0f
                                    for (c in 0 until channelCount) {
                                        sum += shortBuf.get() / 32768.0f
                                    }
                                    mono[f] = sum / channelCount
                                }
                                monoChunks.add(mono)
                                totalMonoSamples += frames
                            }
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                        if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputDone = true
                        }
                    }
                }
            }

            if (totalMonoSamples == 0) {
                return@withContext DecodedAudioFile(emptyList(), 0L)
            }

            val merged = AudioCaptureController.concatArrays(monoChunks)
            val resampled = resampleLinear(merged, sampleRate, TARGET_RATE)
            val durationMs = (resampled.size.toLong() * 1000L) / TARGET_RATE
            val chunks = SileroVadProcessor.packSegmentsIntoChunks(listOf(resampled))
                .map { AudioCaptureController.normalizeQuietSpeech(it) }
            DecodedAudioFile(chunks = chunks, durationMs = durationMs)
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { extractor.release() }
        }
    }

    internal fun resampleLinear(input: FloatArray, fromRate: Int, toRate: Int): FloatArray {
        if (input.isEmpty() || fromRate == toRate || fromRate <= 0 || toRate <= 0) return input
        val ratio = fromRate.toDouble() / toRate.toDouble()
        val outLen = (input.size / ratio).toInt().coerceAtLeast(1)
        val out = FloatArray(outLen)
        val lastIdx = input.lastIndex
        for (i in 0 until outLen) {
            val srcPos = i * ratio
            val idx = srcPos.toInt().coerceAtMost(lastIdx)
            val next = (idx + 1).coerceAtMost(lastIdx)
            val frac = (srcPos - idx).toFloat()
            out[i] = input[idx] * (1f - frac) + input[next] * frac
        }
        return out
    }
}
