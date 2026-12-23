import SottoCore
import XCTest

@testable import SottoEngine

/// Real speech through the real models. Needs SOTTO_MODELS_DIR, and
/// SOTTO_TEST_WAV pointing at 16 kHz mono 16-bit speech with SOTTO_TEST_TEXT
/// holding some words it contains.
final class SpeechEngineTests: XCTestCase {
    private func samples() throws -> [Float] {
        let env = ProcessInfo.processInfo.environment
        guard env["SOTTO_MODELS_DIR"] != nil, let path = env["SOTTO_TEST_WAV"] else {
            throw XCTSkip("SOTTO_MODELS_DIR and SOTTO_TEST_WAV are not set")
        }
        let data = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
        // Walk the RIFF chunks to the audio data.
        func u32(_ i: Int) -> Int { (0..<4).reduce(0) { $0 | Int(data[i + $1]) << (8 * $1) } }
        var offset = 12
        while offset + 8 <= data.count {
            let size = u32(offset + 4)
            if data[offset..<offset + 4].elementsEqual("data".utf8) {
                let end = min(offset + 8 + size, data.count - 1)
                return stride(from: offset + 8, to: end, by: 2).map {
                    Float(Int16(bitPattern: UInt16(data[$0]) | UInt16(data[$0 + 1]) << 8)) / 32768
                }
            }
            offset += 8 + size + size % 2
        }
        throw XCTSkip("no audio data in \(path)")
    }

    private func assertRecognized(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        print("transcript: \(text)")
        XCTAssertFalse(text.isEmpty, file: file, line: line)
        if let expected = ProcessInfo.processInfo.environment["SOTTO_TEST_TEXT"] {
            XCTAssertTrue(
                text.lowercased().contains(expected.lowercased()), "got: \(text)", file: file, line: line)
        }
    }

    func testBundledModelTranscribesSpeech() async throws {
        let audio = try samples()
        let engine = try SpeechEngine()
        assertRecognized(await engine.transcribeRaw(audio))
        let preview = await engine.transcribePreview(audio)
        XCTAssertFalse(preview.isEmpty)
        let silence = await engine.transcribePreview([])
        XCTAssertEqual(silence, "")
    }

    @MainActor
    func testSilenceMonitorFiresAfterSpeech() async throws {
        let audio = try samples()
        let engine = try SpeechEngine()
        let stopped = expectation(description: "auto-stop")
        let monitor = try XCTUnwrap(engine.makeSilenceMonitor(minSilenceSeconds: 0.5) { stopped.fulfill() })
        for start in stride(from: 0, to: audio.count, by: 1600) {
            monitor.feed(Array(audio[start..<min(start + 1600, audio.count)]))
        }
        monitor.feed([Float](repeating: 0, count: 32_000))
        await fulfillment(of: [stopped], timeout: 20)
    }

    @MainActor
    func testSilenceAloneNeverStopsARecording() async throws {
        _ = try samples()
        let engine = try SpeechEngine()
        var fired = false
        let monitor = try XCTUnwrap(engine.makeSilenceMonitor(minSilenceSeconds: 0.5) { fired = true })
        monitor.feed([Float](repeating: 0, count: 80_000))
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertFalse(fired)
    }
}

final class ModelManagerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sotto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    private func makeArchive(files: [String]) throws -> URL {
        let model = dir.appendingPathComponent("src/some-model")
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        for name in files { try Data(name.utf8).write(to: model.appendingPathComponent(name)) }
        let archive = dir.appendingPathComponent("some-model.tar.bz2")
        let tar = try XCTUnwrap(Executable("tar"))
        let (status, _) = try tar.run([
            "-cjf", archive.path, "-C", dir.appendingPathComponent("src").path, "some-model",
        ])
        XCTAssertEqual(status, 0)
        return archive
    }

    func testImportsCustomArchive() async throws {
        let archive = try makeArchive(files: ["tokens.txt", "encoder_model.ort", "decoder_model_merged.ort"])
        let model = try await ModelManager.importAsrModel(
            from: archive, expectedSpec: nil, modelsDirectory: dir.appendingPathComponent("models"))
        XCTAssertEqual(model.kind, .moonshineV2)
        XCTAssertFalse(model.verifiedSha256)
        XCTAssertEqual(model.displayName, "some-model")
        XCTAssertTrue(FileManager.default.fileExists(atPath: model.path + "/tokens.txt"))
        ModelManager.deleteAsrModel(model, modelsDirectory: dir.appendingPathComponent("models"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.path))
    }

    func testImportsFolder() async throws {
        _ = try makeArchive(files: ["tokens.txt", "encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx"])
        let folder = dir.appendingPathComponent("src/some-model")
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("test_wavs"), withIntermediateDirectories: true)
        try Data("sound".utf8).write(to: folder.appendingPathComponent("test_wavs/a.wav"))
        let model = try await ModelManager.importAsrModel(
            from: URL(fileURLWithPath: folder.path), expectedSpec: nil, modelsDirectory: dir.appendingPathComponent("models"))
        XCTAssertEqual(model.kind, .parakeetTdt)
        XCTAssertEqual(model.displayName, "some-model")
        XCTAssertTrue(FileManager.default.fileExists(atPath: model.path + "/tokens.txt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: model.path + "/test_wavs"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path + "/test_wavs/a.wav"), "the original stays")

        let samples = try await ModelManager.importAsrModel(
            from: folder.appendingPathComponent("test_wavs"), expectedSpec: nil,
            modelsDirectory: dir.appendingPathComponent("models"))
        XCTAssertEqual(samples.displayName, "some-model")
        XCTAssertTrue(FileManager.default.fileExists(atPath: samples.path + "/tokens.txt"))

        let other = dir.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        do {
            _ = try await ModelManager.importAsrModel(
                from: other, expectedSpec: nil, modelsDirectory: dir.appendingPathComponent("models"))
            XCTFail("a folder without a model must be rejected")
        } catch let error as ModelManager.ImportError {
            guard case .unrecognizedAsrLayout = error else { return XCTFail("\(error)") }
        }
    }

    func testRejectsTamperedOfficialDownload() async throws {
        let archive = try makeArchive(files: ["tokens.txt"])
        let spec = try XCTUnwrap(OfficialModelCatalog.asrUpgrades.first)
        do {
            _ = try await ModelManager.importAsrModel(
                from: archive, expectedSpec: spec, modelsDirectory: dir.appendingPathComponent("models"))
            XCTFail("a wrong checksum must be rejected")
        } catch let error as ModelManager.ImportError {
            guard case .shaMismatch = error else { return XCTFail("\(error)") }
        }
    }

    func testRejectsUnknownLayoutAndBadArchive() async throws {
        let models = dir.appendingPathComponent("models")
        let unknown = try makeArchive(files: ["readme.txt"])
        do {
            _ = try await ModelManager.importAsrModel(from: unknown, expectedSpec: nil, modelsDirectory: models)
            XCTFail("unknown layout must be rejected")
        } catch let error as ModelManager.ImportError {
            guard case .unrecognizedAsrLayout = error else { return XCTFail("\(error)") }
        }
        let bad = dir.appendingPathComponent("bad.tar.bz2")
        try Data("not an archive".utf8).write(to: bad)
        do {
            _ = try await ModelManager.importAsrModel(from: bad, expectedSpec: nil, modelsDirectory: models)
            XCTFail("a bad archive must be rejected")
        } catch let error as ModelManager.ImportError {
            guard case .extractionFailed = error else { return XCTFail("\(error)") }
        }
    }

    func testRejectsNonGguf() async throws {
        let file = dir.appendingPathComponent("x.gguf")
        try Data("nope".utf8).write(to: file)
        do {
            _ = try await ModelManager.importLlmModel(from: file, expectedSpec: nil, modelsDirectory: dir)
            XCTFail("must be rejected")
        } catch let error as ModelManager.ImportError {
            guard case .invalidGgufHeader = error else { return XCTFail("\(error)") }
        }
    }
}

final class ExecutableTests: XCTestCase {
    func testReadsMoreThanAPipeHolds() throws {
        let (status, data) = try XCTUnwrap(Executable("head")).run(["-c", "3000000", "/dev/zero"])
        XCTAssertEqual(status, 0)
        XCTAssertEqual(data.count, 3_000_000)
    }

    func testReportsFailureAndErrorText() throws {
        let (status, data) = try XCTUnwrap(Executable("ls")).run(["/no/such/folder"], reading: .errors)
        XCTAssertNotEqual(status, 0)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("/no/such/folder"))
        XCTAssertNil(Executable("no-such-program"))
        XCTAssertThrowsError(try XCTUnwrap(Executable("/no/such/program")).run([]))
    }
}
