import AppKit
import Foundation
import SottoCore

/// Handles offline model imports, SHA-256 verification against OfficialModelCatalog,
/// extraction of `.tar.bz2` ASR archives, and deletion. Zero network requests:
/// clicking Download simply hands the official HTTPS URL to the user's browser.
enum ModelManager {
    enum ImportError: LocalizedError {
        case shaMismatch(expected: String, actual: String)
        case extractionFailed(String)
        case unrecognizedAsrLayout
        case invalidGgufHeader

        var errorDescription: String? {
            switch self {
            case .shaMismatch(let expected, let actual):
                return "SHA-256 mismatch. Expected \(expected.prefix(12))…, got \(actual.prefix(12))…. Re-download the file."
            case .extractionFailed(let msg):
                return "Could not extract archive: \(msg)"
            case .unrecognizedAsrLayout:
                return "Archive does not contain a supported Moonshine v2 or Parakeet TDT model (tokens.txt + encoder/decoder)."
            case .invalidGgufHeader:
                return "Selected file is not a valid GGUF model."
            }
        }
    }

    @MainActor
    static func openDownloadInBrowser(_ spec: OfficialModelSpec) {
        guard let url = URL(string: spec.downloadUrl) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Imports an ASR model archive (`.tar.bz2` or extracted directory) with SHA-256 verification.
    static func importAsrModel(
        from sourceURL: URL,
        expectedSpec: OfficialModelSpec?
    ) async throws -> InstalledAsrModel {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var isDir: ObjCBool = false
            fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir)

            let sha: String
            let matchedSpec: OfficialModelSpec?
            let verified: Bool
            let sizeBytes: Int64

            if isDir.boolValue {
                sha = ""
                matchedSpec = expectedSpec
                verified = false
                sizeBytes = directorySize(sourceURL)
            } else {
                sha = try OfficialModelCatalog.sha256Hex(ofFileAt: sourceURL)
                let attrs = try fm.attributesOfItem(atPath: sourceURL.path)
                sizeBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                if let expected = expectedSpec {
                    if sha.caseInsensitiveCompare(expected.sha256) != .orderedSame {
                        throw ImportError.shaMismatch(expected: expected.sha256, actual: sha)
                    }
                    matchedSpec = expected
                    verified = true
                } else if let found = OfficialModelCatalog.find(sha256: sha), found.stage == .asr {
                    matchedSpec = found
                    verified = true
                } else {
                    matchedSpec = nil
                    verified = false
                }
            }

            let id = matchedSpec?.id ?? "custom-asr-\(UUID().uuidString.prefix(8))"
            let destRoot = SettingsStore.modelsDirectory.appendingPathComponent("asr/\(id)", isDirectory: true)
            try? fm.removeItem(at: destRoot)
            try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)

            if isDir.boolValue {
                try fm.copyItem(at: sourceURL, to: destRoot.appendingPathComponent(sourceURL.lastPathComponent))
            } else {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                proc.arguments = ["-xf", sourceURL.path, "-C", destRoot.path]
                let errPipe = Pipe()
                proc.standardError = errPipe
                try proc.run()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else {
                    let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "tar failed"
                    try? fm.removeItem(at: destRoot)
                    throw ImportError.extractionFailed(msg.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }

            guard let (modelDir, detectedKind) = locateAsrDirectory(in: destRoot) else {
                try? fm.removeItem(at: destRoot)
                throw ImportError.unrecognizedAsrLayout
            }

            // Strip sample test_wavs if present.
            try? fm.removeItem(at: modelDir.appendingPathComponent("test_wavs"))

            let finalSize = sizeBytes > 0 ? sizeBytes : directorySize(modelDir)
            let displayName = matchedSpec?.displayName
                ?? sourceURL.deletingPathExtension().deletingPathExtension().lastPathComponent
            return InstalledAsrModel(
                id: id,
                displayName: displayName,
                kind: matchedSpec?.asrKind ?? detectedKind,
                isBundled: false,
                path: modelDir.path,
                sizeBytes: finalSize,
                sha256: sha,
                catalogId: matchedSpec?.id,
                verifiedSha256: verified
            )
        }.value
    }

    /// Imports a local `.gguf` LLM model with SHA-256 verification.
    static func importLlmModel(
        from sourceURL: URL,
        expectedSpec: OfficialModelSpec?
    ) async throws -> InstalledLlmModel {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            // Verify GGUF magic bytes ("GGUF").
            let handle = try FileHandle(forReadingFrom: sourceURL)
            let header = handle.readData(ofLength: 4)
            try? handle.close()
            guard header == Data("GGUF".utf8) else {
                throw ImportError.invalidGgufHeader
            }

            let sha = try OfficialModelCatalog.sha256Hex(ofFileAt: sourceURL)
            let matchedSpec: OfficialModelSpec?
            let verified: Bool
            if let expected = expectedSpec {
                if sha.caseInsensitiveCompare(expected.sha256) != .orderedSame {
                    throw ImportError.shaMismatch(expected: expected.sha256, actual: sha)
                }
                matchedSpec = expected
                verified = true
            } else if let found = OfficialModelCatalog.find(sha256: sha), found.stage == .llm {
                matchedSpec = found
                verified = true
            } else {
                matchedSpec = nil
                verified = false
            }

            let id = matchedSpec?.id ?? "custom-llm-\(UUID().uuidString.prefix(8))"
            let llmDir = SettingsStore.modelsDirectory.appendingPathComponent("llm", isDirectory: true)
            try fm.createDirectory(at: llmDir, withIntermediateDirectories: true)
            let destFile = llmDir.appendingPathComponent(matchedSpec?.fileName ?? sourceURL.lastPathComponent)
            if fm.fileExists(atPath: destFile.path) {
                try fm.removeItem(at: destFile)
            }
            try fm.copyItem(at: sourceURL, to: destFile)

            let attrs = try fm.attributesOfItem(atPath: destFile.path)
            let sizeBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let displayName = matchedSpec?.displayName ?? sourceURL.deletingPathExtension().lastPathComponent

            return InstalledLlmModel(
                id: id,
                displayName: displayName,
                filePath: destFile.path,
                sizeBytes: sizeBytes,
                sha256: sha,
                catalogId: matchedSpec?.id,
                verifiedSha256: verified
            )
        }.value
    }

    static func deleteAsrModel(_ model: InstalledAsrModel) {
        guard !model.isBundled else { return }
        let root = SettingsStore.modelsDirectory.appendingPathComponent("asr/\(model.id)", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(atPath: model.path)
    }

    static func deleteLlmModel(_ model: InstalledLlmModel) {
        try? FileManager.default.removeItem(atPath: model.filePath)
    }

    private static func locateAsrDirectory(in root: URL) -> (URL, AsrModelKind)? {
        let fm = FileManager.default
        if let kind = inspectAsrDir(root) { return (root, kind) }
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return nil }
        for case let url as URL in enumerator {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if let kind = inspectAsrDir(url) { return (url, kind) }
        }
        return nil
    }

    private static func inspectAsrDir(_ dir: URL) -> AsrModelKind? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: dir.path), items.contains("tokens.txt") else {
            return nil
        }
        if items.contains("encoder_model.ort") && items.contains("decoder_model_merged.ort") {
            return .moonshineV2
        }
        let hasEnc = items.contains { $0.hasPrefix("encoder") && $0.hasSuffix(".onnx") }
        let hasDec = items.contains { $0.hasPrefix("decoder") && $0.hasSuffix(".onnx") }
        let hasJoin = items.contains { $0.hasPrefix("joiner") && $0.hasSuffix(".onnx") }
        if hasEnc && hasDec && hasJoin {
            return .parakeetTdt
        }
        return nil
    }

    private static func directorySize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
