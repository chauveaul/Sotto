package dev.chauveau.sotto.cleanup

import dev.chauveau.sotto.storage.CapitalizationMode
import dev.chauveau.sotto.storage.DictionaryEntry
import dev.chauveau.sotto.storage.StyleTone
import dev.chauveau.sotto.storage.VoiceSnippet
import org.junit.Assert.assertEquals
import org.junit.Test

class FastCleanupEngineTest {

    private val engine = FastCleanupEngine()

    @Test
    fun stripsHesitationFillersButKeepsLegitimateLike() {
        val out = engine.clean(
            rawTranscript = "um I uh really like this app",
            options = FastCleanupOptions(removeFillers = true),
            context = DictationContext(),
        )
        assertEquals("I really like this app", out)
    }

    @Test
    fun stripsParentheticalLikeAndLeadingConversationalFiller() {
        val out = engine.clean(
            rawTranscript = "So, we should, like, ship it today.",
            options = FastCleanupOptions(removeFillers = true),
            context = DictationContext(),
        )
        assertEquals("We should ship it today.", out)
    }

    @Test
    fun resolvesMakeItSelfCorrection() {
        val out = engine.clean(
            rawTranscript = "let's meet at 3 actually wait make it 4",
            options = FastCleanupOptions(),
            context = DictationContext(),
        )
        assertEquals("Let's meet at 4", out)
    }

    @Test
    fun resolvesScratchThatCorrection() {
        val out = engine.clean(
            rawTranscript = "tell him Tuesday scratch that tell him Wednesday",
            options = FastCleanupOptions(),
            context = DictationContext(),
        )
        assertEquals("Tell him Wednesday", out)
    }

    @Test
    fun appliesPersonalDictionaryLongestFirst() {
        val out = engine.clean(
            rawTranscript = "pushing vibe rpc to graphene os",
            options = FastCleanupOptions(
                dictionary = listOf(
                    DictionaryEntry("vibe rpc", "vibe-rpc"),
                    DictionaryEntry("graphene os", "GrapheneOS"),
                ),
            ),
            context = DictationContext(),
        )
        assertEquals("Pushing vibe-rpc to GrapheneOS", out)
    }

    @Test
    fun expandsExactVoiceSnippetWithLeadingSpace() {
        val out = engine.clean(
            rawTranscript = "my email.",
            options = FastCleanupOptions(
                snippets = listOf(VoiceSnippet("my email", "lucas@chauveau.dev")),
            ),
            context = DictationContext(textBeforeCursor = "Reach me at"),
        )
        assertEquals(" lucas@chauveau.dev", out)
    }

    @Test
    fun addsLeadingSpaceAndLowercasesMidSentenceContinuation() {
        val out = engine.clean(
            rawTranscript = "Tomorrow morning",
            options = FastCleanupOptions(),
            context = DictationContext(textBeforeCursor = "See you"),
        )
        assertEquals(" tomorrow morning", out)
    }

    @Test
    fun preservesAcronymsMidSentence() {
        val out = engine.clean(
            rawTranscript = "EPFL campus",
            options = FastCleanupOptions(),
            context = DictationContext(textBeforeCursor = "Heading to"),
        )
        assertEquals(" EPFL campus", out)
    }

    @Test
    fun appliesCasualAndFormalToneRules() {
        val casual = engine.clean(
            rawTranscript = "On my way.",
            options = FastCleanupOptions(),
            context = DictationContext(tone = StyleTone.CASUAL),
        )
        assertEquals("On my way", casual)

        val formal = engine.clean(
            rawTranscript = "please find the attached report",
            options = FastCleanupOptions(),
            context = DictationContext(tone = StyleTone.FORMAL),
        )
        assertEquals("Please find the attached report.", formal)
    }

    @Test
    fun respectsPasswordFieldBypass() {
        val out = engine.clean(
            rawTranscript = "um correct horse",
            options = FastCleanupOptions(removeFillers = true, smartPunctuation = true),
            context = DictationContext(isPasswordField = true, tone = StyleTone.FORMAL),
        )
        assertEquals("Um correct horse", out)
    }

    @Test
    fun supportsLowercaseAndPreserveCapitalizationModes() {
        val lower = engine.clean(
            rawTranscript = "Hey I am testing graphene os.",
            options = FastCleanupOptions(
                capitalizationMode = CapitalizationMode.LOWERCASE,
                dictionary = listOf(DictionaryEntry("graphene os", "GrapheneOS")),
            ),
            context = DictationContext(tone = StyleTone.CASUAL),
        )
        assertEquals("hey i am testing GrapheneOS", lower)

        val preserved = engine.clean(
            rawTranscript = "already lowercase sentence",
            options = FastCleanupOptions(capitalizationMode = CapitalizationMode.PRESERVE),
            context = DictationContext(tone = StyleTone.NATURAL),
        )
        assertEquals("already lowercase sentence", preserved)
    }
}
