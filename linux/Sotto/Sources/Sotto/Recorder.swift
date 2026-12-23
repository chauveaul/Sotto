import CSottoAudio
import Foundation
import SottoCore

struct Microphone: Equatable {
    /// PipeWire's node name: the same after a restart or replugging.
    let id: String
    let name: String
}

/// Records 16 kHz mono audio through PipeWire, into memory only.
final class Recorder: AudioCapturing, @unchecked Sendable {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    var preferredDeviceUID: String?
    var onLevels: (([Float]) -> Void)?
    var onMicSilentChanged: ((Bool) -> Void)?
    var onMaxDurationReached: (() -> Void)?
    /// Microphones were plugged in or removed. On the main queue.
    var onDevicesChanged: (() -> Void)?
    var onChunk: (([Float]) -> Void)? {
        get { lock.withLock { chunkHandler } }
        set { lock.withLock { chunkHandler = newValue } }
    }
    private(set) var isRecording = false

    private let lock = NSLock()
    private var capture = CaptureBuffer()
    private var chunkHandler: (([Float]) -> Void)?
    private var audio: OpaquePointer?

    init() {
        var events = sotto_audio_events()
        events.context = Unmanaged.passUnretained(self).toOpaque()
        events.samples = { context, samples, count in
            let recorder = Unmanaged<Recorder>.fromOpaque(context!).takeUnretainedValue()
            recorder.received(Array(UnsafeBufferPointer(start: samples, count: count)))
        }
        events.devices_changed = { context in
            let recorder = Unmanaged<Recorder>.fromOpaque(context!).takeUnretainedValue()
            DispatchQueue.main.async { recorder.devicesChanged() }
        }
        audio = sotto_audio_new(&events)
    }

    /// True when PipeWire is running.
    var isAvailable: Bool { audio.map { sotto_audio_connect($0) } ?? false }

    var microphones: [Microphone] {
        guard let audio, sotto_audio_connect(audio) else { return [] }
        var devices = [sotto_audio_device](repeating: sotto_audio_device(), count: 32)
        let count = Int(sotto_audio_devices(audio, &devices, 32))
        return devices.prefix(count).map { device in
            func text<T>(_ field: T) -> String {
                withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            }
            return Microphone(id: text(device.name), name: text(device.description))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func start() throws {
        guard let audio, sotto_audio_connect(audio) else {
            throw Failure(errorDescription: "PipeWire isn't running, so Sotto can't hear you")
        }
        guard !microphones.isEmpty else { throw Failure(errorDescription: "No microphone found") }
        lock.withLock { capture.reset() }
        guard sotto_audio_start(audio, preferredDeviceUID) else {
            throw Failure(errorDescription: "The microphone couldn't be opened")
        }
        isRecording = true
    }

    func stop() -> [Float] {
        if let audio { sotto_audio_stop(audio) }
        isRecording = false
        return lock.withLock { capture.drain() }
    }

    func snapshotSamples() -> [Float] { lock.withLock { capture.samples } }

    func play(_ samples: [Float]) {
        if let audio { sotto_audio_play(audio, samples, samples.count) }
    }

    func shutdown() {
        sotto_audio_free(audio)
        audio = nil
    }

    private func received(_ chunk: [Float]) {
        let (update, handler) = lock.withLock { (capture.append(chunk), chunkHandler) }
        handler?(chunk)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRecording else { return }
            self.onLevels?(update.levels)
            if let silent = update.micSilentChanged { self.onMicSilentChanged?(silent) }
            if update.hitMaxDuration { self.onMaxDurationReached?() }
        }
    }

    private func devicesChanged() {
        // PipeWire moves the recording to another microphone by itself. With none
        // left, finish with what was said so far.
        if isRecording, microphones.isEmpty { onMaxDurationReached?() }
        onDevicesChanged?()
    }
}

/// Short soft cues, computed rather than shipped as files.
enum Sounds {
    static func samples(for cue: SoundCue) -> [Float] {
        switch cue {
        case .start: return tone([(1318.5, 0, 0.11)])
        case .stop: return tone([(880, 0, 0.09), (1174.7, 0.05, 0.11)])
        case .cancel: return tone([(587.3, 0, 0.10), (440, 0.07, 0.14)])
        case .error: return tone([(220, 0, 0.16), (207.7, 0.12, 0.22)])
        }
    }

    /// Notes of (frequency, start, decay), with a soft attack.
    private static func tone(_ notes: [(frequency: Double, start: Double, decay: Double)]) -> [Float] {
        let rate = 48_000.0
        let length = notes.map { $0.start + $0.decay * 2.2 }.max()!
        return (0..<Int(length * rate)).map { i in
            let time = Double(i) / rate
            var value = 0.0
            for note in notes where time >= note.start {
                let t = time - note.start
                let envelope = min(t / 0.004, 1) * exp(-t / (note.decay / 2.5))
                let phase = 2 * Double.pi * note.frequency * t
                value += (sin(phase) + 0.18 * sin(2 * phase)) * envelope
            }
            // Fade out the very end, so it can't click.
            return Float(value * 0.35 * 0.5 * min((length - time) / 0.01, 1))
        }
    }
}
