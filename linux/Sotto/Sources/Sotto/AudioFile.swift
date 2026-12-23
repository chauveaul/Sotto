import Foundation
import SottoCore
import SottoEngine

/// Decodes audio and video files to 16 kHz mono with FFmpeg, through a pipe:
/// nothing is written to disk.
enum AudioFile {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func decode(_ url: URL) async throws -> [Float] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try run(url) })
            }
        }
    }

    private static func run(_ url: URL) throws -> [Float] {
        guard let ffmpeg = Executable(ProcessInfo.processInfo.environment["SOTTO_FFMPEG"] ?? "ffmpeg") else {
            throw Failure(errorDescription: "FFmpeg isn't available")
        }
        let (status, data) = try ffmpeg.run([
            "-v", "error", "-nostdin",
            // Only this file: a playlist can't make FFmpeg open anything else.
            "-protocol_whitelist", "file,pipe", "-i", "file:\(url.path)",
            "-vn", "-ac", "1", "-ar", "\(AudioChunking.sampleRate)", "-f", "f32le", "pipe:1",
        ])
        guard status == 0 || !data.isEmpty else {
            throw Failure(errorDescription: "Couldn't read \(url.lastPathComponent)")
        }
        guard data.count >= 4 else { throw Failure(errorDescription: "No audio in \(url.lastPathComponent)") }
        var samples = [Float](repeating: 0, count: data.count / 4)
        _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return samples
    }
}
