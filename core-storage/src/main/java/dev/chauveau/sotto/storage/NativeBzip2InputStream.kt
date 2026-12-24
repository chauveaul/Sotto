package dev.chauveau.sotto.storage

import org.apache.commons.compress.compressors.bzip2.BZip2CompressorInputStream
import java.io.IOException
import java.io.InputStream

/**
 * Native libbz2 streaming InputStream (~100x faster than pure-Java BZip2CompressorInputStream
 * on large 460+ MB sherpa-onnx ASR archives).
 */
internal class NativeBzip2InputStream(
    private val source: InputStream,
    bufferSize: Int = 256 * 1024,
) : InputStream() {
    private var handle: Long = nativeCreate()
    private val inBuf = ByteArray(bufferSize)
    private var inPos = 0
    private var inLimit = 0
    private val singleByte = ByteArray(1)
    private val counts = IntArray(2)
    private var streamEnded = false
    private var closed = false

    init {
        if (handle == 0L) {
            throw IOException("Failed to initialize native bzip2 decompressor.")
        }
    }

    @Synchronized
    override fun read(): Int {
        val n = read(singleByte, 0, 1)
        return if (n <= 0) -1 else (singleByte[0].toInt() and 0xFF)
    }

    @Synchronized
    override fun read(b: ByteArray, off: Int, len: Int): Int {
        if (closed) throw IOException("Stream closed")
        if (off < 0 || len < 0 || off > b.size - len) throw IndexOutOfBoundsException()
        if (len == 0) return 0
        if (streamEnded) return -1

        while (true) {
            if (inPos >= inLimit) {
                val n = source.read(inBuf)
                if (n <= 0) {
                    inPos = 0
                    inLimit = 0
                } else {
                    inPos = 0
                    inLimit = n
                }
            }

            val availIn = inLimit - inPos
            val rc = nativeDecompress(handle, inBuf, inPos, availIn, b, off, len, counts)
            val consumed = counts[0]
            val produced = counts[1]
            inPos += consumed

            when (rc) {
                BZ_OK -> {
                    if (produced > 0) return produced
                    if (availIn == 0 && consumed == 0) {
                        throw IOException("Unexpected EOF inside bzip2 archive.")
                    }
                }
                BZ_STREAM_END -> {
                    // Check if another concatenated bzip2 stream follows
                    if (inPos >= inLimit) {
                        val next = source.read(inBuf)
                        if (next > 0) {
                            inPos = 0
                            inLimit = next
                        }
                    }
                    if (inPos < inLimit) {
                        nativeDestroy(handle)
                        handle = nativeCreate()
                        if (handle == 0L) throw IOException("Failed to reset native bzip2 decompressor.")
                        if (produced > 0) return produced
                    } else {
                        streamEnded = true
                        return if (produced > 0) produced else -1
                    }
                }
                else -> throw IOException("Native bzip2 decompression error (code=$rc)")
            }
        }
    }

    @Synchronized
    override fun close() {
        if (!closed) {
            closed = true
            val h = handle
            handle = 0L
            if (h != 0L) {
                nativeDestroy(h)
            }
            source.close()
        }
    }

    companion object {
        private const val BZ_OK = 0
        private const val BZ_STREAM_END = 4

        private val nativeLoaded: Boolean = try {
            System.loadLibrary("sotto_bz2")
            true
        } catch (_: UnsatisfiedLinkError) {
            false
        }

        fun open(source: InputStream): InputStream =
            if (nativeLoaded) NativeBzip2InputStream(source) else BZip2CompressorInputStream(source, true)

        @JvmStatic
        private external fun nativeCreate(): Long

        @JvmStatic
        private external fun nativeDecompress(
            handle: Long,
            inBuf: ByteArray,
            inOffset: Int,
            inLength: Int,
            outBuf: ByteArray,
            outOffset: Int,
            outLength: Int,
            countsOut: IntArray,
        ): Int

        @JvmStatic
        private external fun nativeDestroy(handle: Long)
    }
}
