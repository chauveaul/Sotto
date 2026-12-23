import Foundation

/// Collects 16 kHz mono samples while recording: keeps them in RAM up to the
/// two-minute cap, drives the waveform, and notices a muted microphone.
/// Not thread-safe: the platform recorder guards it with its own lock.
public struct CaptureBuffer: Sendable {
    /// Digital silence for this long means the microphone is probably muted.
    public static let silentMicSeconds = 2.2

    public struct Update: Equatable, Sendable {
        public var levels: [Float]
        /// Set only when the muted-microphone state flips.
        public var micSilentChanged: Bool?
        /// True once, when the recording cap is reached.
        public var hitMaxDuration: Bool
    }

    public private(set) var samples: [Float] = []
    private var meter = SpectrumMeter()
    private var silentSamples = 0
    private var micSilentReported = false
    private var maxDurationReported = false
    private let maxSamples: Int

    public init(maxSamples: Int = AudioChunking.maxRecordingSamples) {
        self.maxSamples = maxSamples
    }

    public mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        meter.reset()
        silentSamples = 0
        micSilentReported = false
        maxDurationReported = false
    }

    /// Returns everything captured and frees the memory.
    public mutating func drain() -> [Float] {
        let out = samples
        samples = []
        reset()
        return out
    }

    public mutating func append(_ chunk: [Float]) -> Update {
        var update = Update(levels: [], micSilentChanged: nil, hitMaxDuration: false)

        let remaining = maxSamples - samples.count
        if remaining > 0 {
            samples.append(contentsOf: chunk.prefix(remaining))
            if samples.count >= maxSamples, !maxDurationReported {
                maxDurationReported = true
                update.hitMaxDuration = true
            }
        }
        update.levels = meter.process(chunk)

        if AudioChunking.peakAmplitude(chunk) < AudioChunking.silentMicPeakThreshold {
            silentSamples += chunk.count
            if !micSilentReported,
                silentSamples >= Int(Double(AudioChunking.sampleRate) * Self.silentMicSeconds)
            {
                micSilentReported = true
                update.micSilentChanged = true
            }
        } else {
            silentSamples = 0
            if micSilentReported {
                micSilentReported = false
                update.micSilentChanged = false
            }
        }
        return update
    }
}
