package dev.chauveau.sotto.cleanup

import dev.chauveau.sotto.storage.CleanupMode
import dev.chauveau.sotto.storage.InstalledLlmModel
import dev.chauveau.sotto.storage.SottoSettings
import dev.chauveau.sotto.storage.StyleTone
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File

data class CleanupResult(
    val text: String,
    val usedSmartLlm: Boolean,
    val cleanupMs: Long,
)

/**
 * Coordinates Stage 2 cleanup: always runs [FastCleanupEngine], and when Smart mode is
 * active with a user-imported GGUF model (and not in a password field), passes the
 * transcript through [LlamaNativeBridge] with a strict rewrite prompt and timeout fallback.
 */
class SmartCleanupEngine(
    private val fastEngine: FastCleanupEngine = FastCleanupEngine(),
) {
    private val mutex = Mutex()
    private var loadedModelPath: String? = null

    suspend fun clean(
        rawTranscript: String,
        settings: SottoSettings,
        context: DictationContext,
    ): CleanupResult {
        val t0 = System.nanoTime()
        val fastOptions = FastCleanupOptions(
            removeFillers = settings.removeFillers,
            smartPunctuation = settings.smartPunctuation,
            capitalizationMode = settings.capitalizationMode,
            dictionary = settings.dictionary,
            snippets = settings.snippets,
        )

        val fastOutput = fastEngine.clean(rawTranscript, fastOptions, context)
        if (fastOutput.isBlank()) {
            return CleanupResult("", usedSmartLlm = false, cleanupMs = elapsedMs(t0))
        }

        val llmModel = settings.activeLlmModel()
        val shouldUseLlm = settings.cleanupMode == CleanupMode.SMART &&
            !context.isPasswordField &&
            llmModel != null &&
            File(llmModel.filePath).exists() &&
            LlamaNativeBridge.isAvailable()

        if (!shouldUseLlm || llmModel == null) {
            return CleanupResult(fastOutput, usedSmartLlm = false, cleanupMs = elapsedMs(t0))
        }

        val rewritten = runLlmRewrite(
            text = fastOutput.trim(),
            model = llmModel,
            tone = context.tone,
            dictionaryTerms = settings.dictionary.map { it.replacement },
        )

        if (rewritten.isNullOrBlank() || looksLikeConversationalRefusal(rewritten, fastOutput)) {
            return CleanupResult(fastOutput, usedSmartLlm = false, cleanupMs = elapsedMs(t0))
        }

        // Re-apply dictionary and cursor-aware leading space on the rewritten output
        val finalized = fastEngine.applyLeadingSpace(
            fastEngine.applyDictionary(rewritten.trim(), settings.dictionary),
            context.textBeforeCursor,
        )
        return CleanupResult(finalized, usedSmartLlm = true, cleanupMs = elapsedMs(t0))
    }

    /**
     * Select-to-rewrite: applies a spoken editing instruction (e.g. "make this more concise",
     * "translate to French") to highlighted text using the local GGUF LLM.
     */
    suspend fun rewriteSelection(
        selectedText: String,
        instruction: String,
        settings: SottoSettings,
        context: DictationContext,
    ): CleanupResult? {
        val t0 = System.nanoTime()
        val llmModel = settings.activeLlmModel() ?: return null
        if (context.isPasswordField || !File(llmModel.filePath).exists() || !LlamaNativeBridge.isAvailable()) {
            return null
        }

        val rewritten = withContext(Dispatchers.Default) {
            mutex.withLock {
                val threads = Runtime.getRuntime().availableProcessors().coerceIn(2, 4)
                if (loadedModelPath != llmModel.filePath) {
                    val ok = LlamaNativeBridge.nativeLoadModel(llmModel.filePath, threads)
                    if (!ok) return@withLock null
                    loadedModelPath = llmModel.filePath
                }

                val isQwen3 = llmModel.filePath.contains("qwen3", ignoreCase = true) ||
                    llmModel.displayName.contains("qwen3", ignoreCase = true)
                val noThink = if (isQwen3) " /no_think" else ""
                val systemPrompt = "You are an inline text editor. Apply the user's spoken instruction to the selected text. " +
                    "Output ONLY the edited text with no quotes, markdown fences, or commentary.$noThink"
                val userPrompt = "Instruction: ${instruction.trim()}\n\nSelected text:\n${selectedText.trim()}"
                val maxTokens = (selectedText.length / 2 + 96).coerceIn(96, 384)
                val raw = LlamaNativeBridge.nativeRewrite(
                    systemPrompt = systemPrompt,
                    userText = userPrompt,
                    maxTokens = maxTokens,
                    timeoutMs = 7000L,
                ) ?: return@withLock null

                sanitizeLlmOutput(raw)
            }
        }

        if (rewritten.isNullOrBlank()) return null
        return CleanupResult(
            text = rewritten.trim(),
            usedSmartLlm = true,
            cleanupMs = elapsedMs(t0),
        )
    }

    suspend fun unloadLlm() = withContext(Dispatchers.IO) {
        mutex.withLock {
            if (loadedModelPath != null && LlamaNativeBridge.ensureLibraryLoaded()) {
                LlamaNativeBridge.nativeUnloadModel()
            }
            loadedModelPath = null
        }
    }

    private suspend fun runLlmRewrite(
        text: String,
        model: InstalledLlmModel,
        tone: StyleTone,
        dictionaryTerms: List<String>,
    ): String? = withContext(Dispatchers.Default) {
        mutex.withLock {
            val threads = Runtime.getRuntime().availableProcessors().coerceIn(2, 4)
            if (loadedModelPath != model.filePath) {
                val ok = LlamaNativeBridge.nativeLoadModel(model.filePath, threads)
                if (!ok) return@withLock null
                loadedModelPath = model.filePath
            }

            val systemPrompt = buildSystemPrompt(tone, dictionaryTerms, isQwen3 = model.filePath.contains("qwen3", ignoreCase = true) || model.displayName.contains("qwen3", ignoreCase = true))
            val maxTokens = (text.length / 2 + 48).coerceIn(64, 256)
            val raw = LlamaNativeBridge.nativeRewrite(
                systemPrompt = systemPrompt,
                userText = "Transcript:\n$text",
                maxTokens = maxTokens,
                timeoutMs = 4500L,
            ) ?: return@withLock null

            sanitizeLlmOutput(raw)
        }
    }

    private fun buildSystemPrompt(
        tone: StyleTone,
        dictionaryTerms: List<String>,
        isQwen3: Boolean = false,
    ): String {
        val toneHint = when (tone) {
            StyleTone.CASUAL -> "Keep a relaxed, conversational messaging style."
            StyleTone.FORMAL -> "Use crisp, professional punctuation and complete sentences."
            StyleTone.NATURAL -> "Preserve the speaker's natural voice."
        }
        val vocabHint = if (dictionaryTerms.isNotEmpty()) {
            " Preserve exact spelling for these terms if mentioned: ${dictionaryTerms.take(20).joinToString(", ")}."
        } else {
            ""
        }
        val noThinkSuffix = if (isQwen3) " /no_think" else ""
        return "You are a dictation cleanup filter. Clean up the user's speech transcript: remove filler words, " +
            "resolve self-corrections (keep only the final intended phrasing), fix punctuation and formatting. " +
            "$toneHint$vocabHint Output ONLY the cleaned text with no quotes, commentary, or replies.$noThinkSuffix"
    }

    private fun sanitizeLlmOutput(raw: String): String {
        var out = raw.trim()
        // Strip <think>...</think> blocks produced by reasoning-capable small models like Qwen3
        out = out.replace(Regex("""<think>[\s\S]*?</think>""", RegexOption.IGNORE_CASE), "").trim()
        // Strip wrapping quotes if the model added them
        if (out.length >= 2 && out.startsWith("\"") && out.endsWith("\"")) {
            out = out.substring(1, out.length - 1).trim()
        }
        return out
    }

    private fun looksLikeConversationalRefusal(rewritten: String, original: String): Boolean {
        val lower = rewritten.lowercase()
        if (lower.startsWith("sure,") || lower.startsWith("here is") || lower.startsWith("certainly")) {
            return true
        }
        // Guard against runaway hallucination (> 2.2x original length + 40 chars)
        return rewritten.length > (original.length * 2.2 + 40).toInt()
    }

    private fun elapsedMs(startNano: Long): Long = (System.nanoTime() - startNano) / 1_000_000L
}
