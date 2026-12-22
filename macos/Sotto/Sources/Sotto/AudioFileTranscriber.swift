import AVFoundation
import Foundation
import SottoCore

/// Offline audio file transcription (.m4a, .mp3, .wav, .aac, .caf, .aiff, .flac, .ogg, .mp4).
/// Decodes audio completely in memory to 16 kHz mono Float32 PCM and transcribes locally.
enum AudioFileTranscriber {
    enum TranscribeError: LocalizedError {
        case unreadableAudio(String)
        case emptyAudio

        var errorDescription: String? {
            switch self {
            case .unreadableAudio(let msg): return "Couldn't decode audio file: \(msg)"
            case .emptyAudio: return "No speech found in audio file"
            }
        }
    }

    static let supportedExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aac", "caf", "aiff", "aif", "flac", "ogg", "opus", "mp4", "mov",
    ]

    static func decodeTo16kMono(_ url: URL) async throws -> [Float] {
        // Prefer AVAssetReader (handles compressed formats like .m4a/.mp3/.aac/.mp4 reliably).
        do {
            return try await decodeWithAssetReader(url)
        } catch {
            // Fallback to AVAudioFile for raw PCM formats.
            return try decodeWithAudioFile(url)
        }
    }

    private static func decodeWithAssetReader(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else {
            throw TranscribeError.unreadableAudio("no audio track")
        }

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(AudioChunking.sampleRate),
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw TranscribeError.unreadableAudio("unsupported output format")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw TranscribeError.unreadableAudio(reader.error?.localizedDescription ?? "failed to start reader")
        }

        var samples: [Float] = []
        while reader.status == .reading {
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var length = 0
            var dataPtr: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &dataPtr)
            guard status == kCMBlockBufferNoErr, let dataPtr, length > 0 else { continue }
            let count = length / MemoryLayout<Float>.size
            dataPtr.withMemoryRebound(to: Float.self, capacity: count) { ptr in
                samples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count))
            }
        }
        if reader.status == .failed {
            throw TranscribeError.unreadableAudio(reader.error?.localizedDescription ?? "reader error")
        }
        guard !samples.isEmpty else { throw TranscribeError.emptyAudio }
        return samples
    }

    private static func decodeWithAudioFile(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let srcFormat = file.processingFormat
        guard let dstFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(AudioChunking.sampleRate),
            channels: 1,
            interleaved: false
        ),
            let converter = AVAudioConverter(from: srcFormat, to: dstFormat)
        else {
            throw TranscribeError.unreadableAudio("converter unavailable")
        }

        let chunkFrames: AVAudioFrameCount = 8192
        var samples: [Float] = []
        while file.framePosition < file.length {
            let remaining = AVAudioFrameCount(min(AVAudioFramePosition(chunkFrames), file.length - file.framePosition))
            guard let inBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: remaining) else { break }
            try file.read(into: inBuf, frameCount: remaining)
            let ratio = dstFormat.sampleRate / srcFormat.sampleRate
            let outCap = AVAudioFrameCount(Double(inBuf.frameLength) * ratio) + 64
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outCap) else { break }
            var consumed = false
            var err: NSError?
            let status = converter.convert(to: outBuf, error: &err) { _, statusPtr in
                if consumed {
                    statusPtr.pointee = .noDataNow
                    return nil
                }
                consumed = true
                statusPtr.pointee = .haveData
                return inBuf
            }
            if status == .error { throw err ?? TranscribeError.unreadableAudio("conversion failed") }
            if let ch = outBuf.floatChannelData?[0], outBuf.frameLength > 0 {
                samples.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(outBuf.frameLength)))
            }
        }
        guard !samples.isEmpty else { throw TranscribeError.emptyAudio }
        return samples
    }
}
