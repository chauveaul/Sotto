import Foundation

// Mirrors the cleanup settings in core-storage/SottoModels.kt so the macOS app
// and the Android app clean transcripts the same way.

public enum StyleTone: String, Codable, CaseIterable, Sendable {
    case natural, casual, formal

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).lowercased()
        guard let value = StyleTone(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown StyleTone: \(raw)")
        }
        self = value
    }

    public var displayName: String {
        switch self {
        case .natural: return "Natural"
        case .casual: return "Casual"
        case .formal: return "Formal"
        }
    }

    /// Uppercase form matching Android's Kotlin enum serialization.
    public var androidWireValue: String { rawValue.uppercased() }
}

public enum CapitalizationMode: String, Codable, CaseIterable, Sendable {
    case auto, lowercase, preserve

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).lowercased()
        guard let value = CapitalizationMode(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown CapitalizationMode: \(raw)")
        }
        self = value
    }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .lowercase: return "lowercase"
        case .preserve: return "Preserve"
        }
    }
}

public struct DictionaryEntry: Codable, Equatable, Sendable {
    public var spoken: String
    public var replacement: String
    public init(_ spoken: String, _ replacement: String) {
        self.spoken = spoken
        self.replacement = replacement
    }
}

public struct VoiceSnippet: Codable, Equatable, Sendable {
    public var trigger: String
    public var expansion: String
    public init(_ trigger: String, _ expansion: String) {
        self.trigger = trigger
        self.expansion = expansion
    }
}

public struct DictationContext: Sendable {
    public var textBeforeCursor: String
    public var appBundleId: String?
    public var isPasswordField: Bool
    public var tone: StyleTone

    public init(
        textBeforeCursor: String = "",
        appBundleId: String? = nil,
        isPasswordField: Bool = false,
        tone: StyleTone = .natural
    ) {
        self.textBeforeCursor = textBeforeCursor
        self.appBundleId = appBundleId
        self.isPasswordField = isPasswordField
        self.tone = tone
    }
}

public struct FastCleanupOptions: Sendable {
    public var removeFillers: Bool
    public var smartPunctuation: Bool
    public var capitalizationMode: CapitalizationMode
    public var dictionary: [DictionaryEntry]
    public var snippets: [VoiceSnippet]

    public init(
        removeFillers: Bool = true,
        smartPunctuation: Bool = true,
        capitalizationMode: CapitalizationMode = .auto,
        dictionary: [DictionaryEntry] = [],
        snippets: [VoiceSnippet] = []
    ) {
        self.removeFillers = removeFillers
        self.smartPunctuation = smartPunctuation
        self.capitalizationMode = capitalizationMode
        self.dictionary = dictionary
        self.snippets = snippets
    }
}
