import XCTest

@testable import SottoCore

/// Mirrors core-cleanup/src/test/.../FastCleanupEngineTest.kt so both apps
/// clean transcripts identically.
final class FastCleanupEngineTests: XCTestCase {
    private let engine = FastCleanupEngine()

    func testStripsHesitationFillersButKeepsLegitimateLike() {
        let out = engine.clean("um I uh really like this app", options: FastCleanupOptions(removeFillers: true))
        XCTAssertEqual(out, "I really like this app")
    }

    func testStripsParentheticalLikeAndLeadingConversationalFiller() {
        let out = engine.clean("So, we should, like, ship it today.", options: FastCleanupOptions(removeFillers: true))
        XCTAssertEqual(out, "We should ship it today.")
    }

    func testResolvesMakeItSelfCorrection() {
        XCTAssertEqual(engine.clean("let's meet at 3 actually wait make it 4"), "Let's meet at 4")
    }

    func testResolvesScratchThatCorrection() {
        XCTAssertEqual(engine.clean("tell him Tuesday scratch that tell him Wednesday"), "Tell him Wednesday")
    }

    func testResolvesRetroactiveWisprStyleCorrectionsAndLeadingFillers() {
        XCTAssertEqual(
            engine.clean("So, yeah, what about fellow? Actually say filler, not fellow."),
            "What about filler?"
        )
        XCTAssertEqual(
            engine.clean("What about fellow? Actually, not fellow, filler."),
            "What about filler?"
        )
        XCTAssertEqual(
            engine.clean("Let's deploy on Tuesday. Actually change Tuesday to Thursday."),
            "Let's deploy on Thursday."
        )
        XCTAssertEqual(
            engine.clean("Send it to John. I meant Jon, not John."),
            "Send it to Jon."
        )
    }

    func testAppliesPersonalDictionaryLongestFirst() {
        let out = engine.clean(
            "pushing vibe rpc to graphene os",
            options: FastCleanupOptions(dictionary: [
                DictionaryEntry("vibe rpc", "vibe-rpc"),
                DictionaryEntry("graphene os", "GrapheneOS"),
            ])
        )
        XCTAssertEqual(out, "Pushing vibe-rpc to GrapheneOS")
    }

    func testExpandsExactVoiceSnippetWithLeadingSpace() {
        let out = engine.clean(
            "my email.",
            options: FastCleanupOptions(snippets: [VoiceSnippet("my email", "me@example.com")]),
            context: DictationContext(textBeforeCursor: "Reach me at")
        )
        XCTAssertEqual(out, " me@example.com")
    }

    func testAddsLeadingSpaceAndLowercasesMidSentenceContinuation() {
        let out = engine.clean("Tomorrow morning", context: DictationContext(textBeforeCursor: "See you"))
        XCTAssertEqual(out, " tomorrow morning")
    }

    func testPreservesAcronymsMidSentence() {
        let out = engine.clean("EPFL campus", context: DictationContext(textBeforeCursor: "Heading to"))
        XCTAssertEqual(out, " EPFL campus")
    }

    func testAppliesCasualAndFormalToneRules() {
        XCTAssertEqual(engine.clean("On my way.", context: DictationContext(tone: .casual)), "On my way")
        XCTAssertEqual(
            engine.clean("please find the attached report", context: DictationContext(tone: .formal)),
            "Please find the attached report."
        )
    }

    func testRespectsPasswordFieldBypass() {
        let out = engine.clean(
            "um correct horse",
            options: FastCleanupOptions(removeFillers: true, smartPunctuation: true),
            context: DictationContext(isPasswordField: true, tone: .formal)
        )
        XCTAssertEqual(out, "Um correct horse")
    }

    func testSupportsLowercaseAndPreserveCapitalizationModes() {
        let lower = engine.clean(
            "Hey I am testing graphene os.",
            options: FastCleanupOptions(
                capitalizationMode: .lowercase,
                dictionary: [DictionaryEntry("graphene os", "GrapheneOS")]
            ),
            context: DictationContext(tone: .casual)
        )
        XCTAssertEqual(lower, "hey i am testing GrapheneOS")

        let preserved = engine.clean(
            "already lowercase sentence",
            options: FastCleanupOptions(capitalizationMode: .preserve),
            context: DictationContext(tone: .natural)
        )
        XCTAssertEqual(preserved, "already lowercase sentence")
    }

    func testSpokenPunctuation() {
        XCTAssertEqual(engine.clean("is it ready question mark"), "Is it ready?")
        XCTAssertEqual(engine.clean("first line new line second line"), "First line\nsecond line")
    }

    func testEmptyInput() {
        XCTAssertEqual(engine.clean("   "), "")
    }
}
