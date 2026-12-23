import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

public enum DictationState: Equatable, Sendable {
    case idle
    case recording(started: Date)
    case transcribing(String)
    case done(String)
    case failed(String)
}

/// What Sotto knows about the text field being dictated into.
public struct FocusedTextSnapshot: Equatable, Sendable {
    /// Bundle ID on macOS, Wayland app ID on Linux.
    public var appBundleId: String?
    public var appName: String?
    public var isPasswordField: Bool
    public var textBeforeCursor: String
    public var selectedText: String
    /// Text caret bounds in the platform's screen coordinates, when known.
    public var caretScreenRect: CGRect?

    public init(
        appBundleId: String? = nil,
        appName: String? = nil,
        isPasswordField: Bool = false,
        textBeforeCursor: String = "",
        selectedText: String = "",
        caretScreenRect: CGRect? = nil
    ) {
        self.appBundleId = appBundleId
        self.appName = appName
        self.isPasswordField = isPasswordField
        self.textBeforeCursor = textBeforeCursor
        self.selectedText = selectedText
        self.caretScreenRect = caretScreenRect
    }
}

public struct CleanupResult: Equatable, Sendable {
    public let text: String
    public let usedSmartLlm: Bool

    public init(text: String, usedSmartLlm: Bool) {
        self.text = text
        self.usedSmartLlm = usedSmartLlm
    }
}

/// Watches live audio and reports when the speaker has stopped talking.
public protocol SilenceMonitoring: AnyObject, Sendable {
    func feed(_ samples: [Float])
    func cancel()
}

public protocol SpeechTranscribing: AnyObject, Sendable {
    /// New audio needed before another live preview pass is worthwhile.
    var previewStepSeconds: Double { get }
    func transcribePreview(_ samples: [Float]) async -> String
    func transcribeRaw(_ samples: [Float], minSilenceSeconds: Float) async -> String
    func makeSilenceMonitor(
        minSilenceSeconds: Float, onSilence: @escaping @MainActor () -> Void
    ) -> SilenceMonitoring?
}

public protocol TranscriptCleaning: AnyObject, Sendable {
    /// True when the local LLM library is present, so selections can be rewritten.
    var canUseLlm: Bool { get }
    func clean(rawTranscript: String, settings: SottoSettings, context: DictationContext) async -> CleanupResult
    func rewriteSelection(
        selectedText: String, instruction: String, settings: SottoSettings, context: DictationContext
    ) async -> CleanupResult?
}

/// Microphone capture. Callbacks arrive on the main queue, except `onChunk`,
/// which arrives on the audio thread.
public protocol AudioCapturing: AnyObject {
    var preferredDeviceUID: String? { get set }
    var isRecording: Bool { get }
    var onLevels: (([Float]) -> Void)? { get set }
    var onChunk: (([Float]) -> Void)? { get set }
    var onMicSilentChanged: ((Bool) -> Void)? { get set }
    /// Also used when the last microphone disappears mid-recording.
    var onMaxDurationReached: (() -> Void)? { get set }
    func start() throws
    func stop() -> [Float]
    func snapshotSamples() -> [Float]
}

@MainActor
public protocol PreviewDisplaying: AnyObject {
    func showListening(caretRect: CGRect?)
    func update(tokens: [LiveTranscriptToken], finalizing: Bool)
    func hide(reason: String)
}

public enum SoundCue: String, CaseIterable, Sendable {
    case start, stop, cancel, error
}

public enum InsertOutcome: Equatable, Sendable {
    case inserted
    case copiedOnly
}

public enum MicrophoneReadiness: Equatable, Sendable {
    case ready
    /// The platform is asking the user, and will call `begin()` again itself.
    case pending
    case blocked(String)
}

/// Everything the dictation flow needs from the operating system.
@MainActor
public protocol DictationPlatform: AnyObject {
    func microphoneReadiness() -> MicrophoneReadiness
    /// Reads the focused app and text field. Called before recording starts.
    func captureContext() -> FocusedTextSnapshot
    func insert(_ text: String) -> InsertOutcome
    /// Undoes the last insertion. Returns false when that isn't possible.
    func undoLastInsert() -> Bool
    func play(_ cue: SoundCue)
    /// Makes Esc cancel the recording, only while one is running.
    func setCancelKeyActive(_ active: Bool)
    /// Shown when text could only be copied, e.g. "Copied. Allow pasting to…".
    var copiedOnlyMessage: String { get }
    var undoUnavailableMessage: String { get }
}

/// The dictation flow shared by the macOS and Linux apps: record, preview,
/// transcribe, clean up, insert, undo. Knows nothing about windows or keys.
@MainActor
public final class DictationSession {
    public private(set) var state: DictationState = .idle
    public private(set) var levels: [Float] = Array(repeating: 0, count: 16)
    public private(set) var isMicSilent = false
    public private(set) var isRewriteMode = false
    public private(set) var canUndo = false
    public private(set) var lastInsertedText: String?

    /// The loaded speech model, or nil while loading or after a failure.
    public var engine: SpeechTranscribing?
    public var engineError: String?

    /// Wraps every visible change, so a UI can animate it and refresh.
    /// `animated` is false for the waveform, which changes many times a second.
    public var applyChange: (_ animated: Bool, _ change: () -> Void) -> Void = { _, change in change() }
    /// Called after `state` changed.
    public var onStateChanged: (() -> Void)?
    /// Called just before recording starts, e.g. to move the panel to the active screen.
    public var onWillRecord: (() -> Void)?

    private let audio: AudioCapturing
    private let cleaner: TranscriptCleaning
    private let preview: PreviewDisplaying
    private unowned let platform: DictationPlatform
    private let settingsProvider: () -> SottoSettings
    private var settings: SottoSettings { settingsProvider() }

    private var silenceMonitor: SilenceMonitoring?
    private var previewTask: Task<Void, Never>?
    private var settleWork: DispatchWorkItem?
    private var resetWork: DispatchWorkItem?
    private var lastLiveRaw = ""
    private var lastLiveCleaned = ""
    private var context: FocusedTextSnapshot?

    public init(
        audio: AudioCapturing,
        cleaner: TranscriptCleaning,
        preview: PreviewDisplaying,
        platform: DictationPlatform,
        settings: @escaping () -> SottoSettings
    ) {
        self.audio = audio
        self.cleaner = cleaner
        self.preview = preview
        self.platform = platform
        self.settingsProvider = settings

        audio.onLevels = { [weak self] levels in
            MainActor.assumeIsolated {
                guard let self, self.isRecording else { return }
                self.applyChange(false) { self.levels = levels }
            }
        }
        audio.onMicSilentChanged = { [weak self] silent in
            MainActor.assumeIsolated {
                guard let self, self.isRecording else { return }
                self.applyChange(true) { self.isMicSilent = silent }
            }
        }
        audio.onMaxDurationReached = { [weak self] in
            MainActor.assumeIsolated { self?.finish() }
        }
    }

    public var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    // MARK: Hotkey and buttons

    public func hotKeyDown() {
        if settings.recordingMode == .holdToTalk {
            switch state {
            case .idle, .done, .failed: begin()
            case .recording, .transcribing: break
            }
        } else {
            toggle()
        }
    }

    public func hotKeyUp() {
        if settings.recordingMode == .holdToTalk { finish() }
    }

    public func toggle() {
        switch state {
        case .idle, .done, .failed: begin()
        case .recording: finish()
        case .transcribing: break
        }
    }

    // MARK: Recording

    public func begin() {
        switch state {
        case .recording, .transcribing: return
        case .idle, .done, .failed: break
        }
        switch platform.microphoneReadiness() {
        case .ready: break
        case .pending: return
        case .blocked(let message):
            fail(message)
            return
        }
        guard let engine else {
            fail(engineError ?? "The speech model is still loading")
            return
        }

        // Look at the focused field before recording changes anything on screen.
        let snapshot = platform.captureContext()
        context = snapshot
        let settings = self.settings
        isRewriteMode =
            !snapshot.isPasswordField
            && !snapshot.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && settings.activeLlmModel() != nil && cleaner.canUseLlm

        onWillRecord?()

        stopSilenceMonitor()
        if settings.recordingMode == .autoStop {
            let monitor = engine.makeSilenceMonitor(
                minSilenceSeconds: Float(settings.vadSilenceMs) / 1000.0
            ) { [weak self] in self?.finish() }
            silenceMonitor = monitor
            audio.onChunk = { monitor?.feed($0) }
        }

        audio.preferredDeviceUID = settings.preferredInputDeviceUID
        do {
            try audio.start()
        } catch {
            stopSilenceMonitor()
            isRewriteMode = false
            fail(error.localizedDescription)
            return
        }

        platform.setCancelKeyActive(true)
        platform.play(.start)
        resetWork?.cancel()
        isMicSilent = false
        setState(.recording(started: Date()))

        if settings.liveTranscription && !snapshot.isPasswordField {
            preview.showListening(caretRect: snapshot.caretScreenRect)
            startPreviewLoop(engine: engine, settings: settings, snapshot: snapshot)
        } else {
            preview.hide(reason: "disabledOrPassword")
        }
    }

    public func finish() {
        guard isRecording, let engine else { return }
        stopPreviewLoop(hide: false)
        let settings = self.settings
        if !lastLiveCleaned.isEmpty {
            let settled = LiveTranscriptDiffer.build(
                rawTranscript: lastLiveRaw,
                previousCleaned: lastLiveCleaned,
                options: settings.fastCleanupOptions,
                context: DictationContext(tone: settings.tone(forBundleId: context?.appBundleId)),
                markAllSettled: true
            )
            preview.update(tokens: settled.tokens, finalizing: true)
        }
        let samples = stopCapture()
        let snapshot = context
        let rewriting = isRewriteMode
        isRewriteMode = false

        guard samples.count >= AudioChunking.sampleRate / 4 else {
            preview.hide(reason: "tooShort")
            platform.play(.cancel)
            show(.done("Nothing heard"), for: 1.2)
            return
        }

        platform.play(.stop)
        setState(.transcribing(rewriting ? "Rewriting…" : "Transcribing…"))

        Task { [weak self] in
            let raw = await engine.transcribeRaw(
                samples, minSilenceSeconds: Float(settings.vadSilenceMs) / 1000.0)
            await self?.handleTranscript(raw, settings: settings, snapshot: snapshot, rewriting: rewriting)
        }
    }

    public func cancel() {
        guard isRecording else { return }
        stopPreviewLoop(hide: true)
        _ = stopCapture()
        isRewriteMode = false
        platform.play(.cancel)
        setState(.idle)
    }

    /// Stops everything without inserting. Used when the app quits.
    public func shutdown() {
        stopPreviewLoop(hide: true)
        resetWork?.cancel()
        if audio.isRecording { _ = stopCapture() }
    }

    private func stopCapture() -> [Float] {
        platform.setCancelKeyActive(false)
        stopSilenceMonitor()
        let samples = audio.stop()
        levels = Array(repeating: 0, count: levels.count)
        isMicSilent = false
        return samples
    }

    private func stopSilenceMonitor() {
        audio.onChunk = nil
        silenceMonitor?.cancel()
        silenceMonitor = nil
    }

    // MARK: Result

    private func handleTranscript(
        _ raw: String, settings: SottoSettings, snapshot: FocusedTextSnapshot?, rewriting: Bool
    ) async {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            preview.hide(reason: "emptyTranscript")
            show(.done("Nothing heard"), for: 1.2)
            return
        }

        // Hands-free "delete that" undoes the previous insertion.
        if !rewriting, lastInsertedText != nil, SmartCleanupLogic.isUndoCommand(raw) {
            preview.hide(reason: "undo")
            undoLast()
            return
        }

        let cleanupContext = DictationContext(
            textBeforeCursor: snapshot?.textBeforeCursor ?? "",
            appBundleId: snapshot?.appBundleId,
            isPasswordField: snapshot?.isPasswordField ?? false,
            tone: settings.tone(forBundleId: snapshot?.appBundleId)
        )

        if rewriting, let selected = snapshot?.selectedText, !selected.isEmpty,
            let rewritten = await cleaner.rewriteSelection(
                selectedText: selected, instruction: raw, settings: settings, context: cleanupContext)
        {
            deliver(rewritten.text, label: "Rewritten")
            return
        }

        let result = await cleaner.clean(rawTranscript: raw, settings: settings, context: cleanupContext)
        deliver(result.text, label: result.usedSmartLlm ? "Polished" : "Inserted")
    }

    private func deliver(_ text: String, label: String) {
        preview.hide(reason: "deliver")
        guard !text.isEmpty else {
            show(.done("Nothing heard"), for: 1.2)
            return
        }
        lastInsertedText = text
        switch platform.insert(text) {
        case .inserted:
            canUndo = true
            show(.done(label), for: 1.2)
        case .copiedOnly:
            canUndo = false
            show(.done(platform.copiedOnlyMessage), for: 3.5)
        }
    }

    public func undoLast() {
        guard platform.undoLastInsert() else {
            show(.done(platform.undoUnavailableMessage), for: 2.5)
            return
        }
        lastInsertedText = nil
        canUndo = false
        show(.done("Undone"), for: 1.0)
    }

    // MARK: State

    /// Shows an error for a moment, with its sound.
    public func fail(_ message: String) {
        platform.play(.error)
        show(.failed(message), for: 3.5)
    }

    /// Shows progress of work outside dictation, e.g. transcribing a file.
    public func showProgress(_ message: String) {
        resetWork?.cancel()
        setState(.transcribing(message))
    }

    /// Shows a result, then returns to idle.
    public func showDone(_ message: String, for seconds: Double) {
        show(.done(message), for: seconds)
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
        applyChange(true) { state = new }
        onStateChanged?()
    }

    // MARK: Live preview

    private func startPreviewLoop(
        engine: SpeechTranscribing, settings: SottoSettings, snapshot: FocusedTextSnapshot
    ) {
        stopPreviewLoop(hide: false)
        lastLiveRaw = ""
        lastLiveCleaned = ""

        let context = DictationContext(
            appBundleId: snapshot.appBundleId,
            isPasswordField: snapshot.isPasswordField,
            tone: settings.tone(forBundleId: snapshot.appBundleId)
        )
        let options = settings.fastCleanupOptions
        let minNewSamples = Int(Double(AudioChunking.sampleRate) * engine.previewStepSeconds)
        let windowLimit = AudioChunking.sampleRate * 20
        let slideStep = AudioChunking.sampleRate * 16

        previewTask = Task { [weak self] in
            var frozenPrefix = ""
            var windowStart = 0
            var seenSamples = 0

            try? await Task.sleep(nanoseconds: 280_000_000)

            while !Task.isCancelled {
                guard let self, self.isRecording else { break }
                let samples = self.audio.snapshotSamples()

                if samples.count - seenSamples >= minNewSamples {
                    let newAudio = Array(samples[seenSamples...])
                    seenSamples = samples.count

                    if AudioChunking.peakAmplitude(newAudio) >= AudioChunking.silentMicPeakThreshold {
                        // Bound the decode window so long dictations stay snappy.
                        if samples.count - windowStart > windowLimit, !self.lastLiveRaw.isEmpty {
                            frozenPrefix = self.lastLiveRaw
                            windowStart = max(0, samples.count - (windowLimit - slideStep))
                        }

                        let partial = await engine.transcribePreview(Array(samples[windowStart...]))
                        guard !Task.isCancelled, self.isRecording else { break }

                        let raw = [frozenPrefix, partial].filter { !$0.isEmpty }.joined(separator: " ")
                        if !raw.isEmpty, raw != self.lastLiveRaw {
                            self.showPreview(raw: raw, options: options, context: context)
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 220_000_000)
            }
        }
    }

    private func showPreview(raw: String, options: FastCleanupOptions, context: DictationContext) {
        let diff = LiveTranscriptDiffer.build(
            rawTranscript: raw, previousCleaned: lastLiveCleaned, options: options, context: context)
        lastLiveRaw = raw
        lastLiveCleaned = diff.cleanedText
        preview.update(tokens: diff.tokens, finalizing: false)

        // New words settle to grey after a short pause in speech.
        settleWork?.cancel()
        guard diff.hasFreshTokens else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isRecording, self.lastLiveRaw == raw else { return }
                let settled = LiveTranscriptDiffer.build(
                    rawTranscript: raw, previousCleaned: diff.cleanedText, options: options,
                    context: context, markAllSettled: true)
                self.preview.update(tokens: settled.tokens, finalizing: false)
            }
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func stopPreviewLoop(hide: Bool) {
        previewTask?.cancel()
        previewTask = nil
        settleWork?.cancel()
        settleWork = nil
        if hide {
            preview.hide(reason: "stopped")
            lastLiveRaw = ""
            lastLiveCleaned = ""
        }
    }
}
