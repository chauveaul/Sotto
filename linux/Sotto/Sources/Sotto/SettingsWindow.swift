import CSottoDesktop
import CSottoUI
import Foundation
import SottoCore
import SottoEngine

/// The five Settings tabs, with the same options as on macOS. `refresh` brings
/// everything in line with the current settings, whoever changed them.
@MainActor
final class SettingsWindow {
    private unowned let app: App
    private var core: AppCore { app.core }
    private var settings: SottoSettings { core.settings }
    private let window: OpaquePointer
    private var updates: [() -> Void] = []
    /// What a list showed last, so it is only rebuilt (and scrolled) when it changed.
    private var shown: [String: String] = [:]
    private var isCapturing = false
    private var backupMessage: String?

    init(app: App) {
        self.app = app
        window = ui_settings_window("Sotto Settings", 720, 640)
        buildGeneral()
        buildCleanup()
        buildDictionary()
        buildModels()
        buildAudio()
    }

    func show() {
        refresh()
        ui_window_present(window)
    }

    private var wasImporting = false

    func toast(_ message: String) { ui_window_toast(window, message) }

    func refresh() { updates.forEach { $0() } }

    // MARK: Building blocks

    private func update(_ body: @escaping () -> Void) { updates.append(body) }

    /// Runs `build` on an emptied group when `key` differs from the last time.
    private func list(_ name: String, _ group: OpaquePointer, key: @escaping () -> String, build: @escaping () -> Void) {
        update { [unowned self] in
            let now = key()
            guard self.shown[name] != now else { return }
            self.shown[name] = now
            ui_group_clear(group)
            build()
        }
    }

    private func change(_ mutate: @escaping (inout SottoSettings) -> Void) {
        // After the widget's own signal: a refresh may replace the row that sent it.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.core.updateSettings(mutate) } }
    }

    private func toggle(_ group: OpaquePointer, _ title: String, _ subtitle: String? = nil, _ path: WritableKeyPath<SottoSettings, Bool>) -> OpaquePointer {
        let context = Closure<Bool>.retained { [unowned self] on in self.change { $0[keyPath: path] = on } }
        let row = ui_switch_row(
            group, title, subtitle,
            { context, on in onMain(context, Closure<Bool>.self) { $0.run(on) } }, context, releaseClosure)!
        update { [unowned self] in ui_switch_set(row, self.settings[keyPath: path]) }
        return row
    }

    private func setChoice(_ row: OpaquePointer, _ labels: [String], _ selected: Int) {
        let strings = labels.map { strdup($0) }
        defer { strings.forEach { free($0) } }
        ui_choice_set(row, strings.map { UnsafePointer($0) }, Int32(labels.count), Int32(selected))
    }

    private func choiceRow(_ group: OpaquePointer, _ title: String, _ subtitle: String? = nil, _ changed: @escaping @MainActor (Int) -> Void) -> OpaquePointer {
        ui_choice_row(
            group, title, subtitle,
            { context, index in onMain(context, Closure<Int>.self) { $0.run(Int(index)) } },
            Closure<Int>.retained(changed), releaseClosure)
    }

    private func choice<T: Equatable>(
        _ group: OpaquePointer, _ title: String, _ options: [T], _ label: @escaping (T) -> String,
        _ path: WritableKeyPath<SottoSettings, T>
    ) -> OpaquePointer {
        let row = choiceRow(group, title) { [unowned self] index in self.change { $0[keyPath: path] = options[index] } }
        update { [unowned self] in
            self.setChoice(row, options.map(label), options.firstIndex(of: self.settings[keyPath: path]) ?? 0)
        }
        return row
    }

    @discardableResult
    private func button(
        _ row: OpaquePointer, _ text: String, tooltip: String? = nil, style: String? = nil, _ action: @escaping @MainActor () -> Void
    ) -> OpaquePointer {
        ui_row_button(
            row, text, tooltip, style, { context in onMain(context, Closure<Void>.self) { $0.run(()) } },
            Closure<Void>.retained { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { action() } }
            }, releaseClosure)
    }

    private func entry(_ group: OpaquePointer, _ title: String, _ submit: @escaping @MainActor () -> Void) -> OpaquePointer {
        ui_entry_row(
            group, title, { context in onMain(context, Closure<Void>.self) { $0.run(()) } },
            Closure<Void>.retained { _ in submit() }, releaseClosure)
    }

    private func text(_ row: OpaquePointer) -> String {
        let raw = ui_entry_get(row)!
        defer { ui_free(raw) }
        return String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func chooseFile(
        _ title: String, _ mode: ui_file_mode = UI_OPEN_FILE, name: String? = nil, extensions: String? = nil,
        _ chosen: @escaping @MainActor (URL) -> Void
    ) {
        ui_choose_file(
            window, title, mode, name, extensions,
            { context, path in
                let url = URL(fileURLWithPath: String(cString: path!))
                onMain(context, Closure<URL>.self) { $0.run(url) }
            }, Closure<URL>.retained(chosen), releaseClosure)
    }

    private func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000
            ? String(format: "%.2f GB", Double(bytes) / 1e9) : String(format: "%.0f MB", Double(bytes) / 1e6)
    }

    // MARK: General

    private func buildGeneral() {
        let page = ui_page(window, "General", "emblem-system-symbolic")

        let shortcut = ui_group(page, "Dictation Shortcut", nil)!
        let key = ui_row(shortcut, "Shortcut", nil)!
        let record = button(key, "") { [unowned self] in self.captureShortcut() }
        let off = button(key, "Turn Off") { [unowned self] in self.core.updateSettings { $0.linuxHotKey = .off } }
        button(key, "Reset") { [unowned self] in self.core.updateSettings { $0.linuxHotKey = .defaultSpec } }
        update { [unowned self] in
            ui_button_set_label(record, self.isCapturing ? "Press keys…" : self.app.hotKeyLabel)
            let problem: String?
            switch self.app.hotkeys.problem {
            case nil where self.core.settings.linuxHotKey == .off:
                problem = "Use your own binds instead, with commands like “sotto toggle”."
            case nil: problem = nil
            case .taken: problem = "Something else already uses this shortcut. Pick a different one."
            case .refused(let message): problem = "This shortcut isn't allowed: \(message)"
            case .unsupported:
                problem = "This compositor doesn't let apps register shortcuts. Add one to its configuration: \(self.app.hotkeys.manualBind)"
            }
            ui_set_sensitive(off, self.core.settings.linuxHotKey != .off)
            ui_row_set(key, "Shortcut", problem)
        }
        _ = choice(shortcut, "Recording Mode", RecordingMode.allCases, \.displayName, \.recordingMode)
        let silence = ui_slider_row(
            shortcut, "Silence before auto-stop", 600, 2500, 100,
            { context, value in onMain(context, Closure<Double>.self) { $0.run(value) } },
            Closure<Double>.retained { [unowned self] value in
                self.change { $0.vadSilenceMs = Int((value / 100).rounded()) * 100 }
            }, releaseClosure)!
        update { [unowned self] in
            let ms = Double(self.settings.vadSilenceMs)
            ui_slider_set(silence, ms, String(format: "%.1f s", ms / 1000))
            ui_set_visible(silence, self.settings.recordingMode == .autoStop)
        }

        let interface = ui_group(page, "Interface & Behavior", nil)!
        let placement = choice(
            interface, "Floating Pill Placement", DisplayPlacement.allCases,
            { $0 == .menuBarOnly ? "Tray only" : $0.displayName }, \.displayPlacement)
        update { [unowned self] in
            let hidden = self.settings.displayPlacement == .menuBarOnly && !Tray.isAvailable
            ui_row_set(
                placement, "Floating Pill Placement",
                hidden ? "No tray is running, so Sotto is hidden until you use the shortcut." : nil)
        }
        _ = toggle(
            interface, "Live transcription preview at the cursor",
            "Shows words while you speak: new ones in amber, corrected ones struck through.", \.liveTranscription)
        let tray = toggle(interface, "Show tray icon", nil, \.showMenuBarIcon)
        update {
            ui_row_set(tray, "Show tray icon", Tray.isAvailable ? nil : "No tray is running.")
        }
        _ = toggle(interface, "Subtle sound cues on start & stop", nil, \.soundFeedback)
        let login = toggle(interface, "Launch Sotto at login", nil, \.launchAtLogin)
        let managed = LoginItem.isManaged
        ui_set_sensitive(login, !managed)
        if managed { ui_row_set(login, "Launch Sotto at login", "Set in your NixOS or Home Manager configuration.") }

        let status = ui_group(page, "System", nil)!
        func statusRow(_ name: String, _ check: @escaping () -> (ok: Bool, title: String, detail: String?)) {
            let row = ui_row(status, name, nil)!
            update { [unowned self] in
                let now = check()
                guard self.shown["status \(name)"] != "\(now)" else { return }
                self.shown["status \(name)"] = "\(now)"
                ui_row_set(row, now.title, now.detail)
                ui_row_icon(row, now.ok ? "object-select-symbolic" : "dialog-warning-symbolic", now.ok ? "success" : "warning")
            }
        }
        statusRow("Microphone") { [unowned self] in
            guard self.app.recorder.isAvailable else {
                return (false, "Microphone: PipeWire isn't running", "Sotto records through PipeWire (services.pipewire.enable).")
            }
            return self.app.recorder.microphones.isEmpty
                ? (false, "Microphone: none found", nil) : (true, "Microphone: ready", nil)
        }
        statusRow("Shortcut") { [unowned self] in
            if self.settings.linuxHotKey == .off { return (true, "Shortcut: turned off", nil) }
            return self.app.hotkeys.problem == nil
                ? (true, "Shortcut: ready", nil) : (false, "Shortcut: not working", "See Dictation Shortcut above.")
        }
        statusRow("Tray") {
            Tray.isAvailable
                ? (true, "Tray: ready", nil) : (false, "Tray: none running", "Waybar and most panels have one to turn on.")
        }
        statusRow("Text") { [unowned self] in
            switch self.app.insertionSupport {
            case .direct: return (true, "Text insertion: ready", "Goes straight into the text field, without the clipboard.")
            case .paste: return (true, "Text insertion: by pasting", "Your clipboard is put back afterwards.")
            case .none: return (false, "Text insertion: clipboard only", "This compositor doesn't let Sotto type. Paste the text yourself.")
            }
        }
    }

    private func captureShortcut() {
        if isCapturing {
            endCapture()
            return
        }
        isCapturing = true
        app.hotkeys.setPaused(true)
        refresh()
        ui_capture_shortcut(
            window,
            { context, key, ctrl, alt, shift, superKey in
                let key = key.string
                onMain(context, SettingsWindow.self) { window in
                    window.isCapturing = false
                    if let key {
                        let flags: [(Bool, LinuxHotKeySpec.Modifier)] = [
                            (ctrl, .ctrl), (alt, .alt), (shift, .shift), (superKey, .super),
                        ]
                        let spec = LinuxHotKeySpec(key: key, modifiers: flags.filter(\.0).map(\.1))
                        window.core.updateSettings { $0.linuxHotKey = spec }
                    }
                    window.app.hotkeys.setPaused(false)
                    window.refresh()
                }
            }, Unmanaged.passUnretained(self).toOpaque())
    }

    private func endCapture() {
        ui_cancel_capture(window)
        isCapturing = false
        app.hotkeys.setPaused(false)
        refresh()
    }

    // MARK: Cleanup & Tone

    private func buildCleanup() {
        let page = ui_page(window, "Cleanup", "edit-clear-all-symbolic")
        let cleanup = ui_group(page, "Transcript Cleanup", nil)!
        let mode = choice(cleanup, "Cleanup Mode", CleanupMode.allCases, \.displayName, \.cleanupMode)
        update { [unowned self] in
            let missing = self.settings.cleanupMode == .smart && self.settings.activeLlmModel() == nil
            ui_row_set(
                mode, "Cleanup Mode",
                missing ? "Import a local GGUF model in the Models tab to use Smart cleanup and Select-to-Rewrite." : nil)
        }
        _ = choice(cleanup, "Default Tone", StyleTone.allCases, \.displayName, \.defaultTone)
        _ = choice(cleanup, "Capitalization", CapitalizationMode.allCases, \.displayName, \.capitalizationMode)
        _ = toggle(cleanup, "Remove filler words (um, uh, like…)", nil, \.removeFillers)
        _ = toggle(cleanup, "Smart & spoken punctuation", nil, \.smartPunctuation)

        let rules = ui_group(page, "Per-App Tone Rules", nil)!
        list("rules", rules, key: { [unowned self] in "\(self.settings.appStyles.map { [$0.packageName, $0.label] })" }) { [unowned self] in
            for rule in self.settings.appStyles {
                let id = rule.packageName
                let row = self.choiceRow(rules, rule.label, id) { [unowned self] index in
                    self.change { s in
                        guard let at = s.appStyles.firstIndex(where: { $0.packageName == id }) else { return }
                        s.appStyles[at].tone = StyleTone.allCases[index]
                    }
                }
                self.ruleRows[id] = row
                self.button(row, "icon:user-trash-symbolic", tooltip: "Remove") { [unowned self] in
                    self.core.updateSettings { $0.appStyles.removeAll { $0.packageName == id } }
                }
            }
        }
        update { [unowned self] in
            for rule in self.settings.appStyles {
                guard let row = self.ruleRows[rule.packageName] else { continue }
                self.setChoice(row, StyleTone.allCases.map(\.displayName), StyleTone.allCases.firstIndex(of: rule.tone) ?? 0)
            }
        }

        let add = ui_group(page, "Add a Rule", nil)!
        var id: OpaquePointer!, name: OpaquePointer!, tone: OpaquePointer!
        let submit: @MainActor () -> Void = { [unowned self] in
            let appID = self.text(id)
            guard !appID.isEmpty else { return }
            let label = self.text(name)
            let rule = AppStyleRule(
                packageName: appID, label: label.isEmpty ? appID : label, tone: StyleTone.allCases[Int(ui_choice_get(tone))])
            ui_entry_set(id, "")
            ui_entry_set(name, "")
            self.core.updateSettings { s in
                s.appStyles.removeAll { $0.packageName == appID }
                s.appStyles.append(rule)
            }
        }
        id = entry(add, "App ID (e.g. org.gnome.TextEditor)", submit)
        name = entry(add, "Name", submit)
        tone = choiceRow(add, "Tone") { _ in }
        setChoice(tone, StyleTone.allCases.map(\.displayName), StyleTone.allCases.firstIndex(of: .casual) ?? 0)
        let row = ui_row(add, "", nil)!
        button(row, "Pick Application…") { [unowned self] in
            self.chooseApp { picked in
                ui_entry_set(id, picked.id)
                ui_entry_set(name, picked.name)
            }
        }
        button(row, "Add", style: "suggested-action", submit)
    }

    private var ruleRows: [String: OpaquePointer] = [:]

    private func chooseApp(_ chosen: @escaping @MainActor ((name: String, id: String)) -> Void) {
        let apps = app.openApps
        let names = apps.map { strdup($0.name) }, ids = apps.map { strdup($0.id) }
        defer { (names + ids).forEach { free($0) } }
        let list = zip(names, ids).map { ui_app(name: $0, id: $1) }
        ui_choose_app(
            window, list, Int32(list.count),
            { context, name, id in
                let picked = (name: String(cString: name!), id: String(cString: id!))
                onMain(context, Closure<(name: String, id: String)>.self) { $0.run(picked) }
            }, Closure<(name: String, id: String)>.retained(chosen), releaseClosure)
    }

    // MARK: Dictionary

    private func buildDictionary() {
        let page = ui_page(window, "Dictionary", "accessories-dictionary-symbolic")

        let words = ui_group(page, "Personal Dictionary", nil)!
        list("words", words, key: { [unowned self] in "\(self.settings.dictionary)" }) { [unowned self] in
            for (index, item) in self.settings.dictionary.enumerated() {
                let row = ui_row(words, item.replacement, "Spoken: \(item.spoken)")!
                self.button(row, "icon:user-trash-symbolic", tooltip: "Remove") { [unowned self] in
                    guard self.settings.dictionary.indices.contains(index), self.settings.dictionary[index] == item else { return }
                    self.core.updateSettings { $0.dictionary.remove(at: index) }
                }
            }
        }
        pairEditor(page, "Add a Word", "Spoken phrase", "Replacement") { [unowned self] spoken, replacement in
            self.core.updateSettings { $0.dictionary.append(DictionaryEntry(spoken, replacement)) }
        }

        let snippets = ui_group(page, "Voice Snippets", nil)!
        list("snippets", snippets, key: { [unowned self] in "\(self.settings.snippets)" }) { [unowned self] in
            if self.settings.snippets.isEmpty {
                _ = ui_row(snippets, "No snippets yet", "Say a trigger to insert a longer text, such as your address.")
            }
            for (index, item) in self.settings.snippets.enumerated() {
                let row = ui_row(snippets, item.trigger, String(item.expansion.prefix(120)))!
                self.button(row, "icon:user-trash-symbolic", tooltip: "Remove") { [unowned self] in
                    guard self.settings.snippets.indices.contains(index), self.settings.snippets[index] == item else { return }
                    self.core.updateSettings { $0.snippets.remove(at: index) }
                }
            }
        }
        pairEditor(page, "Add a Snippet", "Trigger (e.g. my email)", "Expansion text") { [unowned self] trigger, expansion in
            self.core.updateSettings { $0.snippets.append(VoiceSnippet(trigger, expansion)) }
        }

        let backup = ui_group(page, "Local JSON Backup", nil)!
        let row = ui_row(backup, "Dictionary, snippets and app rules", nil)!
        button(row, "Export…") { [unowned self] in self.exportBackup() }
        button(row, "Import…") { [unowned self] in self.importBackup() }
        update { [unowned self] in
            ui_row_set(
                row, "Dictionary, snippets and app rules",
                self.backupMessage ?? "Works with Sotto on macOS and Android.")
        }
    }

    private func pairEditor(
        _ page: OpaquePointer?, _ title: String, _ first: String, _ second: String,
        _ add: @escaping @MainActor (String, String) -> Void
    ) {
        let group = ui_group(page, title, nil)!
        var a: OpaquePointer!, b: OpaquePointer!
        let submit: @MainActor () -> Void = { [unowned self] in
            let (left, right) = (self.text(a), self.text(b))
            guard !left.isEmpty, !right.isEmpty else { return }
            ui_entry_set(a, "")
            ui_entry_set(b, "")
            add(left, right)
        }
        a = entry(group, first, submit)
        b = entry(group, second, submit)
        button(b, "Add", style: "suggested-action", submit)
    }

    private func exportBackup() {
        chooseFile("Export Backup", UI_SAVE_FILE, name: "sotto-vocabulary-backup.json") { [unowned self] url in
            let backup = VocabularyBackup(
                version: 1, dictionary: self.settings.dictionary, snippets: self.settings.snippets,
                appStyles: self.settings.appStyles)
            do {
                try Data(VocabularyBackupCodec.encode(backup).utf8).write(to: url, options: .atomic)
                self.backupMessage = "Exported \(self.summary(backup))."
            } catch {
                self.backupMessage = "Export failed: \(error.localizedDescription)"
            }
            self.refresh()
        }
    }

    private func importBackup() {
        chooseFile("Import Backup", extensions: "json") { [unowned self] url in
            do {
                let backup = try self.core.importBackup(String(contentsOf: url, encoding: .utf8))
                self.backupMessage = "Imported \(self.summary(backup))."
            } catch {
                self.backupMessage = "Import failed: \(error.localizedDescription)"
            }
            self.refresh()
        }
    }

    private func summary(_ backup: VocabularyBackup) -> String {
        "\(backup.dictionary.count) terms, \(backup.snippets.count) snippets, \(backup.appStyles.count) app rules"
    }

    // MARK: Models

    private func buildModels() {
        let page = ui_page(window, "Models", "drive-harddisk-symbolic")

        let progress = ui_group(page, "", nil)!
        list("progress", progress, key: { [unowned self] in "\(self.core.isImportingModel) \(self.core.modelStatusMessage ?? "")" }) { [unowned self] in
            ui_set_visible(progress, self.core.modelStatusMessage != nil)
            guard let message = self.core.modelStatusMessage else { return }
            if self.core.isImportingModel {
                _ = ui_spinner_row(progress, message)
            } else {
                _ = ui_row(progress, message, nil)
                // The import may have been started from further down the page.
                if self.wasImporting { self.toast(message) }
            }
            self.wasImporting = self.core.isImportingModel
        }

        let busy: () -> Bool = { [unowned self] in self.core.isImportingModel }
        let speech = ui_group(page, "Installed Speech Models", nil)!
        list("speech", speech, key: { [unowned self] in "\(self.settings.installedAsrModels) \(self.settings.activeAsrModelId) \(busy())" }) { [unowned self] in
            for model in self.settings.installedAsrModels {
                let row = ui_row(speech, model.displayName, self.size(model.sizeBytes))!
                if model.isBundled { ui_row_badge(row, "Bundled", "success") }
                else if model.verifiedSha256 { ui_row_badge(row, "SHA-256 Verified", "success") }
                if self.settings.activeAsrModelId == model.id { ui_row_badge(row, "Active", "accent") }
                else { self.button(row, "Use") { [unowned self] in self.core.selectAsrModel(id: model.id) } }
                if !model.isBundled {
                    self.button(row, "icon:user-trash-symbolic", tooltip: "Delete") { [unowned self] in self.core.deleteAsrModel(model) }
                }
            }
            let row = ui_row(speech, "Import Custom Speech Model", ".tar.bz2 archive or folder")!
            let archive = self.button(row, "Archive…") { [unowned self] in
                self.chooseFile("Import Speech Model") { self.core.importAsrModel(from: $0, expectedSpec: nil) }
            }
            let folder = self.button(row, "Folder…") { [unowned self] in
                self.chooseFile("Import Speech Model", UI_OPEN_FOLDER) { self.core.importAsrModel(from: $0, expectedSpec: nil) }
            }
            ui_set_sensitive(archive, !busy())
            ui_set_sensitive(folder, !busy())
        }
        catalog(page, "Official Speech Upgrades", OfficialModelCatalog.asrUpgrades, \.installedAsrIds) { [unowned self] url, spec in
            self.core.importAsrModel(from: url, expectedSpec: spec)
        }

        let llm = ui_group(page, "Smart Cleanup & Select-to-Rewrite", nil)!
        list("llm", llm, key: { [unowned self] in "\(self.settings.installedLlmModels) \(self.settings.activeLlmModelId ?? "") \(busy())" }) { [unowned self] in
            let available = LlamaBridge.shared.isAvailable
            let status = ui_row(llm, available ? "Local llama.cpp runtime ready" : "This build has no llama.cpp runtime", nil)!
            ui_row_icon(status, available ? "object-select-symbolic" : "dialog-warning-symbolic", available ? "success" : "warning")
            for model in self.settings.installedLlmModels {
                let row = ui_row(llm, model.displayName, self.size(model.sizeBytes))!
                if model.verifiedSha256 { ui_row_badge(row, "SHA-256 Verified", "success") }
                if self.settings.activeLlmModelId == model.id { ui_row_badge(row, "Active", "accent") }
                else {
                    self.button(row, "Use") { [unowned self] in
                        self.core.updateSettings {
                            $0.activeLlmModelId = model.id
                            $0.cleanupMode = .smart
                        }
                    }
                }
                self.button(row, "icon:user-trash-symbolic", tooltip: "Delete") { [unowned self] in self.core.deleteLlmModel(model) }
            }
            let row = ui_row(llm, "Import Custom GGUF Model", nil)!
            let choose = self.button(row, "Choose…") { [unowned self] in
                self.chooseFile("Import Local LLM", extensions: "gguf") { self.core.importLlmModel(from: $0, expectedSpec: nil) }
            }
            ui_set_sensitive(choose, !busy())
        }
        catalog(page, "Official Local LLMs", OfficialModelCatalog.llmUpgrades, \.installedLlmIds) { [unowned self] url, spec in
            self.core.importLlmModel(from: url, expectedSpec: spec)
        }
    }

    private func catalog(
        _ page: OpaquePointer?, _ title: String, _ specs: [OfficialModelSpec], _ installed: KeyPath<SottoSettings, Set<String>>,
        _ load: @escaping @MainActor (URL, OfficialModelSpec) -> Void
    ) {
        let group = ui_group(page, title, "Your browser downloads the file. Sotto checks its SHA-256 before using it.")!
        list(title, group, key: { [unowned self] in "\(self.settings[keyPath: installed].sorted()) \(self.core.isImportingModel)" }) { [unowned self] in
            for spec in specs {
                let row = ui_tall_row(group, spec.displayName, "\(spec.sizeLabel) · \(spec.publisher)\n\(spec.summary)")!
                ui_row_badge(row, spec.badge, "accent")
                if self.settings[keyPath: installed].contains(spec.id) {
                    ui_row_badge(row, "Installed", "success")
                    continue
                }
                self.button(row, "Download") { sotto_open_link(spec.downloadUrl) }
                let choose = self.button(row, "Import & Use") { [unowned self] in
                    self.chooseFile("Import \(spec.displayName)") { load($0, spec) }
                }
                ui_set_sensitive(choose, !self.core.isImportingModel)
            }
        }
    }

    // MARK: Audio & Privacy

    private func buildAudio() {
        let page = ui_page(window, "Audio", "audio-input-microphone-symbolic")

        let input = ui_group(page, "Microphone Input", nil)!
        var ids: [String?] = [nil]
        let device = choiceRow(input, "Input Device") { [unowned self] index in
            let id = ids[index]
            self.change { $0.preferredInputDeviceUID = id }
        }
        update { [unowned self] in
            let microphones = self.app.recorder.microphones
            let chosen = self.settings.preferredInputDeviceUID
            ids = [nil] + microphones.map(\.id)
            var labels = ["System Default"] + microphones.map(\.name)
            if let chosen, !ids.contains(chosen) {
                ids.append(chosen)
                labels.append("Not connected (using the default)")
            }
            self.setChoice(device, labels, ids.firstIndex(of: chosen) ?? 0)
        }

        let files = ui_group(page, "Offline Audio File Transcription", nil)!
        list("files", files, key: { [unowned self] in "\(String(describing: self.core.fileTranscript))" }) { [unowned self] in
            let row = ui_row(files, "Transcribe a recording", "Audio and video files, completely on this computer.")!
            self.button(row, "Choose File…") { [unowned self] in self.app.chooseAudioFile() }
            guard let result = self.core.fileTranscript else { return }
            let header = ui_row(files, result.fileName, nil)!
            self.button(header, "Copy") { [unowned self] in
                self.app.copy(result.text)
                self.toast("Copied")
            }
            _ = ui_text_block(files, result.text)
        }

        let privacy = ui_group(page, "Zero-Network Privacy", nil)!
        for (icon, line) in [
            ("network-offline-symbolic", "No network code or telemetry. Sotto never connects to the internet."),
            ("media-record-symbolic", "Audio stays in memory only and is discarded right after transcription."),
            ("changes-prevent-symbolic", "No dictation history is stored."),
            ("edit-paste-symbolic", "When Sotto has to paste, it asks clipboard managers to skip the text and puts your clipboard back."),
        ] {
            ui_row_icon(ui_row(privacy, line, nil), icon, nil)
        }
    }
}

extension SottoSettings {
    fileprivate var installedAsrIds: Set<String> { Set(installedAsrModels.compactMap(\.catalogId)) }
    fileprivate var installedLlmIds: Set<String> { Set(installedLlmModels.compactMap(\.catalogId)) }
}
