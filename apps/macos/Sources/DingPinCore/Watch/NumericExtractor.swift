import Foundation

/// Pure numeric & KPI summary extractor for Vision OCR output.
public enum NumericExtractor {
    private static let numberPattern = try! NSRegularExpression(
        pattern: #"[-+]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?"#
    )

    public static func extractNumbers(from text: String) -> [Double] {
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        let matches = numberPattern.matches(in: text, options: [], range: range)
        return matches.compactMap { match in
            let raw = nsText.substring(with: match.range).replacingOccurrences(of: ",", with: "")
            return Double(raw)
        }
    }

    public static func evaluateThreshold(
        _ value: Double,
        comparator: NumericComparator,
        threshold: Double
    ) -> Bool {
        switch comparator {
        case .greaterThan: return value > threshold
        case .lessThan: return value < threshold
        case .greaterOrEqual: return value >= threshold
        case .lessOrEqual: return value <= threshold
        }
    }

    /// Produces a compact high-signal string suitable for a `130x28pt` KPI chip.
    public static func compactKPISummary(
        from ocrText: String,
        fallbackLabel: String,
        maxLength: Int = 18
    ) -> (text: String, number: Double?) {
        let lines = ocrText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let chosenLine: String
        if let preferred = lines.first(where: { line in
            let hasDigit = line.rangeOfCharacter(from: .decimalDigits) != nil
            return hasDigit && (line.contains("%") || line.contains("$") || line.contains("¥") || line.contains("€") || line.count <= maxLength)
        }) {
            chosenLine = preferred
        } else if let numericLine = lines.first(where: { $0.rangeOfCharacter(from: .decimalDigits) != nil }) {
            chosenLine = numericLine
        } else {
            chosenLine = lines.first ?? ""
        }

        let numbers = extractNumbers(from: chosenLine.isEmpty ? ocrText : chosenLine)
        let firstNum = numbers.first

        let cleanLabel = fallbackLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        var summary: String
        if chosenLine.isEmpty {
            summary = cleanLabel.isEmpty ? "—" : cleanLabel
        } else if !cleanLabel.isEmpty && !chosenLine.localizedCaseInsensitiveContains(cleanLabel) {
            summary = "\(cleanLabel) \(chosenLine)"
        } else {
            summary = chosenLine
        }

        if summary.count > maxLength {
            summary = String(summary.prefix(max(1, maxLength - 1))) + "…"
        }
        return (summary, firstNum)
    }
}
