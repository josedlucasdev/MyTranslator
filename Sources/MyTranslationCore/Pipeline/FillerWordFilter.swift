import Foundation

/// Context-aware filter that removes spoken vocal hesitations, parenthetical discourse fillers,
/// and accidental word stutters in English and Spanish without breaking valid grammar.
public enum FillerWordFilter {
    private static let universalParentheticalHesitationRegex = try! NSRegularExpression(
        pattern: #"(?i),\s*\b(?:u+m+|u+h+|uh[\s-]huh|e+r+m+|e+h+|e+m+|h+m+|m+m+|a+h+|aj[áa])\b\s*,"#
    )
    private static let universalHesitationRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:u+m+|u+h+|uh[\s-]huh|e+r+m+|e+h+|e+m+|h+m+|m+m+|a+h+|aj[áa])\b"#
    )
    private static let englishStandaloneErRegex = try! NSRegularExpression(
        pattern: #"(?:^|[,;\s])\ber\b(?=[,;.?!\s]|$)"#
    )

    // English multi-word pause-bounded discourse fillers
    private static let enMultiWordRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:^|(?<=[,;.?!\s]))(?:you know|y'know|i mean|to be honest|if you will|you see|sort of|kind of)(?:\s*[,…]+|(?=$|[.?!]))"#
    )
    private static let enMidCommaMultiWordRegex = try! NSRegularExpression(
        pattern: #"(?i),\s*(?:you know|y'know|i mean|to be honest|if you will|you see|sort of|kind of)\s*,"#
    )

    // Spanish multi-word fillers
    private static let esParentheticalOSeaRegex = try! NSRegularExpression(
        pattern: #"(?i),\s*\b(?:o\s+sea|osea)\b\s*,"#
    )
    private static let esOSeaRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:o\s+sea|osea)\b"#
    )
    private static let esMultiWordRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:(?:,\s*|\b)por así decirlo\b(?:\s*,)?|(?:,\s*)?\bes decir\b\s*,|^\s*a ver\s*,)"#
    )
    private static let esTrailingQuestionTagRegex = try! NSRegularExpression(
        pattern: #"(?i),?\s*(?:¿\s*)?(?:me entiendes|me explico|sabes|verdad|no)\s*\?$"#
    )

    // English comma/pause-bounded single-word fillers (loops up to 3x for chains like "Um, like, well, ...")
    private static let enLeadingSingleRegex = try! NSRegularExpression(
        pattern: #"(?i)^(?:[,;\s]*)(?:like|well|so|right|basically|actually|literally|honestly)\s*(?:,+|\.{3}|…)\s*"#
    )
    private static let enMidSingleRegex = try! NSRegularExpression(
        pattern: #"(?i),\s*(?:like|well|right|basically|actually|literally|honestly)\s*,"#
    )
    private static let enTrailingSingleRegex = try! NSRegularExpression(
        pattern: #"(?i),\s*(?:right|like)\s*([.?!]?)$"#
    )

    // Spanish comma/pause-bounded single-word fillers
    private static let esLeadingSingleRegex = try! NSRegularExpression(
        pattern: #"(?i)^(?:[,;\s]*)(?:este|bueno|pues|entonces|digamos|nada|mira)\s*(?:,+|\.{3}|…)\s*"#
    )
    private static let esMidSingleRegex = try! NSRegularExpression(
        pattern: #"(?i),\s*(?:este|bueno|pues|digamos|tipo|sabes|verdad)\s*,"#
    )
    private static let esTrailingSingleRegex = try! NSRegularExpression(
        pattern: #"(?i),\s*(?:verdad|no|sabes|eh)\s*([.?!]?)$"#
    )

    // Accidental consecutive duplicate word stutters ("I I think", "yo yo creo")
    private static let stutterRegex = try! NSRegularExpression(
        pattern: #"(?i)\b([\p{L}']{1,14})(?:[\s,]+)\1\b"#
    )

    private static let multiSpaceRegex = try! NSRegularExpression(pattern: #"\s{2,}"#)
    private static let spaceBeforePunctRegex = try! NSRegularExpression(pattern: #"\s+([,.;:?!])"#)
    private static let multiCommaRegex = try! NSRegularExpression(pattern: #"(?:,\s*){2,}"#)
    private static let commaBeforeTerminalRegex = try! NSRegularExpression(pattern: #",\s*([.?!])"#)
    private static let strayLeadingRegex = try! NSRegularExpression(pattern: #"^[\s,.;:—–\-]+"#)

    public static func clean(_ text: String, languageCode: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let hadLeadingUppercase = firstLetterIsUppercase(trimmed)
        let baseLang = languageCode.lowercased().split(separator: "-").first.map(String.init) ?? ""
        var out = trimmed

        // Pass 1: Vocal hesitations in both languages (strip paired parenthetical commas first)
        out = replace(universalParentheticalHesitationRegex, in: out, with: " ")
        out = replace(universalHesitationRegex, in: out, with: " ")
        if baseLang == "en" || baseLang.isEmpty {
            out = replace(englishStandaloneErRegex, in: out, with: " ")
        }

        // Normalize stray spacing/commas briefly so chained fillers align cleanly at start or commas
        out = replace(strayLeadingRegex, in: out, with: "")

        // Pre-strip leading comma-bounded single-word fillers before mid-comma multi-word fillers consume the comma
        for _ in 0..<2 {
            let prev = out
            if baseLang == "en" {
                out = replace(enLeadingSingleRegex, in: out, with: "")
            } else if baseLang == "es" {
                out = replace(esLeadingSingleRegex, in: out, with: "")
            } else {
                out = replace(enLeadingSingleRegex, in: out, with: "")
                out = replace(esLeadingSingleRegex, in: out, with: "")
            }
            out = replace(strayLeadingRegex, in: out, with: "")
            if out == prev { break }
        }

        // Pass 2: Multi-word discourse fillers
        if baseLang == "en" {
            out = replace(enMidCommaMultiWordRegex, in: out, with: " ")
            for _ in 0..<3 {
                let updated = replace(enMultiWordRegex, in: out, with: "")
                if updated == out { break }
                out = updated
            }
        } else if baseLang == "es" {
            out = replace(esParentheticalOSeaRegex, in: out, with: " ")
            out = replace(esOSeaRegex, in: out, with: " ")
            out = replace(esMultiWordRegex, in: out, with: " ")
            out = replace(esTrailingQuestionTagRegex, in: out, with: "?")
        } else {
            out = replace(enMidCommaMultiWordRegex, in: out, with: " ")
            out = replace(enMultiWordRegex, in: out, with: "")
            out = replace(esParentheticalOSeaRegex, in: out, with: " ")
            out = replace(esOSeaRegex, in: out, with: " ")
            out = replace(esMultiWordRegex, in: out, with: " ")
        }

        out = replace(strayLeadingRegex, in: out, with: "")

        // Pass 3: Comma/pause-bounded single-word fillers (repeated up to 3x for chains)
        for _ in 0..<3 {
            let prev = out
            if baseLang == "en" {
                out = replace(enLeadingSingleRegex, in: out, with: "")
                out = replace(enMidSingleRegex, in: out, with: " ")
                out = replace(enTrailingSingleRegex, in: out, with: "$1")
            } else if baseLang == "es" {
                out = replace(esLeadingSingleRegex, in: out, with: "")
                out = replace(esMidSingleRegex, in: out, with: " ")
                out = replace(esTrailingSingleRegex, in: out, with: "$1")
            } else {
                out = replace(enLeadingSingleRegex, in: out, with: "")
                out = replace(esLeadingSingleRegex, in: out, with: "")
                out = replace(enMidSingleRegex, in: out, with: " ")
                out = replace(esMidSingleRegex, in: out, with: " ")
                out = replace(enTrailingSingleRegex, in: out, with: "$1")
                out = replace(esTrailingSingleRegex, in: out, with: "$1")
            }
            out = replace(strayLeadingRegex, in: out, with: "")
            if out == prev { break }
        }

        // Pass 4: Stutter / accidental duplicate word collapse (preserving valid "had had")
        for _ in 0..<3 {
            let updated = collapseStutters(in: out)
            if updated == out { break }
            out = updated
        }

        // Pass 5: Punctuation, whitespace, and capitalization cleanup
        out = replace(multiCommaRegex, in: out, with: ", ")
        out = replace(commaBeforeTerminalRegex, in: out, with: "$1")
        out = replace(spaceBeforePunctRegex, in: out, with: "$1")
        out = replace(multiSpaceRegex, in: out, with: " ")
        out = replace(strayLeadingRegex, in: out, with: "")
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)

        guard out.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
            return ""
        }

        if hadLeadingUppercase {
            out = capitalizeFirstLetter(in: out)
        }
        return out
    }

    private static func collapseStutters(in text: String) -> String {
        let ns = text as NSString
        let matches = stutterRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2 else { continue }
            let wordRange = match.range(at: 1)
            let word = ns.substring(with: wordRange)
            if word.lowercased() == "had" { continue }
            result.replaceCharacters(in: match.range, with: word)
        }
        return result as String
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func firstLetterIsUppercase(_ text: String) -> Bool {
        for ch in text {
            if ch.isLetter {
                return ch.isUppercase
            }
        }
        return false
    }

    private static func capitalizeFirstLetter(in text: String) -> String {
        guard let idx = text.firstIndex(where: \.isLetter) else { return text }
        let upper = String(text[idx]).uppercased()
        var copy = text
        copy.replaceSubrange(idx...idx, with: upper)
        return copy
    }
}
