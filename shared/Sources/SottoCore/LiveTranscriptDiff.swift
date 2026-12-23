import Foundation

public struct LiveTranscriptToken: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        /// Stable words already seen in earlier live updates (muted grey).
        case settled
        /// Newly recognized or revised words (warm Sotto amber/orange).
        case fresh
        /// Self-corrected or stripped filler words (dim strikethrough).
        case struck
    }

    public let text: String
    public let style: Style

    public init(_ text: String, style: Style) {
        self.text = text
        self.style = style
    }
}

public struct LiveTranscriptSnapshot: Equatable, Sendable {
    public let tokens: [LiveTranscriptToken]
    public let cleanedText: String
    public let hasFreshTokens: Bool

    public init(tokens: [LiveTranscriptToken], cleanedText: String, hasFreshTokens: Bool) {
        self.tokens = tokens
        self.cleanedText = cleanedText
        self.hasFreshTokens = hasFreshTokens
    }
}

/// Builds styled live preview tokens (grey settled words, amber/orange new words,
/// and dim strikethroughs for self-corrections & filler words) while staying aligned
/// with FastCleanupEngine's final cleaned output.
public enum LiveTranscriptDiffer {
    private static let cleanupEngine = FastCleanupEngine()

    public static func build(
        rawTranscript: String,
        previousCleaned: String,
        options: FastCleanupOptions = FastCleanupOptions(),
        context: DictationContext = DictationContext(),
        markAllSettled: Bool = false
    ) -> LiveTranscriptSnapshot {
        let trimmedRaw = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else {
            return LiveTranscriptSnapshot(tokens: [], cleanedText: "", hasFreshTokens: false)
        }

        let cleaned = cleanupEngine.clean(trimmedRaw, options: options, context: context)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Extract inline correction markers from the raw transcript so the user can
        // see self-corrections ("Friday" -> "tonight", "scratch that") and recent fillers struck through.
        let annotations = extractCorrections(from: trimmedRaw, options: options, isPasswordField: context.isPasswordField)

        guard !cleaned.isEmpty else {
            // Only fillers or a full "scratch that" so far -> show struck raw preview.
            if !annotations.struckPrefix.isEmpty {
                return LiveTranscriptSnapshot(
                    tokens: [LiveTranscriptToken(annotations.struckPrefix, style: .struck)],
                    cleanedText: "",
                    hasFreshTokens: false
                )
            }
            return LiveTranscriptSnapshot(tokens: [], cleanedText: "", hasFreshTokens: false)
        }

        let prevWords = splitWords(previousCleaned)
        let currWords = splitWords(cleaned)
        let stableCount: Int
        if markAllSettled {
            stableCount = currWords.count
        } else {
            stableCount = commonPrefixWordCount(prevWords, currWords)
        }

        var tokens: [LiveTranscriptToken] = []

        // 1. If a "scratch that" / "never mind" dropped a leading clause, show it struck first.
        if !annotations.struckPrefix.isEmpty {
            tokens.append(LiveTranscriptToken(annotations.struckPrefix, style: .struck))
        }

        // 2. Render cleaned words, injecting inline struck words right before their replacement.
        var settledChunk: [String] = []
        var freshChunk: [String] = []

        func flushChunks() {
            if !settledChunk.isEmpty {
                tokens.append(LiveTranscriptToken(settledChunk.joined(separator: " "), style: .settled))
                settledChunk.removeAll(keepingCapacity: true)
            }
            if !freshChunk.isEmpty {
                tokens.append(LiveTranscriptToken(freshChunk.joined(separator: " "), style: .fresh))
                freshChunk.removeAll(keepingCapacity: true)
            }
        }

        var remainingInlineCorrections = annotations.inlineReplacements

        for (idx, word) in currWords.enumerated() {
            let normalizedWord = normalizeWord(word)
            if let matchIdx = remainingInlineCorrections.firstIndex(where: { normalizeWord($0.replacement) == normalizedWord }) {
                let corr = remainingInlineCorrections.remove(at: matchIdx)
                flushChunks()
                tokens.append(LiveTranscriptToken(corr.struck, style: .struck))
                freshChunk.append(word)
                continue
            }

            if idx < stableCount {
                if !freshChunk.isEmpty { flushChunks() }
                settledChunk.append(word)
            } else {
                if !settledChunk.isEmpty { flushChunks() }
                freshChunk.append(word)
            }
        }
        flushChunks()

        // 3. If a trailing hesitation filler ("um", "uh") was just spoken at the very end, show it subtly struck.
        if let trailingFiller = annotations.trailingFiller {
            tokens.append(LiveTranscriptToken(trailingFiller, style: .struck))
        }

        let hasFresh = tokens.contains { $0.style == .fresh }
        return LiveTranscriptSnapshot(tokens: tokens, cleanedText: cleaned, hasFreshTokens: hasFresh)
    }

    // MARK: - Correction & Filler Extraction

    private struct InlineReplacement {
        let struck: String
        let replacement: String
    }

    private struct CorrectionAnnotations {
        var struckPrefix: String = ""
        var inlineReplacements: [InlineReplacement] = []
        var trailingFiller: String? = nil
    }

    private static let inlineMakeItRegex = NSRegularExpression(
        "(\\b\\S+)(?:,?\\s+(?:actually|wait|no|sorry|i mean))+[,]?\\s+(?:make it|change that to|rather)\\s+(\\S+)",
        ignoreCase: true
    )

    private static let trailingHesitationRegex = NSRegularExpression(
        "(?:^|\\s)(u+m+|u+h+|e+r+m*|h+m+m*)[,.]?$",
        ignoreCase: true
    )

    private static func extractCorrections(
        from raw: String,
        options: FastCleanupOptions,
        isPasswordField: Bool
    ) -> CorrectionAnnotations {
        guard !isPasswordField else { return CorrectionAnnotations() }
        var result = CorrectionAnnotations()
        let nsRaw = raw as NSString
        let fullRange = NSRange(location: 0, length: nsRaw.length)

        // Check "scratch that" / "never mind": everything before the marker is struck.
        if let scratchMatch = FastCleanupEngine.scratchThat.firstMatch(in: raw, range: fullRange),
            scratchMatch.range.location > 0
        {
            let before = nsRaw.substring(to: scratchMatch.range.location)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingTrailing([",", "."])
            if !before.isEmpty {
                result.struckPrefix = before
            }
        }

        // Check retroactive corrections ("Actually say filler, not fellow.", "Change X to Y", etc.)
        if let retro = FastCleanupEngine.findRetroactiveCorrection(in: raw) {
            result.inlineReplacements.append(
                InlineReplacement(struck: retro.target, replacement: retro.replacement)
            )
        }

        // Check "<token> actually wait make it <replacement>" inline self-corrections.
        let matches = inlineMakeItRegex.matches(in: raw, range: fullRange)
        for m in matches where m.numberOfRanges >= 3 {
            let struck = nsRaw.substring(with: m.range(at: 1)).trimmingTrailing([",", "."])
            let repl = nsRaw.substring(with: m.range(at: 2)).trimmingTrailing([",", "."])
            if !struck.isEmpty && !repl.isEmpty {
                result.inlineReplacements.append(InlineReplacement(struck: struck, replacement: repl))
            }
        }

        // Check if the user just uttered a hesitation filler at the end.
        if options.removeFillers,
            let fillerMatch = trailingHesitationRegex.firstMatch(in: raw, range: fullRange),
            fillerMatch.numberOfRanges >= 2
        {
            result.trailingFiller = nsRaw.substring(with: fillerMatch.range(at: 1)).lowercased()
        }

        return result
    }

    /// Keeps the preview bubble compact (trailing ~3 lines) during long dictations
    /// while preserving full text for final delivery.
    public static func tail(of tokens: [LiveTranscriptToken], maxCharacters: Int) -> [LiveTranscriptToken] {
        let total = tokens.reduce(0) { $0 + $1.text.count + 1 }
        guard total > maxCharacters else { return tokens }

        var kept: [LiveTranscriptToken] = []
        var budget = maxCharacters
        for token in tokens.reversed() {
            if token.text.count <= budget {
                kept.append(token)
                budget -= (token.text.count + 1)
            } else if budget > 12 {
                let words = token.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                var tailWords: [String] = []
                var used = 0
                for w in words.reversed() {
                    if used + w.count + 1 > budget { break }
                    tailWords.append(w)
                    used += w.count + 1
                }
                if !tailWords.isEmpty {
                    let text = "… " + tailWords.reversed().joined(separator: " ")
                    kept.append(LiveTranscriptToken(text, style: token.style))
                }
                break
            } else {
                break
            }
        }
        return kept.reversed()
    }

    private static func splitWords(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func normalizeWord(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }

    private static func commonPrefixWordCount(_ a: [String], _ b: [String]) -> Int {
        let limit = min(a.count, b.count)
        var i = 0
        while i < limit && normalizeWord(a[i]) == normalizeWord(b[i]) {
            i += 1
        }
        return i
    }
}
