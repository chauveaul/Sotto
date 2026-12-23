import Foundation
import SottoCore

/// App-level behaviour shared by the macOS and Linux apps, around the
/// dictation session: loading speech models, importing and deleting models,
/// transcribing audio files, and saving settings.
@MainActor
public final class AppCore {
    public struct FileTranscript: Equatable, Sendable {
        public let fileName: String
        public let text: String
    }

    public let session: DictationSession
    public private(set) var settings: SottoSettings
    public private(set) var isEngineReady = false
    public private(set) var isImportingModel = false
    public private(set) var modelStatusMessage: String?
    public private(set) var fileTranscript: FileTranscript?
    public var engineError: String? { session.engineError }

    /// Called before any visible change here (session changes use `session.applyChange`).
    public var onWillChange: (() -> Void)?
    /// Called after settings were changed and saved.
    public var onSettingsChanged: ((_ old: SottoSettings, _ new: SottoSettings) -> Void)?

    private let cleaner: SmartCleanupService
    private let settingsFile: URL
    private var loadGeneration = 0

    private final class SettingsBox { var value = SottoSettings() }
    private let box: SettingsBox

    public init(
        audio: AudioCapturing,
        preview: PreviewDisplaying,
        platform: DictationPlatform,
        settingsFile: URL = SottoPaths.settingsFile
    ) {
        let box = SettingsBox()
        let cleaner = SmartCleanupService()
        box.value = SettingsFile.load(from: settingsFile)
        self.box = box
        self.cleaner = cleaner
        self.settingsFile = settingsFile
        self.settings = box.value
        self.session = DictationSession(
            audio: audio, cleaner: cleaner, preview: preview, platform: platform,
            settings: { box.value })
        audio.preferredDeviceUID = box.value.preferredInputDeviceUID
    }

    public func shutdown() {
        session.shutdown()
        cleaner.unloadBeforeExit()
    }

    // MARK: Settings

    public func updateSettings(_ mutate: (inout SottoSettings) -> Void) {
        var new = settings
        mutate(&new)
        guard new != settings else { return }
        let old = settings
        onWillChange?()
        settings = new
        box.value = new
        SettingsFile.save(new, to: settingsFile)
        onSettingsChanged?(old, new)
    }

    /// Adds a backup's entries to the current vocabulary and returns a summary.
    @discardableResult
    public func importBackup(_ json: String) throws -> VocabularyBackup {
        let backup = try VocabularyBackupCodec.decode(json)
        updateSettings { $0.merge(backup) }
        return backup
    }

    // MARK: Speech models

    public func loadEngine() {
        let model = settings.activeAsrModel()
        onWillChange?()
        isEngineReady = false
        session.engineError = nil
        loadGeneration += 1
        let generation = loadGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try SpeechEngine(model: model) }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    // A newer model may have been picked while this one loaded.
                    guard let self, generation == self.loadGeneration else { return }
                    self.onWillChange?()
                    switch result {
                    case .success(let engine):
                        self.session.engine = engine
                        self.isEngineReady = true
                    case .failure(let error):
                        self.session.engine = nil
                        self.session.engineError = error.localizedDescription
                    }
                    self.session.onStateChanged?()
                }
            }
        }
    }

    public func selectAsrModel(id: String) {
        guard settings.activeAsrModelId != id else { return }
        updateSettings { $0.activeAsrModelId = id }
        loadEngine()
    }

    public func importAsrModel(from url: URL, expectedSpec: OfficialModelSpec?) {
        startImport("Verifying SHA-256 & extracting \(url.lastPathComponent)…")
        Task { [weak self] in
            do {
                let model = try await ModelManager.importAsrModel(from: url, expectedSpec: expectedSpec)
                guard let self else { return }
                self.updateSettings { s in
                    s.installedAsrModels.removeAll { $0.id == model.id }
                    s.installedAsrModels.append(model)
                    s.activeAsrModelId = model.id
                }
                self.finishImport(
                    model.verifiedSha256
                        ? "Verified SHA-256 & activated \(model.displayName)."
                        : "Imported & activated \(model.displayName).")
                self.loadEngine()
            } catch {
                self?.finishImport(error.localizedDescription)
            }
        }
    }

    public func deleteAsrModel(_ model: InstalledAsrModel) {
        guard !model.isBundled else { return }
        ModelManager.deleteAsrModel(model)
        let wasActive = settings.activeAsrModelId == model.id
        updateSettings { s in
            s.installedAsrModels.removeAll { $0.id == model.id }
            if wasActive { s.activeAsrModelId = SottoSettings.bundledMoonshineId }
        }
        if wasActive { loadEngine() }
    }

    // MARK: Local LLMs

    public func importLlmModel(from url: URL, expectedSpec: OfficialModelSpec?) {
        startImport("Verifying SHA-256 & copying \(url.lastPathComponent)…")
        Task { [weak self] in
            do {
                let model = try await ModelManager.importLlmModel(from: url, expectedSpec: expectedSpec)
                guard let self else { return }
                self.updateSettings { s in
                    s.installedLlmModels.removeAll { $0.id == model.id }
                    s.installedLlmModels.append(model)
                    s.activeLlmModelId = model.id
                    s.cleanupMode = .smart
                }
                self.finishImport(
                    model.verifiedSha256
                        ? "Verified SHA-256 & enabled Smart LLM (\(model.displayName))."
                        : "Imported & enabled Smart LLM (\(model.displayName)).")
            } catch {
                self?.finishImport(error.localizedDescription)
            }
        }
    }

    public func deleteLlmModel(_ model: InstalledLlmModel) {
        cleaner.unload()
        ModelManager.deleteLlmModel(model)
        updateSettings { s in
            s.installedLlmModels.removeAll { $0.id == model.id }
            if s.activeLlmModelId == model.id {
                s.activeLlmModelId = s.installedLlmModels.first?.id
                if s.activeLlmModelId == nil { s.cleanupMode = .fast }
            }
        }
    }

    private func startImport(_ message: String) {
        onWillChange?()
        isImportingModel = true
        modelStatusMessage = message
    }

    private func finishImport(_ message: String) {
        onWillChange?()
        isImportingModel = false
        modelStatusMessage = message
        session.onStateChanged?()
    }

    // MARK: Audio files

    public static let supportedAudioExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aac", "caf", "aiff", "aif", "flac", "ogg", "opus", "mp4", "mov",
    ]

    /// Transcribes a file offline, copies the text and shows it.
    public func transcribeAudioFile(
        url: URL,
        decode: @escaping @Sendable (URL) async throws -> [Float],
        copy: @escaping @MainActor (String) -> Void
    ) {
        // Don't take over the screen (or the speech engine) mid-dictation.
        switch session.state {
        case .recording, .transcribing: return
        case .idle, .done, .failed: break
        }
        guard let engine = session.engine else {
            session.fail(engineError ?? "Speech model is still loading")
            return
        }
        let ext = url.pathExtension.lowercased()
        guard Self.supportedAudioExtensions.contains(ext) else {
            session.fail("Unsupported audio format: .\(ext)")
            return
        }
        let settings = self.settings
        let fileName = url.lastPathComponent
        session.showProgress("Transcribing \(fileName)…")

        Task { [weak self, cleaner] in
            do {
                let samples = try await decode(url)
                let raw = await engine.transcribeRaw(samples, minSilenceSeconds: 1.1)
                let cleaned = await cleaner.clean(
                    rawTranscript: raw, settings: settings, context: DictationContext(tone: settings.defaultTone))
                guard let self else { return }
                guard !cleaned.text.isEmpty else {
                    self.session.showDone("No speech detected in \(fileName)", for: 2.5)
                    return
                }
                copy(cleaned.text)
                self.onWillChange?()
                self.fileTranscript = FileTranscript(fileName: fileName, text: cleaned.text)
                self.session.showDone("Transcribed & copied (\(cleaned.text.count) chars)", for: 3.0)
            } catch {
                self?.session.fail(error.localizedDescription)
            }
        }
    }
}
