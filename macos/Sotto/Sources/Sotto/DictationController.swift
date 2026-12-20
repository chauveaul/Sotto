import AVFoundation
import AppKit
import Combine
import SottoCore
import SwiftUI

enum DictationState: Equatable {
    case idle
    case recording(started: Date)
    case transcribing
    case done(String)
    case failed(String)
}

/// Owns the notch panel and runs a dictation: hover the dot or press ⌃⌥D to
/// start, see the waveform, press stop (or the hotkey again) and the cleaned
/// text is pasted into the app you were using.
@MainActor
final class DictationController: ObservableObject {
    @Published private(set) var state: DictationState = .idle
    @Published private(set) var hovered = false
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: 16)
    @Published private(set) var geometry = NotchGeometry.current()
    @Published private(set) var micGranted = Permissions.microphone == .authorized
    @Published private(set) var axTrusted = Permissions.accessibilityTrusted
    @Published private(set) var engineError: String?

    private let panel = NotchPanel()
    private let recorder = AudioRecorder()
    private var engine: SpeechEngine?
    private var hotKey: GlobalHotKey?
    private var monitors: [Any] = []
    private var collapseWork: DispatchWorkItem?
    private var resetWork: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    // MARK: Layout

    /// True when the shape is open below the notch (menu, waveform or message).
    var isOpen: Bool {
        if case .idle = state { return hovered }
        return true
    }

    var silhouetteSize: CGSize {
        let g = geometry
        let base = g.notchWidth
        switch state {
        case .idle where !hovered:
            return g.hasPhysicalNotch
                ? CGSize(width: base + 2 * 26, height: g.notchHeight)
                : CGSize(width: 64, height: g.notchHeight)
        case .idle:
            return CGSize(width: max(base + 140, 340), height: g.notchHeight + (needsPermissionRow ? 74 : 50))
        case .recording, .transcribing:
            return CGSize(width: max(base + 120, 330), height: g.notchHeight + 50)
        case .done, .failed:
            return CGSize(width: max(base + 120, 330), height: g.notchHeight + 44)
        }
    }

    var topRadius: CGFloat { isOpen ? 12 : 6 }
    var bottomRadius: CGFloat { isOpen ? 20 : 9 }

    /// Changes whenever the shape should animate to a new size.
    var layoutKey: String { "\(silhouetteSize.width)x\(silhouetteSize.height)" }

    var dotColor: Color {
        switch state {
        case .recording: return Palette.recording
        case .transcribing: return .yellow
        case .failed: return .orange
        default: return engine == nil ? Color.gray : Palette.accent
        }
    }

    private var needsPermissionRow: Bool { !micGranted || !axTrusted || engineError != nil }

    // MARK: Lifecycle

    func start() {
        let root = NotchRootView(model: self)
        let hosting = PassThroughHostingView(rootView: root)
        hosting.activeRect = { [weak self] in
            MainActor.assumeIsolated { self?.activeSwiftUIRect() ?? .zero }
        }
        panel.contentView = hosting
        layoutPanel()
        panel.orderFrontRegardless()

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

        hotKey = GlobalHotKey(keyCode: GlobalHotKey.defaultKeyCode, modifiers: GlobalHotKey.defaultModifiers) {
            [weak self] in self?.toggle()
        }

        recorder.onLevels = { [weak self] levels in
            MainActor.assumeIsolated { self?.levels = levels }
        }

        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.layoutPanel() }
            })
        // Permissions change in System Settings while Sotto runs.
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshPermissions() }
            })

        loadEngine()
    }

    func shutdown() {
        if recorder.isRecording { _ = recorder.stop() }
        hotKey?.stop()
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
    }

    private func loadEngine() {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try SpeechEngine() }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch result {
                    case .success(let engine):
                        self.engine = engine
                        self.engineError = nil
                    case .failure(let error):
                        self.engineError = error.localizedDescription
                    }
                }
            }
        }
    }

    // MARK: Dictation

    func toggle() {
        switch state {
        case .idle, .done, .failed: begin()
        case .recording: finish()
        case .transcribing: break
        }
    }

    func begin() {
        refreshPermissions()
        switch Permissions.microphone {
        case .authorized:
            break
        case .notDetermined:
            Permissions.requestMicrophone { [weak self] granted in
                guard let self else { return }
                self.refreshPermissions()
                if granted { self.begin() } else { self.fail("Microphone access is off") }
            }
            return
        default:
            fail("Turn on Sotto in Privacy & Security > Microphone")
            Permissions.openMicrophoneSettings()
            return
        }
        guard engine != nil else {
            fail(engineError ?? "The speech model is still loading")
            return
        }
        do {
            try recorder.start()
        } catch {
            fail(error.localizedDescription)
            return
        }
        resetWork?.cancel()
        collapseWork?.cancel()
        collapseWork = nil
        hovered = false
        setState(.recording(started: Date()))
    }

    func finish() {
        guard case .recording = state, let engine else { return }
        let samples = recorder.stop()
        levels = Array(repeating: 0, count: levels.count)
        guard samples.count >= AudioChunking.sampleRate / 4 else {
            show(.done("Nothing heard"), for: 1.2)
            return
        }
        setState(.transcribing)
        engine.transcribe(samples, options: FastCleanupOptions(), context: DictationContext()) { [weak self] text in
            self?.deliver(text)
        }
    }

    func cancel() {
        guard case .recording = state else { return }
        _ = recorder.stop()
        levels = Array(repeating: 0, count: levels.count)
        setState(.idle)
    }

    private func deliver(_ text: String) {
        guard !text.isEmpty else {
            show(.done("Nothing heard"), for: 1.2)
            return
        }
        switch TextInserter.insert(text) {
        case .pasted:
            show(.done("Inserted"), for: 1.0)
        case .copiedOnly:
            show(.done("Copied. Allow pasting to insert it for you"), for: 3.5)
        }
    }

    private func fail(_ message: String) {
        show(.failed(message), for: 3.5)
    }

    private func show(_ new: DictationState, for seconds: Double) {
        setState(new)
        resetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch self.state {
                case .done, .failed: self.setState(.idle)
                default: break
                }
            }
        }
        resetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func setState(_ new: DictationState) {
        withAnimation(Motion.standard) { state = new }
        updateMouseHandling()
    }

    // MARK: Permissions

    func requestMicrophone() {
        if Permissions.microphone == .notDetermined {
            Permissions.requestMicrophone { [weak self] _ in self?.refreshPermissions() }
        } else {
            Permissions.openMicrophoneSettings()
        }
    }

    func requestAccessibility() {
        Permissions.promptAccessibility()
        // The prompt doesn't report back; check again shortly after.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        }
    }

    private func refreshPermissions() {
        micGranted = Permissions.microphone == .authorized
        axTrusted = Permissions.accessibilityTrusted
    }

    // MARK: Hover and hit testing

    private func layoutPanel() {
        geometry = NotchGeometry.current()
        let size = NotchPanel.size
        panel.setFrame(
            CGRect(
                x: geometry.notch.midX - size.width / 2,
                y: geometry.screenFrame.maxY - size.height,
                width: size.width,
                height: size.height),
            display: true)
    }

    /// The visible shape in the panel's SwiftUI (top-left) coordinates.
    private func activeSwiftUIRect() -> CGRect {
        let s = silhouetteSize
        return CGRect(x: (NotchPanel.size.width - s.width) / 2, y: 0, width: s.width, height: s.height)
    }

    /// The visible shape in screen coordinates, with a little slack.
    private func shapeScreenRect(slack: CGFloat) -> CGRect {
        let s = silhouetteSize
        return CGRect(
            x: geometry.notch.midX - s.width / 2 - slack,
            y: geometry.screenFrame.maxY - s.height - slack,
            width: s.width + 2 * slack,
            height: s.height + slack)
    }

    private func mouseMoved() {
        guard case .idle = state else { return }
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

    /// The panel takes clicks only while it shows buttons.
    private func updateMouseHandling() {
        switch state {
        case .idle: panel.ignoresMouseEvents = !hovered
        case .recording: panel.ignoresMouseEvents = false
        default: panel.ignoresMouseEvents = true
        }
        if !panel.ignoresMouseEvents { panel.orderFrontRegardless() }
    }
}
