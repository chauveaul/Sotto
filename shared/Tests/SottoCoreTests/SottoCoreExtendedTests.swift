import XCTest

@testable import SottoCore

final class SottoCoreExtendedTests: XCTestCase {
    func testOfficialModelCatalogHasValidPinnedDigestsAndUrls() {
        XCTAssertEqual(OfficialModelCatalog.asrUpgrades.count, 3)
        XCTAssertEqual(OfficialModelCatalog.llmUpgrades.count, 3)
        XCTAssertEqual(OfficialModelCatalog.all.count, 6)

        let ids = Set(OfficialModelCatalog.all.map(\.id))
        XCTAssertEqual(ids.count, OfficialModelCatalog.all.count)

        let hexSet = CharacterSet(charactersIn: "0123456789abcdef")
        for spec in OfficialModelCatalog.all {
            XCTAssertTrue(spec.downloadUrl.hasPrefix("https://"), "Non-HTTPS url for \(spec.id)")
            XCTAssertEqual(spec.sha256.count, 64, "Invalid SHA-256 length for \(spec.id)")
            XCTAssertTrue(spec.sha256.lowercased().unicodeScalars.allSatisfy { hexSet.contains($0) })
            XCTAssertEqual(OfficialModelCatalog.find(id: spec.id), spec)
            XCTAssertEqual(OfficialModelCatalog.find(sha256: spec.sha256.uppercased()), spec)
        }
    }

    func testSha256HexOfFile() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // Standard NIST FIPS 180-4 test vector for "abc".
        try Data("abc".utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let hex = try OfficialModelCatalog.sha256Hex(ofFileAt: tmp)
        XCTAssertEqual(hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testVocabularyBackupRoundTripAndAndroidInterop() throws {
        let backup = VocabularyBackup(
            version: 1,
            dictionary: [DictionaryEntry("vibe rpc", "vibe-rpc")],
            snippets: [VoiceSnippet("my email", "me@example.com")],
            appStyles: [
                AppStyleRule(packageName: "com.apple.mail", label: "Mail", tone: .formal),
                AppStyleRule(packageName: "org.thoughtcrime.securesms", label: "Signal", tone: .casual),
            ]
        )

        let encoded = try VocabularyBackupCodec.encode(backup)
        XCTAssertTrue(encoded.contains("\"FORMAL\""), "Should encode uppercase tone for Android compatibility")
        XCTAssertTrue(encoded.contains("\"CASUAL\""))

        let decoded = try VocabularyBackupCodec.decode(encoded)
        XCTAssertEqual(decoded, backup)

        // Decode an exact Android-generated JSON payload (with unknown keys ignored).
        let androidJson = """
        {
          "version": 1,
          "dictionary": [{"spoken": "graphene os", "replacement": "GrapheneOS"}],
          "snippets": [{"trigger": "sig", "expansion": "Best, Alex"}],
          "appStyles": [{"packageName": "ch.protonmail.android", "label": "Proton Mail", "tone": "FORMAL"}],
          "extraAndroidField": true
        }
        """
        let fromAndroid = try VocabularyBackupCodec.decode(androidJson)
        XCTAssertEqual(fromAndroid.dictionary, [DictionaryEntry("graphene os", "GrapheneOS")])
        XCTAssertEqual(fromAndroid.snippets, [VoiceSnippet("sig", "Best, Alex")])
        XCTAssertEqual(fromAndroid.appStyles, [AppStyleRule(packageName: "ch.protonmail.android", label: "Proton Mail", tone: .formal)])
    }

    func testSmartCleanupSanitizationAndRefusalGuard() {
        XCTAssertEqual(
            SmartCleanupLogic.sanitizeLlmOutput("<think>reasoning here</think>\n\"Hello world.\""),
            "Hello world."
        )
        XCTAssertEqual(
            SmartCleanupLogic.sanitizeLlmOutput("```\nCleaned text\n```"),
            "Cleaned text"
        )
        XCTAssertTrue(SmartCleanupLogic.looksLikeConversationalRefusal("Sure, here is the cleaned text:", original: "hello"))
        XCTAssertTrue(SmartCleanupLogic.looksLikeConversationalRefusal(String(repeating: "a", count: 100), original: "hi"))
        XCTAssertFalse(SmartCleanupLogic.looksLikeConversationalRefusal("Hello, how are you?", original: "hello how are you"))

        XCTAssertTrue(SmartCleanupLogic.isUndoCommand("Delete that."))
        XCTAssertTrue(SmartCleanupLogic.isUndoCommand("undo that!"))
        XCTAssertFalse(SmartCleanupLogic.isUndoCommand("please delete that file"))

        let qwenPrompt = SmartCleanupLogic.buildCleanupSystemPrompt(
            tone: .formal,
            dictionaryTerms: ["GrapheneOS", "Sotto"],
            isQwen3: true
        )
        XCTAssertTrue(qwenPrompt.hasSuffix("/no_think"))
        XCTAssertTrue(qwenPrompt.contains("GrapheneOS, Sotto"))
    }

    func testSettingsToneLookupAndHotKeyLabel() {
        var settings = SottoSettings()
        settings.defaultTone = .natural
        #if os(Linux)
            XCTAssertEqual(settings.tone(forBundleId: "thunderbird"), .formal)
            XCTAssertEqual(settings.tone(forBundleId: "signal"), .casual)
        #else
            XCTAssertEqual(settings.tone(forBundleId: "com.apple.mail"), .formal)
            XCTAssertEqual(settings.tone(forBundleId: "com.apple.MobileSMS"), .casual)
        #endif
        XCTAssertEqual(settings.tone(forBundleId: "com.unknown.app"), .natural)
        XCTAssertEqual(HotKeySpec.defaultSpec.label, "⌃⌥D")
    }

    func testPeakAmplitudeDetectsSilence() {
        XCTAssertLessThan(AudioChunking.peakAmplitude([Float](repeating: 0, count: 512)), AudioChunking.silentMicPeakThreshold)
        XCTAssertGreaterThan(AudioChunking.peakAmplitude([0, 0.25, -0.1]), AudioChunking.silentMicPeakThreshold)
    }

    func testLiveTranscriptDiffHighlightsNewWordsAndStrikethroughCorrections() {
        let first = LiveTranscriptDiffer.build(rawTranscript: "let's ship it", previousCleaned: "")
        XCTAssertEqual(first.cleanedText, "Let's ship it")
        XCTAssertEqual(first.tokens, [LiveTranscriptToken("Let's ship it", style: .fresh)])

        let second = LiveTranscriptDiffer.build(
            rawTranscript: "let's ship it Friday actually wait make it tonight",
            previousCleaned: first.cleanedText
        )
        XCTAssertEqual(second.cleanedText, "Let's ship it tonight")
        XCTAssertEqual(second.tokens, [
            LiveTranscriptToken("Let's ship it", style: .settled),
            LiveTranscriptToken("Friday", style: .struck),
            LiveTranscriptToken("tonight", style: .fresh),
        ])

        let scratch = LiveTranscriptDiffer.build(
            rawTranscript: "tell him Tuesday scratch that tell him Wednesday",
            previousCleaned: ""
        )
        XCTAssertEqual(scratch.cleanedText, "Tell him Wednesday")
        XCTAssertEqual(scratch.tokens, [
            LiveTranscriptToken("tell him Tuesday", style: .struck),
            LiveTranscriptToken("Tell him Wednesday", style: .fresh),
        ])

        let filler = LiveTranscriptDiffer.build(rawTranscript: "hello world um", previousCleaned: "Hello world")
        XCTAssertEqual(filler.tokens, [
            LiveTranscriptToken("Hello world", style: .settled),
            LiveTranscriptToken("um", style: .struck),
        ])

        let settled = LiveTranscriptDiffer.build(
            rawTranscript: "hello world",
            previousCleaned: "Hello world",
            markAllSettled: true
        )
        XCTAssertEqual(settled.tokens, [LiveTranscriptToken("Hello world", style: .settled)])

        let retro = LiveTranscriptDiffer.build(
            rawTranscript: "So, yeah, what about fellow? Actually say filler, not fellow.",
            previousCleaned: "What about fellow?"
        )
        XCTAssertEqual(retro.cleanedText, "What about filler?")
        XCTAssertEqual(retro.tokens, [
            LiveTranscriptToken("What about", style: .settled),
            LiveTranscriptToken("fellow", style: .struck),
            LiveTranscriptToken("filler?", style: .fresh),
        ])
    }

    func testSettingsDecodesLegacyJsonWithoutLiveTranscriptionKey() throws {
        let legacyJson = """
        {"activeAsrModelId":"official-parakeet-tdt-0.6b-v3","displayPlacement":"notch"}
        """
        let decoded = try JSONDecoder().decode(SottoSettings.self, from: Data(legacyJson.utf8))
        XCTAssertEqual(decoded.activeAsrModelId, "official-parakeet-tdt-0.6b-v3")
        XCTAssertEqual(decoded.displayPlacement, .rightEdge)
        XCTAssertTrue(decoded.liveTranscription)
    }
}
