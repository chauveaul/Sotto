import Foundation

/// Turns live 16 kHz audio into a handful of bar heights for the recording
/// waveform: the energy of speech frequency bands from 150 Hz to 4 kHz,
/// log-spaced, each measured with a Goertzel filter. Pure Swift so it runs in
/// unit tests; at 16 bands over 512-sample frames it costs well under 1% CPU.
public struct SpectrumMeter: Sendable {
    public let bandCount: Int
    public let sampleRate: Double
    public private(set) var levels: [Float]

    private let coefficients: [Float]
    private let frameSize = 512
    private var pending: [Float] = []
    /// Bars rise fast and fall slowly, like a VU meter.
    private let attack: Float = 0.6
    private let release: Float = 0.18

    public init(bandCount: Int = 16, sampleRate: Double = 16_000, lowHz: Double = 150, highHz: Double = 4_000) {
        self.bandCount = bandCount
        self.sampleRate = sampleRate
        self.levels = Array(repeating: 0, count: bandCount)
        let ratio = pow(highHz / lowHz, 1 / Double(max(bandCount - 1, 1)))
        self.coefficients = (0..<bandCount).map { i in
            let f = lowHz * pow(ratio, Double(i))
            return Float(2 * cos(2 * Double.pi * f / sampleRate))
        }
    }

    /// Feeds samples of any length and returns the current levels in [0, 1].
    public mutating func process(_ samples: [Float]) -> [Float] {
        pending.append(contentsOf: samples)
        while pending.count >= frameSize {
            let frame = Array(pending.prefix(frameSize))
            pending.removeFirst(frameSize)
            update(with: frame)
        }
        return levels
    }

    public mutating func reset() {
        pending.removeAll()
        levels = Array(repeating: 0, count: bandCount)
    }

    private mutating func update(with frame: [Float]) {
        let n = Float(frame.count)
        for (i, coeff) in coefficients.enumerated() {
            var s1: Float = 0
            var s2: Float = 0
            for x in frame {
                let s0 = x + coeff * s1 - s2
                s2 = s1
                s1 = s0
            }
            let power = max(s1 * s1 + s2 * s2 - coeff * s1 * s2, 0)
            let magnitude = sqrt(power) / (n / 2)
            // Map roughly -60 dB...-6 dB onto 0...1.
            let db = 20 * log10(max(magnitude, 1e-6))
            let target = min(max((db + 60) / 54, 0), 1)
            let k = target > levels[i] ? attack : release
            levels[i] += (target - levels[i]) * k
        }
    }
}
