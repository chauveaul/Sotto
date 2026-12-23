import Foundation

public enum CleanupMode: String, Codable, CaseIterable, Sendable {
    case fast
    case smart

    public var displayName: String {
        switch self {
        case .fast: return "Fast (instant)"
        case .smart: return "Smart (local LLM)"
        }
    }
}

public enum AsrModelKind: String, Codable, CaseIterable, Sendable {
    case moonshineV2 = "MOONSHINE_V2"
    case parakeetTdt = "PARAKEET_TDT"
}

public enum RecordingMode: String, Codable, CaseIterable, Sendable {
    /// Press hotkey (or click) to start, press again to stop.
    case toggle
    /// Hold the hotkey while speaking; release to transcribe.
    case holdToTalk
    /// Press to start; automatically stops when Silero VAD detects trailing silence.
    case autoStop

    public var displayName: String {
        switch self {
        case .toggle: return "Toggle"
        case .holdToTalk: return "Hold to talk"
        case .autoStop: return "Hands-free (auto-stop)"
        }
    }
}

public enum DisplayPlacement: String, Codable, CaseIterable, Sendable {
    /// Pin to the middle of the right edge of the primary screen.
    case rightEdge
    /// Follow the middle of the right edge of whichever display contains the cursor.
    case activeScreen
    /// Hide the floating right-edge pill when idle; control Sotto from the menu bar & hotkey.
    case menuBarOnly

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "rightEdge", "notch": self = .rightEdge
        case "activeScreen": self = .activeScreen
        case "menuBarOnly": self = .menuBarOnly
        default: self = .rightEdge
        }
    }

    public var displayName: String {
        switch self {
        case .rightEdge: return "Right edge (primary)"
        case .activeScreen: return "Right edge (active screen)"
        case .menuBarOnly: return "Menu bar only"
        }
    }
}

public struct HotKeySpec: Codable, Equatable, Sendable {
    /// Carbon virtual key code (e.g. kVK_ANSI_D = 2).
    public var keyCode: UInt32
    /// Carbon modifier mask (e.g. controlKey | optionKey = 0x1800).
    public var modifiers: UInt32

    public static let defaultSpec = HotKeySpec(keyCode: 2, modifiers: 0x1000 | 0x0800)  // ⌃⌥D

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var label: String {
        var out = ""
        if modifiers & 0x1000 != 0 { out += "⌃" }  // controlKey
        if modifiers & 0x0800 != 0 { out += "⌥" }  // optionKey
        if modifiers & 0x0200 != 0 { out += "⇧" }  // shiftKey
        if modifiers & 0x0100 != 0 { out += "⌘" }  // cmdKey
        out += Self.keyName(for: keyCode)
        return out
    }

    public static func keyName(for keyCode: UInt32) -> String {
        switch keyCode {
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 24: return "="
        case 25: return "9"
        case 26: return "7"
        case 27: return "-"
        case 28: return "8"
        case 29: return "0"
        case 30: return "]"
        case 31: return "O"
        case 32: return "U"
        case 33: return "["
        case 34: return "I"
        case 35: return "P"
        case 36: return "↩"
        case 37: return "L"
        case 38: return "J"
        case 39: return "'"
        case 40: return "K"
        case 41: return ";"
        case 42: return "\\"
        case 43: return ","
        case 44: return "/"
        case 45: return "N"
        case 46: return "M"
        case 47: return "."
        case 48: return "⇥"
        case 49: return "Space"
        case 50: return "`"
        case 51: return "⌫"
        case 53: return "⎋"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 99: return "F3"
        case 100: return "F8"
        case 101: return "F9"
        case 103: return "F11"
        case 109: return "F10"
        case 111: return "F12"
        case 118: return "F4"
        case 120: return "F2"
        case 122: return "F1"
        default: return "Key\(keyCode)"
        }
    }
}

/// The Linux shortcut, by XKB key name (e.g. "d", "space", "F9"), so it follows
/// the keyboard layout. Kept apart from `HotKeySpec`, whose key codes are Carbon's.
public struct LinuxHotKeySpec: Codable, Equatable, Sendable {
    public enum Modifier: String, Codable, CaseIterable, Sendable {
        case ctrl, alt, shift, `super`

        public var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    public var key: String
    public var modifiers: [Modifier]

    public static let defaultSpec = LinuxHotKeySpec(key: "d", modifiers: [.ctrl, .alt])
    /// For those who bind `sotto toggle` in their compositor's configuration instead.
    public static let off = LinuxHotKeySpec(key: "", modifiers: [])

    public init(key: String, modifiers: [Modifier]) {
        self.key = key
        // A fixed order, so equal shortcuts compare equal.
        self.modifiers = Modifier.allCases.filter(modifiers.contains)
    }

    public var label: String {
        if self == .off { return "Off" }
        let name = key.count == 1 ? key.uppercased() : key.prefix(1).uppercased() + key.dropFirst()
        return (modifiers.map(\.label) + [name]).joined(separator: "+")
    }
}

public struct InstalledAsrModel: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var displayName: String
    public var kind: AsrModelKind
    public var isBundled: Bool
    public var path: String
    public var sizeBytes: Int64
    public var sha256: String
    public var catalogId: String?
    public var verifiedSha256: Bool

    public init(
        id: String,
        displayName: String,
        kind: AsrModelKind,
        isBundled: Bool,
        path: String,
        sizeBytes: Int64,
        sha256: String = "",
        catalogId: String? = nil,
        verifiedSha256: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.kind = kind
        self.isBundled = isBundled
        self.path = path
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.catalogId = catalogId
        self.verifiedSha256 = verifiedSha256
    }
}

public struct InstalledLlmModel: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var displayName: String
    public var filePath: String
    public var sizeBytes: Int64
    public var sha256: String
    public var catalogId: String?
    public var verifiedSha256: Bool

    public init(
        id: String,
        displayName: String,
        filePath: String,
        sizeBytes: Int64,
        sha256: String = "",
        catalogId: String? = nil,
        verifiedSha256: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.filePath = filePath
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.catalogId = catalogId
        self.verifiedSha256 = verifiedSha256
    }
}

public struct AppStyleRule: Codable, Equatable, Identifiable, Sendable {
    /// Bundle ID on macOS (e.g. `com.apple.mail`) or package name on Android.
    /// Encoded as `packageName` for cross-platform JSON backup compatibility.
    public var packageName: String
    public var label: String
    public var tone: StyleTone

    public var id: String { packageName }

    public init(packageName: String, label: String, tone: StyleTone) {
        self.packageName = packageName
        self.label = label
        self.tone = tone
    }
}

public struct SottoSettings: Codable, Equatable, Sendable {
    public static let bundledMoonshineId = "bundled-moonshine-v2-tiny-en"
    public static let bundledMoonshineDirName = "sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27"
    public static let bundledVadFileName = "silero_vad_v5.onnx"

    public static let bundledMoonshineModel = InstalledAsrModel(
        id: bundledMoonshineId,
        displayName: "Moonshine v2 Tiny EN (Bundled)",
        kind: .moonshineV2,
        isBundled: true,
        path: bundledMoonshineDirName,
        sizeBytes: 44_000_000
    )

    public static let defaultDictionary: [DictionaryEntry] = [
        DictionaryEntry("graphene os", "GrapheneOS"),
        DictionaryEntry("sotto", "Sotto"),
    ]

    #if os(Linux)
    /// By Wayland app ID. A name without dots also matches Flatpak-style IDs:
    /// "thunderbird" covers "org.mozilla.Thunderbird".
    public static let defaultAppStyles: [AppStyleRule] = [
        AppStyleRule(packageName: "signal", label: "Signal", tone: .casual),
        AppStyleRule(packageName: "org.telegram.desktop", label: "Telegram", tone: .casual),
        AppStyleRule(packageName: "slack", label: "Slack", tone: .casual),
        AppStyleRule(packageName: "discord", label: "Discord", tone: .casual),
        AppStyleRule(packageName: "vesktop", label: "Vesktop", tone: .casual),
        AppStyleRule(packageName: "thunderbird", label: "Thunderbird", tone: .formal),
        AppStyleRule(packageName: "org.gnome.Geary", label: "Geary", tone: .formal),
        AppStyleRule(packageName: "org.gnome.Evolution", label: "Evolution", tone: .formal),
        AppStyleRule(packageName: "Proton Mail", label: "Proton Mail", tone: .formal),
    ]
    #else
    public static let defaultAppStyles: [AppStyleRule] = [
        AppStyleRule(packageName: "org.whispersystems.signal-desktop", label: "Signal", tone: .casual),
        AppStyleRule(packageName: "com.apple.MobileSMS", label: "Messages", tone: .casual),
        AppStyleRule(packageName: "com.tinyspeck.slackmacgap", label: "Slack", tone: .casual),
        AppStyleRule(packageName: "com.hnc.Discord", label: "Discord", tone: .casual),
        AppStyleRule(packageName: "com.apple.mail", label: "Mail", tone: .formal),
        AppStyleRule(packageName: "ch.protonmail.desktop", label: "Proton Mail", tone: .formal),
    ]
    #endif

    public var activeAsrModelId: String = bundledMoonshineId
    public var activeLlmModelId: String? = nil
    public var cleanupMode: CleanupMode = .fast
    public var capitalizationMode: CapitalizationMode = .auto
    public var defaultTone: StyleTone = .natural
    public var removeFillers: Bool = true
    public var smartPunctuation: Bool = true
    public var recordingMode: RecordingMode = .toggle
    public var vadSilenceMs: Int = 1100
    public var hotKey: HotKeySpec = .defaultSpec
    public var linuxHotKey: LinuxHotKeySpec = .defaultSpec
    public var displayPlacement: DisplayPlacement = .rightEdge
    public var showMenuBarIcon: Bool = true
    public var soundFeedback: Bool = true
    public var liveTranscription: Bool = true
    public var launchAtLogin: Bool = false
    public var preferredInputDeviceUID: String? = nil
    public var installedAsrModels: [InstalledAsrModel] = [bundledMoonshineModel]
    public var installedLlmModels: [InstalledLlmModel] = []
    public var dictionary: [DictionaryEntry] = defaultDictionary
    public var snippets: [VoiceSnippet] = []
    public var appStyles: [AppStyleRule] = defaultAppStyles

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SottoSettings()
        activeAsrModelId = try c.decodeIfPresent(String.self, forKey: .activeAsrModelId) ?? d.activeAsrModelId
        activeLlmModelId = try c.decodeIfPresent(String.self, forKey: .activeLlmModelId)
        cleanupMode = try c.decodeIfPresent(CleanupMode.self, forKey: .cleanupMode) ?? d.cleanupMode
        capitalizationMode = try c.decodeIfPresent(CapitalizationMode.self, forKey: .capitalizationMode) ?? d.capitalizationMode
        defaultTone = try c.decodeIfPresent(StyleTone.self, forKey: .defaultTone) ?? d.defaultTone
        removeFillers = try c.decodeIfPresent(Bool.self, forKey: .removeFillers) ?? d.removeFillers
        smartPunctuation = try c.decodeIfPresent(Bool.self, forKey: .smartPunctuation) ?? d.smartPunctuation
        recordingMode = try c.decodeIfPresent(RecordingMode.self, forKey: .recordingMode) ?? d.recordingMode
        vadSilenceMs = try c.decodeIfPresent(Int.self, forKey: .vadSilenceMs) ?? d.vadSilenceMs
        hotKey = try c.decodeIfPresent(HotKeySpec.self, forKey: .hotKey) ?? d.hotKey
        linuxHotKey = try c.decodeIfPresent(LinuxHotKeySpec.self, forKey: .linuxHotKey) ?? d.linuxHotKey
        displayPlacement = try c.decodeIfPresent(DisplayPlacement.self, forKey: .displayPlacement) ?? d.displayPlacement
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? d.showMenuBarIcon
        soundFeedback = try c.decodeIfPresent(Bool.self, forKey: .soundFeedback) ?? d.soundFeedback
        liveTranscription = try c.decodeIfPresent(Bool.self, forKey: .liveTranscription) ?? d.liveTranscription
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        preferredInputDeviceUID = try c.decodeIfPresent(String.self, forKey: .preferredInputDeviceUID)
        installedAsrModels = try c.decodeIfPresent([InstalledAsrModel].self, forKey: .installedAsrModels) ?? d.installedAsrModels
        installedLlmModels = try c.decodeIfPresent([InstalledLlmModel].self, forKey: .installedLlmModels) ?? d.installedLlmModels
        dictionary = try c.decodeIfPresent([DictionaryEntry].self, forKey: .dictionary) ?? d.dictionary
        snippets = try c.decodeIfPresent([VoiceSnippet].self, forKey: .snippets) ?? d.snippets
        appStyles = try c.decodeIfPresent([AppStyleRule].self, forKey: .appStyles) ?? d.appStyles
    }

    public func activeAsrModel() -> InstalledAsrModel {
        installedAsrModels.first { $0.id == activeAsrModelId }
            ?? installedAsrModels.first
            ?? Self.bundledMoonshineModel
    }

    public func activeLlmModel() -> InstalledLlmModel? {
        guard let id = activeLlmModelId else { return nil }
        return installedLlmModels.first { $0.id == id }
    }

    public func tone(forBundleId bundleId: String?) -> StyleTone {
        guard let bundleId, !bundleId.isEmpty else { return defaultTone }
        func rule(_ id: String) -> StyleTone? {
            appStyles.first { $0.packageName.caseInsensitiveCompare(id) == .orderedSame }?.tone
        }
        if let tone = rule(bundleId) { return tone }
        #if os(Linux)
            if let name = bundleId.split(separator: ".").last, let tone = rule(String(name)) { return tone }
        #endif
        return defaultTone
    }

    /// Adds a backup's entries, replacing tone rules for the same app.
    public mutating func merge(_ backup: VocabularyBackup) {
        for entry in backup.dictionary where !dictionary.contains(entry) { dictionary.append(entry) }
        for snippet in backup.snippets where !snippets.contains(snippet) { snippets.append(snippet) }
        for rule in backup.appStyles {
            appStyles.removeAll { $0.packageName == rule.packageName }
            appStyles.append(rule)
        }
    }

    public var fastCleanupOptions: FastCleanupOptions {
        FastCleanupOptions(
            removeFillers: removeFillers,
            smartPunctuation: smartPunctuation,
            capitalizationMode: capitalizationMode,
            dictionary: dictionary,
            snippets: snippets
        )
    }
}
