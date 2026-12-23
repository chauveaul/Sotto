import Foundation

/// Where Sotto keeps its files, and how settings.json is read and written.
///
/// macOS: everything in ~/Library/Application Support/Sotto (excluded from backups).
/// Linux: settings in $XDG_CONFIG_HOME/sotto, models in $XDG_DATA_HOME/sotto.
public enum SottoPaths {
    #if os(Linux)
        public static let configDirectory: URL = makePrivateDirectory(
            xdgDirectory("XDG_CONFIG_HOME", fallback: ".config").appendingPathComponent("sotto", isDirectory: true))
        public static let dataDirectory: URL = makePrivateDirectory(
            xdgDirectory("XDG_DATA_HOME", fallback: ".local/share").appendingPathComponent("sotto", isDirectory: true))

        /// The XDG spec says to ignore relative paths in these variables.
        static func xdgDirectory(
            _ variable: String,
            fallback: String,
            environment: [String: String] = ProcessInfo.processInfo.environment
        ) -> URL {
            if let value = environment[variable], value.hasPrefix("/") {
                return URL(fileURLWithPath: value, isDirectory: true)
            }
            return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent(fallback, isDirectory: true)
        }

        private static func makePrivateDirectory(_ dir: URL) -> URL {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            return dir
        }
    #else
        public static let configDirectory: URL = {
            let base =
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            var dir = base.appendingPathComponent("Sotto", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
            return dir
        }()
        public static var dataDirectory: URL { configDirectory }
    #endif

    public static var settingsFile: URL { configDirectory.appendingPathComponent("settings.json") }

    public static var modelsDirectory: URL {
        let dir = dataDirectory.appendingPathComponent("models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

public enum SettingsFile {
    /// Reads settings, or returns the defaults when there is no readable file.
    public static func load(from url: URL) -> SottoSettings {
        guard let data = try? Data(contentsOf: url),
            var loaded = try? JSONDecoder().decode(SottoSettings.self, from: data)
        else { return SottoSettings() }
        sanitize(&loaded)
        return loaded
    }

    public static func save(_ settings: SottoSettings, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        #if os(Linux)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
    }

    /// Restores the bundled model and drops imported ones whose files are gone.
    static func sanitize(_ s: inout SottoSettings) {
        if !s.installedAsrModels.contains(where: { $0.id == SottoSettings.bundledMoonshineId }) {
            s.installedAsrModels.insert(SottoSettings.bundledMoonshineModel, at: 0)
        }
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
}
