package dev.chauveau.sotto.audio

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs

class AudioCaptureControllerTest {
    private class StrictFakeNativeVad : NativeVadHandle {
        val releaseCount = AtomicInteger(0)
        val useAfterFreeViolations = AtomicInteger(0)
        val concurrentAccessViolations = AtomicInteger(0)
        private val inUse = AtomicBoolean(false)
        @Volatile
        private var freed = false

        private inline fun <T> guardNative(block: () -> T): T {
            if (!inUse.compareAndSet(false, true)) {
                concurrentAccessViolations.incrementAndGet()
            }
            try {
                if (freed) {
                    useAfterFreeViolations.incrementAndGet()
                }
                return block()
            } finally {
                inUse.set(false)
            }
        }

        override fun acceptWaveform(samples: FloatArray) = guardNative { Thread.yield() }
        override fun isSpeechDetected(): Boolean = guardNative { false }
        override fun flush() = guardNative { Thread.yield() }
        override fun empty(): Boolean = guardNative { true }
        override fun frontSamples(): FloatArray = guardNative { FloatArray(0) }
        override fun pop() = guardNative {}
        override fun reset() = guardNative { Thread.yield() }
        override fun clear() = guardNative { Thread.yield() }
        override fun release() = guardNative {
            releaseCount.incrementAndGet()
            freed = true
        }
    }

    @Test
    fun sileroVadProcessorNeverDoubleFreesOrUsesAfterReleaseUnderContention() {
        repeat(25) {
            val fake = StrictFakeNativeVad()
            val processor = SileroVadProcessor(vad = fake, windowSize = 512)
            val threads = 6
            val start = CountDownLatch(1)
            val done = CountDownLatch(threads)
            val pool = Executors.newFixedThreadPool(threads)
            val samples = FloatArray(1024) { 0.1f }

            for (t in 0 until threads) {
                pool.submit {
                    try {
                        start.await()
                        when (t % 3) {
                            0 -> repeat(40) { processor.acceptSamples(samples) }
                            1 -> repeat(40) {
                                processor.reset()
                                processor.flushAndCollectSegments()
                            }
                            2 -> repeat(10) { processor.release() }
                        }
                    } finally {
                        done.countDown()
                    }
                }
            }
            start.countDown()
            assertTrue(done.await(10, TimeUnit.SECONDS))
            pool.shutdownNow()

            assertTrue(processor.isReleased)
            assertEquals("Native Vad must be freed exactly once", 1, fake.releaseCount.get())
            assertEquals("Native Vad must never be used after release", 0, fake.useAfterFreeViolations.get())
            assertEquals("Native Vad must never be accessed concurrently", 0, fake.concurrentAccessViolations.get())
            assertFalse(processor.acceptSamples(samples))
            assertTrue(processor.flushAndCollectSegments().isEmpty())
            assertFalse(processor.hasCompletedSegment())
        }
    }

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
