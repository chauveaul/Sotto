package dev.chauveau.sotto.storage

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.compressors.gzip.GzipCompressorInputStream
import java.io.BufferedInputStream
import java.io.File
import java.io.FileOutputStream
import java.io.FilterInputStream
import java.io.InputStream
import java.security.MessageDigest

sealed class ImportResult {
    data class AsrImported(val model: InstalledAsrModel) : ImportResult()
    data class LlmImported(val model: InstalledLlmModel) : ImportResult()
    data class Error(val message: String) : ImportResult()
}

/**
 * Offline Storage Access Framework (SAF) model importer.
 * Imports sherpa-onnx ASR archives (.tar.bz2 / .tar.gz / .tar) and llama.cpp .gguf models
 * strictly from local device storage with zero network permission.
 */
class SafModelImporter(context: Context) {
    private val appContext = context.applicationContext
    private val asrRoot = File(appContext.filesDir, "models/asr")
    private val llmRoot = File(appContext.filesDir, "models/llm")

    suspend fun importFromUri(
        uri: Uri,
        expectedSpec: OfficialModelSpec? = null,
        onProgress: (String) -> Unit = {},
    ): ImportResult = withContext(Dispatchers.IO) {
        val (fileName, fileSizeBytes) = resolveFileMeta(uri)
        if (fileName == null) {
            return@withContext ImportResult.Error("Unable to read selected file name.")
        }
        val lower = fileName.lowercase()

        when {
            lower.endsWith(".gguf") -> {
                if (expectedSpec != null && expectedSpec.stage != ModelStage.LLM) {
                    return@withContext ImportResult.Error(
                        "Expected ${expectedSpec.fileName} (speech archive), not a .gguf file.",
                    )
                }
                importGguf(uri, fileName, fileSizeBytes, expectedSpec, onProgress)
            }
            lower.endsWith(".tar.bz2") || lower.endsWith(".tbz2") ||
                lower.endsWith(".tar.gz") || lower.endsWith(".tgz") ||
                lower.endsWith(".tar") -> {
                if (expectedSpec != null && expectedSpec.stage != ModelStage.ASR) {
                    return@withContext ImportResult.Error(
                        "Expected ${expectedSpec.fileName} (.gguf model), not a .tar archive.",
                    )
                }
                importAsrArchive(uri, fileName, fileSizeBytes, expectedSpec, onProgress)
            }
            else -> ImportResult.Error(
                "Unsupported file \"$fileName\". Select a sherpa-onnx .tar.bz2/.tar.gz archive or a .gguf LLM file.",
            )
        }
    }

    private fun importGguf(
        uri: Uri,
        fileName: String,
        fileSizeBytes: Long,
        expectedSpec: OfficialModelSpec?,
        onProgress: (String) -> Unit,
    ): ImportResult {
        llmRoot.mkdirs()
        val id = sanitizeId(expectedSpec?.id ?: fileName.removeSuffix(".gguf"))
        val destFile = File(llmRoot, "$id.gguf")
        val tmpFile = File(llmRoot, "$id.gguf.part")

        onProgress("Importing & hashing $fileName...")
        val digest = MessageDigest.getInstance("SHA-256")
        var totalBytes = 0L

        try {
            val rawStream = appContext.contentResolver.openInputStream(uri)
                ?: return ImportResult.Error("Cannot open selected file.")

            rawStream.use { input ->
                val buffered = BufferedInputStream(input, 256 * 1024)
                buffered.mark(4)
                val magic = ByteArray(4)
                val readMagic = buffered.read(magic)
                if (readMagic < 4 || String(magic, Charsets.US_ASCII) != "GGUF") {
                    return ImportResult.Error("Selected file is not a valid GGUF model (missing GGUF header).")
                }
                buffered.reset()

                var lastReportMs = 0L
                FileOutputStream(tmpFile).use { fos ->
                    val buf = ByteArray(256 * 1024)
                    while (true) {
                        val n = buffered.read(buf)
                        if (n <= 0) break
                        digest.update(buf, 0, n)
                        fos.write(buf, 0, n)
                        totalBytes += n
                        val now = System.currentTimeMillis()
                        if (now - lastReportMs >= 250L) {
                            lastReportMs = now
                            onProgress(formatProgress("Importing & hashing", totalBytes, fileSizeBytes))
                        }
                    }
                }
            }

            val sha = digest.digest().toHex()
            if (expectedSpec != null && !sha.equals(expectedSpec.sha256, ignoreCase = true)) {
                tmpFile.delete()
                return ImportResult.Error(
                    "SHA-256 verification failed for ${expectedSpec.displayName}. " +
                        "Please select ${expectedSpec.fileName} downloaded from the official link.",
                )
            }

            if (destFile.exists()) destFile.delete()
            if (!tmpFile.renameTo(destFile)) {
                tmpFile.copyTo(destFile, overwrite = true)
                tmpFile.delete()
            }

            val verifiedSpec = expectedSpec ?: OfficialModelCatalog.findBySha256(sha)
            val displayName = verifiedSpec?.displayName
                ?: fileName.removeSuffix(".gguf").replace('_', ' ').replace('-', ' ')
            return ImportResult.LlmImported(
                InstalledLlmModel(
                    id = verifiedSpec?.id ?: "llm-$id",
                    displayName = displayName,
                    filePath = destFile.absolutePath,
                    sizeBytes = totalBytes,
                    sha256 = sha,
                    catalogId = verifiedSpec?.id,
                    verifiedSha256 = verifiedSpec != null,
                ),
            )
        } catch (t: Throwable) {
            tmpFile.delete()
            return ImportResult.Error("Failed to import GGUF model: ${t.message ?: t.javaClass.simpleName}")
        }
    }

    private fun importAsrArchive(
        uri: Uri,
        fileName: String,
        fileSizeBytes: Long,
        expectedSpec: OfficialModelSpec?,
        onProgress: (String) -> Unit,
    ): ImportResult {
        asrRoot.mkdirs()
        // Clean up any stale staging directories left behind by an interrupted previous import
        asrRoot.listFiles().orEmpty()
            .filter { it.isDirectory && it.name.startsWith(".staging-") }
            .forEach { it.deleteRecursively() }

        val baseId = sanitizeId(
            expectedSpec?.id ?: fileName
                .removeSuffix(".tar.bz2")
                .removeSuffix(".tbz2")
                .removeSuffix(".tar.gz")
                .removeSuffix(".tgz")
                .removeSuffix(".tar"),
        )
        val stagingDir = File(asrRoot, ".staging-$baseId-${System.currentTimeMillis()}")
        val finalDir = File(asrRoot, baseId)

        onProgress("Extracting & verifying $fileName...")
        val digest = MessageDigest.getInstance("SHA-256")
        var extractedBytes = 0L

        try {
            stagingDir.mkdirs()
            val rawStream = appContext.contentResolver.openInputStream(uri)
                ?: return ImportResult.Error("Cannot open selected archive.")

            rawStream.use { input ->
                val countingDigest = CountingDigestInputStream(
                    BufferedInputStream(input, 256 * 1024),
                    digest,
                )
                val decompressed: InputStream = when {
                    fileName.lowercase().endsWith(".bz2") || fileName.lowercase().endsWith(".tbz2") ->
                        NativeBzip2InputStream.open(countingDigest)
                    fileName.lowercase().endsWith(".gz") || fileName.lowercase().endsWith(".tgz") ->
                        GzipCompressorInputStream(BufferedInputStream(countingDigest, 256 * 1024))
                    else -> countingDigest
                }

                val buf = ByteArray(256 * 1024)
                val tar = TarArchiveInputStream(BufferedInputStream(decompressed, 256 * 1024))
                val canonicalRoot = stagingDir.canonicalPath + File.separator
                var lastReportMs = 0L
                while (true) {
                    val entry = tar.nextEntry ?: break
                    if (entry.isDirectory) continue
                    val outFile = File(stagingDir, entry.name)
                    if (!outFile.canonicalPath.startsWith(canonicalRoot)) {
                        throw SecurityException("Blocked path traversal entry: ${entry.name}")
                    }
                    // Skip test wavs to save storage
                    if (entry.name.contains("test_wavs/")) continue
                    outFile.parentFile?.mkdirs()
                    val shortName = entry.name.substringAfterLast('/')
                    FileOutputStream(outFile).use { fos ->
                        while (true) {
                            val n = tar.read(buf)
                            if (n <= 0) break
                            fos.write(buf, 0, n)
                            extractedBytes += n
                            val now = System.currentTimeMillis()
                            if (now - lastReportMs >= 250L) {
                                lastReportMs = now
                                onProgress(
                                    formatProgress(
                                        "Extracting ($shortName)",
                                        countingDigest.bytesRead,
                                        fileSizeBytes,
                                    ),
                                )
                            }
                        }
                    }
                }
                // Drain remaining compressed trailer bytes so SHA-256 matches the exact archive file
                while (countingDigest.read(buf) > 0) {
                    // draining to EOF for exact archive digest
                }
            }

            val sha = digest.digest().toHex()
            if (expectedSpec != null && !sha.equals(expectedSpec.sha256, ignoreCase = true)) {
                stagingDir.deleteRecursively()
                return ImportResult.Error(
                    "SHA-256 verification failed for ${expectedSpec.displayName}. " +
                        "Please select ${expectedSpec.fileName} downloaded from the official link.",
                )
            }

            // Unwrap single top-level directory common in sherpa-onnx tarballs
            val children = stagingDir.listFiles().orEmpty()
            val modelSourceDir = if (children.size == 1 && children[0].isDirectory) {
                children[0]
            } else {
                stagingDir
            }

            val detectedKind = detectAsrModelKind(modelSourceDir)
                ?: run {
                    stagingDir.deleteRecursively()
                    return ImportResult.Error(
                        "Archive did not contain a recognized Parakeet TDT or Moonshine model (missing tokens.txt or model weights).",
                    )
                }

            if (finalDir.exists()) finalDir.deleteRecursively()
            if (!modelSourceDir.renameTo(finalDir)) {
                modelSourceDir.copyRecursively(finalDir, overwrite = true)
            }
            stagingDir.deleteRecursively()

            val verifiedSpec = expectedSpec ?: OfficialModelCatalog.findBySha256(sha)
            val label = verifiedSpec?.displayName ?: buildDisplayName(baseId, detectedKind)
            return ImportResult.AsrImported(
                InstalledAsrModel(
                    id = verifiedSpec?.id ?: "asr-$baseId",
                    displayName = label,
                    kind = detectedKind,
                    isBundled = false,
                    path = finalDir.absolutePath,
                    sizeBytes = extractedBytes,
                    sha256 = sha,
                    catalogId = verifiedSpec?.id,
                    verifiedSha256 = verifiedSpec != null,
                ),
            )
        } catch (t: Throwable) {
            stagingDir.deleteRecursively()
            return ImportResult.Error("Failed to import ASR archive: ${t.message ?: t.javaClass.simpleName}")
        }
    }

    private fun detectAsrModelKind(dir: File): AsrModelKind? {
        val names = dir.listFiles().orEmpty().map { it.name }.toSet()
        if ("tokens.txt" !in names) return null

        val hasMoonshineV2 = "encoder_model.ort" in names && "decoder_model_merged.ort" in names
        if (hasMoonshineV2) return AsrModelKind.MOONSHINE_V2

        val hasMoonshineV1 = names.any { it.startsWith("preprocess") && it.endsWith(".onnx") } &&
            names.any { it.startsWith("encode") && it.endsWith(".onnx") } &&
            names.any { it.startsWith("uncached_decode") && it.endsWith(".onnx") } &&
            names.any { it.startsWith("cached_decode") && it.endsWith(".onnx") }
        if (hasMoonshineV1) return AsrModelKind.MOONSHINE_V1

        val hasTransducer = names.any { it.startsWith("encoder") && it.endsWith(".onnx") } &&
            names.any { it.startsWith("decoder") && it.endsWith(".onnx") } &&
            names.any { it.startsWith("joiner") && it.endsWith(".onnx") }
        if (hasTransducer) return AsrModelKind.PARAKEET_TDT

        return null
    }

    private fun buildDisplayName(id: String, kind: AsrModelKind): String {
        val clean = id
            .removePrefix("sherpa-onnx-")
            .removePrefix("nemo-")
            .replace('-', ' ')
            .replaceFirstChar { it.uppercase() }
        val suffix = when (kind) {
            AsrModelKind.PARAKEET_TDT -> "Parakeet TDT"
            AsrModelKind.MOONSHINE_V2 -> "Moonshine v2"
            AsrModelKind.MOONSHINE_V1 -> "Moonshine v1"
        }
        return if (clean.contains("parakeet", ignoreCase = true) || clean.contains("moonshine", ignoreCase = true)) {
            clean
        } else {
            "$clean ($suffix)"
        }
    }

    private fun resolveFileMeta(uri: Uri): Pair<String?, Long> {
        var name: String? = null
        var size = -1L
        appContext.contentResolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
            null,
            null,
            null,
        )?.use { c ->
            if (c.moveToFirst()) {
                val nameIdx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIdx >= 0) name = c.getString(nameIdx)
                val sizeIdx = c.getColumnIndex(OpenableColumns.SIZE)
                if (sizeIdx >= 0 && !c.isNull(sizeIdx)) size = c.getLong(sizeIdx)
            }
        }
        return (name ?: uri.lastPathSegment?.substringAfterLast('/')) to size
    }

    private fun formatProgress(prefix: String, readBytes: Long, totalBytes: Long): String {
        val readMb = readBytes / (1024L * 1024L)
        return if (totalBytes > 0L) {
            val totalMb = (totalBytes / (1024L * 1024L)).coerceAtLeast(1L)
            val pct = ((readBytes * 100L) / totalBytes).coerceIn(0L, 100L)
            "$prefix · $readMb / $totalMb MB ($pct%)"
        } else {
            "$prefix · $readMb MB"
        }
    }

    private fun sanitizeId(raw: String): String =
        raw.lowercase().replace(Regex("[^a-z0-9._-]+"), "-").trim('-').ifEmpty { "model" }

    private fun ByteArray.toHex(): String = joinToString("") { "%02x".format(it) }

    private class CountingDigestInputStream(
        input: InputStream,
        private val digest: MessageDigest,
    ) : FilterInputStream(input) {
        @Volatile
        var bytesRead: Long = 0L
            private set

        override fun read(): Int {
            val b = super.read()
            if (b != -1) {
                digest.update(b.toByte())
                bytesRead++
            }
            return b
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            val n = super.read(b, off, len)
            if (n > 0) {
                digest.update(b, off, n)
                bytesRead += n
            }
            return n
        }
    }
}
