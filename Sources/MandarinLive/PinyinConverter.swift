import Foundation
import NaturalLanguage

/// Converts Mandarin Chinese (Simplified or Traditional) into word-segmented tokens
/// with tone-marked Pinyin and per-syllable tone numbers (1–5) for Mandarin learning.
enum PinyinConverter {
    private static let tone1Chars = CharacterSet(charactersIn: "āēīōūǖĀĒĪŌŪǕ")
    private static let tone2Chars = CharacterSet(charactersIn: "áéíóúǘÁÉÍÓÚǗ")
    private static let tone3Chars = CharacterSet(charactersIn: "ǎěǐǒǔǚǍĚǏǑǓǙ")
    private static let tone4Chars = CharacterSet(charactersIn: "àèìòùǜÀÈÌÒÙǛ")

    /// Full Pinyin string with tone marks for a whole sentence.
    static func fullPinyin(for text: String) -> String {
        let tokens = tokenize(text)
        var parts: [String] = []
        for token in tokens {
            if token.isChinese {
                parts.append(token.pinyin)
            } else {
                let trimmed = token.surface.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    parts.append(trimmed)
                }
            }
        }
        return parts.joined(separator: " ")
            .replacingOccurrences(of: " ，", with: ", ")
            .replacingOccurrences(of: " 。", with: ".")
            .replacingOccurrences(of: " ？", with: "?")
            .replacingOccurrences(of: " ！", with: "!")
            .replacingOccurrences(of: " 、", with: ", ")
    }

    /// Segment Mandarin text into natural words with aligned Pinyin & tone metadata.
    static func tokenize(_ text: String, dialect: MandarinDialect = .simplified) -> [AnnotatedToken] {
        guard !text.isEmpty else { return [] }

        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        tokenizer.setLanguage(dialect == .simplified ? .simplifiedChinese : .traditionalChinese)

        var results: [AnnotatedToken] = []
        var cursor = text.startIndex

        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            // Preserve punctuation or whitespace before this word token
            if cursor < range.lowerBound {
                let gap = String(text[cursor..<range.lowerBound])
                if !gap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    results.append(AnnotatedToken(
                        surface: gap,
                        pinyin: "",
                        syllables: [],
                        isChinese: false
                    ))
                }
            }

            let word = String(text[range])
            results.append(annotateWord(word))
            cursor = range.upperBound
            return true
        }

        // Preserve trailing punctuation
        if cursor < text.endIndex {
            let tail = String(text[cursor..<text.endIndex])
            if !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                results.append(AnnotatedToken(
                    surface: tail,
                    pinyin: "",
                    syllables: [],
                    isChinese: false
                ))
            }
        }

        return results
    }

    private static func annotateWord(_ word: String) -> AnnotatedToken {
        guard containsChineseCharacters(word) else {
            return AnnotatedToken(
                surface: word,
                pinyin: "",
                syllables: [],
                isChinese: false
            )
        }

        let pinyin = toToneMarkedPinyin(word)
        let rawSyllables = pinyin
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        let syllables = rawSyllables.map { syl in
            PinyinSyllable(text: syl, tone: detectTone(in: syl))
        }

        return AnnotatedToken(
            surface: word,
            pinyin: pinyin,
            syllables: syllables,
            isChinese: true
        )
    }

    static func toToneMarkedPinyin(_ text: String) -> String {
        let mutable = NSMutableString(string: text) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        return (mutable as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func detectTone(in syllable: String) -> Int {
        for scalar in syllable.unicodeScalars {
            if tone1Chars.contains(scalar) { return 1 }
            if tone2Chars.contains(scalar) { return 2 }
            if tone3Chars.contains(scalar) { return 3 }
            if tone4Chars.contains(scalar) { return 4 }
        }
        if syllable.rangeOfCharacter(from: .letters) != nil {
            return 5 // Neutral tone (轻声)
        }
        return 0
    }

    static func containsChineseCharacters(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            // CJK Unified Ideographs & Extension A
            if (0x4E00...0x9FFF).contains(scalar.value) ||
               (0x3400...0x4DBF).contains(scalar.value) ||
               (0xF900...0xFAFF).contains(scalar.value) {
                return true
            }
        }
        return false
    }
}
