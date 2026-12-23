import CSottoSherpa
import Foundation
import SottoCore

/// Offline speech recognition with sherpa-onnx supporting both bundled Moonshine v2
/// and imported Moonshine Base / NVIDIA Parakeet TDT v2 & v3 models, plus Silero VAD.
public final class SpeechEngine: SpeechTranscribing, @unchecked Sendable {
    public enum EngineError: LocalizedError {
        case modelMissing(String)
        case loadFailed(String)

        public var errorDescription: String? {
            switch self {
            case .modelMissing(let what): return "Speech model not found: \(what)"
            case .loadFailed(let what): return "Couldn't load \(what)"
            }
        }
    }

    static let vadModelName = SottoSettings.bundledVadFileName

    public let loadedModelId: String
    public let modelKind: AsrModelKind
    let vadModelPath: String
    private let recognizer: OpaquePointer
    private let queue = DispatchQueue(label: "dev.chauveau.sotto.asr", qos: .userInitiated)

    public static var version: String { String(cString: sotto_sherpa_version()) }

    /// Parakeet is slower per pass, so preview it a little less often.
    public var previewStepSeconds: Double { modelKind == .parakeetTdt ? 0.45 : 0.30 }

    public init(model: InstalledAsrModel = SottoSettings.bundledMoonshineModel) throws {
        guard let bundledDir = Self.bundledModelsDirectory() else {
            throw EngineError.modelMissing("bundled models folder")
        }
        let vad = bundledDir.appendingPathComponent(Self.vadModelName).path
        guard FileManager.default.fileExists(atPath: vad) else {
            throw EngineError.modelMissing(Self.vadModelName)
        }

        let modelDir: String
        if model.isBundled {
            modelDir = bundledDir.appendingPathComponent(model.path).path
        } else {
            modelDir = model.path
        }
        guard FileManager.default.fileExists(atPath: modelDir) else {
            throw EngineError.modelMissing(model.displayName)
        }

        let cKind: SottoModelKind = (model.kind == .parakeetTdt) ? SOTTO_MODEL_PARAKEET_TDT : SOTTO_MODEL_MOONSHINE_V2
        let threads = Int32(min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 4))
        guard let rec = sotto_recognizer_create(cKind, modelDir, threads) else {
            throw EngineError.loadFailed(model.displayName)
        }
        self.loadedModelId = model.id
        self.modelKind = model.kind
        self.recognizer = rec
        self.vadModelPath = vad
    }

    deinit { sotto_recognizer_destroy(recognizer) }

    /// Fast single-pass preview decode for live transcription while speaking.
    /// Runs on the same serial ASR queue so it never overlaps with final decoding.
    public func transcribePreview(_ samples: [Float]) async -> String {
        guard samples.count >= AudioChunking.sampleRate / 3 else { return "" }
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                let normalized = AudioChunking.normalizeQuietSpeech(samples)
                let padded = AudioChunking.packSegmentsIntoChunks([normalized]).first ?? normalized
                let text: String = padded.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress,
                        let cstr = sotto_recognizer_transcribe(
                            recognizer, base, Int32(buf.count), Int32(AudioChunking.sampleRate))
                    else { return "" }
                    defer { sotto_string_free(cstr) }
                    return String(cString: cstr).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                continuation.resume(returning: text)
            }
        }
    }

    /// Trims silence with Silero VAD and decodes speech chunks into a raw transcript.
    public func transcribeRaw(_ samples: [Float], minSilenceSeconds: Float = 1.1) async -> String {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let chunks = speechChunks(samples, minSilenceSeconds: minSilenceSeconds)
                    .map(AudioChunking.normalizeQuietSpeech)
                var parts: [String] = []
                for chunk in chunks where !chunk.isEmpty {
                    let text: String? = chunk.withUnsafeBufferPointer { buf in
                        guard let base = buf.baseAddress,
                            let cstr = sotto_recognizer_transcribe(
                                recognizer, base, Int32(buf.count), Int32(AudioChunking.sampleRate))
                        else { return nil }
                        defer { sotto_string_free(cstr) }
                        return String(cString: cstr)
                    }
                    if let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                        parts.append(t)
                    }
                }
                continuation.resume(returning: parts.joined(separator: " "))
            }
        }
    }

    /// Creates a real-time Silero VAD session for hands-free auto-stop on silence.
    public func makeSilenceMonitor(
        minSilenceSeconds: Float, onSilence: @escaping @MainActor () -> Void
    ) -> SilenceMonitoring? {
        LiveVadMonitor(vadModelPath: vadModelPath, minSilenceSeconds: minSilenceSeconds, onAutoStop: onSilence)
    }

    private func speechChunks(_ samples: [Float], minSilenceSeconds: Float) -> [[Float]] {
        if samples.isEmpty { return [] }
        var segments: [[Float]] = []
        if let vad = sotto_vad_create(vadModelPath, minSilenceSeconds) {
            defer { sotto_vad_destroy(vad) }
            samples.withUnsafeBufferPointer { buf in
                _ = sotto_vad_accept(vad, buf.baseAddress, Int32(buf.count))
            }
            sotto_vad_flush(vad)
            while sotto_vad_has_segment(vad) != 0 {
                var n: Int32 = 0
                guard let p = sotto_vad_pop_segment(vad, &n) else { continue }
                segments.append(Array(UnsafeBufferPointer(start: p, count: Int(n))))
                sotto_samples_free(p)
            }
        }
        let speech = segments.reduce(0) { $0 + $1.count }
        if speech >= AudioChunking.minSpeechSamples {
            return AudioChunking.packSegmentsIntoChunks(segments)
        }
        return AudioChunking.packSegmentsIntoChunks([samples])
    }

    /// SOTTO_MODELS_DIR, or Sotto.app/Contents/Resources/models, or (debug builds) Vendor/models.
    public static func bundledModelsDirectory() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["SOTTO_MODELS_DIR"] {
            candidates.append(URL(fileURLWithPath: env))
        }
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("models"))
        }
        #if DEBUG
            candidates.append(macVendorDirectory(#filePath).appendingPathComponent("models"))
        #endif
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent(vadModelName).path) }
    }
}

/// macos/Sotto/Vendor, for debug builds run straight from the repository.
func macVendorDirectory(_ sourceFile: String) -> URL {
    var root = URL(fileURLWithPath: sourceFile)
    for _ in 0..<4 { root.deleteLastPathComponent() }
    return root.appendingPathComponent("macos/Sotto/Vendor")
}

/// Feeds live 16 kHz audio chunks into Silero VAD during recording and triggers
/// auto-stop once speech has occurred and then paused for `minSilenceSeconds`.
final class LiveVadMonitor: SilenceMonitoring, @unchecked Sendable {
    private let vad: OpaquePointer
    private let queue = DispatchQueue(label: "dev.chauveau.sotto.livevad", qos: .userInitiated)
    private let onAutoStop: @MainActor () -> Void
    private var sawSpeech = false
    private var stopped = false

    init?(vadModelPath: String, minSilenceSeconds: Float, onAutoStop: @escaping @MainActor () -> Void) {
        guard let v = sotto_vad_create(vadModelPath, max(0.5, minSilenceSeconds)) else { return nil }
        self.vad = v
        self.onAutoStop = onAutoStop
    }

    deinit {
        sotto_vad_destroy(vad)
    }

    func feed(_ samples: [Float]) {
        queue.async { [weak self] in
            guard let self, !self.stopped, !samples.isEmpty else { return }
            let detected = samples.withUnsafeBufferPointer { buf -> Int32 in
                guard let base = buf.baseAddress else { return 0 }
                return sotto_vad_accept(self.vad, base, Int32(buf.count))
            }
            if detected != 0 {
                self.sawSpeech = true
            }
            if self.sawSpeech && sotto_vad_has_segment(self.vad) != 0 {
                self.stopped = true
                Task { @MainActor in self.onAutoStop() }
            }
        }
    }

    func cancel() {
        queue.async { [weak self] in
            self?.stopped = true
        }
    }
}
