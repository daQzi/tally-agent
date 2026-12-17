import Foundation

/// Hybrid Chinese Pinyin + initial (`wx` -> 微信) + English + Bundle ID matcher for iOS App Library search.
public enum PinyinMatcher {
    public static func pinyinForms(of text: String) -> (full: String, initials: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", "") }

        var separated = ""
        separated.reserveCapacity(trimmed.count * 2)
        var prevCJK = false
        var prevASCII = false
        for scalar in trimmed.unicodeScalars {
            let cjk = isHanzi(scalar)
            let ascii = CharacterSet.alphanumerics.contains(scalar) && scalar.value < 128
            if (cjk && (prevCJK || prevASCII)) || (ascii && prevCJK) {
                separated.append(" ")
            }
            separated.unicodeScalars.append(scalar)
            prevCJK = cjk
            prevASCII = ascii
        }

        let mutable = NSMutableString(string: separated)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)

        let latin = (mutable as String).lowercased()
        let tokens = latin
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }
        return (tokens.joined(), tokens.compactMap { $0.first.map(String.init) }.joined())
    }

    public static func matches(
        query: String,
        name: String,
        englishName: String = "",
        bundleID: String = "",
        extraTitle: String = ""
    ) -> Bool {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return true }
        let tokens = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return true }

        let nameLow = name.lowercased()
        let enLow = englishName.lowercased()
        let bidLow = bundleID.lowercased()
        let extraLow = extraTitle.lowercased()
        let namePy = pinyinForms(of: name)
        let extraPy = pinyinForms(of: extraTitle)

        return tokens.allSatisfy { tok in
            nameLow.contains(tok) ||
            enLow.contains(tok) ||
            bidLow.contains(tok) ||
            extraLow.contains(tok) ||
            namePy.initials.contains(tok) ||
            namePy.full.contains(tok) ||
            extraPy.initials.contains(tok) ||
            extraPy.full.contains(tok)
        }
    }

    private static func isHanzi(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }
}
