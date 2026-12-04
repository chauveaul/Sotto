package dev.chauveau.sotto.cleanup

import dev.chauveau.sotto.storage.CapitalizationMode
import dev.chauveau.sotto.storage.DictionaryEntry
import dev.chauveau.sotto.storage.StyleTone
import dev.chauveau.sotto.storage.VoiceSnippet

data class DictationContext(
    val textBeforeCursor: String = "",
    val packageName: String? = null,
    val isPasswordField: Boolean = false,
    val tone: StyleTone = StyleTone.NATURAL,
)

data class FastCleanupOptions(
    val removeFillers: Boolean = true,
    val smartPunctuation: Boolean = true,
    val capitalizationMode: CapitalizationMode = CapitalizationMode.AUTO,
    val dictionary: List<DictionaryEntry> = emptyList(),
    val snippets: List<VoiceSnippet> = emptyList(),
)

/**
 * Deterministic, sub-millisecond Stage 2 transcript cleanup engine.
 * Handles voice snippets, filler removal, basic self-corrections, spoken punctuation,
 * personal dictionary replacements, tone adjustments, and cursor-aware spacing.
 */
class FastCleanupEngine {

    fun clean(
        rawTranscript: String,
        options: FastCleanupOptions = FastCleanupOptions(),
        context: DictationContext = DictationContext(),
    ): String {
        val trimmed = rawTranscript.trim()
        if (trimmed.isEmpty()) return ""

        // 1. Exact voice snippet triggers take top priority (strip trailing punctuation for matching)
        val normalizedTrigger = trimmed.lowercase().trimEnd('.', ',', '!', '?').trim()
        options.snippets.firstOrNull { it.trigger.lowercase() == normalizedTrigger }?.let { snippet ->
            return applyLeadingSpace(snippet.expansion, context.textBeforeCursor)
        }

        var text = trimmed

        // 2. Spoken formatting commands
        if (options.smartPunctuation) {
            text = applySpokenPunctuation(text)
        }

        // 3. Inline snippet expansion when preceded by "insert <trigger>"
        for (snippet in options.snippets) {
            val pattern = Regex(
                """\binsert\s+${Regex.escape(snippet.trigger)}\b""",
                RegexOption.IGNORE_CASE,
            )
            text = pattern.replace(text) { snippet.expansion }
        }

        // 4. Deterministic filler stripping (keeps legitimate uses like "I like it")
        if (options.removeFillers && !context.isPasswordField) {
            text = stripFillers(text)
        }

        // 5. Simple deterministic self-correction markers
        if (!context.isPasswordField) {
            text = resolveSimpleSelfCorrections(text)
        }

        // 6. Personal dictionary replacements (longest spoken phrase first)
        text = applyDictionary(text, options.dictionary)

        // 7. Whitespace & punctuation spacing normalization
        text = normalizeSpacingAndPunctuation(text)

        // 8. Sentence capitalization & tone rules
        text = applyCapitalizationAndTone(
            input = text,
            context = context,
            smartPunctuation = options.smartPunctuation,
            capitalizationMode = options.capitalizationMode,
            dictionary = options.dictionary,
        )

        // 9. Context-aware leading space based on text before cursor
        return applyLeadingSpace(text, context.textBeforeCursor)
    }

    internal fun stripFillers(input: String): String {
        var text = input

        // Unambiguous hesitation sounds anywhere
        text = HESITATION_REGEX.replace(text, " ")

        // Conversational starter fillers at sentence boundaries
        text = LEADING_FILLER_REGEX.replace(text, "$1")

        // "like" only when clearly used as a parenthetical filler (", like,")
        text = PARENTHETICAL_LIKE_REGEX.replace(text, " ")

        // Repeated adjacent words ("the the", "I I")
        text = REPEATED_WORD_REGEX.replace(text, "$1")

        return text
    }

    internal fun resolveSimpleSelfCorrections(input: String): String {
        var text = input
        // Pattern: "<token>[,] actually wait[,] make it <replacement>" -> "<replacement>"
        text = MAKE_IT_CORRECTION_REGEX.replace(text, "$1")
        // Pattern: "scratch that" / "never mind" at start of clause drops the preceding clause
        val scratchIdx = SCRATCH_THAT_REGEX.find(text)
        if (scratchIdx != null) {
            val after = text.substring(scratchIdx.range.last + 1).trimStart(',', ' ')
            if (after.isNotEmpty()) {
                text = after
            }
        }
        return text
    }

    internal fun applySpokenPunctuation(input: String): String {
        var text = input
        text = NEW_PARAGRAPH_REGEX.replace(text, "\n\n")
        text = NEW_LINE_REGEX.replace(text, "\n")
        text = QUESTION_MARK_REGEX.replace(text, "?")
        text = EXCLAMATION_MARK_REGEX.replace(text, "!")
        text = PERIOD_WORD_REGEX.replace(text, ".")
        text = COMMA_WORD_REGEX.replace(text, ",")
        return text
    }

    internal fun applyDictionary(input: String, entries: List<DictionaryEntry>): String {
        if (entries.isEmpty()) return input
        var text = input
        val sorted = entries.sortedByDescending { it.spoken.length }
        for (entry in sorted) {
            val regex = Regex("""\b${Regex.escape(entry.spoken)}\b""", RegexOption.IGNORE_CASE)
            text = regex.replace(text) { entry.replacement }
        }
        return text
    }

    internal fun normalizeSpacingAndPunctuation(input: String): String {
        var text = input
        // Collapse horizontal whitespace while keeping explicit newlines
        text = text.replace(Regex("""[ \t]{2,}"""), " ")
        text = text.replace(Regex(""" *\n *"""), "\n")
        // Remove space before punctuation
        text = text.replace(Regex(""" +([,.;:!?])"""), "$1")
        // Ensure a single space after sentence punctuation when followed by a word
        text = text.replace(Regex("""([,.;:!?])([A-Za-z0-9])"""), "$1 $2")
        // Clean orphaned leading commas/spaces left behind by filler stripping
        text = text.replace(Regex("""^[,;\s]+"""), "")
        text = text.replace(Regex("""([.!?]\s+)[,;]\s*"""), "$1")
        return text.trim()
    }

    internal fun applyCapitalizationAndTone(
        input: String,
        context: DictationContext,
        smartPunctuation: Boolean,
        capitalizationMode: CapitalizationMode = CapitalizationMode.AUTO,
        dictionary: List<DictionaryEntry> = emptyList(),
    ): String {
        if (input.isEmpty()) return ""
        var text = input

        when (capitalizationMode) {
            CapitalizationMode.LOWERCASE -> {
                text = text.lowercase()
                // Restore explicit dictionary replacements so branded casing (e.g. GrapheneOS) stays intact
                for (entry in dictionary.sortedByDescending { it.replacement.length }) {
                    val regex = Regex("""\b${Regex.escape(entry.replacement)}\b""", RegexOption.IGNORE_CASE)
                    text = regex.replace(text) { entry.replacement }
                }
            }
            CapitalizationMode.PRESERVE -> Unit
            CapitalizationMode.AUTO -> {
                // Always capitalize standalone pronoun "i" and contractions ("i'm", "i'll", "i've", "i'd")
                text = STANDALONE_I_REGEX.replace(text) { m -> "I" + m.groupValues[1] }

                // Capitalize after sentence-ending punctuation
                text = AFTER_SENTENCE_REGEX.replace(text) { m ->
                    m.groupValues[1] + m.groupValues[2].uppercase()
                }

                val atSentenceStart = isAtSentenceStart(context.textBeforeCursor)
                val firstChar = text[0]
                if (atSentenceStart && firstChar.isLowerCase() && context.tone != StyleTone.CASUAL) {
                    text = firstChar.uppercaseChar() + text.substring(1)
                } else if (!atSentenceStart && firstChar.isUpperCase() && !isPreservedCapital(text)) {
                    // Mid-sentence continuation: lowercase first letter unless it's "I" or an acronym/dictionary word
                    text = firstChar.lowercaseChar() + text.substring(1)
                }
            }
        }

        if (smartPunctuation && !context.isPasswordField) {
            when (context.tone) {
                StyleTone.CASUAL -> {
                    // Casual messaging tone: drop a trailing lone period (keep "...", "?", "!")
                    if (text.endsWith(".") && !text.endsWith("..")) {
                        text = text.dropLast(1)
                    }
                }
                StyleTone.FORMAL -> {
                    if (text.isNotEmpty() && text.last().isLetterOrDigit()) {
                        text = "$text."
                    }
                }
                StyleTone.NATURAL -> Unit
            }
        }

        return text
    }

    internal fun applyLeadingSpace(text: String, textBeforeCursor: String): String {
        if (text.isEmpty() || textBeforeCursor.isEmpty()) return text
        val prev = textBeforeCursor.last()
        val first = text.first()
        if (prev.isWhitespace() || prev in OPENING_CHARS || first in CLOSING_PUNCTUATION) {
            return text
        }
        return " $text"
    }

    private fun isAtSentenceStart(textBeforeCursor: String): Boolean {
        val trimmed = textBeforeCursor.trimEnd()
        if (trimmed.isEmpty()) return true
        return trimmed.last() in SENTENCE_ENDERS || textBeforeCursor.endsWith("\n")
    }

    private fun isPreservedCapital(text: String): Boolean {
        val firstWord = text.takeWhile { it.isLetterOrDigit() || it == '\'' }
        if (firstWord == "I" || firstWord.startsWith("I'")) return true
        // Preserve acronyms or CamelCase / branded words (e.g. "EPFL", "GrapheneOS")
        return firstWord.count { it.isUpperCase() } >= 2
    }

    companion object {
        private val HESITATION_REGEX = Regex(
            """(?:^|(?<=\s))(?:u+m+|u+h+|e+r+m*|h+m+m*)(?:[,.]?)(?=\s|$)""",
            RegexOption.IGNORE_CASE,
        )
        private val LEADING_FILLER_REGEX = Regex(
            """(^|[.!?]\s+)(?:(?:so|well|basically|actually|you know|i mean),\s+)+""",
            RegexOption.IGNORE_CASE,
        )
        private val PARENTHETICAL_LIKE_REGEX = Regex(
            """,\s+like,\s+""",
            RegexOption.IGNORE_CASE,
        )
        private val REPEATED_WORD_REGEX = Regex(
            """\b(\w+)\s+\1\b""",
            RegexOption.IGNORE_CASE,
        )
        private val MAKE_IT_CORRECTION_REGEX = Regex(
            """\b\S+(?:,?\s+(?:actually|wait|no|sorry|i mean))+[,]?\s+(?:make it|change that to|rather)\s+(\S+)""",
            RegexOption.IGNORE_CASE,
        )
        private val SCRATCH_THAT_REGEX = Regex(
            """\b(?:scratch that|never mind|nevermind)\b""",
            RegexOption.IGNORE_CASE,
        )
        private val NEW_PARAGRAPH_REGEX = Regex("""\bnew paragraph\b""", RegexOption.IGNORE_CASE)
        private val NEW_LINE_REGEX = Regex("""\bnew line\b""", RegexOption.IGNORE_CASE)
        private val QUESTION_MARK_REGEX = Regex("""\bquestion mark\b""", RegexOption.IGNORE_CASE)
        private val EXCLAMATION_MARK_REGEX = Regex("""\bexclamation (?:mark|point)\b""", RegexOption.IGNORE_CASE)
        private val PERIOD_WORD_REGEX = Regex("""\bfull stop\b""", RegexOption.IGNORE_CASE)
        private val COMMA_WORD_REGEX = Regex("""\bcomma\b""", RegexOption.IGNORE_CASE)
        private val STANDALONE_I_REGEX = Regex("""\bi('(?:m|ll|ve|d))?\b""")
        private val AFTER_SENTENCE_REGEX = Regex("""([.!?]\s+)([a-z])""")

        private val SENTENCE_ENDERS = setOf('.', '!', '?', '\n')
        private val OPENING_CHARS = setOf('(', '[', '{', '"', '\'', '\n', '\t')
        private val CLOSING_PUNCTUATION = setOf('.', ',', '!', '?', ';', ':', ')', ']', '}')
    }
}
