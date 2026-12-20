import AVFoundation
import SottoCore

/// Records the default input device with AVAudioEngine, converts it to 16 kHz
/// mono Float32 (what the ASR models expect) and reports waveform levels.
/// Audio stays in memory and is handed back on stop; nothing is written to disk.
final class AudioRecorder {
    enum RecorderError: LocalizedError {
        case noInputDevice
        case unsupportedFormat

        var errorDescription: String? {
            switch self {
            case .noInputDevice: return "No microphone found"
            case .unsupportedFormat: return "The microphone format isn't supported"
            }
        }
    }

    /// Called on the main queue with bar heights in [0, 1].
    var onLevels: (([Float]) -> Void)?

    private let engine = AVAudioEngine()
    private let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: Double(AudioChunking.sampleRate),
        channels: 1,
        interleaved: false
    )!
    private var converter: AVAudioConverter?
    private let lock = NSLock()
    private var samples: [Float] = []
    private var meter = SpectrumMeter()
    private(set) var isRecording = false

    func start() throws {
        guard !isRecording else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecorderError.noInputDevice }
        guard let converter = AVAudioConverter(from: format, to: target) else { throw RecorderError.unsupportedFormat }
        self.converter = converter

        lock.lock()
        samples.removeAll(keepingCapacity: true)
        meter.reset()
        lock.unlock()

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        isRecording = true
    }

    /// Stops recording and returns everything captured.
    func stop() -> [Float] {
        guard isRecording else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRecording = false
        lock.lock()
        defer {
            samples.removeAll()
            lock.unlock()
        }
        return samples
    }

    /// Runs on the audio tap's thread.
    private func process(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = out.floatChannelData?[0], out.frameLength > 0 else { return }
        let chunk = Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))

        lock.lock()
        if samples.count + chunk.count <= AudioChunking.maxRecordingSamples {
            samples.append(contentsOf: chunk)
        }
        let levels = meter.process(chunk)
        lock.unlock()

        DispatchQueue.main.async { [weak self] in self?.onLevels?(levels) }
    }
}
