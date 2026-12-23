import Foundation

/// Audio helpers shared by the recorder and the recognizer. Ports of the
/// companion functions in core-audio (AudioCaptureController.kt and
/// SileroVadProcessor.kt), with the same constants.
public enum AudioChunking {
    public static let sampleRate = 16_000
    /// 24 s ceiling, under the 30 s the ASR models accept in one pass.
    public static let maxChunkSamples = sampleRate * 24
    /// Under 200 ms of detected speech, fall back to the raw recording.
    public static let minSpeechSamples = sampleRate / 5
    /// Two-minute recording cap, as on Android.
    public static let maxRecordingSamples = sampleRate * 120

    static let edgePadSamples = Int(Float(sampleRate) * 0.20)
    static let gapSamples = Int(Float(sampleRate) * 0.16)

    /// Packs speech segments into ASR-safe chunks of at most `maxChunkSamples`,
    /// with 200 ms of padding at each end and 160 ms between segments.
    /// Oversized segments are sliced at the limit first.
    public static func packSegmentsIntoChunks(
        _ segments: [[Float]],
        maxChunkSamples: Int = maxChunkSamples
    ) -> [[Float]] {
        if segments.isEmpty { return [] }
        var normalized: [[Float]] = []
        for seg in segments {
            if seg.count <= maxChunkSamples {
                normalized.append(seg)
            } else {
                var offset = 0
                while offset < seg.count {
                    let end = min(offset + maxChunkSamples, seg.count)
                    normalized.append(Array(seg[offset..<end]))
                    offset = end
                }
            }
        }

        var chunks: [[Float]] = []
        var group: [[Float]] = []
        var groupSamples = 0
        for seg in normalized {
            let extra = group.isEmpty ? seg.count : gapSamples + seg.count
            if !group.isEmpty && groupSamples + extra > maxChunkSamples {
                chunks.append(joinWithPadding(group))
                group.removeAll()
                groupSamples = 0
            }
            group.append(seg)
            groupSamples += group.count == 1 ? seg.count : gapSamples + seg.count
        }
        if !group.isEmpty { chunks.append(joinWithPadding(group)) }
        return chunks
    }

    static func joinWithPadding(_ segments: [[Float]]) -> [Float] {
        let total = segments.reduce(0) { $0 + $1.count }
        if total == 0 { return [] }
        var out = [Float](repeating: 0, count: edgePadSamples * 2 + total + gapSamples * (segments.count - 1))
        var pos = edgePadSamples
        for (i, seg) in segments.enumerated() {
            out.replaceSubrange(pos..<(pos + seg.count), with: seg)
            pos += seg.count
            if i < segments.count - 1 { pos += gapSamples }
        }
        return out
    }

    /// Gently normalizes quiet speech toward a 0.85 peak, at most +18 dB (8x),
    /// and leaves near-silence and already-loud clips alone.
    public static func normalizeQuietSpeech(_ samples: [Float]) -> [Float] {
        if samples.isEmpty { return samples }
        var peak: Float = 0
        for s in samples { peak = max(peak, abs(s)) }
        if peak < 0.008 || peak >= 0.80 { return samples }
        let gain = min(0.85 / peak, 8.0)
        return samples.map { min(max($0 * gain, -0.98), 0.98) }
    }

    /// Peak absolute amplitude of a sample buffer (used for muted-mic detection).
    public static func peakAmplitude(_ samples: [Float]) -> Float {
        var peak: Float = 0
        for s in samples {
            let a = abs(s)
            if a > peak { peak = a }
        }
        return peak
    }

    /// True when the signal is effectively digital silence (e.g. hardware muted mic).
    public static let silentMicPeakThreshold: Float = 0.0015
}
