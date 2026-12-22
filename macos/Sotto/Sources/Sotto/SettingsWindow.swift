import AppKit
import Carbon.HIToolbox
import SottoCore
import SwiftUI
import UniformTypeIdentifiers

/// Manages the native macOS Settings window so an `.accessory` (no-Dock) app
/// can open a full interactive SwiftUI preferences window on demand.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private unowned let controller: DictationController

    init(controller: DictationController) {
        self.controller = controller
    }

    func show() {
        if window == nil {
            let view = SottoSettingsView(controller: controller)
            let hosting = NSHostingController(rootView: view)
            let win = NSWindow(contentViewController: hosting)
            win.title = "Sotto Settings"
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            win.setContentSize(NSSize(width: 680, height: 520))
            win.minSize = NSSize(width: 600, height: 440)
            win.center()
            win.isReleasedWhenClosed = false
            win.delegate = self
            self.window = win
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SottoSettingsView: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        TabView {
            GeneralSettingsTab(controller: controller)
                .tabItem { Label("General", systemImage: "gearshape") }

            CleanupSettingsTab(controller: controller)
                .tabItem { Label("Cleanup & Tone", systemImage: "wand.and.stars") }

            VocabularySettingsTab(controller: controller)
                .tabItem { Label("Dictionary", systemImage: "text.book.closed") }

            ModelsSettingsTab(controller: controller)
                .tabItem { Label("Models", systemImage: "cpu") }

            AudioPrivacyTab(controller: controller)
                .tabItem { Label("Audio & Privacy", systemImage: "lock.shield") }
        }
        .padding(16)
        .frame(minWidth: 620, minHeight: 460)
    }
}

// MARK: - General Tab

private struct GeneralSettingsTab: View {
    @ObservedObject var controller: DictationController
    @State private var isRecordingHotKey = false

    var body: some View {
        Form {
            Section("Dictation Shortcut") {
                HStack {
                    Text("Global Hotkey")
                    Spacer()
                    HotKeyRecorderButton(
                        spec: controller.settings.hotKey,
                        isRecording: $isRecordingHotKey
                    ) { newSpec in
                        controller.updateSettings { $0.hotKey = newSpec }
                    }
                    Button("Reset") {
                        controller.updateSettings { $0.hotKey = .defaultSpec }
                    }
                }
                if controller.hotKeyConflict {
                    Label(
                        "This shortcut is already claimed by another app or macOS. Pick a different combination.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }

                Picker(
                    "Recording Mode",
                    selection: Binding(
                        get: { controller.settings.recordingMode },
                        set: { mode in controller.updateSettings { $0.recordingMode = mode } }
                    )
                ) {
                    ForEach(RecordingMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if controller.settings.recordingMode == .autoStop {
                    HStack {
                        Text("Silence before auto-stop")
                        Slider(
                            value: Binding(
                                get: { Double(controller.settings.vadSilenceMs) },
                                set: { v in controller.updateSettings { $0.vadSilenceMs = Int(v) } }
                            ),
                            in: 600...2500,
                            step: 100
                        )
                        Text(String(format: "%.1fs", Double(controller.settings.vadSilenceMs) / 1000.0))
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }
            }

            Section("Interface & Behavior") {
                Picker(
                    "Floating Pill Placement",
                    selection: Binding(
                        get: { controller.settings.displayPlacement },
                        set: { p in controller.updateSettings { $0.displayPlacement = p } }
                    )
                ) {
                    ForEach(DisplayPlacement.allCases, id: \.self) { p in
                        Text(p.displayName).tag(p)
                    }
                }

                Toggle(
                    "Live transcription preview above cursor",
                    isOn: Binding(
                        get: { controller.settings.liveTranscription },
                        set: { v in controller.updateSettings { $0.liveTranscription = v } }
                    )
                )
                Text("Shows live words above the text cursor while speaking, highlighting new words in amber and self-corrections with strikethrough.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(
                    "Show menu bar icon",
                    isOn: Binding(
                        get: { controller.settings.showMenuBarIcon },
                        set: { v in controller.updateSettings { $0.showMenuBarIcon = v } }
                    )
                )

                Toggle(
                    "Subtle sound cues on start & stop",
                    isOn: Binding(
                        get: { controller.settings.soundFeedback },
                        set: { v in controller.updateSettings { $0.soundFeedback = v } }
                    )
                )

                Toggle(
                    "Launch Sotto at login",
                    isOn: Binding(
                        get: { controller.settings.launchAtLogin },
                        set: { v in controller.updateSettings { $0.launchAtLogin = v } }
                    )
                )
            }

            Section("Permissions") {
                HStack {
                    Label(
                        controller.micGranted ? "Microphone: Granted" : "Microphone: Required",
                        systemImage: controller.micGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
                    )
                    .foregroundStyle(controller.micGranted ? .green : .orange)
                    Spacer()
                    if !controller.micGranted {
                        Button("Grant Microphone") { controller.requestMicrophone() }
                    }
                }

                HStack {
                    Label(
                        controller.axTrusted
                            ? "Accessibility: Granted (auto-paste & cursor context)"
                            : "Accessibility: Needed for auto-paste, cursor context & Select-to-Rewrite",
                        systemImage: controller.axTrusted ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
                    )
                    .foregroundStyle(controller.axTrusted ? .green : .orange)
                    Spacer()
                    if !controller.axTrusted {
                        Button("Allow Pasting") { controller.requestAccessibility() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct HotKeyRecorderButton: View {
    let spec: HotKeySpec
    @Binding var isRecording: Bool
    let onChange: (HotKeySpec) -> Void
    @State private var monitor: Any?

    var body: some View {
        Button(isRecording ? "Press keys…" : spec.label) {
            if isRecording { stopListening() } else { startListening() }
        }
        .buttonStyle(.bordered)
        .onDisappear { stopListening() }
    }

    private func startListening() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopListening()
                return nil
            }
            let mods = GlobalHotKey.carbonModifiers(from: event.modifierFlags)
            // Require at least one modifier key so normal typing isn't stolen globally.
            guard mods != 0 else { return nil }
            onChange(HotKeySpec(keyCode: UInt32(event.keyCode), modifiers: mods))
            stopListening()
            return nil
        }
    }

    private func stopListening() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

// MARK: - Cleanup & Tone Tab

private struct CleanupSettingsTab: View {
    @ObservedObject var controller: DictationController
    @State private var newBundleId = ""
    @State private var newAppLabel = ""
    @State private var newAppTone: StyleTone = .casual

    var body: some View {
        Form {
            Section("Transcript Cleanup") {
                Picker(
                    "Cleanup Mode",
                    selection: Binding(
                        get: { controller.settings.cleanupMode },
                        set: { mode in controller.updateSettings { $0.cleanupMode = mode } }
                    )
                ) {
                    ForEach(CleanupMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                if controller.settings.cleanupMode == .smart && controller.settings.activeLlmModel() == nil {
                    Text("Import a local GGUF model in the Models tab to activate Smart LLM cleanup and Select-to-Rewrite.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Picker(
                    "Default Tone",
                    selection: Binding(
                        get: { controller.settings.defaultTone },
                        set: { t in controller.updateSettings { $0.defaultTone = t } }
                    )
                ) {
                    ForEach(StyleTone.allCases, id: \.self) { t in
                        Text(t.displayName).tag(t)
                    }
                }

                Picker(
                    "Capitalization",
                    selection: Binding(
                        get: { controller.settings.capitalizationMode },
                        set: { c in controller.updateSettings { $0.capitalizationMode = c } }
                    )
                ) {
                    ForEach(CapitalizationMode.allCases, id: \.self) { c in
                        Text(c.displayName).tag(c)
                    }
                }

                Toggle(
                    "Remove filler words (um, uh, like…)",
                    isOn: Binding(
                        get: { controller.settings.removeFillers },
                        set: { v in controller.updateSettings { $0.removeFillers = v } }
                    )
                )

                Toggle(
                    "Smart & spoken punctuation",
                    isOn: Binding(
                        get: { controller.settings.smartPunctuation },
                        set: { v in controller.updateSettings { $0.smartPunctuation = v } }
                    )
                )
            }

            Section("Per-App Tone Rules") {
                ForEach(controller.settings.appStyles) { rule in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(rule.label).fontWeight(.medium)
                            Text(rule.packageName).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker(
                            "",
                            selection: Binding(
                                get: { rule.tone },
                                set: { tone in
                                    controller.updateSettings { s in
                                        if let idx = s.appStyles.firstIndex(where: { $0.packageName == rule.packageName }) {
                                            s.appStyles[idx].tone = tone
                                        }
                                    }
                                }
                            )
                        ) {
                            ForEach(StyleTone.allCases, id: \.self) { t in
                                Text(t.displayName).tag(t)
                            }
                        }
                        .frame(width: 110)

                        Button(role: .destructive) {
                            controller.updateSettings { s in
                                s.appStyles.removeAll { $0.packageName == rule.packageName }
                            }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }

                HStack {
                    Button("Pick Application…") { pickApplication() }
                    TextField("Bundle ID (e.g. com.apple.Notes)", text: $newBundleId)
                    TextField("Name", text: $newAppLabel).frame(width: 110)
                    Picker("", selection: $newAppTone) {
                        ForEach(StyleTone.allCases, id: \.self) { t in Text(t.displayName).tag(t) }
                    }
                    .frame(width: 95)
                    Button("Add") {
                        let bid = newBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !bid.isEmpty else { return }
                        let lbl = newAppLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                        let rule = AppStyleRule(packageName: bid, label: lbl.isEmpty ? bid : lbl, tone: newAppTone)
                        controller.updateSettings { s in
                            s.appStyles.removeAll { $0.packageName == bid }
                            s.appStyles.append(rule)
                        }
                        newBundleId = ""
                        newAppLabel = ""
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func pickApplication() {
        let panel = NSOpenPanel()
        panel.title = "Select an Application"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url),
            let bundleId = bundle.bundleIdentifier
        else { return }
        newBundleId = bundleId
        newAppLabel = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
    }
}

// MARK: - Dictionary & Snippets Tab

private struct VocabularySettingsTab: View {
    @ObservedObject var controller: DictationController
    @State private var spoken = ""
    @State private var replacement = ""
    @State private var trigger = ""
    @State private var expansion = ""
    @State private var backupMessage: String?

    var body: some View {
        Form {
            Section("Personal Dictionary") {
                ForEach(Array(controller.settings.dictionary.enumerated()), id: \.offset) { idx, entry in
                    HStack {
                        Text(entry.spoken).foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                        Text(entry.replacement).fontWeight(.medium)
                        Spacer()
                        Button(role: .destructive) {
                            controller.updateSettings { $0.dictionary.remove(at: idx) }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("Spoken phrase", text: $spoken)
                    TextField("Replacement", text: $replacement)
                    Button("Add") {
                        let s = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
                        let r = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !s.isEmpty, !r.isEmpty else { return }
                        controller.updateSettings { $0.dictionary.append(DictionaryEntry(s, r)) }
                        spoken = ""
                        replacement = ""
                    }
                }
            }

            Section("Voice Snippets") {
                ForEach(Array(controller.settings.snippets.enumerated()), id: \.offset) { idx, snippet in
                    HStack {
                        Text(snippet.trigger).fontWeight(.medium)
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                        Text(snippet.expansion).lineLimit(1).foregroundStyle(.secondary)
                        Spacer()
                        Button(role: .destructive) {
                            controller.updateSettings { $0.snippets.remove(at: idx) }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("Trigger (e.g. my email)", text: $trigger)
                    TextField("Expansion text", text: $expansion)
                    Button("Add") {
                        let t = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
                        let e = expansion.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty, !e.isEmpty else { return }
                        controller.updateSettings { $0.snippets.append(VoiceSnippet(t, e)) }
                        trigger = ""
                        expansion = ""
                    }
                }
            }

            Section("Local JSON Backup (Android-Compatible)") {
                HStack {
                    Button("Export Backup…") { exportBackup() }
                    Button("Import Backup…") { importBackup() }
                    Spacer()
                }
                if let msg = backupMessage {
                    Text(msg).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "sotto-vocabulary-backup.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let backup = VocabularyBackup(
            version: 1,
            dictionary: controller.settings.dictionary,
            snippets: controller.settings.snippets,
            appStyles: controller.settings.appStyles
        )
        do {
            let json = try VocabularyBackupCodec.encode(backup)
            try Data(json.utf8).write(to: url, options: .atomic)
            backupMessage = "Exported \(backup.dictionary.count) terms, \(backup.snippets.count) snippets, \(backup.appStyles.count) app rules."
        } catch {
            backupMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let raw = try String(contentsOf: url, encoding: .utf8)
            let decoded = try VocabularyBackupCodec.decode(raw)
            controller.updateSettings { s in
                for d in decoded.dictionary where !s.dictionary.contains(d) { s.dictionary.append(d) }
                for sn in decoded.snippets where !s.snippets.contains(sn) { s.snippets.append(sn) }
                for r in decoded.appStyles {
                    s.appStyles.removeAll { $0.packageName == r.packageName }
                    s.appStyles.append(r)
                }
            }
            backupMessage = "Imported \(decoded.dictionary.count) terms, \(decoded.snippets.count) snippets, \(decoded.appStyles.count) app rules."
        } catch {
            backupMessage = "Import failed: \(error.localizedDescription)"
        }
    }
}

// MARK: - Models Tab

private struct ModelsSettingsTab: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        Form {
            if controller.isImportingModel {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(controller.modelStatusMessage ?? "Importing model…")
                }
            } else if let msg = controller.modelStatusMessage {
                Text(msg).font(.caption).foregroundStyle(.secondary)
            }

            Section("Installed Speech Models (ASR)") {
                ForEach(controller.settings.installedAsrModels) { model in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(model.displayName).fontWeight(.medium)
                                if model.isBundled {
                                    BadgePill(text: "Bundled", color: .green)
                                } else if model.verifiedSha256 {
                                    BadgePill(text: "SHA-256 Verified", color: .green)
                                }
                            }
                            Text(ByteCountFormatter.string(fromByteCount: model.sizeBytes, countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if controller.settings.activeAsrModelId == model.id {
                            Text("Active").font(.caption).foregroundStyle(.green)
                        } else {
                            Button("Use") { controller.selectAsrModel(id: model.id) }
                        }
                        if !model.isBundled {
                            Button(role: .destructive) {
                                controller.deleteAsrModel(model)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                Button("Import Custom Speech Model (.tar.bz2 or folder)…") {
                    controller.importAsrModel(expectedSpec: nil)
                }
                .disabled(controller.isImportingModel)
            }

            Section("Official Speech Upgrades (Browser Download + SHA-256 Verify)") {
                ForEach(OfficialModelCatalog.asrUpgrades) { spec in
                    CatalogModelRow(
                        spec: spec,
                        isInstalled: controller.settings.installedAsrModels.contains { $0.catalogId == spec.id },
                        busy: controller.isImportingModel,
                        onDownload: { ModelManager.openDownloadInBrowser(spec) },
                        onImport: { controller.importAsrModel(expectedSpec: spec) }
                    )
                }
            }

            Section("Smart Cleanup & Select-to-Rewrite LLMs (GGUF)") {
                if !LlamaBridge.shared.isAvailable {
                    Label(
                        "Native llama.cpp runtime (libsotto_llama.dylib) is not bundled in this build.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                } else {
                    Label("Local llama.cpp runtime ready (Metal accelerated on Apple Silicon).", systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                ForEach(controller.settings.installedLlmModels) { model in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(model.displayName).fontWeight(.medium)
                                if model.verifiedSha256 {
                                    BadgePill(text: "SHA-256 Verified", color: .green)
                                }
                            }
                            Text(ByteCountFormatter.string(fromByteCount: model.sizeBytes, countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if controller.settings.activeLlmModelId == model.id {
                            Text("Active").font(.caption).foregroundStyle(.green)
                        } else {
                            Button("Use") {
                                controller.updateSettings {
                                    $0.activeLlmModelId = model.id
                                    $0.cleanupMode = .smart
                                }
                            }
                        }
                        Button(role: .destructive) {
                            controller.deleteLlmModel(model)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }

                Button("Import Custom GGUF Model…") {
                    controller.importLlmModel(expectedSpec: nil)
                }
                .disabled(controller.isImportingModel)

                ForEach(OfficialModelCatalog.llmUpgrades) { spec in
                    CatalogModelRow(
                        spec: spec,
                        isInstalled: controller.settings.installedLlmModels.contains { $0.catalogId == spec.id },
                        busy: controller.isImportingModel,
                        onDownload: { ModelManager.openDownloadInBrowser(spec) },
                        onImport: { controller.importLlmModel(expectedSpec: spec) }
                    )
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct CatalogModelRow: View {
    let spec: OfficialModelSpec
    let isInstalled: Bool
    let busy: Bool
    let onDownload: () -> Void
    let onImport: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(spec.displayName).fontWeight(.semibold)
                BadgePill(text: spec.badge, color: .accentColor)
                Text(spec.sizeLabel).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if isInstalled {
                    Text("Installed").font(.caption).foregroundStyle(.green)
                } else {
                    Button("Download", action: onDownload)
                    Button("Import & Use", action: onImport).disabled(busy)
                }
            }
            Text(spec.summary).font(.caption).foregroundStyle(.secondary)
            Text(spec.publisher).font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}

private struct BadgePill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.16)))
            .foregroundStyle(color)
    }
}

// MARK: - Audio & Privacy Tab

private struct AudioPrivacyTab: View {
    @ObservedObject var controller: DictationController
    @State private var devices: [AudioInputDevice] = AudioDeviceManager.inputDevices()

    var body: some View {
        Form {
            Section("Microphone Input") {
                HStack {
                    Picker(
                        "Input Device",
                        selection: Binding<String>(
                            get: { controller.settings.preferredInputDeviceUID ?? "" },
                            set: { uid in
                                controller.updateSettings { $0.preferredInputDeviceUID = uid.isEmpty ? nil : uid }
                            }
                        )
                    ) {
                        Text("System Default").tag("")
                        ForEach(devices) { dev in
                            Text(dev.name).tag(dev.uid)
                        }
                    }
                    Button {
                        devices = AudioDeviceManager.inputDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Refresh audio devices")
                }
            }

            Section("Offline Audio File Transcription") {
                HStack {
                    Text("Transcribe .m4a, .mp3, .wav, .aac, .flac, or .ogg files completely locally.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose Audio File…") {
                        controller.openAudioFilePicker()
                    }
                }
                if let res = controller.fileTranscriptResult {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(res.fileName).font(.caption).fontWeight(.semibold)
                            Spacer()
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(res.text, forType: .string)
                            }
                            .controlSize(.small)
                        }
                        ScrollView {
                            Text(res.text)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .font(.body)
                        }
                        .frame(maxHeight: 110)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
                    }
                }
            }

            Section("Zero-Network Privacy") {
                Label("No network code or telemetry. Sotto never connects to the internet.", systemImage: "wifi.slash")
                Label("Audio stays in RAM only and is discarded immediately after transcription.", systemImage: "memorychip")
                Label("No dictation history is stored. Settings & models are excluded from iCloud/Time Machine backups.", systemImage: "lock.fill")
                Label("Clipboard paste uses transient/concealed pasteboard flags so clipboard managers skip dictated text.", systemImage: "doc.on.clipboard")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}
