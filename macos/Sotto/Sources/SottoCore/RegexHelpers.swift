import Foundation

// NSRegularExpression (ICU) supports the look-behinds and case-insensitive
// flags the Kotlin patterns use, so the port can keep them as written.

extension NSRegularExpression {
    convenience init(_ pattern: String, ignoreCase: Bool = false) {
        // The patterns are constants; a typo should fail loudly in tests.
        // swiftlint:disable:next force_try
        try! self.init(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
    }
}

extension String {
    var fullNSRange: NSRange { NSRange(location: 0, length: (self as NSString).length) }

    /// Replaces every match using an ICU template such as "$1".
    func replacing(_ regex: NSRegularExpression, template: String) -> String {
        regex.stringByReplacingMatches(in: self, options: [], range: fullNSRange, withTemplate: template)
    }

    /// Replaces every match with a literal string (no "$" or "\" expansion).
    func replacing(_ regex: NSRegularExpression, literal: String) -> String {
        replacing(regex, template: NSRegularExpression.escapedTemplate(for: literal))
    }

    /// Replaces every match with the result of `transform`, which receives the
    /// match's groups (index 0 is the whole match; an unmatched group is "").
    func replacing(_ regex: NSRegularExpression, transform: ([String]) -> String) -> String {
        let ns = self as NSString
        var out = ""
        var last = 0
        for m in regex.matches(in: self, options: [], range: fullNSRange) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let groups = (0..<m.numberOfRanges).map { i -> String in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
            out += transform(groups)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// The text after the first match, or nil when there is none.
    func suffix(afterFirst regex: NSRegularExpression) -> String? {
        guard let m = regex.firstMatch(in: self, options: [], range: fullNSRange) else { return nil }
        return (self as NSString).substring(from: m.range.location + m.range.length)
    }

    func trimmingTrailing(_ set: Set<Character>) -> String {
        var s = Substring(self)
        while let c = s.last, set.contains(c) { s = s.dropLast() }
        return String(s)
    }

    func trimmingLeading(_ set: Set<Character>) -> String {
        var s = Substring(self)
        while let c = s.first, set.contains(c) { s = s.dropFirst() }
        return String(s)
    }

    func trimmingTrailingWhitespace() -> String {
        var s = Substring(self)
        while let c = s.last, c.isWhitespace { s = s.dropLast() }
        return String(s)
    }
}

extension Character {
    var isLetterOrDigit: Bool { isLetter || isNumber }
}
