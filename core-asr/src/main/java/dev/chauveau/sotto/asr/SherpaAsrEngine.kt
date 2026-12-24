package dev.chauveau.sotto.asr

import android.content.Context
import android.content.res.AssetManager
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.OfflineModelConfig
import com.k2fsa.sherpa.onnx.OfflineMoonshineModelConfig
import com.k2fsa.sherpa.onnx.OfflineRecognizer
import com.k2fsa.sherpa.onnx.OfflineRecognizerConfig
import com.k2fsa.sherpa.onnx.OfflineTransducerModelConfig
import dev.chauveau.sotto.storage.AsrModelKind
import dev.chauveau.sotto.storage.InstalledAsrModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File

data class TranscriptionResult(
    val text: String,
    val inferenceMs: Long,
    val audioDurationMs: Long,
    val modelName: String,
)

interface AsrEngine {
    suspend fun ensureLoaded(model: InstalledAsrModel)
    suspend fun transcribe(samples: FloatArray, sampleRate: Int = 16_000): TranscriptionResult
    suspend fun transcribeChunks(
        chunks: List<FloatArray>,
        sampleRate: Int = 16_000,
        onChunkProgress: (Int, Int) -> Unit = { _, _ -> },
    ): TranscriptionResult
    suspend fun transcribeChunksWithModel(
        model: InstalledAsrModel,
        chunks: List<FloatArray>,
        sampleRate: Int = 16_000,
        onChunkProgress: (Int, Int) -> Unit = { _, _ -> },
    ): TranscriptionResult
    suspend fun unload()
    fun loadedModelId(): String?
}

/**
 * On-device speech recognizer powered by sherpa-onnx.
 * Supports Moonshine v2 (bundled default), Moonshine v1, and NVIDIA Parakeet TDT 0.6B v2/v3.
 */
class SherpaAsrEngine(context: Context) : AsrEngine {
    private val appContext = context.applicationContext
    private val mutex = Mutex()

    private var recognizer: OfflineRecognizer? = null
    private var currentModel: InstalledAsrModel? = null

    override fun loadedModelId(): String? = currentModel?.id

    override suspend fun ensureLoaded(model: InstalledAsrModel): Unit = withContext(Dispatchers.IO) {
        mutex.withLock {
            ensureLoadedLocked(model)
        }
    }

    private fun ensureLoadedLocked(model: InstalledAsrModel): OfflineRecognizer {
        val existing = recognizer
        if (currentModel?.id == model.id && existing != null) return existing
        recognizer = null
        currentModel = null
        existing?.release()

        val threads = Runtime.getRuntime().availableProcessors().coerceIn(2, 4)
        val assetManager: AssetManager? = if (model.isBundled) appContext.assets else null
        val config = buildRecognizerConfig(model, threads)
        val created = OfflineRecognizer(assetManager, config)
        recognizer = created
        currentModel = model
        return created
    }

    override suspend fun transcribe(samples: FloatArray, sampleRate: Int): TranscriptionResult =
        transcribeChunks(if (samples.isEmpty()) emptyList() else listOf(samples), sampleRate)

    override suspend fun transcribeChunks(
        chunks: List<FloatArray>,
        sampleRate: Int,
        onChunkProgress: (Int, Int) -> Unit,
    ): TranscriptionResult =
        withContext(Dispatchers.Default) {
            mutex.withLock {
                val rec = recognizer ?: error("ASR model not loaded")
                transcribeLocked(rec, chunks, sampleRate, onChunkProgress)
            }
        }

    override suspend fun transcribeChunksWithModel(
        model: InstalledAsrModel,
        chunks: List<FloatArray>,
        sampleRate: Int,
        onChunkProgress: (Int, Int) -> Unit,
    ): TranscriptionResult =
        withContext(Dispatchers.Default) {
            mutex.withLock {
                val rec = ensureLoadedLocked(model)
                transcribeLocked(rec, chunks, sampleRate, onChunkProgress)
            }
        }

    private fun transcribeLocked(
        rec: OfflineRecognizer,
        chunks: List<FloatArray>,
        sampleRate: Int,
        onChunkProgress: (Int, Int) -> Unit,
    ): TranscriptionResult {
        val modelName = currentModel?.displayName ?: "unknown"
        val nonEmpty = chunks.filter { it.isNotEmpty() }
        if (nonEmpty.isEmpty()) {
            return TranscriptionResult("", 0L, 0L, modelName)
        }

        val totalAudioMs = (nonEmpty.sumOf { it.size.toLong() } * 1000L) / sampleRate
        val t0 = System.nanoTime()
        val parts = ArrayList<String>(nonEmpty.size)
        nonEmpty.forEachIndexed { idx, chunk ->
            if (nonEmpty.size > 1) {
                onChunkProgress(idx + 1, nonEmpty.size)
            }
            val stream = rec.createStream()
            try {
                stream.acceptWaveform(chunk, sampleRate)
                rec.decode(stream)
                val piece = rec.getResult(stream).text.trim()
                if (piece.isNotEmpty()) parts += piece
            } finally {
                stream.release()
            }
        }
        val elapsedMs = (System.nanoTime() - t0) / 1_000_000L
        return TranscriptionResult(
            text = parts.joinToString(" "),
            inferenceMs = elapsedMs,
            audioDurationMs = totalAudioMs,
            modelName = modelName,
        )
    }

    override suspend fun unload(): Unit = withContext(Dispatchers.IO) {
        mutex.withLock {
            val old = recognizer
            recognizer = null
            currentModel = null
            old?.release()
        }
    }

    private fun buildRecognizerConfig(model: InstalledAsrModel, numThreads: Int): OfflineRecognizerConfig {
        val modelConfig = when (model.kind) {
            AsrModelKind.MOONSHINE_V2 -> {
                val base = model.path.trimEnd('/')
                OfflineModelConfig(
                    moonshine = OfflineMoonshineModelConfig(
                        encoder = "$base/encoder_model.ort",
                        mergedDecoder = "$base/decoder_model_merged.ort",
                    ),
                    tokens = "$base/tokens.txt",
                    numThreads = numThreads,
                    provider = "cpu",
                    debug = false,
                )
            }

            AsrModelKind.MOONSHINE_V1 -> {
                val dir = File(model.path)
                val files = dir.listFiles().orEmpty()
                val preprocess = files.first { it.name.startsWith("preprocess") && it.name.endsWith(".onnx") }
                val encode = files.first { it.name.startsWith("encode") && it.name.endsWith(".onnx") }
                val uncached = files.first { it.name.startsWith("uncached_decode") && it.name.endsWith(".onnx") }
                val cached = files.first { it.name.startsWith("cached_decode") && it.name.endsWith(".onnx") }
                OfflineModelConfig(
                    moonshine = OfflineMoonshineModelConfig(
                        preprocessor = preprocess.absolutePath,
                        encoder = encode.absolutePath,
                        uncachedDecoder = uncached.absolutePath,
                        cachedDecoder = cached.absolutePath,
                    ),
                    tokens = File(dir, "tokens.txt").absolutePath,
                    numThreads = numThreads,
                    provider = "cpu",
                    debug = false,
                )
            }

            AsrModelKind.PARAKEET_TDT -> {
                val dir = File(model.path)
                val files = dir.listFiles().orEmpty()
                val encoder = files.first { it.name.startsWith("encoder") && it.name.endsWith(".onnx") }
                val decoder = files.first { it.name.startsWith("decoder") && it.name.endsWith(".onnx") }
                val joiner = files.first { it.name.startsWith("joiner") && it.name.endsWith(".onnx") }
                OfflineModelConfig(
                    transducer = OfflineTransducerModelConfig(
                        encoder = encoder.absolutePath,
                        decoder = decoder.absolutePath,
                        joiner = joiner.absolutePath,
                    ),
                    tokens = File(dir, "tokens.txt").absolutePath,
                    modelType = "nemo_transducer",
                    numThreads = numThreads,
                    provider = "cpu",
                    debug = false,
                )
            }
        }

        return OfflineRecognizerConfig(
            featConfig = FeatureConfig(sampleRate = 16_000, featureDim = 80),
            modelConfig = modelConfig,
            decodingMethod = "greedy_search",
        )
    }
}
