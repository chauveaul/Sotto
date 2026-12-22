import Foundation
import ServiceManagement
import SottoCore

/// Persists SottoSettings locally in ~/Library/Application Support/Sotto/settings.json.
/// Everything in the Sotto support directory is excluded from iCloud / Time Machine backups.
@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: SottoSettings {
        didSet {
            guard settings != oldValue else { return }
            save()
            if settings.launchAtLogin != oldValue.launchAtLogin {
                applyLaunchAtLogin(settings.launchAtLogin)
            }
        }
    }

    nonisolated static let appSupportDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        var dir = base.appendingPathComponent("Sotto", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }()

    nonisolated static var modelsDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private let fileURL: URL

    init(fileURL: URL = SettingsStore.appSupportDirectory.appendingPathComponent("settings.json")) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
            var loaded = try? JSONDecoder().decode(SottoSettings.self, from: data)
        {
            Self.sanitize(&loaded)
            self.settings = loaded
        } else {
            self.settings = SottoSettings()
        }
        // Sync launchAtLogin with actual system status when running as an app bundle.
        if Bundle.main.bundlePath.hasSuffix(".app") {
            let status = SMAppService.mainApp.status
            if status == .enabled, !settings.launchAtLogin {
                settings.launchAtLogin = true
            }
        }
    }

    private static func sanitize(_ s: inout SottoSettings) {
        if !s.installedAsrModels.contains(where: { $0.id == SottoSettings.bundledMoonshineId }) {
            s.installedAsrModels.insert(SottoSettings.bundledMoonshineModel, at: 0)
        }
        // Remove imported models whose files were manually deleted on disk.
        let fm = FileManager.default
        s.installedAsrModels.removeAll { !$0.isBundled && !fm.fileExists(atPath: $0.path) }
        s.installedLlmModels.removeAll { !fm.fileExists(atPath: $0.filePath) }
        if !s.installedAsrModels.contains(where: { $0.id == s.activeAsrModelId }) {
            s.activeAsrModelId = SottoSettings.bundledMoonshineId
        }
        if let llmId = s.activeLlmModelId, !s.installedLlmModels.contains(where: { $0.id == llmId }) {
            s.activeLlmModelId = s.installedLlmModels.first?.id
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Silently ignore if macOS rejects registration in unsigned/dev builds.
        }
    }
}
