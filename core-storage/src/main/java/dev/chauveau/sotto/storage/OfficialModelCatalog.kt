package dev.chauveau.sotto.storage

enum class ModelStage {
    ASR,
    LLM,
}

/**
 * Curated catalog of official, upstream-hosted models with pinned SHA-256 digests.
 *
 * Sotto holds ZERO network permissions: tapping Download opens the official HTTPS release URL
 * in the user's browser (Vanadium/Firefox), and importing verifies the downloaded file's exact
 * SHA-256 checksum locally before activation.
 */
data class OfficialModelSpec(
    val id: String,
    val stage: ModelStage,
    val displayName: String,
    val badge: String,
    val summary: String,
    val sizeLabel: String,
    val publisher: String,
    val fileName: String,
    val downloadUrl: String,
    val sha256: String,
)

object OfficialModelCatalog {
    val asrUpgrades: List<OfficialModelSpec> = listOf(
        OfficialModelSpec(
            id = "official-moonshine-v2-base-en",
            stage = ModelStage.ASR,
            displayName = "Moonshine v2 Base EN",
            badge = "Fast Upgrade",
            summary = "2.5x larger than bundled Tiny. Much stronger on quiet speech while staying very fast.",
            sizeLabel = "106 MB",
            publisher = "k2-fsa / sherpa-onnx · GitHub Releases",
            fileName = "sherpa-onnx-moonshine-base-en-quantized-2026-02-27.tar.bz2",
            downloadUrl = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-moonshine-base-en-quantized-2026-02-27.tar.bz2",
            sha256 = "43232c1d13013d37317163baec3135bd771a186a4356f28c889bab453bb0e891",
        ),
        OfficialModelSpec(
            id = "official-parakeet-tdt-0.6b-v2",
            stage = ModelStage.ASR,
            displayName = "NVIDIA Parakeet TDT 0.6B v2",
            badge = "Best English",
            summary = "600M-parameter top-ranked English ASR. Near-cloud accuracy with native punctuation.",
            sizeLabel = "460 MB",
            publisher = "k2-fsa / sherpa-onnx · GitHub Releases",
            fileName = "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2",
            downloadUrl = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2",
            sha256 = "6fc4426b54aa549a0019b8a75b8dea59164e71790a37ac56a045ad57f915f714",
        ),
        OfficialModelSpec(
            id = "official-parakeet-tdt-0.6b-v3",
            stage = ModelStage.ASR,
            displayName = "NVIDIA Parakeet TDT 0.6B v3",
            badge = "25 Languages",
            summary = "Multilingual 600M ASR supporting English, French, German, Spanish, Italian, and 20 more.",
            sizeLabel = "464 MB",
            publisher = "k2-fsa / sherpa-onnx · GitHub Releases",
            fileName = "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2",
            downloadUrl = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2",
            sha256 = "1495e91b59d7fc53ddca91f3431758ec99f8fa253fdb0e1e851be0f72b14b0f9",
        ),
    )

    val llmUpgrades: List<OfficialModelSpec> = listOf(
        OfficialModelSpec(
            id = "official-qwen2.5-0.5b-q4km",
            stage = ModelStage.LLM,
            displayName = "Qwen2.5 0.5B Instruct",
            badge = "Fastest LLM",
            summary = "Lightweight local cleanup for filler removal, self-corrections, and punctuation.",
            sizeLabel = "468 MB",
            publisher = "Qwen Official · Hugging Face",
            fileName = "qwen2.5-0.5b-instruct-q4_k_m.gguf",
            downloadUrl = "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf?download=true",
            sha256 = "74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db",
        ),
        OfficialModelSpec(
            id = "official-qwen3-0.6b-q8",
            stage = ModelStage.LLM,
            displayName = "Qwen3 0.6B (Q8_0)",
            badge = "High Precision",
            summary = "Official Qwen3 8-bit quantized model for sharp rewrites and clean formatting.",
            sizeLabel = "610 MB",
            publisher = "Qwen Official · Hugging Face",
            fileName = "Qwen3-0.6B-Q8_0.gguf",
            downloadUrl = "https://huggingface.co/Qwen/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q8_0.gguf?download=true",
            sha256 = "9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031",
        ),
        OfficialModelSpec(
            id = "official-gemma3-1b-q4km",
            stage = ModelStage.LLM,
            displayName = "Gemma 3 1B Instruct",
            badge = "Best Polish",
            summary = "1B-parameter cleanup model from llama.cpp maintainers for natural tone & editing.",
            sizeLabel = "769 MB",
            publisher = "ggml-org Official · Hugging Face",
            fileName = "gemma-3-1b-it-Q4_K_M.gguf",
            downloadUrl = "https://huggingface.co/ggml-org/gemma-3-1b-it-GGUF/resolve/main/gemma-3-1b-it-Q4_K_M.gguf?download=true",
            sha256 = "8ccc5cd1f1b3602548715ae25a66ed73fd5dc68a210412eea643eb20eb75a135",
        ),
    )

    val all: List<OfficialModelSpec> = asrUpgrades + llmUpgrades

    fun findById(id: String): OfficialModelSpec? = all.firstOrNull { it.id == id }

    fun findBySha256(sha256: String): OfficialModelSpec? =
        all.firstOrNull { it.sha256.equals(sha256, ignoreCase = true) }
}
