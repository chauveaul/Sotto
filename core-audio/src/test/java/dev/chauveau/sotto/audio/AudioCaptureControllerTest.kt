package dev.chauveau.sotto.audio

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class AudioCaptureControllerTest {
    @Test
    fun boostsQuietSpeechWithoutClipping() {
        val quiet = floatArrayOf(0.05f, -0.02f, 0.04f, -0.05f)
        val out = AudioCaptureController.normalizeQuietSpeech(quiet)
        val peak = out.maxOf { abs(it) }
        assertTrue("Expected boosted peak around 0.40 (8x cap), got $peak", peak in 0.39f..0.41f)
    }

    @Test
    fun leavesNearSilenceUntouched() {
        val floor = floatArrayOf(0.002f, -0.003f, 0.001f)
        val out = AudioCaptureController.normalizeQuietSpeech(floor)
        assertEquals(0.002f, out[0], 1e-6f)
    }

    @Test
    fun packsLongSegmentsInto24SecondChunks() {
        val sr = AudioCaptureController.SAMPLE_RATE
        // Three 15-second segments -> should pack into 2 chunks (15s + 15s > 24s)
        val segs = listOf(FloatArray(sr * 15), FloatArray(sr * 15), FloatArray(sr * 8))
        val chunks = SileroVadProcessor.packSegmentsIntoChunks(segs)
        assertEquals(2, chunks.size)
        // Single unbroken 50-second speech segment -> sliced into 3 chunks (24s + 24s + 2s)
        val longSeg = listOf(FloatArray(sr * 50))
        val sliced = SileroVadProcessor.packSegmentsIntoChunks(longSeg)
        assertEquals(3, sliced.size)
    }

    @Test
    fun resamples48kHzAudioTo16kHzCleanly() {
        val input = FloatArray(48_000) { i -> kotlin.math.sin(2.0 * Math.PI * 440.0 * i / 48_000.0).toFloat() }
        val out = AudioFileDecoder.resampleLinear(input, 48_000, 16_000)
        assertEquals(16_000, out.size)
        assertTrue(out.maxOf { abs(it) } > 0.9f)
    }
}
