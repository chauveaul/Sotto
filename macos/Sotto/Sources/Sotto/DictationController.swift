import AVFoundation
import AppKit
import Combine
import SottoCore
import SwiftUI
import UniformTypeIdentifiers

enum DictationState: Equatable {
    case idle
    case recording(started: Date)
    case transcribing(String)
    case done(String)
    case failed(String)
}

/// Central coordinator for Sotto on macOS: notch panel, menu bar icon, settings,
/// microphone capture, live Silero VAD auto-stop, Accessibility context, ASR +
/// local Smart LLM cleanup / Select-to-Rewrite, offline file transcription, and pasting.
@MainActor
final class DictationController: ObservableObject {
    @Published private(set) var state: DictationState = .idle
    @Published private(set) var hovered = false
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: 16)
    @Published private(set) var geometry = DockGeometry.current()
    @Published private(set) var micGranted = Permissions.microphone == .authorized
    @Published private(set) var axTrusted = Permissions.accessibilityTrusted
    @Published private(set) var isEngineReady = false
    @Published private(set) var engineError: String?
    @Published private(set) var isMicSilent = false
    @Published private(set) var isRewriteMode = false
    @Published private(set) var hotKeyConflict = false
    @Published private(set) var isImportingModel = false
    @Published private(set) var canUndo = false
    @Published var modelStatusMessage: String?
    @Published var fileTranscriptResult: (fileName: String, text: String)?

    let settingsStore = SettingsStore()
    var settings: SottoSettings { settingsStore.settings }

    private let panel = NotchPanel()
    private let livePreview = LivePreviewController()
    private let recorder = AudioRecorder()
    private let cleanupService = SmartCleanupService()
    private var engine: SpeechEngine?
    private var liveVad: LiveVadMonitor?
    private var livePreviewTask: Task<Void, Never>?
    private var liveSettleWork: DispatchWorkItem?
    private var lastLiveRaw = ""
    private var lastLiveCleaned = ""
    private var hotKey: GlobalHotKey?
    private var escapeHotKey: EscapeCancelHotKey?
    private var menuBar: MenuBarController?
    private var settingsWindow: SettingsWindowController?
    private var capturedContext: FocusedTextSnapshot?
    private var lastInsertedText: String?
    private var monitors: [Any] = []
    private var collapseWork: DispatchWorkItem?
    private var resetWork: DispatchWorkItem?
    private var permissionTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var settingsCancellable: AnyCancellable?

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
            onKeyDown: { [weak self] in self?.handleHotKeyDown() },
            onKeyUp: { [weak self] in self?.handleHotKeyUp() }
        )
        hotKeyConflict = !(hotKey?.isRegistered ?? false)

        escapeHotKey = EscapeCancelHotKey { [weak self] in
            self?.cancel()
        }

        recorder.preferredDeviceUID = settings.preferredInputDeviceUID
        recorder.onLevels = { [weak self] levels in
            MainActor.assumeIsolated { self?.levels = levels }
        }
        recorder.onChunk = { [weak self] chunk in
            self?.liveVad?.feed(chunk)
        }
        recorder.onMicSilentChanged = { [weak self] silent in
            MainActor.assumeIsolated {
                guard let self, case .recording = self.state else { return }
                withAnimation(Motion.standard) { self.isMicSilent = silent }
            }
        }
        recorder.onMaxDurationReached = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, case .recording = self.state else { return }
                self.finish()
            }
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

        settingsCancellable = settingsStore.$settings.sink { [weak self] newSettings in
            guard let self else { return }
            self.objectWillChange.send()
            self.recorder.preferredDeviceUID = newSettings.preferredInputDeviceUID
            if self.hotKey?.currentSpec != newSettings.hotKey {
                self.hotKeyConflict = !(self.hotKey?.register(spec: newSettings.hotKey) ?? false)
            }
            self.layoutPanel()
            self.updatePanelVisibility()
            self.syncMenuBar()
        }

        startPermissionPollingIfNeeded()
        loadEngine()
    }

    func shutdown() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        stopLivePreview(hidePanel: true)
        liveVad?.cancel()
        liveVad = nil
        escapeHotKey?.deactivate()
        if recorder.isRecording { _ = recorder.stop() }
        hotKey?.stop()
        cleanupService.unload()
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
    }

    func updateSettings(_ mutate: (inout SottoSettings) -> Void) {
        var copy = settingsStore.settings
        mutate(&copy)
        settingsStore.settings = copy
    }

    func openSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(controller: self)
        }
        refreshPermissions()
        settingsWindow?.show()
    }

    // MARK: Speech Engine

    func loadEngine() {
        let model = settings.activeAsrModel()
        isEngineReady = false
        engineError = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try SpeechEngine(model: model) }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch result {
                    case .success(let loaded):
                        self.engine = loaded
                        self.isEngineReady = true
                        self.engineError = nil
                    case .failure(let error):
                        self.engine = nil
                        self.isEngineReady = false
                        self.engineError = error.localizedDescription
                    }
                }
            }
        }
    }

    func selectAsrModel(id: String) {
        guard settings.activeAsrModelId != id else { return }
        updateSettings { $0.activeAsrModelId = id }
        loadEngine()
    }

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

    func undoLast() {
        guard TextInserter.undoLastInsert() else {
            show(.done("Allow pasting to undo"), for: 2.5)
            return
        }
        lastInsertedText = nil
        canUndo = false
        show(.done("Undone"), for: 1.0)
    }

    // MARK: Hotkey Handling

    private func handleHotKeyDown() {
        switch settings.recordingMode {
        case .holdToTalk:
            if case .idle = state { begin() }
            else if case .done = state { begin() }
            else if case .failed = state { begin() }
        case .toggle, .autoStop:
            toggle()
        }
    }

    private func handleHotKeyUp() {
        if settings.recordingMode == .holdToTalk, case .recording = state {
            finish()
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

        guard let engine else {
            fail(engineError ?? "The speech model is still loading")
            return
        }

        // Capture focused app, cursor context, password-field flag, and selected text before recording.
        let snapshot = AccessibilityContext.capture()
        capturedContext = snapshot

        let hasLlm = settings.activeLlmModel() != nil && LlamaBridge.shared.isAvailable
        isRewriteMode = !snapshot.isPasswordField
            && !snapshot.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hasLlm

        if settings.displayPlacement == .activeScreen || settings.displayPlacement == .menuBarOnly {
            layoutPanel()
        }

        // Attach live Silero VAD when hands-free auto-stop is active.
        liveVad?.cancel()
        liveVad = nil
        if settings.recordingMode == .autoStop {
            let silenceSec = Float(settings.vadSilenceMs) / 1000.0
            liveVad = engine.makeLiveVadMonitor(minSilenceSeconds: silenceSec) { [weak self] in
                guard let self, case .recording = self.state else { return }
                self.finish()
            }
        }

        recorder.preferredDeviceUID = settings.preferredInputDeviceUID
        do {
            try recorder.start()
        } catch {
            liveVad?.cancel()
            liveVad = nil
            fail(error.localizedDescription)
            return
        }

        escapeHotKey?.activate()
        SoundFeedback.play(.start, enabled: settings.soundFeedback)
        resetWork?.cancel()
        collapseWork?.cancel()
        collapseWork = nil
        hovered = false
        isMicSilent = false
        setState(.recording(started: Date()))

        if settings.liveTranscription && !snapshot.isPasswordField {
            livePreview.showListening(caretRect: snapshot.caretScreenRect)
            startLivePreviewLoop(engine: engine, currentSettings: settings, snapshot: snapshot)
        } else {
            livePreview.hide(reason: "disabledOrPassword")
        }
    }

    private func startLivePreviewLoop(
        engine: SpeechEngine,
        currentSettings: SottoSettings,
        snapshot: FocusedTextSnapshot
    ) {
        stopLivePreview(hidePanel: false)
        lastLiveRaw = ""
        lastLiveCleaned = ""

        let tone = currentSettings.tone(forBundleId: snapshot.appBundleId)
        let context = DictationContext(
            textBeforeCursor: "",
            appBundleId: snapshot.appBundleId,
            isPasswordField: snapshot.isPasswordField,
            tone: tone
        )
        let options = currentSettings.fastCleanupOptions
        let minNewSamples = Int(Double(AudioChunking.sampleRate) * (engine.modelKind == .parakeetTdt ? 0.45 : 0.30))
        let pollNs: UInt64 = 220_000_000
        let windowLimitSamples = AudioChunking.sampleRate * 20
        let slideStepSamples = AudioChunking.sampleRate * 16

        livePreviewTask = Task { [weak self] in
            var frozenPrefix = ""
            var windowStart = 0
            var lastSampleCount = 0

            try? await Task.sleep(nanoseconds: 280_000_000)

            while !Task.isCancelled {
                guard let self, case .recording = self.state else { break }
                let allSamples = self.recorder.snapshotSamples()
                let newCount = allSamples.count - lastSampleCount

                if newCount >= minNewSamples {
                    let deltaSlice = Array(allSamples[lastSampleCount..<allSamples.count])
                    lastSampleCount = allSamples.count

                    if AudioChunking.peakAmplitude(deltaSlice) >= AudioChunking.silentMicPeakThreshold {
                        // Keep the active decode window bounded so long dictations stay snappy.
                        if allSamples.count - windowStart > windowLimitSamples, !self.lastLiveRaw.isEmpty {
                            frozenPrefix = self.lastLiveRaw
                            windowStart = max(0, allSamples.count - (windowLimitSamples - slideStepSamples))
                        }

                        let slice = Array(allSamples[windowStart..<allSamples.count])
                        let partial = await engine.transcribePreview(slice)
                        if Task.isCancelled { break }
                        guard case .recording = self.state else { break }

                        let combinedRaw: String
                        if frozenPrefix.isEmpty {
                            combinedRaw = partial
                        } else if partial.isEmpty {
                            combinedRaw = frozenPrefix
                        } else {
                            combinedRaw = "\(frozenPrefix) \(partial)"
                        }

                        if !combinedRaw.isEmpty, combinedRaw != self.lastLiveRaw {
                            let diff = LiveTranscriptDiffer.build(
                                rawTranscript: combinedRaw,
                                previousCleaned: self.lastLiveCleaned,
                                options: options,
                                context: context,
                                markAllSettled: false
                            )
                            self.lastLiveRaw = combinedRaw
                            self.lastLiveCleaned = diff.cleanedText
                            self.livePreview.update(tokens: diff.tokens, finalizing: false)

                            // Smoothly settle orange new words into grey after a brief pause.
                            self.liveSettleWork?.cancel()
                            if diff.hasFreshTokens {
                                let settleRaw = combinedRaw
                                let settleCleaned = diff.cleanedText
                                let work = DispatchWorkItem { [weak self] in
                                    MainActor.assumeIsolated {
                                        guard let self, case .recording = self.state,
                                            self.lastLiveRaw == settleRaw
                                        else { return }
                                        let settled = LiveTranscriptDiffer.build(
                                            rawTranscript: settleRaw,
                                            previousCleaned: settleCleaned,
                                            options: options,
                                            context: context,
                                            markAllSettled: true
                                        )
                                        self.livePreview.update(tokens: settled.tokens, finalizing: false)
                                    }
                                }
                                self.liveSettleWork = work
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
                            }
                        }
                    }
                }

                try? await Task.sleep(nanoseconds: pollNs)
            }
        }
    }

    private func stopLivePreview(hidePanel: Bool) {
        livePreviewTask?.cancel()
        livePreviewTask = nil
        liveSettleWork?.cancel()
        liveSettleWork = nil
        if hidePanel {
            livePreview.hide(reason: "stopLivePreview")
            lastLiveRaw = ""
            lastLiveCleaned = ""
        }
    }

    func finish() {
        guard case .recording = state, let engine else { return }
        stopLivePreview(hidePanel: false)
        if !lastLiveCleaned.isEmpty {
            let finalPreview = LiveTranscriptDiffer.build(
                rawTranscript: lastLiveRaw,
                previousCleaned: lastLiveCleaned,
                options: settings.fastCleanupOptions,
                context: DictationContext(tone: settings.tone(forBundleId: capturedContext?.appBundleId)),
                markAllSettled: true
            )
            livePreview.update(tokens: finalPreview.tokens, finalizing: true)
        }
        escapeHotKey?.deactivate()
        liveVad?.cancel()
        liveVad = nil
        let samples = recorder.stop()
        levels = Array(repeating: 0, count: levels.count)
        isMicSilent = false

        guard samples.count >= AudioChunking.sampleRate / 4 else {
            isRewriteMode = false
            livePreview.hide(reason: "tooShort")
            SoundFeedback.play(.cancel, enabled: settings.soundFeedback)
            show(.done("Nothing heard"), for: 1.2)
            return
        }

        let currentSettings = settings
        let snapshot = capturedContext
        let rewriteActive = isRewriteMode
        isRewriteMode = false

        SoundFeedback.play(.stop, enabled: currentSettings.soundFeedback)
        setState(.transcribing(rewriteActive ? "Rewriting…" : "Transcribing…"))

        Task { [weak self] in
            let silenceSec = Float(currentSettings.vadSilenceMs) / 1000.0
            let raw = await engine.transcribeRaw(samples, minSilenceSeconds: silenceSec)
            guard let self else { return }

            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.livePreview.hide(reason: "emptyTranscript")
                self.show(.done("Nothing heard"), for: 1.2)
                return
            }

            // Hands-free "delete that" undo of the previous insertion.
            if !rewriteActive, self.lastInsertedText != nil, SmartCleanupLogic.isUndoCommand(raw) {
                self.livePreview.hide(reason: "undo")
                if TextInserter.undoLastInsert() {
                    self.lastInsertedText = nil
                    self.canUndo = false
                    self.show(.done("Undone"), for: 1.0)
                } else {
                    self.show(.done("Allow pasting to undo"), for: 2.5)
                }
                return
            }

            let tone = currentSettings.tone(forBundleId: snapshot?.appBundleId)
            let context = DictationContext(
                textBeforeCursor: snapshot?.textBeforeCursor ?? "",
                appBundleId: snapshot?.appBundleId,
                isPasswordField: snapshot?.isPasswordField ?? false,
                tone: tone
            )

            if rewriteActive, let selected = snapshot?.selectedText, !selected.isEmpty {
                if let rewritten = await self.cleanupService.rewriteSelection(
                    selectedText: selected,
                    instruction: raw,
                    settings: currentSettings,
                    context: context
                ) {
                    self.deliver(rewritten.text, label: "Rewritten")
                    return
                }
            }

            let result = await self.cleanupService.clean(
                rawTranscript: raw,
                settings: currentSettings,
                context: context
            )
            self.deliver(result.text, label: result.usedSmartLlm ? "Polished" : "Inserted")
        }
    }

    func cancel() {
        guard case .recording = state else { return }
        stopLivePreview(hidePanel: true)
        escapeHotKey?.deactivate()
        liveVad?.cancel()
        liveVad = nil
        _ = recorder.stop()
        levels = Array(repeating: 0, count: levels.count)
        isMicSilent = false
        isRewriteMode = false
        SoundFeedback.play(.cancel, enabled: settings.soundFeedback)
        setState(.idle)
    }

    private func deliver(_ text: String, label: String) {
        livePreview.hide(reason: "deliver")
        guard !text.isEmpty else {
            show(.done("Nothing heard"), for: 1.2)
            return
        }
        lastInsertedText = text
        switch TextInserter.insert(text) {
        case .pasted:
            canUndo = true
            show(.done(label), for: 1.2)
        case .copiedOnly:
            canUndo = false
            show(.done("Copied. Allow pasting to insert automatically"), for: 3.5)
        }
    }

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
        guard let engine else {
            fail(engineError ?? "Speech model is still loading")
            return
        }
        let ext = url.pathExtension.lowercased()
        guard AudioFileTranscriber.supportedExtensions.contains(ext) else {
            fail("Unsupported audio format: .\(ext)")
            return
        }
        let currentSettings = settings
        let fileName = url.lastPathComponent
        setState(.transcribing("Transcribing \(fileName)…"))

        Task { [weak self] in
            do {
                let samples = try await AudioFileTranscriber.decodeTo16kMono(url)
                let raw = await engine.transcribeRaw(samples, minSilenceSeconds: 1.1)
                let context = DictationContext(tone: currentSettings.defaultTone)
                let cleaned = await self?.cleanupService.clean(
                    rawTranscript: raw,
                    settings: currentSettings,
                    context: context
                )
                guard let self else { return }
                let text = cleaned?.text ?? raw
                guard !text.isEmpty else {
                    self.show(.done("No speech detected in \(fileName)"), for: 2.5)
                    return
                }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                self.fileTranscriptResult = (fileName: fileName, text: text)
                self.show(.done("Transcribed & copied (\(text.count) chars)"), for: 3.0)
            } catch {
                self?.fail(error.localizedDescription)
            }
        }
    }

    // MARK: Model Import / Delete

    func importAsrModel(expectedSpec: OfficialModelSpec?) {
        let panel = NSOpenPanel()
        panel.title = expectedSpec.map { "Import \($0.displayName)" } ?? "Import Speech Model (.tar.bz2)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = (expectedSpec == nil)
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isImportingModel = true
        modelStatusMessage = "Verifying SHA-256 & extracting \(url.lastPathComponent)…"
        Task { [weak self] in
            do {
                let installed = try await ModelManager.importAsrModel(from: url, expectedSpec: expectedSpec)
                guard let self else { return }
                self.updateSettings { s in
                    s.installedAsrModels.removeAll { $0.id == installed.id }
                    s.installedAsrModels.append(installed)
                    s.activeAsrModelId = installed.id
                }
                self.isImportingModel = false
                self.modelStatusMessage = installed.verifiedSha256
                    ? "Verified SHA-256 & activated \(installed.displayName)."
                    : "Imported & activated \(installed.displayName)."
                self.loadEngine()
            } catch {
                self?.isImportingModel = false
                self?.modelStatusMessage = error.localizedDescription
            }
        }
    }

    func importLlmModel(expectedSpec: OfficialModelSpec?) {
        let panel = NSOpenPanel()
        panel.title = expectedSpec.map { "Import \($0.displayName)" } ?? "Import Local LLM (.gguf)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isImportingModel = true
        modelStatusMessage = "Verifying SHA-256 & copying \(url.lastPathComponent)…"
        Task { [weak self] in
            do {
                let installed = try await ModelManager.importLlmModel(from: url, expectedSpec: expectedSpec)
                guard let self else { return }
                self.updateSettings { s in
                    s.installedLlmModels.removeAll { $0.id == installed.id }
                    s.installedLlmModels.append(installed)
                    s.activeLlmModelId = installed.id
                    s.cleanupMode = .smart
                }
                self.isImportingModel = false
                self.modelStatusMessage = installed.verifiedSha256
                    ? "Verified SHA-256 & enabled Smart LLM (\(installed.displayName))."
                    : "Imported & enabled Smart LLM (\(installed.displayName))."
            } catch {
                self?.isImportingModel = false
                self?.modelStatusMessage = error.localizedDescription
            }
        }
    }

    func deleteAsrModel(_ model: InstalledAsrModel) {
        guard !model.isBundled else { return }
        ModelManager.deleteAsrModel(model)
        let wasActive = settings.activeAsrModelId == model.id
        updateSettings { s in
            s.installedAsrModels.removeAll { $0.id == model.id }
            if s.activeAsrModelId == model.id {
                s.activeAsrModelId = SottoSettings.bundledMoonshineId
            }
        }
        if wasActive { loadEngine() }
    }

    func deleteLlmModel(_ model: InstalledLlmModel) {
        cleanupService.unload()
        ModelManager.deleteLlmModel(model)
        updateSettings { s in
            s.installedLlmModels.removeAll { $0.id == model.id }
            if s.activeLlmModelId == model.id {
                s.activeLlmModelId = s.installedLlmModels.first?.id
                if s.activeLlmModelId == nil { s.cleanupMode = .fast }
            }
        }
    }

    // MARK: State Helpers

    private func fail(_ message: String) {
        SoundFeedback.play(.error, enabled: settings.soundFeedback)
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
        default: panel.ignoresMouseEvents = true
        }
        if !panel.ignoresMouseEvents && isPanelVisible { panel.orderFrontRegardless() }
    }
}
