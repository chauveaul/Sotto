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
}
