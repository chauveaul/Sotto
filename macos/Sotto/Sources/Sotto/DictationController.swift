import AVFoundation
import AppKit
import Combine
import SottoCore
import SottoEngine
import SwiftUI
import UniformTypeIdentifiers

/// Coordinates Sotto on macOS: the edge panel, menu bar icon, settings window,
/// hotkeys and permissions, around the dictation flow shared with Linux (`AppCore`).
@MainActor
final class DictationController: ObservableObject {
    @Published private(set) var hovered = false
    @Published private(set) var geometry = DockGeometry.current()
    @Published private(set) var micGranted = Permissions.microphone == .authorized
    @Published private(set) var axTrusted = Permissions.accessibilityTrusted
    @Published private(set) var hotKeyConflict = false

    // Shared state. `objectWillChange` is sent by the hooks installed in `init`.
    var state: DictationState { core.session.state }
    var levels: [Float] { core.session.levels }
    var isMicSilent: Bool { core.session.isMicSilent }
    var isRewriteMode: Bool { core.session.isRewriteMode }
    var canUndo: Bool { core.session.canUndo }
    var isEngineReady: Bool { core.isEngineReady }
    var engineError: String? { core.engineError }
    var isImportingModel: Bool { core.isImportingModel }
    var modelStatusMessage: String? { core.modelStatusMessage }
    var fileTranscriptResult: AppCore.FileTranscript? { core.fileTranscript }
    var settings: SottoSettings { core.settings }

    private var core: AppCore!
    private let panel = NotchPanel()
    private var hotKey: GlobalHotKey?
    private var escapeHotKey: EscapeCancelHotKey?
    private var menuBar: MenuBarController?
    private var settingsWindow: SettingsWindowController?
    private var monitors: [Any] = []
    private var collapseWork: DispatchWorkItem?
    private var permissionTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    init() {
        core = AppCore(audio: AudioRecorder(), preview: LivePreviewController(), platform: self)
        core.onWillChange = { [weak self] in self?.objectWillChange.send() }
        core.onSettingsChanged = { [weak self] old, new in self?.settingsChanged(from: old, to: new) }
        core.session.applyChange = { [weak self] animated, change in
            if animated {
                withAnimation(Motion.standard) {
                    self?.objectWillChange.send()
                    change()
                }
            } else {
                self?.objectWillChange.send()
                change()
            }
        }
        core.session.onStateChanged = { [weak self] in self?.stateChanged() }
        core.session.onWillRecord = { [weak self] in
            guard let self else { return }
            if self.settings.displayPlacement != .rightEdge { self.layoutPanel() }
            self.collapseWork?.cancel()
            self.collapseWork = nil
            self.hovered = false
        }
        LoginItem.syncFromSystem(core)
    }

    // MARK: Layout

    /// True when the notch silhouette should be visible at all.
    var isPanelVisible: Bool {
        if settings.displayPlacement != .menuBarOnly { return true }
        if case .idle = state { return false }
        return true
    }

    /// True when the shape is expanded below the notch (menu, waveform, or status).
    var isOpen: Bool {
        if case .idle = state { return hovered }
        return true
    }

    var silhouetteSize: CGSize {
        switch state {
        case .idle where !hovered:
            return CGSize(width: 20, height: 58)
        case .idle:
            return CGSize(width: 56, height: 96)
        case .recording:
            return CGSize(width: 34, height: isMicSilent ? 174 : 152)
        case .transcribing:
            return CGSize(width: 28, height: 74)
        case .done:
            return CGSize(width: canUndo ? 158 : 114, height: 36)
        case .failed:
            return CGSize(width: 224, height: 48)
        }
    }

    var layoutKey: String { "\(silhouetteSize.width)x\(silhouetteSize.height)x\(isPanelVisible)x\(isOpen)" }

    var shortModelLabel: String {
        let name = settings.activeAsrModel().displayName
        if name.localizedCaseInsensitiveContains("Parakeet") && name.localizedCaseInsensitiveContains("v3") {
            return "Parakeet v3"
        }
        if name.localizedCaseInsensitiveContains("Parakeet") && name.localizedCaseInsensitiveContains("v2") {
            return "Parakeet v2"
        }
        if name.localizedCaseInsensitiveContains("Base") {
            return "Moonshine Base"
        }
        if name.localizedCaseInsensitiveContains("Tiny") {
            return "Moonshine Tiny"
        }
        return String(name.prefix(16))
    }

    /// Average energy in [0, 1] used to breathe the concentric mic halo rings.
    var audioEnergy: CGFloat {
        guard !levels.isEmpty else { return 0 }
        let avg = levels.reduce(0, +) / Float(levels.count)
        return CGFloat(min(max(avg, 0), 1))
    }

    var dotColor: Color {
        switch state {
        case .recording: return Palette.amber
        case .transcribing: return Palette.amberBright
        case .failed: return .orange
        default: return isEngineReady ? Palette.emerald : Color.gray
        }
    }

    var needsStatusRow: Bool { !micGranted || !axTrusted || engineError != nil || hotKeyConflict }

    // MARK: Lifecycle

    func start() {
        let root = NotchRootView(model: self)
        let hosting = PassThroughHostingView(rootView: root)
        hosting.activeRect = { [weak self] in
            MainActor.assumeIsolated { self?.activeSwiftUIRect() ?? .zero }
        }
        panel.contentView = hosting
        layoutPanel()
        updatePanelVisibility()

        menuBar = MenuBarController(controller: self)
        syncMenuBar()

        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            Task { @MainActor in self?.mouseMoved() }
        }) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            Task { @MainActor in self?.mouseMoved() }
            return e
        }) {
            monitors.append(l)
        }

        hotKey = GlobalHotKey(
            spec: settings.hotKey,
            onKeyDown: { [weak self] in self?.core.session.hotKeyDown() },
            onKeyUp: { [weak self] in self?.core.session.hotKeyUp() }
        )
        hotKeyConflict = !(hotKey?.isRegistered ?? false)

        escapeHotKey = EscapeCancelHotKey { [weak self] in
            self?.cancel()
        }

        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.layoutPanel() }
            })
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshPermissions() }
            })

        startPermissionPollingIfNeeded()
        core.loadEngine()
    }

    func shutdown() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        core.shutdown()
        escapeHotKey?.deactivate()
        hotKey?.stop()
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
    }

    func updateSettings(_ mutate: (inout SottoSettings) -> Void) {
        core.updateSettings(mutate)
    }

    func importBackup(_ json: String) throws -> VocabularyBackup { try core.importBackup(json) }

    private func settingsChanged(from old: SottoSettings, to new: SottoSettings) {
        if old.launchAtLogin != new.launchAtLogin { LoginItem.apply(new.launchAtLogin) }
        if let hotKey, hotKey.currentSpec != new.hotKey {
            hotKeyConflict = !hotKey.register(spec: new.hotKey)
        }
        layoutPanel()
        updatePanelVisibility()
        syncMenuBar()
    }

    func openSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(controller: self)
        }
        refreshPermissions()
        settingsWindow?.show()
    }

    // MARK: Models

    func selectAsrModel(id: String) { core.selectAsrModel(id: id) }
    func deleteAsrModel(_ model: InstalledAsrModel) { core.deleteAsrModel(model) }
    func deleteLlmModel(_ model: InstalledLlmModel) { core.deleteLlmModel(model) }

    func cycleTone() {
        let all = StyleTone.allCases
        guard let idx = all.firstIndex(of: settings.defaultTone) else { return }
        let next = all[(idx + 1) % all.count]
        updateSettings { $0.defaultTone = next }
    }

    func cycleOrConfigureModel() {
        let installed = settings.installedAsrModels
        guard installed.count > 1 else {
            openSettings()
            return
        }
        let idx = installed.firstIndex { $0.id == settings.activeAsrModelId } ?? 0
        let next = installed[(idx + 1) % installed.count]
        selectAsrModel(id: next.id)
    }

    // MARK: Dictation

    func toggle() { core.session.toggle() }
    func finish() { core.session.finish() }
    func cancel() { core.session.cancel() }
    func undoLast() { core.session.undoLast() }

    // MARK: Offline Audio File Transcription

    func openAudioFilePicker() {
        let panel = NSOpenPanel()
        panel.title = "Transcribe Audio File Offline"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio, .mpeg4Movie, .movie]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        transcribeAudioFile(url: url)
    }

    func transcribeAudioFile(url: URL) {
        core.transcribeAudioFile(url: url, decode: { try await AudioFileTranscriber.decodeTo16kMono($0) }) { text in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
        }
    }

    // MARK: Model Import

    func importAsrModel(expectedSpec: OfficialModelSpec?) {
        let panel = NSOpenPanel()
        panel.title = expectedSpec.map { "Import \($0.displayName)" } ?? "Import Speech Model (.tar.bz2)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = (expectedSpec == nil)
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        core.importAsrModel(from: url, expectedSpec: expectedSpec)
    }

    func importLlmModel(expectedSpec: OfficialModelSpec?) {
        let panel = NSOpenPanel()
        panel.title = expectedSpec.map { "Import \($0.displayName)" } ?? "Import Local LLM (.gguf)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        core.importLlmModel(from: url, expectedSpec: expectedSpec)
    }

    // MARK: State Helpers

    private func stateChanged() {
        updatePanelVisibility()
        updateMouseHandling()
        syncMenuBar()
    }

    private func syncMenuBar() {
        let visible = settings.showMenuBarIcon || settings.displayPlacement == .menuBarOnly
        menuBar?.update(visible: visible, state: state)
    }

    private func updatePanelVisibility() {
        if isPanelVisible {
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    // MARK: Permissions

    func requestMicrophone() {
        if Permissions.microphone == .notDetermined {
            Permissions.requestMicrophone { [weak self] _ in self?.refreshPermissions() }
        } else {
            Permissions.openMicrophoneSettings()
        }
        startPermissionPollingIfNeeded()
    }

    func requestAccessibility() {
        Permissions.promptAccessibility()
        startPermissionPollingIfNeeded()
    }

    func refreshPermissions() {
        let mic = Permissions.microphone == .authorized
        let ax = Permissions.accessibilityTrusted
        if mic != micGranted { micGranted = mic }
        if ax != axTrusted { axTrusted = ax }
        if mic && ax {
            permissionTimer?.invalidate()
            permissionTimer = nil
        }
    }

    private func startPermissionPollingIfNeeded() {
        guard (!micGranted || !axTrusted), permissionTimer == nil else { return }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshPermissions() }
        }
    }

    // MARK: Hover & Hit Testing

    private func layoutPanel() {
        geometry = DockGeometry.current(placement: settings.displayPlacement)
        let size = NotchPanel.size
        panel.setFrame(
            CGRect(
                x: geometry.anchorRightX - size.width,
                y: geometry.anchorY - size.height / 2,
                width: size.width,
                height: size.height),
            display: true)
    }

    /// Visible right-edge shape in SwiftUI top-left coordinates.
    private func activeSwiftUIRect() -> CGRect {
        let s = silhouetteSize
        return CGRect(
            x: NotchPanel.size.width - s.width,
            y: (NotchPanel.size.height - s.height) / 2,
            width: s.width,
            height: s.height
        )
    }

    /// Visible right-edge shape in macOS screen coordinates, with hover slack.
    private func shapeScreenRect(slack: CGFloat) -> CGRect {
        let s = silhouetteSize
        return CGRect(
            x: geometry.anchorRightX - s.width - slack,
            y: geometry.anchorY - s.height / 2 - slack,
            width: s.width + slack + 4,
            height: s.height + 2 * slack)
    }

    private func mouseMoved() {
        guard settings.displayPlacement != .menuBarOnly else { return }
        guard case .idle = state else { return }
        if settings.displayPlacement == .activeScreen {
            let next = DockGeometry.current(placement: .activeScreen)
            if next != geometry { layoutPanel() }
        }
        let p = NSEvent.mouseLocation
        if hovered {
            if shapeScreenRect(slack: 14).contains(p) {
                collapseWork?.cancel()
                collapseWork = nil
            } else if collapseWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.collapseWork = nil
                        if !self.shapeScreenRect(slack: 14).contains(NSEvent.mouseLocation) {
                            self.setHovered(false)
                        }
                    }
                }
                collapseWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            }
        } else if shapeScreenRect(slack: 6).contains(p) {
            refreshPermissions()
            setHovered(true)
        }
    }

    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        withAnimation(Motion.standard) { hovered = value }
        updateMouseHandling()
    }

    private func updateMouseHandling() {
        switch state {
        case .idle: panel.ignoresMouseEvents = !hovered
        case .recording: panel.ignoresMouseEvents = false
        // The Undo button needs clicks.
        case .done where canUndo: panel.ignoresMouseEvents = false
        default: panel.ignoresMouseEvents = true
        }
        if !panel.ignoresMouseEvents && isPanelVisible { panel.orderFrontRegardless() }
    }
}

// MARK: - Platform services for the shared dictation flow

extension DictationController: DictationPlatform {
    var copiedOnlyMessage: String { "Copied. Allow pasting to insert automatically" }
    var undoUnavailableMessage: String { "Allow pasting to undo" }

    func microphoneReadiness() -> MicrophoneReadiness {
        refreshPermissions()
        switch Permissions.microphone {
        case .authorized:
            return .ready
        case .notDetermined:
            Permissions.requestMicrophone { [weak self] granted in
                guard let self else { return }
                self.refreshPermissions()
                if granted {
                    self.core.session.begin()
                } else {
                    self.core.session.fail("Microphone access is off")
                }
            }
            return .pending
        default:
            Permissions.openMicrophoneSettings()
            return .blocked("Turn on Sotto in Privacy & Security > Microphone")
        }
    }

    func captureContext() -> FocusedTextSnapshot { AccessibilityContext.capture() }

    func insert(_ text: String) -> InsertOutcome { TextInserter.insert(text) }

    func undoLastInsert() -> Bool { TextInserter.undoLastInsert() }

    func play(_ cue: SoundCue) { SoundFeedback.play(cue, enabled: settings.soundFeedback) }

    func setCancelKeyActive(_ active: Bool) {
        if active { escapeHotKey?.activate() } else { escapeHotKey?.deactivate() }
    }
}
