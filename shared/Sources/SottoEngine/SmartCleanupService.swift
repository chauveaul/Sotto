import Foundation
import SottoCore

/// Coordinates Stage 2 cleanup: always runs FastCleanupEngine, and when Smart mode is
/// enabled with an imported GGUF model (and not in a password field), refines the output
/// locally via LlamaBridge. Also powers Select-to-Rewrite.
public final class SmartCleanupService: TranscriptCleaning, @unchecked Sendable {
    private static let logger = Log("SmartCleanup")
    private let fastEngine = FastCleanupEngine()
    private let queue = DispatchQueue(label: "dev.chauveau.sotto.llm", qos: .userInitiated)

    private let hardLimitSeconds: Double

    public init(hardLimitSeconds: Double = 12) {
        self.hardLimitSeconds = hardLimitSeconds
    }

    public var canUseLlm: Bool { LlamaBridge.shared.isAvailable }

    public func clean(
        rawTranscript: String,
        settings: SottoSettings,
        context: DictationContext
    ) async -> CleanupResult {
        let fastOutput = fastEngine.clean(rawTranscript, options: settings.fastCleanupOptions, context: context)
        guard !fastOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return CleanupResult(text: "", usedSmartLlm: false)
        }

        let llmModel = settings.activeLlmModel()
        let bridgeReady = LlamaBridge.shared.isAvailable
        guard settings.cleanupMode == .smart,
            !context.isPasswordField,
            let llmModel,
            FileManager.default.fileExists(atPath: llmModel.filePath),
            bridgeReady
        else {
            Self.logger.notice("fastOnly mode=\(settings.cleanupMode.rawValue) hasModel=\(llmModel != nil) bridge=\(bridgeReady)")
            return CleanupResult(text: fastOutput, usedSmartLlm: false)
        }

        let t0 = Date()
        let rewritten = await runModel(llmModel) {
            let isQwen3 = SmartCleanupLogic.isQwen3(modelNameOrPath: llmModel.filePath)
                || SmartCleanupLogic.isQwen3(modelNameOrPath: llmModel.displayName)
            let systemPrompt = SmartCleanupLogic.buildCleanupSystemPrompt(
                tone: context.tone,
                dictionaryTerms: settings.dictionary.map(\.replacement),
                isQwen3: isQwen3
            )
            let trimmedFast = fastOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            let maxTokens = Int32(min(max(trimmedFast.count / 2 + 48, 64), 256))
            let raw = LlamaBridge.shared.rewrite(
                systemPrompt: systemPrompt,
                userText: "Input: \(trimmedFast)",
                maxTokens: maxTokens,
                timeoutMs: 6500
            )
            return raw.map(SmartCleanupLogic.sanitizeLlmOutput)
        }
        let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)

        guard let rewritten,
            !rewritten.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !SmartCleanupLogic.looksLikeConversationalRefusal(rewritten, original: fastOutput)
        else {
            Self.logger.notice("llmFallback elapsedMs=\(elapsedMs) nilOrRefused=true")
            return CleanupResult(text: fastOutput, usedSmartLlm: false)
        }
        Self.logger.notice("llmSuccess elapsedMs=\(elapsedMs)")

        // Re-apply personal dictionary and cursor-aware leading space via FastCleanupEngine
        let withDict = fastEngine.clean(
            rewritten,
            options: FastCleanupOptions(
                removeFillers: false,
                smartPunctuation: false,
                capitalizationMode: .preserve,
                dictionary: settings.dictionary,
                snippets: []
            ),
            context: context
        )
        return CleanupResult(text: withDict, usedSmartLlm: true)
    }

    /// Select-to-Rewrite: applies a spoken instruction to highlighted text via the local GGUF LLM.
    public func rewriteSelection(
        selectedText: String,
        instruction: String,
        settings: SottoSettings,
        context: DictationContext
    ) async -> CleanupResult? {
        guard !context.isPasswordField,
            let llmModel = settings.activeLlmModel(),
            FileManager.default.fileExists(atPath: llmModel.filePath),
            LlamaBridge.shared.isAvailable
        else { return nil }

        let rewritten = await runModel(llmModel) {
            let isQwen3 = SmartCleanupLogic.isQwen3(modelNameOrPath: llmModel.filePath)
                || SmartCleanupLogic.isQwen3(modelNameOrPath: llmModel.displayName)
            let prompts = SmartCleanupLogic.buildRewritePrompts(
                selectedText: selectedText,
                instruction: instruction,
                isQwen3: isQwen3
            )
            let maxTokens = Int32(min(max(selectedText.count / 2 + 96, 96), 384))
            let raw = LlamaBridge.shared.rewrite(
                systemPrompt: prompts.system,
                userText: prompts.user,
                maxTokens: maxTokens,
                timeoutMs: 8000
            )
            return raw.map(SmartCleanupLogic.sanitizeLlmOutput)
        }

        guard let rewritten, !rewritten.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return CleanupResult(text: rewritten.trimmingCharacters(in: .whitespacesAndNewlines), usedSmartLlm: true)
    }

    /// Runs `work` with the model loaded. Gives up waiting after `hardLimitSeconds`: the limits
    /// passed to llama.cpp don't count loading, and can't interrupt a slow device.
    private func runModel(_ model: InstalledLlmModel, _ work: @escaping @Sendable () -> String?) async -> String? {
        await withCheckedContinuation { cont in
            let answer = FirstAnswer(cont)
            queue.async {
                let threads = Int32(min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 4))
                guard !answer.isGiven else { return }
                guard LlamaBridge.shared.loadModel(path: model.filePath, threads: threads) else {
                    Self.logger.error("loadModel failed")
                    answer.give(nil)
                    return
                }
                answer.give(answer.isGiven ? nil : work())
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + hardLimitSeconds) { answer.give(nil) }
        }
    }

    public func unload() {
        queue.async {
            LlamaBridge.shared.unloadModel()
        }
    }

    /// Exiting with a model still loaded crashes in llama.cpp's Metal cleanup.
    public func unloadBeforeExit() {
        let unloaded = DispatchSemaphore(value: 0)
        queue.async {
            LlamaBridge.shared.unloadModel()
            unloaded.signal()
        }
        _ = unloaded.wait(timeout: .now() + 2)
    }
}

/// Resumes a continuation with whichever answer comes first.
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }

    var isGiven: Bool { lock.withLock { continuation == nil } }

    func give(_ text: String?) {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: text)
    }
}
