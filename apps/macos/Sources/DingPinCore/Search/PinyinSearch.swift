import Foundation

/// Native `CFStringTransform`-based hybrid search supporting English, Chinese characters,
/// full pinyin (`weixin`, `feishu`), pinyin initials (`wx`, `fs`), and custom aliases.
public enum PinyinSearch {
    /// Returns lowercased space-collapsed full pinyin and per-syllable/word initials.
    public static func pinyinForms(of text: String) -> (full: String, initials: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", "") }

        // Insert boundary spaces between CJK ideographs and ASCII alphanumerics so each Hanzi
        // turns into its own syllable token (`微信WeChat` -> `wei xin WeChat`).
        var separated = ""
        separated.reserveCapacity(trimmed.count * 2)
        var previousWasCJK = false
        var previousWasASCII = false
        for scalar in trimmed.unicodeScalars {
            let isCJK = isHanzi(scalar)
            let isASCII = CharacterSet.alphanumerics.contains(scalar) && scalar.value < 128
            if isCJK && (previousWasCJK || previousWasASCII) {
                separated.append(" ")
            } else if isASCII && previousWasCJK {
                separated.append(" ")
            }
            separated.unicodeScalars.append(scalar)
            previousWasCJK = isCJK
            previousWasASCII = isASCII
        }

        let mutable = NSMutableString(string: separated)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)

        let latin = (mutable as String).lowercased()
        let tokens = latin
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }

        let full = tokens.joined()
        let initials = tokens.compactMap { $0.first.map(String.init) }.joined()
        return (full, initials)
    }

    /// Computes relevance score (`0` means non-matching). Multi-word queries require EVERY token to match.
    public static func score(
        query: String,
        appName: String,
        windowTitle: String,
        bundleID: String,
        alias: String?
    ) -> Int {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanQuery.isEmpty else { return 1 }

        let queryTokens = cleanQuery
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !queryTokens.isEmpty else { return 1 }

        let cleanAlias = (alias ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanApp = appName.lowercased()
        let cleanTitle = windowTitle.lowercased()
        let cleanBundle = bundleID.lowercased()

        let appPinyin = pinyinForms(of: appName)
        let titlePinyin = pinyinForms(of: windowTitle)
        let aliasPinyin = pinyinForms(of: alias ?? "")

        var totalScore = 0
        for token in queryTokens {
            var tokenBest = 0

            if !cleanAlias.isEmpty {
                if cleanAlias == token {
                    tokenBest = max(tokenBest, 120)
                } else if cleanAlias.hasPrefix(token) {
                    tokenBest = max(tokenBest, 105)
                } else if cleanAlias.contains(token) {
                    tokenBest = max(tokenBest, 90)
                } else if aliasPinyin.initials.hasPrefix(token) || aliasPinyin.full.contains(token) {
                    tokenBest = max(tokenBest, 80)
                }
            }

            if cleanApp == token {
                tokenBest = max(tokenBest, 100)
            } else if cleanApp.hasPrefix(token) {
                tokenBest = max(tokenBest, 85)
            } else if cleanApp.contains(token) {
                tokenBest = max(tokenBest, 70)
            } else if appPinyin.initials == token {
                tokenBest = max(tokenBest, 82)
            } else if appPinyin.initials.hasPrefix(token) {
                tokenBest = max(tokenBest, 74)
            } else if appPinyin.full.contains(token) {
                tokenBest = max(tokenBest, 64)
            }

            if cleanTitle.contains(token) {
                tokenBest = max(tokenBest, 60)
            } else if titlePinyin.initials.contains(token) || titlePinyin.full.contains(token) {
                tokenBest = max(tokenBest, 45)
            }

            if cleanBundle.contains(token) {
                tokenBest = max(tokenBest, 35)
            }

            guard tokenBest > 0 else { return 0 }
            totalScore += tokenBest
        }

        return totalScore
    }

    private static func isHanzi(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }
}
