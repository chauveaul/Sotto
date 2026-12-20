import Foundation

/// Deterministic, sub-millisecond transcript cleanup: voice snippets, filler
/// removal, simple self-corrections, spoken punctuation, the personal
/// dictionary, tone and cursor-aware spacing.
///
/// A line-for-line port of core-cleanup/FastCleanupEngine.kt. Keep the two in
/// step: FastCleanupEngineTests mirrors the Android unit tests.
public struct FastCleanupEngine: Sendable {
    public init() {}

    public func clean(
        _ rawTranscript: String,
        options: FastCleanupOptions = FastCleanupOptions(),
        context: DictationContext = DictationContext()
    ) -> String {
        let trimmed = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }

        // 1. Exact voice snippet triggers take top priority.
        let normalizedTrigger = trimmed.lowercased()
            .trimmingTrailing([".", ",", "!", "?"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let snippet = options.snippets.first(where: { $0.trigger.lowercased() == normalizedTrigger }) {
            return applyLeadingSpace(snippet.expansion, textBeforeCursor: context.textBeforeCursor)
        }

        var text = trimmed

        // 2. Spoken formatting commands.
        if options.smartPunctuation {
            text = applySpokenPunctuation(text)
        }

        // 3. Inline snippet expansion when preceded by "insert <trigger>".
        for snippet in options.snippets {
            let pattern = NSRegularExpression(
                "\\binsert\\s+\(NSRegularExpression.escapedPattern(for: snippet.trigger))\\b",
                ignoreCase: true
            )
            text = text.replacing(pattern, literal: snippet.expansion)
        }

        // 4. Filler stripping (keeps legitimate uses like "I like it").
        if options.removeFillers && !context.isPasswordField {
            text = stripFillers(text)
        }

        // 5. Simple self-correction markers.
        if !context.isPasswordField {
            text = resolveSimpleSelfCorrections(text)
        }

        // 6. Personal dictionary (longest spoken phrase first).
        text = applyDictionary(text, entries: options.dictionary)

        // 7. Whitespace and punctuation spacing.
        text = normalizeSpacingAndPunctuation(text)

        // 8. Capitalization and tone.
        text = applyCapitalizationAndTone(
            text,
            context: context,
            smartPunctuation: options.smartPunctuation,
            capitalizationMode: options.capitalizationMode,
            dictionary: options.dictionary
        )

        // 9. Leading space based on the text before the cursor.
        return applyLeadingSpace(text, textBeforeCursor: context.textBeforeCursor)
    }

    func stripFillers(_ input: String) -> String {
        var text = input
        text = text.replacing(Self.hesitation, template: " ")
        text = text.replacing(Self.leadingFiller, template: "$1")
        text = text.replacing(Self.parentheticalLike, template: " ")
        text = text.replacing(Self.repeatedWord, template: "$1")
        return text
    }

    func resolveSimpleSelfCorrections(_ input: String) -> String {
        var text = input
        // "<token>[,] actually wait[,] make it <replacement>" -> "<replacement>"
        text = text.replacing(Self.makeItCorrection, template: "$1")
        // "scratch that" / "never mind" drops the preceding clause.
        if let after = text.suffix(afterFirst: Self.scratchThat) {
            let rest = after.trimmingLeading([",", " "])
            if !rest.isEmpty { text = rest }
        }
        return text
    }

    func applySpokenPunctuation(_ input: String) -> String {
        var text = input
        text = text.replacing(Self.newParagraph, literal: "\n\n")
        text = text.replacing(Self.newLine, literal: "\n")
        text = text.replacing(Self.questionMark, literal: "?")
        text = text.replacing(Self.exclamationMark, literal: "!")
        text = text.replacing(Self.periodWord, literal: ".")
        text = text.replacing(Self.commaWord, literal: ",")
        return text
    }

    func applyDictionary(_ input: String, entries: [DictionaryEntry]) -> String {
        if entries.isEmpty { return input }
        var text = input
        // Stable sort, longest first, like Kotlin's sortedByDescending.
        let sorted = entries.enumerated()
            .sorted { a, b in
                a.element.spoken.count != b.element.spoken.count
                    ? a.element.spoken.count > b.element.spoken.count
                    : a.offset < b.offset
            }
            .map(\.element)
        for entry in sorted {
            let regex = NSRegularExpression(
                "\\b\(NSRegularExpression.escapedPattern(for: entry.spoken))\\b",
                ignoreCase: true
            )
            text = text.replacing(regex, literal: entry.replacement)
        }
        return text
    }

    func normalizeSpacingAndPunctuation(_ input: String) -> String {
        var text = input
        text = text.replacing(Self.multiSpace, template: " ")
        text = text.replacing(Self.spacedNewline, template: "\n")
        text = text.replacing(Self.spaceBeforePunct, template: "$1")
        text = text.replacing(Self.punctThenWord, template: "$1 $2")
        text = text.replacing(Self.leadingOrphans, template: "")
        text = text.replacing(Self.orphanAfterSentence, template: "$1")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func applyCapitalizationAndTone(
        _ input: String,
        context: DictationContext,
        smartPunctuation: Bool,
        capitalizationMode: CapitalizationMode = .auto,
        dictionary: [DictionaryEntry] = []
    ) -> String {
        if input.isEmpty { return "" }
        var text = input

        switch capitalizationMode {
        case .lowercase:
            text = text.lowercased()
            // Restore dictionary replacements so branded casing stays intact.
            let byLength = dictionary.enumerated()
                .sorted { a, b in
                    a.element.replacement.count != b.element.replacement.count
                        ? a.element.replacement.count > b.element.replacement.count
                        : a.offset < b.offset
                }
                .map(\.element)
            for entry in byLength {
                let regex = NSRegularExpression(
                    "\\b\(NSRegularExpression.escapedPattern(for: entry.replacement))\\b",
                    ignoreCase: true
                )
                text = text.replacing(regex, literal: entry.replacement)
            }
        case .preserve:
            break
        case .auto:
            // Standalone "i" and its contractions.
            text = text.replacing(Self.standaloneI) { g in "I" + g[1] }
            // Capitalize after sentence-ending punctuation.
            text = text.replacing(Self.afterSentence) { g in g[1] + g[2].uppercased() }

            let atSentenceStart = isAtSentenceStart(context.textBeforeCursor)
            if let first = text.first {
                if atSentenceStart && first.isLowercase && context.tone != .casual {
                    text = first.uppercased() + text.dropFirst()
                } else if !atSentenceStart && first.isUppercase && !isPreservedCapital(text) {
                    // Mid-sentence continuation: lowercase unless "I" or an acronym.
                    text = first.lowercased() + text.dropFirst()
                }
            }
        }

        if smartPunctuation && !context.isPasswordField {
            switch context.tone {
            case .casual:
                // Drop a trailing lone period (keep "...", "?" and "!").
                if text.hasSuffix(".") && !text.hasSuffix("..") {
                    text.removeLast()
                }
            case .formal:
                if let last = text.last, last.isLetterOrDigit {
                    text += "."
                }
            case .natural:
                break
            }
        }

        return text
    }

    func applyLeadingSpace(_ text: String, textBeforeCursor: String) -> String {
        guard let first = text.first, let prev = textBeforeCursor.last else { return text }
        if prev.isWhitespace || Self.openingChars.contains(prev) || Self.closingPunctuation.contains(first) {
            return text
        }
        return " " + text
    }

    private func isAtSentenceStart(_ textBeforeCursor: String) -> Bool {
        let trimmed = textBeforeCursor.trimmingTrailingWhitespace()
        guard let last = trimmed.last else { return true }
        return Self.sentenceEnders.contains(last) || textBeforeCursor.hasSuffix("\n")
    }

    private func isPreservedCapital(_ text: String) -> Bool {
        let firstWord = String(text.prefix { $0.isLetterOrDigit || $0 == "'" })
        if firstWord == "I" || firstWord.hasPrefix("I'") { return true }
        // Acronyms and branded words ("EPFL", "GrapheneOS").
        return firstWord.filter(\.isUppercase).count >= 2
    }

    // MARK: Patterns (same as the Kotlin companion object)

    static let hesitation = NSRegularExpression(
        "(?:^|(?<=\\s))(?:u+m+|u+h+|e+r+m*|h+m+m*)(?:[,.]?)(?=\\s|$)", ignoreCase: true)
    static let leadingFiller = NSRegularExpression(
        "(^|[.!?]\\s+)(?:(?:so|well|basically|actually|you know|i mean),\\s+)+", ignoreCase: true)
    static let parentheticalLike = NSRegularExpression(",\\s+like,\\s+", ignoreCase: true)
    static let repeatedWord = NSRegularExpression("\\b(\\w+)\\s+\\1\\b", ignoreCase: true)
    static let makeItCorrection = NSRegularExpression(
        "\\b\\S+(?:,?\\s+(?:actually|wait|no|sorry|i mean))+[,]?\\s+(?:make it|change that to|rather)\\s+(\\S+)",
        ignoreCase: true)
    static let scratchThat = NSRegularExpression("\\b(?:scratch that|never mind|nevermind)\\b", ignoreCase: true)
    static let newParagraph = NSRegularExpression("\\bnew paragraph\\b", ignoreCase: true)
    static let newLine = NSRegularExpression("\\bnew line\\b", ignoreCase: true)
    static let questionMark = NSRegularExpression("\\bquestion mark\\b", ignoreCase: true)
    static let exclamationMark = NSRegularExpression("\\bexclamation (?:mark|point)\\b", ignoreCase: true)
    static let periodWord = NSRegularExpression("\\bfull stop\\b", ignoreCase: true)
    static let commaWord = NSRegularExpression("\\bcomma\\b", ignoreCase: true)
    static let standaloneI = NSRegularExpression("\\bi('(?:m|ll|ve|d))?\\b")
    static let afterSentence = NSRegularExpression("([.!?]\\s+)([a-z])")

    static let multiSpace = NSRegularExpression("[ \\t]{2,}")
    static let spacedNewline = NSRegularExpression(" *\\n *")
    static let spaceBeforePunct = NSRegularExpression(" +([,.;:!?])")
    static let punctThenWord = NSRegularExpression("([,.;:!?])([A-Za-z0-9])")
    static let leadingOrphans = NSRegularExpression("^[,;\\s]+")
    static let orphanAfterSentence = NSRegularExpression("([.!?]\\s+)[,;]\\s*")

    static let sentenceEnders: Set<Character> = [".", "!", "?", "\n"]
    static let openingChars: Set<Character> = ["(", "[", "{", "\"", "'", "\n", "\t"]
    static let closingPunctuation: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}"]
}
