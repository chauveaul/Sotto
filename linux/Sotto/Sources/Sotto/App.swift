import CSottoAudio
import CSottoDesktop
import CSottoUI
import CSottoWayland
import Foundation
import SottoCore
import SottoEngine

/// Coordinates Sotto on Linux: the pill, tray, Settings window and hotkeys,
/// around the dictation flow shared with macOS (`AppCore`).
@MainActor
final class App: PillModel {
    private(set) var core: AppCore!
    private(set) var hotkeys: Hotkeys!
    let recorder = Recorder()
    let compositor = Compositor()

    private var wayland: OpaquePointer?
    private var waylandWatch: UInt32 = 0
    private var textField: TextField!
    private var pill: Pill!
    private var tray: Tray!
    private var settingsWindow: SettingsWindow?
    private var cues: [SoundCue: [Float]] = [:]
    private var isLaunched = false

    // MARK: Lifecycle

    func start() {
        // GTK runs the main loop; Swift's main queue has to run inside it.
        sotto_attach_main_queue()
        connectWayland()
        sotto_a11y_start()
        textField = TextField(wayland: wayland, compositor: compositor)
        for cue in SoundCue.allCases { cues[cue] = Sounds.samples(for: cue) }

        core = AppCore(audio: recorder, preview: Preview(wayland: wayland), platform: self)
        core.onWillChange = { [weak self] in
            // The change itself follows right after this call.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh(animated: true) } }
        }
        core.onSettingsChanged = { [weak self] old, new in self?.settingsChanged(from: old, to: new) }
        core.session.applyChange = { [weak self] animated, change in
            change()
            self?.pill?.refresh(animated: animated)
        }
        core.session.onStateChanged = { [weak self] in self?.stateChanged() }
        core.session.onWillRecord = { [weak self] in
            guard let self else { return }
            self.pill.willRecord()
            if self.core.settings.displayPlacement != .rightEdge { self.pill.show(onFocusedOutput: true) }
        }

        pill = Pill(model: self)
        tray = Tray(app: self)
        hotkeys = Hotkeys(wayland: wayland, compositor: compositor, spec: core.settings.linuxHotKey)
        hotkeys.onPress = { [weak self] in self?.core.session.hotKeyDown() }
        hotkeys.onRelease = { [weak self] in self?.core.session.hotKeyUp() }
        hotkeys.onEscape = { [weak self] in self?.core.session.cancel() }
        hotkeys.onProblemChanged = { [weak self] in self?.refresh(animated: true) }
        recorder.onDevicesChanged = { [weak self] in
            MainActor.assumeIsolated { self?.refresh(animated: true) }
        }
        compositor.onFocusedOutputChanged = { [weak self] in
            guard let self, self.core.settings.displayPlacement == .activeScreen else { return }
            self.placePill()
        }
        ui_watch_monitors(
            { context in
                onMain(context, App.self) {
                    $0.compositor.monitorsChanged()
                    $0.placePill()
                }
            }, Unmanaged.passUnretained(self).toOpaque())
        compositor.startEvents()
        hotkeys.start()

        // systemd stops services with SIGTERM; the microphone must be let go first.
        let context = Unmanaged.passUnretained(self).toOpaque()
        for signal in [SIGTERM, SIGINT, SIGHUP] { ui_on_signal(signal, { _ in ui_quit() }, context) }

        updatePillVisibility()
        syncTray()
        LoginItem.syncFromSystem(core)
        core.loadEngine()
    }

    func shutdown() {
        core.shutdown()
        hotkeys.stop()
        compositor.stop()
        tray.update(visible: false, state: .idle)
        recorder.shutdown()
        ui_unwatch(waylandWatch)
        if let wayland { sotto_wl_close(wayland) }
        wayland = nil
    }

    private func connectWayland() {
        var events = sotto_wl_events()
        events.context = Unmanaged.passUnretained(self).toOpaque()
        events.text_field_changed = { _ in }
        events.hotkey = { context, id, pressed in onMain(context, App.self) { $0.hotkeys.hotkeyEvent(id, pressed) } }
        events.hotkey_status = { context, _, status, message in
            let message = message.string
            onMain(context, App.self) { $0.hotkeys.hotkeyStatus(status, message) }
        }
        events.disconnected = { _ in
            // The desktop session is gone.
            MainActor.assumeIsolated { ui_quit() }
        }
        wayland = sotto_wl_connect(&events)
        guard let wayland else {
            Log("app").error("no Wayland compositor found")
            return
        }
        waylandWatch = ui_watch_fd(
            sotto_wl_fd(wayland),
            { context in onMain(context, App.self) { if let w = $0.wayland { sotto_wl_process(w) } } },
            events.context)
    }

    // MARK: Commands

    /// Returns text to print where the command was typed.
    func perform(_ command: Command) -> String? {
        let isFirst = !isLaunched
        isLaunched = true
        switch command {
        case .launch(let background): if !isFirst, !background { openSettings() }
        case .toggle: core.session.toggle()
        case .start: core.session.begin()
        case .stop: core.session.finish()
        case .cancel: core.session.cancel()
        case .undo: core.session.undoLast()
        case .settings: openSettings()
        case .transcribe(let url): transcribeWhenReady(url)
        case .status: return status
        case .quit: ui_quit()
        case .version: break
        }
        return nil
    }

    private var status: String {
        func yes(_ value: Bool) -> String { value ? "yes" : "no" }
        let shortcut: String
        switch hotkeys.problem {
        case nil where core.settings.linuxHotKey == .off: shortcut = "off"
        case nil: shortcut = "\(hotKeyLabel), through \(hotkeys.description)"
        case .taken: shortcut = "\(hotKeyLabel) is used by something else"
        case .refused(let message): shortcut = "\(hotKeyLabel) refused: \(message)"
        case .unsupported: shortcut = "not supported by this compositor"
        }
        let activity: String
        switch core.session.state {
        case .idle, .done: activity = "idle"
        case .recording: activity = "recording"
        case .transcribing: activity = "transcribing"
        case .failed(let message): activity = message
        }
        return """
            State:           \(activity)
            Compositor:      \(compositor.name)
            Shortcut:        \(shortcut)
            Text insertion:  \(insertionSupport)
            Tray:            \(yes(Tray.isAvailable))
            Microphones:     \(recorder.microphones.map(\.name).joined(separator: ", "))
            Speech model:    \(engineError ?? (isEngineReady ? "ready" : "loading"))
            Local LLM:       \(yes(LlamaBridge.shared.isAvailable))

            """
    }

    /// A file given at launch waits for the speech model.
    private func transcribeWhenReady(_ url: URL, attempts: Int = 100) {
        guard !isEngineReady, engineError == nil, attempts > 0 else {
            transcribe(url)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            MainActor.assumeIsolated { self.transcribeWhenReady(url, attempts: attempts - 1) }
        }
    }

    // MARK: Pill

    var state: DictationState { core.session.state }
    var levels: [Float] { core.session.levels }
    var isMicSilent: Bool { core.session.isMicSilent }
    var isRewriteMode: Bool { core.session.isRewriteMode }
    var canUndo: Bool { core.session.canUndo }
    var isEngineReady: Bool { core.isEngineReady }
    var engineError: String? { core.engineError }
    var needsAttention: Bool { engineError != nil || hotkeys.problem != nil || recorder.microphones.isEmpty }
    var hotKeyLabel: String { core.settings.linuxHotKey.label }

    func toggle() { core.session.toggle() }
    func finish() { core.session.finish() }
    func undoLast() { core.session.undoLast() }

    func openSettings() {
        LoginItem.syncFromSystem(core)
        if settingsWindow == nil { settingsWindow = SettingsWindow(app: self) }
        settingsWindow?.show()
    }

    func transcribe(_ url: URL) {
        core.transcribeAudioFile(url: url, decode: { try await AudioFile.decode($0) }) { [weak self] text in
            self?.textField.copy(text)
        }
    }

    func copy(_ text: String) { textField.copy(text) }

    func chooseAudioFile() {
        ui_choose_file(
            nil, "Transcribe Audio File Offline", UI_OPEN_FILE, nil,
            AppCore.supportedAudioExtensions.sorted().joined(separator: " "),
            { context, path in
                let path = String(cString: path!)
                onMain(context, App.self) { $0.transcribe(URL(fileURLWithPath: path)) }
            }, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    enum InsertionSupport { case direct, paste, none }

    var insertionSupport: InsertionSupport {
        guard let wayland else { return .none }
        if sotto_wl_has_input_method(wayland) { return .direct }
        return sotto_wl_has_clipboard(wayland) && sotto_wl_has_virtual_keyboard(wayland) ? .paste : .none
    }

    /// The menu has to close first, so the app behind it is focused again.
    func toggleFromMenu() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            MainActor.assumeIsolated {
                self.compositor.restoreFocus()
                self.toggle()
            }
        }
    }

    /// App IDs of open windows, for the per-app tone rules.
    var openApps: [(name: String, id: String)] {
        final class List { var apps: [(name: String, id: String)] = [] }
        let list = List()
        if let wayland {
            sotto_wl_each_app(
                wayland,
                { context, title, id in
                    let list = Unmanaged<List>.fromOpaque(context!).takeUnretainedValue()
                    list.apps.append((String(cString: title!), String(cString: id!)))
                }, Unmanaged.passUnretained(list).toOpaque())
        }
        return list.apps.filter { $0.id != appID }
    }

    // MARK: State

    private func stateChanged() {
        updatePillVisibility()
        syncTray()
        if case .recording = state {} else { hotkeys.setEscape(false) }
        // Undo and insertion connect by themselves; without them nothing else lets go.
        switch state {
        case .recording, .transcribing: break
        case .idle, .done, .failed: textField.disconnect()
        }
        if pillIsMisplaced { placePill() }
        settingsWindow?.refresh()
    }

    private func refresh(animated: Bool) {
        pill?.refresh(animated: animated)
        settingsWindow?.refresh()
    }

    private func settingsChanged(from old: SottoSettings, to new: SottoSettings) {
        if old.launchAtLogin != new.launchAtLogin, LoginItem.isEnabled != new.launchAtLogin,
            let problem = LoginItem.apply(new.launchAtLogin)
        {
            settingsWindow?.toast(problem)
            DispatchQueue.main.async { MainActor.assumeIsolated { LoginItem.syncFromSystem(self.core) } }
        }
        hotkeys?.register(new.linuxHotKey)
        if old.displayPlacement != new.displayPlacement { pill.hide() }
        updatePillVisibility()
        syncTray()
        refresh(animated: true)
    }

    private var pillIsMisplaced = false

    /// Moves the pill to the right screen, once it isn't busy.
    private func placePill() {
        guard case .idle = state else {
            pillIsMisplaced = true
            return
        }
        pillIsMisplaced = false
        let placement = core.settings.displayPlacement
        if placement != .menuBarOnly { pill.show(onFocusedOutput: placement == .activeScreen) }
    }

    private func updatePillVisibility() {
        var visible = core.settings.displayPlacement != .menuBarOnly
        if !visible { if case .idle = state {} else { visible = true } }
        if visible {
            pill.showIfNeeded(onFocusedOutput: core.settings.displayPlacement != .rightEdge)
        } else {
            pill.hide()
        }
    }

    private func syncTray() {
        let settings = core.settings
        tray.update(visible: settings.showMenuBarIcon || settings.displayPlacement == .menuBarOnly, state: state)
    }

    func trayHostChanged() { settingsWindow?.refresh() }
}

// MARK: - Platform services for the shared dictation flow

extension App: DictationPlatform {
    var copiedOnlyMessage: String { "Copied. Paste it where you want it" }
    var undoUnavailableMessage: String { "Can't undo in this window" }

    /// Linux has no permission prompt; what's missing is reported when recording starts.
    func microphoneReadiness() -> MicrophoneReadiness { .ready }

    func captureContext() -> FocusedTextSnapshot { textField.capture() }

    func insert(_ text: String) -> InsertOutcome { textField.insert(text) }

    func undoLastInsert() -> Bool { textField.undo() }

    func play(_ cue: SoundCue) {
        if core.settings.soundFeedback, let samples = cues[cue] { recorder.play(samples) }
    }

    func setCancelKeyActive(_ active: Bool) { hotkeys.setEscape(active) }
}
