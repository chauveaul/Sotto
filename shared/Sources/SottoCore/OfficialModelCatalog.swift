import Foundation

#if canImport(CryptoKit)
    import CryptoKit
#else
    import Crypto
#endif

public enum ModelStage: String, Codable, Sendable {
    case asr
    case llm
}

/// Curated catalog of official, upstream-hosted models with pinned SHA-256 digests.
/// Mirrors `core-storage/OfficialModelCatalog.kt`. Sotto makes zero network requests:
/// clicking Download opens the official HTTPS URL in the user's browser, and importing
/// verifies the downloaded file's exact SHA-256 checksum locally before activation.
public struct OfficialModelSpec: Equatable, Identifiable, Sendable {
    public let id: String
    public let stage: ModelStage
    public let displayName: String
    public let badge: String
    public let summary: String
    public let sizeLabel: String
    public let publisher: String
    public let fileName: String
    public let downloadUrl: String
    public let sha256: String
    public let asrKind: AsrModelKind?

    public init(
        id: String,
        stage: ModelStage,
        displayName: String,
        badge: String,
        summary: String,
        sizeLabel: String,
        publisher: String,
        fileName: String,
        downloadUrl: String,
        sha256: String,
        asrKind: AsrModelKind? = nil
    ) {
        self.id = id
        self.stage = stage
        self.displayName = displayName
        self.badge = badge
        self.summary = summary
        self.sizeLabel = sizeLabel
        self.publisher = publisher
        self.fileName = fileName
        self.downloadUrl = downloadUrl
        self.sha256 = sha256
        self.asrKind = asrKind
    }
}

public enum OfficialModelCatalog {
    public static let asrUpgrades: [OfficialModelSpec] = [
        OfficialModelSpec(
            id: "official-moonshine-v2-base-en",
            stage: .asr,
            displayName: "Moonshine v2 Base EN",
            badge: "Fast Upgrade",
            summary: "2.5x larger than bundled Tiny. Much stronger on quiet speech while staying very fast.",
            sizeLabel: "106 MB",
            publisher: "k2-fsa / sherpa-onnx · GitHub Releases",
            fileName: "sherpa-onnx-moonshine-base-en-quantized-2026-02-27.tar.bz2",
            downloadUrl: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-moonshine-base-en-quantized-2026-02-27.tar.bz2",
            sha256: "43232c1d13013d37317163baec3135bd771a186a4356f28c889bab453bb0e891",
            asrKind: .moonshineV2
        ),
        OfficialModelSpec(
            id: "official-parakeet-tdt-0.6b-v2",
            stage: .asr,
            displayName: "NVIDIA Parakeet TDT 0.6B v2",
            badge: "Best English",
            summary: "600M-parameter top-ranked English ASR. Near-cloud accuracy with native punctuation.",
            sizeLabel: "460 MB",
            publisher: "k2-fsa / sherpa-onnx · GitHub Releases",
            fileName: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2",
            downloadUrl: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2",
            sha256: "6fc4426b54aa549a0019b8a75b8dea59164e71790a37ac56a045ad57f915f714",
            asrKind: .parakeetTdt
        ),
        OfficialModelSpec(
            id: "official-parakeet-tdt-0.6b-v3",
            stage: .asr,
            displayName: "NVIDIA Parakeet TDT 0.6B v3",
            badge: "25 Languages",
            summary: "Multilingual 600M ASR supporting English, French, German, Spanish, Italian, and 20 more.",
            sizeLabel: "466 MB",
            publisher: "k2-fsa / sherpa-onnx · GitHub Releases",
            fileName: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2",
            downloadUrl: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2",
            sha256: "a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1",
            asrKind: .parakeetTdt
        ),
    ]

    public static let llmUpgrades: [OfficialModelSpec] = [
        OfficialModelSpec(
            id: "official-qwen2.5-0.5b-q4km",
            stage: .llm,
            displayName: "Qwen2.5 0.5B Instruct",
            badge: "Fastest LLM",
            summary: "Lightweight local cleanup for filler removal, self-corrections, and punctuation.",
            sizeLabel: "468 MB",
            publisher: "Qwen Official · Hugging Face",
            fileName: "qwen2.5-0.5b-instruct-q4_k_m.gguf",
            downloadUrl: "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf?download=true",
            sha256: "74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db"
        ),
        OfficialModelSpec(
            id: "official-qwen3-0.6b-q8",
            stage: .llm,
            displayName: "Qwen3 0.6B (Q8_0)",
            badge: "High Precision",
            summary: "Official Qwen3 8-bit quantized model for sharp rewrites and clean formatting.",
            sizeLabel: "610 MB",
            publisher: "Qwen Official · Hugging Face",
            fileName: "Qwen3-0.6B-Q8_0.gguf",
            downloadUrl: "https://huggingface.co/Qwen/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q8_0.gguf?download=true",
            sha256: "9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031"
        ),
        OfficialModelSpec(
            id: "official-gemma3-1b-q4km",
            stage: .llm,
            displayName: "Gemma 3 1B Instruct",
            badge: "Best Polish",
            summary: "1B-parameter cleanup model from llama.cpp maintainers for natural tone & editing.",
            sizeLabel: "769 MB",
            publisher: "ggml-org Official · Hugging Face",
            fileName: "gemma-3-1b-it-Q4_K_M.gguf",
            downloadUrl: "https://huggingface.co/ggml-org/gemma-3-1b-it-GGUF/resolve/main/gemma-3-1b-it-Q4_K_M.gguf?download=true",
            sha256: "8ccc5cd1f1b3602548715ae25a66ed73fd5dc68a210412eea643eb20eb75a135"
        ),
    ]

    public static let all: [OfficialModelSpec] = asrUpgrades + llmUpgrades

    public static func find(id: String) -> OfficialModelSpec? {
        all.first { $0.id == id }
    }

    public static func find(sha256: String) -> OfficialModelSpec? {
        all.first { $0.sha256.caseInsensitiveCompare(sha256) == .orderedSame }
    }

    /// Streams a file on disk to compute its lowercase hex SHA-256 digest without loading it into memory.
    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        func hashNextChunk() -> Bool {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }
        #if canImport(ObjectiveC)
            while autoreleasepool(invoking: hashNextChunk) {}
        #else
            while hashNextChunk() {}
        #endif
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
