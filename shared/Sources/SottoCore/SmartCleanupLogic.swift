import Foundation

/// Pure Swift prompt construction and output sanitization mirroring Android's
/// `SmartCleanupEngine.kt`.
public enum SmartCleanupLogic {
    public static func isQwen3(modelNameOrPath: String) -> Bool {
        modelNameOrPath.localizedCaseInsensitiveContains("qwen3")
    }

    public static func buildCleanupSystemPrompt(
        tone: StyleTone,
        dictionaryTerms: [String],
        isQwen3: Bool
    ) -> String {
        let toneHint: String
        switch tone {
        case .casual:
            toneHint = "Keep a relaxed, conversational messaging style."
        case .formal:
            toneHint = "Use crisp, professional punctuation and complete sentences."
        case .natural:
            toneHint = "Preserve the speaker's natural voice."
        }
        let vocabHint = dictionaryTerms.isEmpty
            ? ""
            : " Preserve exact spelling for these terms if mentioned: \(dictionaryTerms.prefix(20).joined(separator: ", "))."
        let noThinkSuffix = isQwen3 ? " /no_think" : ""
        return """
        You are a voice dictation cleanup filter. Clean the speaker's transcript:
        1. Remove conversational fillers (um, uh, so, yeah, like, you know).
        2. Resolve ALL self-corrections, keeping ONLY the final intended wording and removing the correction instruction itself.
        3. Fix punctuation and formatting. \(toneHint)\(vocabHint)
        Examples:
        Input: So, yeah, what about fellow? Actually say filler, not fellow.
        Output: What about filler?
        Input: Let's meet Tuesday, actually wait make it Thursday.
        Output: Let's meet Thursday.
        Input: Tell him I'm late, scratch that, tell him I'm here.
        Output: Tell him I'm here.
        Output ONLY the final cleaned text with no quotes, labels, commentary, or replies.\(noThinkSuffix)
        """
    }

    public static func buildRewritePrompts(
        selectedText: String,
        instruction: String,
        isQwen3: Bool
    ) -> (system: String, user: String) {
        let noThink = isQwen3 ? " /no_think" : ""
        let system = "You are an inline text editor. Apply the user's spoken instruction to the selected text. "
            + "Output ONLY the edited text with no quotes, markdown fences, or commentary.\(noThink)"
        let user = "Instruction: \(instruction.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
            + "Selected text:\n\(selectedText.trimmingCharacters(in: .whitespacesAndNewlines))"
        return (system, user)
    }

    public static func sanitizeLlmOutput(_ raw: String) -> String {
        var out = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip <think>...</think> blocks produced by reasoning-capable small models like Qwen3.
        let thinkRegex = NSRegularExpression("<think>[\\s\\S]*?</think>", ignoreCase: true)
        out = out.replacing(thinkRegex, literal: "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip wrapping markdown code fences if emitted.
        if out.hasPrefix("```"), out.hasSuffix("```"), out.count >= 6 {
            let lines = out.components(separatedBy: .newlines)
            if lines.count >= 3 {
                out = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // Strip leading "Output:" / "Cleaned:" label if echoed by a small model.
        let labelRegex = NSRegularExpression("^(?:output|cleaned(?:\\s+text)?)\\s*:\\s*", ignoreCase: true)
        out = out.replacing(labelRegex, literal: "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip wrapping double quotes if the model added them.
        if out.count >= 2, out.hasPrefix("\""), out.hasSuffix("\"") {
            out = String(out.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }

    public static func looksLikeConversationalRefusal(_ rewritten: String, original: String) -> Bool {
        let lower = rewritten.lowercased()
        if lower.hasPrefix("sure,") || lower.hasPrefix("here is") || lower.hasPrefix("certainly") {
            return true
        }
        return rewritten.count > Int(Double(original.count) * 2.2) + 40
    }

    /// True if the spoken utterance is a hands-free undo command ("delete that").
    public static func isUndoCommand(_ rawTranscript: String) -> Bool {
        let normalized = rawTranscript
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingTrailing([".", ",", "!", "?"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized == "delete that" || normalized == "undo that"
    }
}
