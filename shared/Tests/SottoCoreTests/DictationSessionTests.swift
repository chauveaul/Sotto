import XCTest

@testable import SottoCore

// Fakes for everything around the dictation flow.

private final class FakeAudio: AudioCapturing {
    var preferredDeviceUID: String?
    var isRecording = false
    var onLevels: (([Float]) -> Void)?
    var onChunk: (([Float]) -> Void)?
    var onMicSilentChanged: ((Bool) -> Void)?
    var onMaxDurationReached: (() -> Void)?
    var samples = [Float](repeating: 0.2, count: AudioChunking.sampleRate)
    var startError: Error?

    func start() throws {
        if let startError { throw startError }
        isRecording = true
    }
    func stop() -> [Float] {
        isRecording = false
        return samples
    }
    func snapshotSamples() -> [Float] { samples }
}

private final class FakeMonitor: SilenceMonitoring, @unchecked Sendable {
    var fed = 0
    var cancelled = false
    func feed(_ samples: [Float]) { fed += samples.count }
    func cancel() { cancelled = true }
}

private final class FakeEngine: SpeechTranscribing, @unchecked Sendable {
    var previewStepSeconds = 0.30
    var transcript = "hello world"
    var previewText = "hello"
    var previews = 0
    var monitor: FakeMonitor?
    var monitorSilence: Float?
    var onSilence: (@MainActor () -> Void)?

    func transcribePreview(_ samples: [Float]) async -> String {
        previews += 1
        return previewText
    }
    func transcribeRaw(_ samples: [Float], minSilenceSeconds: Float) async -> String { transcript }
    func makeSilenceMonitor(
        minSilenceSeconds: Float, onSilence: @escaping @MainActor () -> Void
    ) -> SilenceMonitoring? {
        monitorSilence = minSilenceSeconds
        self.onSilence = onSilence
        monitor = FakeMonitor()
        return monitor
    }
}

private final class FakeCleaner: TranscriptCleaning, @unchecked Sendable {
    var canUseLlm = false
    var usedLlm = false
    var rewritten: String? = "rewritten text"
    var contexts: [DictationContext] = []
    var instructions: [String] = []

    func clean(rawTranscript: String, settings: SottoSettings, context: DictationContext) async -> CleanupResult {
        contexts.append(context)
        let text = FastCleanupEngine().clean(rawTranscript, options: settings.fastCleanupOptions, context: context)
        return CleanupResult(text: text, usedSmartLlm: usedLlm)
    }
    func rewriteSelection(
        selectedText: String, instruction: String, settings: SottoSettings, context: DictationContext
    ) async -> CleanupResult? {
        instructions.append(instruction)
        return rewritten.map { CleanupResult(text: $0, usedSmartLlm: true) }
    }
}

@MainActor
private final class FakePreview: PreviewDisplaying {
    var visible = false
    var shown = 0
    var updates: [[LiveTranscriptToken]] = []
    func showListening(caretRect: CGRect?) {
        visible = true
        shown += 1
    }
    func update(tokens: [LiveTranscriptToken], finalizing: Bool) { updates.append(tokens) }
    func hide(reason: String) { visible = false }
}

@MainActor
private final class FakePlatform: DictationPlatform {
    var readiness: MicrophoneReadiness = .ready
    var snapshot = FocusedTextSnapshot()
    var inserted: [String] = []
    var outcome: InsertOutcome = .inserted
    var canUndo = true
    var undoCount = 0
    var cues: [SoundCue] = []
    var cancelKeyActive = false
    let copiedOnlyMessage = "copied only"
    let undoUnavailableMessage = "no undo"

    func microphoneReadiness() -> MicrophoneReadiness { readiness }
    func captureContext() -> FocusedTextSnapshot { snapshot }
    func insert(_ text: String) -> InsertOutcome {
        inserted.append(text)
        return outcome
    }
    func undoLastInsert() -> Bool {
        if canUndo { undoCount += 1 }
        return canUndo
    }
    func play(_ cue: SoundCue) { cues.append(cue) }
    func setCancelKeyActive(_ active: Bool) { cancelKeyActive = active }
}

@MainActor
final class DictationSessionTests: XCTestCase {
    private var audio: FakeAudio!
    private var engine: FakeEngine!
    private var cleaner: FakeCleaner!
    private var preview: FakePreview!
    private var platform: FakePlatform!
    private var settings: SottoSettings!
    private var session: DictationSession!

    override func setUp() async throws {
        audio = FakeAudio()
        engine = FakeEngine()
        cleaner = FakeCleaner()
        preview = FakePreview()
        platform = FakePlatform()
        settings = SottoSettings()
        session = DictationSession(
            audio: audio, cleaner: cleaner, preview: preview, platform: platform,
            settings: { [unowned self] in self.settings })
        session.engine = engine
    }

    /// Waits for the async part of a dictation to finish.
    private func waitUntil(
        _ what: String, timeout: Double = 5, file: StaticString = #filePath, line: UInt = #line,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for \(what), state is \(session.state)", file: file, line: line)
                return
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func dictate(_ transcript: String) async {
        engine.transcript = transcript
        session.begin()
        session.finish()
        await waitUntil("the result") {
            if case .transcribing = self.session.state { return false }
            return true
        }
    }

    func testToggleRecordsThenInserts() async {
        session.hotKeyDown()
        XCTAssertTrue(session.isRecording)
        XCTAssertTrue(platform.cancelKeyActive)
        session.hotKeyUp()
        XCTAssertTrue(session.isRecording, "releasing the key must not stop toggle mode")
        session.hotKeyDown()
        XCTAssertEqual(session.state, .transcribing("Transcribing…"))
        XCTAssertFalse(platform.cancelKeyActive)
        await waitUntil("insertion") { !self.platform.inserted.isEmpty }
        XCTAssertEqual(platform.inserted, ["Hello world"])
        XCTAssertEqual(session.state, .done("Inserted"))
        XCTAssertTrue(session.canUndo)
        XCTAssertEqual(platform.cues, [.start, .stop])
    }

    func testHoldToTalkIgnoresRepeatsAndStopsOnRelease() async {
        settings.recordingMode = .holdToTalk
        session.hotKeyDown()
        session.hotKeyDown()
        session.hotKeyDown()
        XCTAssertTrue(session.isRecording, "key repeat must not stop the recording")
        session.hotKeyUp()
        await waitUntil("insertion") { !self.platform.inserted.isEmpty }
        XCTAssertEqual(platform.inserted.count, 1)
        session.hotKeyUp()
        XCTAssertEqual(platform.inserted.count, 1)
    }

    func testHandsFreeStopsOnSilence() async throws {
        settings.recordingMode = .autoStop
        settings.vadSilenceMs = 1500
        session.hotKeyDown()
        XCTAssertEqual(engine.monitorSilence, 1.5)
        audio.onChunk?([0, 0, 0])
        XCTAssertEqual(engine.monitor?.fed, 3)
        try XCTUnwrap(engine.onSilence)()
        XCTAssertFalse(session.isRecording)
        XCTAssertEqual(engine.monitor?.cancelled, true)
        XCTAssertNil(audio.onChunk)
        await waitUntil("insertion") { !self.platform.inserted.isEmpty }
    }

    func testSilenceMonitorOnlyInHandsFreeMode() {
        session.begin()
        XCTAssertNil(engine.monitor)
        session.cancel()
    }

    func testCancelInsertsNothing() async {
        session.begin()
        session.cancel()
        XCTAssertEqual(session.state, .idle)
        XCTAssertFalse(platform.cancelKeyActive)
        XCTAssertFalse(audio.isRecording)
        XCTAssertFalse(preview.visible)
        XCTAssertEqual(platform.cues, [.start, .cancel])
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(platform.inserted.isEmpty)
        session.cancel()
        XCTAssertEqual(platform.cues.count, 2, "cancelling twice does nothing")
    }

    func testTooShortAndEmptyRecordings() async {
        audio.samples = [Float](repeating: 0.2, count: AudioChunking.sampleRate / 4 - 1)
        session.begin()
        session.finish()
        XCTAssertEqual(session.state, .done("Nothing heard"))

        audio.samples = [Float](repeating: 0.2, count: AudioChunking.sampleRate)
        await dictate("  \n")
        XCTAssertEqual(session.state, .done("Nothing heard"))
        XCTAssertTrue(platform.inserted.isEmpty)
        XCTAssertFalse(preview.visible)
    }

    func testDoneStateReturnsToIdle() async {
        await dictate("hello")
        await waitUntil("idle") { self.session.state == .idle }
    }

    func testReachingTheCapFinishes() async {
        session.begin()
        audio.onMaxDurationReached?()
        await waitUntil("insertion") { !self.platform.inserted.isEmpty }
    }

    func testMicrophoneProblems() {
        platform.readiness = .blocked("no mic access")
        session.begin()
        XCTAssertEqual(session.state, .failed("no mic access"))

        platform.readiness = .ready
        audio.startError = NSError(domain: "t", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone found"])
        session.begin()
        XCTAssertEqual(session.state, .failed("No microphone found"))
        XCTAssertFalse(platform.cancelKeyActive)
    }

    func testPendingPermissionWaits() {
        platform.readiness = .pending
        session.begin()
        XCTAssertEqual(session.state, .idle)
    }

    func testEngineNotLoaded() {
        session.engine = nil
        session.begin()
        XCTAssertEqual(session.state, .failed("The speech model is still loading"))
        session.engineError = "Couldn't load it"
        session.begin()
        XCTAssertEqual(session.state, .failed("Couldn't load it"))
    }

    func testDeleteThatUndoesOnlyAfterAnInsertion() async {
        await dictate("delete that")
        XCTAssertEqual(platform.undoCount, 0)
        XCTAssertEqual(platform.inserted.count, 1, "with nothing to undo it is ordinary text")

        await dictate("delete that")
        XCTAssertEqual(platform.undoCount, 1)
        XCTAssertEqual(session.state, .done("Undone"))
        XCTAssertFalse(session.canUndo)
    }

    func testUndoUnavailable() async {
        await dictate("hello")
        platform.canUndo = false
        session.undoLast()
        XCTAssertEqual(session.state, .done("no undo"))
    }

    func testCopiedOnlyCannotBeUndone() async {
        platform.outcome = .copiedOnly
        await dictate("hello")
        XCTAssertEqual(session.state, .done("copied only"))
        XCTAssertFalse(session.canUndo)
    }

    func testPasswordFieldHasNoPreviewAndNoRewrite() async {
        enableLlm()
        platform.snapshot = FocusedTextSnapshot(isPasswordField: true, selectedText: "secret")
        session.begin()
        XCTAssertEqual(preview.shown, 0)
        XCTAssertFalse(session.isRewriteMode)
        session.finish()
        await waitUntil("insertion") { !self.platform.inserted.isEmpty }
        XCTAssertTrue(cleaner.instructions.isEmpty)
        XCTAssertEqual(cleaner.contexts.first?.isPasswordField, true)
    }

    private func enableLlm() {
        settings.installedLlmModels = [
            InstalledLlmModel(id: "m", displayName: "M", filePath: "/tmp/m.gguf", sizeBytes: 1)
        ]
        settings.activeLlmModelId = "m"
        cleaner.canUseLlm = true
    }

    func testSelectToRewrite() async {
        enableLlm()
        platform.snapshot = FocusedTextSnapshot(selectedText: "some long text")
        session.begin()
        XCTAssertTrue(session.isRewriteMode)
        engine.transcript = "make this shorter"
        session.finish()
        XCTAssertEqual(session.state, .transcribing("Rewriting…"))
        await waitUntil("insertion") { !self.platform.inserted.isEmpty }
        XCTAssertEqual(cleaner.instructions, ["make this shorter"])
        XCTAssertEqual(platform.inserted, ["rewritten text"])
        XCTAssertEqual(session.state, .done("Rewritten"))
    }

    func testSelectionWithoutLlmIsPlainDictation() async {
        platform.snapshot = FocusedTextSnapshot(selectedText: "some long text")
        await dictate("hello")
        XCTAssertTrue(cleaner.instructions.isEmpty)
        XCTAssertEqual(session.state, .done("Inserted"))
    }

    func testContextAndPerAppToneReachCleanup() async {
        settings.appStyles = [AppStyleRule(packageName: "org.app", label: "App", tone: .casual)]
        platform.snapshot = FocusedTextSnapshot(appBundleId: "org.app", textBeforeCursor: "I think")
        await dictate("hello")
        XCTAssertEqual(cleaner.contexts.first?.tone, .casual)
        XCTAssertEqual(cleaner.contexts.first?.textBeforeCursor, "I think")
    }

    func testLivePreviewShowsText() async {
        session.begin()
        XCTAssertTrue(preview.visible)
        await waitUntil("a preview") { !self.preview.updates.isEmpty }
        XCTAssertEqual(preview.updates.first?.map(\.text).joined(separator: " ").lowercased().hasPrefix("hello"), true)
        session.cancel()
    }

    func testLivePreviewCanBeTurnedOff() async {
        settings.liveTranscription = false
        session.begin()
        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(preview.shown, 0)
        XCTAssertEqual(engine.previews, 0)
        session.cancel()
    }

    func testMutedMicWarningClearsWhenRecordingEnds() {
        audio.onMicSilentChanged?(true)
        XCTAssertFalse(session.isMicSilent, "ignored when not recording")
        session.begin()
        audio.onMicSilentChanged?(true)
        XCTAssertTrue(session.isMicSilent)
        session.cancel()
        XCTAssertFalse(session.isMicSilent)
    }
}

final class CaptureBufferTests: XCTestCase {
    func testCapStopsGrowthAndReportsOnce() {
        var buffer = CaptureBuffer(maxSamples: 1000)
        XCTAssertFalse(buffer.append([Float](repeating: 0.5, count: 600)).hitMaxDuration)
        XCTAssertTrue(buffer.append([Float](repeating: 0.5, count: 600)).hitMaxDuration)
        XCTAssertEqual(buffer.samples.count, 1000)
        XCTAssertFalse(buffer.append([0.5]).hitMaxDuration)
        XCTAssertEqual(buffer.drain().count, 1000)
        XCTAssertTrue(buffer.samples.isEmpty)
    }

    func testMutedMicrophoneAfterTwoPointTwoSeconds() {
        var buffer = CaptureBuffer()
        let second = [Float](repeating: 0, count: 16_000)
        XCTAssertNil(buffer.append(second).micSilentChanged)
        XCTAssertNil(buffer.append(second).micSilentChanged)
        XCTAssertEqual(buffer.append(second).micSilentChanged, true)
        XCTAssertNil(buffer.append(second).micSilentChanged)
        XCTAssertEqual(buffer.append([0.3]).micSilentChanged, false)
    }
}

final class SettingsCompatibilityTests: XCTestCase {
    func testSettingsFromTheFirstMacReleaseLoadUnchanged() throws {
        let old = """
            {"activeAsrModelId":"bundled-moonshine-v2-tiny-en","cleanupMode":"fast","defaultTone":"casual",
             "displayPlacement":"notch","hotKey":{"keyCode":9,"modifiers":2304},"recordingMode":"holdToTalk",
             "vadSilenceMs":900,"soundFeedback":false,"dictionary":[{"spoken":"a","replacement":"b"}]}
            """
        let s = try JSONDecoder().decode(SottoSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.hotKey, HotKeySpec(keyCode: 9, modifiers: 2304))
        XCTAssertEqual(s.hotKey.label, "⌥⌘V")
        XCTAssertEqual(s.linuxHotKey, .defaultSpec)
        XCTAssertEqual(s.recordingMode, .holdToTalk)
        XCTAssertEqual(s.defaultTone, .casual)
        XCTAssertEqual(s.displayPlacement, .rightEdge)
        XCTAssertEqual(s.vadSilenceMs, 900)
        XCTAssertFalse(s.soundFeedback)
        XCTAssertEqual(s.dictionary, [DictionaryEntry("a", "b")])
    }

    func testLoadDropsMissingModelsAndKeepsTheBundledOne() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sotto-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var s = SottoSettings()
        s.installedAsrModels = [
            InstalledAsrModel(
                id: "gone", displayName: "Gone", kind: .parakeetTdt, isBundled: false, path: "/nope", sizeBytes: 1)
        ]
        s.activeAsrModelId = "gone"
        s.installedLlmModels = [InstalledLlmModel(id: "l", displayName: "L", filePath: "/nope.gguf", sizeBytes: 1)]
        s.activeLlmModelId = "l"
        SettingsFile.save(s, to: url)
        let loaded = SettingsFile.load(from: url)
        XCTAssertEqual(loaded.installedAsrModels.map(\.id), [SottoSettings.bundledMoonshineId])
        XCTAssertEqual(loaded.activeAsrModelId, SottoSettings.bundledMoonshineId)
        XCTAssertTrue(loaded.installedLlmModels.isEmpty)
        XCTAssertNil(loaded.activeLlmModelId)
    }

    func testUnreadableSettingsFallBackToDefaults() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sotto-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(SettingsFile.load(from: url), SottoSettings())
    }

    func testLinuxHotKeyLabels() {
        XCTAssertEqual(LinuxHotKeySpec.defaultSpec.label, "Ctrl+Alt+D")
        let spec = LinuxHotKeySpec(key: "space", modifiers: [.super, .ctrl])
        XCTAssertEqual(spec, LinuxHotKeySpec(key: "space", modifiers: [.ctrl, .super]))
        XCTAssertEqual(spec.label, "Ctrl+Super+Space")
        XCTAssertEqual(LinuxHotKeySpec.off.label, "Off")
    }

    #if os(Linux)
        func testToneRulesMatchFlatpakIds() {
            var s = SottoSettings()
            s.defaultTone = .natural
            XCTAssertEqual(s.tone(forBundleId: "org.mozilla.Thunderbird"), .formal)
            XCTAssertEqual(s.tone(forBundleId: "Slack"), .casual)
            XCTAssertEqual(s.tone(forBundleId: "org.telegram.desktop"), .casual)
            XCTAssertEqual(s.tone(forBundleId: "firefox"), .natural)
        }
    #endif

    func testBackupMergeReplacesRulesForTheSameApp() {
        var s = SottoSettings()
        s.dictionary = [DictionaryEntry("a", "b")]
        s.appStyles = [AppStyleRule(packageName: "x", label: "X", tone: .formal)]
        s.merge(
            VocabularyBackup(
                dictionary: [DictionaryEntry("a", "b"), DictionaryEntry("c", "d")],
                appStyles: [AppStyleRule(packageName: "x", label: "X", tone: .casual)]))
        XCTAssertEqual(s.dictionary.count, 2)
        XCTAssertEqual(s.appStyles.map(\.tone), [.casual])
    }
}
