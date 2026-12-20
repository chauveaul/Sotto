import XCTest

@testable import SottoCore

final class AudioChunkingTests: XCTestCase {
    func testShortSegmentsShareOneChunkWithPadding() {
        let a = [Float](repeating: 0.1, count: 1_000)
        let b = [Float](repeating: 0.2, count: 2_000)
        let chunks = AudioChunking.packSegmentsIntoChunks([a, b])
        XCTAssertEqual(chunks.count, 1)
        let expected = AudioChunking.edgePadSamples * 2 + 3_000 + AudioChunking.gapSamples
        XCTAssertEqual(chunks[0].count, expected)
        XCTAssertEqual(chunks[0][AudioChunking.edgePadSamples], 0.1)
    }

    func testOversizedSegmentIsSliced() {
        let long = [Float](repeating: 0.1, count: AudioChunking.maxChunkSamples * 2 + 10)
        let chunks = AudioChunking.packSegmentsIntoChunks([long])
        XCTAssertEqual(chunks.count, 3)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= AudioChunking.maxChunkSamples + 2 * AudioChunking.edgePadSamples })
    }

    func testNormalizeBoostsQuietSpeechOnly() {
        let quiet: [Float] = [0.05, -0.05, 0.02]
        let boosted = AudioChunking.normalizeQuietSpeech(quiet)
        XCTAssertEqual(boosted[0], 0.4, accuracy: 0.001)  // capped at 8x
        let silence: [Float] = [0.001, -0.002]
        XCTAssertEqual(AudioChunking.normalizeQuietSpeech(silence), silence)
        let loud: [Float] = [0.9, -0.5]
        XCTAssertEqual(AudioChunking.normalizeQuietSpeech(loud), loud)
    }
}

final class SpectrumMeterTests: XCTestCase {
    func testSilenceStaysFlat() {
        var meter = SpectrumMeter()
        let levels = meter.process([Float](repeating: 0, count: 4_096))
        XCTAssertTrue(levels.allSatisfy { $0 == 0 })
    }

    func testToneLightsItsOwnBand() {
        var meter = SpectrumMeter(bandCount: 16)
        // 150 Hz is band 0's centre; band 15 sits at 4 kHz.
        let tone = (0..<8_192).map { Float(0.5 * sin(2 * Double.pi * 150 * Double($0) / 16_000)) }
        let levels = meter.process(tone)
        XCTAssertGreaterThan(levels[0], 0.5)
        XCTAssertGreaterThan(levels[0], levels[15] + 0.3)
    }
}
