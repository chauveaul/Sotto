import Foundation

/// Cross-platform JSON backup for dictionary, voice snippets, and per-app tone rules.
/// Wire-compatible with Android's `VocabularyBackupCodec.kt` (uppercase StyleTone values).
public struct VocabularyBackup: Equatable, Sendable {
    public var version: Int
    public var dictionary: [DictionaryEntry]
    public var snippets: [VoiceSnippet]
    public var appStyles: [AppStyleRule]

    public init(
        version: Int = 1,
        dictionary: [DictionaryEntry] = [],
        snippets: [VoiceSnippet] = [],
        appStyles: [AppStyleRule] = []
    ) {
        self.version = version
        self.dictionary = dictionary
        self.snippets = snippets
        self.appStyles = appStyles
    }
}

public enum VocabularyBackupCodec {
    private struct WireAppStyleRule: Codable {
        var packageName: String
        var label: String
        var tone: String
    }

    private struct WireBackup: Codable {
        var version: Int?
        var dictionary: [DictionaryEntry]?
        var snippets: [VoiceSnippet]?
        var appStyles: [WireAppStyleRule]?
    }

    public static func encode(_ backup: VocabularyBackup) throws -> String {
        let wire = WireBackup(
            version: backup.version,
            dictionary: backup.dictionary,
            snippets: backup.snippets,
            appStyles: backup.appStyles.map {
                WireAppStyleRule(packageName: $0.packageName, label: $0.label, tone: $0.tone.androidWireValue)
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(wire)
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode(_ raw: String) throws -> VocabularyBackup {
        let data = Data(raw.utf8)
        let wire = try JSONDecoder().decode(WireBackup.self, from: data)
        let rules: [AppStyleRule] = (wire.appStyles ?? []).compactMap { r in
            guard let tone = StyleTone(rawValue: r.tone.lowercased()) else { return nil }
            return AppStyleRule(packageName: r.packageName, label: r.label, tone: tone)
        }
        return VocabularyBackup(
            version: wire.version ?? 1,
            dictionary: wire.dictionary ?? [],
            snippets: wire.snippets ?? [],
            appStyles: rules
        )
    }
}
