import CSottoSherpa
import Foundation
import SottoCore

/// Offline speech recognition with sherpa-onnx, the same engine and bundled
/// model (Moonshine v2 Tiny EN) as the Android app.
final class SpeechEngine {
    enum EngineError: LocalizedError {
        case modelMissing(String)
        case loadFailed(String)

        var errorDescription: String? {
            switch self {
            case .modelMissing(let what): return "Speech model not found: \(what)"
            case .loadFailed(let what): return "Couldn't load \(what)"
            }
        }
    }

    static let bundledModelName = "sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27"
    static let vadModelName = "silero_vad_v5.onnx"

    private let recognizer: OpaquePointer
    private let vadModelPath: String
    private let queue = DispatchQueue(label: "dev.chauveau.sotto.asr", qos: .userInitiated)
    private let cleanup = FastCleanupEngine()

    var version: String { String(cString: sotto_sherpa_version()) }

    init() throws {
        guard let models = Self.modelsDirectory() else {
            throw EngineError.modelMissing("models folder (run scripts/fetch-macos-deps.sh)")
        }
        let modelDir = models.appendingPathComponent(Self.bundledModelName).path
        let vad = models.appendingPathComponent(Self.vadModelName).path
        guard FileManager.default.fileExists(atPath: modelDir) else { throw EngineError.modelMissing(Self.bundledModelName) }
        guard FileManager.default.fileExists(atPath: vad) else { throw EngineError.modelMissing(Self.vadModelName) }

        let threads = Int32(min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 4))
        guard let rec = sotto_recognizer_create(SOTTO_MODEL_MOONSHINE_V2, modelDir, threads) else {
            throw EngineError.loadFailed("the speech model")
        }
        recognizer = rec
        vadModelPath = vad
    }

    deinit { sotto_recognizer_destroy(recognizer) }

    /// Trims silence with Silero VAD, transcribes in ASR-sized chunks and runs
    /// the fast cleanup. Calls back on the main queue.
    func transcribe(
        _ samples: [Float],
        options: FastCleanupOptions,
        context: DictationContext,
        completion: @escaping @MainActor (String) -> Void
    ) {
        queue.async { [self] in
            let chunks = speechChunks(samples).map(AudioChunking.normalizeQuietSpeech)
            var parts: [String] = []
            for chunk in chunks where !chunk.isEmpty {
                let text: String? = chunk.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress,
                        let cstr = sotto_recognizer_transcribe(recognizer, base, Int32(buf.count), Int32(AudioChunking.sampleRate))
                    else { return nil }
                    defer { sotto_string_free(cstr) }
                    return String(cString: cstr)
                }
                if let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { parts.append(t) }
            }
            let raw = parts.joined(separator: " ")
            let cleaned = cleanup.clean(raw, options: options, context: context)
            Task { @MainActor in completion(cleaned) }
        }
    }

    /// The speech segments Silero finds, packed into chunks; the raw recording
    /// when less than 200 ms of speech was detected (as on Android).
    private func speechChunks(_ samples: [Float]) -> [[Float]] {
        if samples.isEmpty { return [] }
        var segments: [[Float]] = []
        if let vad = sotto_vad_create(vadModelPath, 1.1) {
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

    /// SOTTO_MODELS_DIR, or Sotto.app/Contents/Resources/models, or (debug
    /// builds only) the fetched Vendor/models when running with `swift run`.
    static func modelsDirectory() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["SOTTO_MODELS_DIR"] {
            candidates.append(URL(fileURLWithPath: env))
        }
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("models"))
        }
        #if DEBUG
            let packageDir = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            candidates.append(packageDir.appendingPathComponent("Vendor/models"))
        #endif
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent(vadModelName).path) }
    }
}
