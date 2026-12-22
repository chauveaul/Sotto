import AVFoundation
import AudioToolbox
import CoreAudio
import SottoCore

/// Records audio with AVAudioEngine, converts to 16 kHz mono Float32, streams
/// waveform levels and live chunks (for real-time Silero VAD auto-stop), warns on
/// muted/silent microphones, handles hardware device switches cleanly, and stops
/// gracefully at the 2-minute recording cap. Audio stays in RAM only.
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
    /// Called on a background audio thread with each 16 kHz mono Float32 chunk.
    var onChunk: (([Float]) -> Void)?
    /// Called on the main queue when sustained digital silence (>2.2s) is detected or clears.
    var onMicSilentChanged: ((Bool) -> Void)?
    /// Called on the main queue when the 2-minute recording cap is reached.
    var onMaxDurationReached: (() -> Void)?

    /// Optional CoreAudio device UID to record from (nil = system default).
    var preferredDeviceUID: String?

    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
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
    private var silentSamplesCount = 0
    private var micSilentReported = false
    private var maxDurationReported = false
    private(set) var isRecording = false

    func start() throws {
        guard !isRecording else { return }

        lock.lock()
        samples.removeAll(keepingCapacity: true)
        meter.reset()
        silentSamplesCount = 0
        micSilentReported = false
        maxDurationReported = false
        lock.unlock()

        try startEngine(fresh: true)
        isRecording = true
    }

    /// Returns a thread-safe snapshot of samples recorded so far (for live preview).
    func snapshotSamples() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }

    /// Stops recording and returns everything captured.
    func stop() -> [Float] {
        guard isRecording else { return [] }
        isRecording = false
        teardownEngine()
        lock.lock()
        defer {
            samples.removeAll()
            silentSamplesCount = 0
            micSilentReported = false
            maxDurationReported = false
            lock.unlock()
        }
        return samples
    }

    private func startEngine(fresh: Bool) throws {
        teardownEngine()
        let eng = AVAudioEngine()

        // Apply preferred input device before querying outputFormat.
        if let uid = preferredDeviceUID, let devID = AudioDeviceManager.deviceID(forUID: uid),
            let unit = eng.inputNode.audioUnit
        {
            var id = devID
            AudioUnitSetProperty(
                unit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &id,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }

        let input = eng.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecorderError.noInputDevice }
        guard let conv = AVAudioConverter(from: format, to: target) else { throw RecorderError.unsupportedFormat }

        self.converter = conv
        self.engine = eng

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.process(buffer)
        }

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: eng,
            queue: .main
        ) { [weak self] _ in
            self?.handleConfigurationChange()
        }

        eng.prepare()
        do {
            try eng.start()
        } catch {
            teardownEngine()
            throw error
        }
    }

    private func teardownEngine() {
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
            configObserver = nil
        }
        if let eng = engine {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
            eng.reset()
        }
        engine = nil
        converter = nil
    }

    private func handleConfigurationChange() {
        guard isRecording else { return }
        // Hardware mic switched (e.g. AirPods connected/disconnected); seamlessly rebuild engine
        // while keeping already-recorded samples in memory.
        do {
            try startEngine(fresh: false)
        } catch {
            // If no input device remains, finish gracefully with what we captured.
            onMaxDurationReached?()
        }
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

        let peak = AudioChunking.peakAmplitude(chunk)
        var silentStateChanged: Bool?
        var hitMaxDuration = false

        lock.lock()
        let remaining = AudioChunking.maxRecordingSamples - samples.count
        if remaining > 0 {
            let toAppend = chunk.count <= remaining ? chunk : Array(chunk.prefix(remaining))
            samples.append(contentsOf: toAppend)
            if samples.count >= AudioChunking.maxRecordingSamples, !maxDurationReported {
                maxDurationReported = true
                hitMaxDuration = true
            }
        }
        let levels = meter.process(chunk)

        if peak < AudioChunking.silentMicPeakThreshold {
            silentSamplesCount += chunk.count
            // 2.2 seconds of digital silence -> warn user mic may be muted.
            if !micSilentReported, silentSamplesCount >= Int(Double(AudioChunking.sampleRate) * 2.2) {
                micSilentReported = true
                silentStateChanged = true
            }
        } else {
            silentSamplesCount = 0
            if micSilentReported {
                micSilentReported = false
                silentStateChanged = false
            }
        }
        lock.unlock()

        onChunk?(chunk)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onLevels?(levels)
            if let silent = silentStateChanged {
                self.onMicSilentChanged?(silent)
            }
            if hitMaxDuration {
                self.onMaxDurationReached?()
            }
        }
    }
}
