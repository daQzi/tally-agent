import Foundation

public struct SemanticVersion: Comparable, Sendable, Equatable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public init(major: Int, minor: Int = 0, patch: Int = 0, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init?(parsing raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        if let plusIdx = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIdx])
        }
        var preParts: [String] = []
        if let hyphenIdx = cleaned.firstIndex(of: "-") {
            let preStr = String(cleaned[cleaned.index(after: hyphenIdx)...])
            preParts = preStr.split(separator: ".").map(String.init).filter { !$0.isEmpty }
            cleaned = String(cleaned[..<hyphenIdx])
        }
        let segments = cleaned.split(separator: ".").compactMap { Int($0) }
        guard !segments.isEmpty else { return nil }
        self.major = segments[0]
        self.minor = segments.count > 1 ? segments[1] : 0
        self.patch = segments.count > 2 ? segments[2] : 0
        self.prerelease = preParts
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, true):
            return false
        case (true, false):
            return false // Stable > prerelease
        case (false, true):
            return true // Prerelease < stable
        case (false, false):
            let count = min(lhs.prerelease.count, rhs.prerelease.count)
            for idx in 0..<count {
                let a = lhs.prerelease[idx]
                let b = rhs.prerelease[idx]
                if a == b { continue }
                switch (Int(a), Int(b)) {
                case (.some(let an), .some(let bn)):
                    return an < bn
                case (.some, .none):
                    return true // Numeric identifiers always have lower precedence than non-numeric
                case (.none, .some):
                    return false
                case (.none, .none):
                    return a < b
                }
            }
            return lhs.prerelease.count < rhs.prerelease.count
        }
    }
}

public struct AppcastReleaseItem: Sendable, Equatable {
    public let title: String
    public let shortVersion: String
    public let buildVersion: String
    public let downloadURL: String
    public let edSignature: String?
    public let byteLength: Int64?
    public let releaseNotes: String
    public let pubDate: String

    public init(
        title: String,
        shortVersion: String,
        buildVersion: String,
        downloadURL: String,
        edSignature: String? = nil,
        byteLength: Int64? = nil,
        releaseNotes: String = "",
        pubDate: String = ""
    ) {
        self.title = title
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
        self.downloadURL = downloadURL
        self.edSignature = edSignature
        self.byteLength = byteLength
        self.releaseNotes = releaseNotes
        self.pubDate = pubDate
    }
}

/// Parses and generates Sparkle 2 compatible `appcast.xml` RSS feeds using Foundation `XMLParser`.
public enum AppcastXMLParser {
    public static func parseItems(from xmlData: Data) -> [AppcastReleaseItem] {
        let delegate = SparkleRSSDelegate()
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        guard parser.parse() else {
            return []
        }
        return delegate.items.sorted { lhs, rhs in
            isNewer(
                candidateShortVersion: lhs.shortVersion,
                candidateBuild: lhs.buildVersion,
                thanCurrentShortVersion: rhs.shortVersion,
                currentBuild: rhs.buildVersion
            )
        }
    }

    public static func newestItem(from xmlData: Data) -> AppcastReleaseItem? {
        parseItems(from: xmlData).first
    }

    public static func isNewer(
        candidateShortVersion: String,
        candidateBuild: String,
        thanCurrentShortVersion currentShortVersion: String,
        currentBuild: String
    ) -> Bool {
        if let candVer = SemanticVersion(parsing: candidateShortVersion),
           let curVer = SemanticVersion(parsing: currentShortVersion) {
            if candVer != curVer {
                return candVer > curVer
            }
        } else if candidateShortVersion != currentShortVersion {
            return candidateShortVersion.compare(currentShortVersion, options: .numeric) == .orderedDescending
        }

        let candBuildNum = Int(candidateBuild.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let curBuildNum = Int(currentBuild.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return candBuildNum > curBuildNum
    }

    public static func generateAppcastXML(
        item: AppcastReleaseItem,
        channelTitle: String = "Tally Releases"
    ) -> String {
        let sigAttr: String
        if let sig = item.edSignature, !sig.isEmpty {
            sigAttr = " sparkle:edSignature=\"\(escapeXML(sig))\""
        } else {
            sigAttr = ""
        }
        let lenAttr = item.byteLength.map { " length=\"\($0)\"" } ?? ""
        let pubTag = item.pubDate.isEmpty ? "" : "\n      <pubDate>\(escapeXML(item.pubDate))</pubDate>"
        let descTag = item.releaseNotes.isEmpty
            ? ""
            : "\n      <description><![CDATA[\(item.releaseNotes)]]></description>"

        return """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <channel>
            <title>\(escapeXML(channelTitle))</title>
            <language>zh-CN</language>
            <item>
              <title>\(escapeXML(item.title))</title>\(pubTag)\(descTag)
              <sparkle:version>\(escapeXML(item.buildVersion))</sparkle:version>
              <sparkle:shortVersionString>\(escapeXML(item.shortVersion))</sparkle:shortVersionString>
              <enclosure url="\(escapeXML(item.downloadURL))"\(lenAttr)\(sigAttr) type="application/octet-stream" sparkle:os="macos" />
            </item>
          </channel>
        </rss>
        """
    }

    private static func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

private final class SparkleRSSDelegate: NSObject, XMLParserDelegate {
    var items: [AppcastReleaseItem] = []

    private var insideItem = false
    private var currentElement = ""
    private var buffer = ""

    private var title = ""
    private var shortVersion = ""
    private var buildVersion = ""
    private var downloadURL = ""
    private var edSignature: String?
    private var byteLength: Int64?
    private var releaseNotes = ""
    private var pubDate = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName
        buffer = ""

        if elementName == "item" {
            insideItem = true
            title = ""
            shortVersion = ""
            buildVersion = ""
            downloadURL = ""
            edSignature = nil
            byteLength = nil
            releaseNotes = ""
            pubDate = ""
            return
        }

        if insideItem && elementName == "enclosure" {
            if let url = attributeDict["url"], !url.isEmpty {
                downloadURL = url
            }
            if let lenStr = attributeDict["length"], let len = Int64(lenStr) {
                byteLength = len
            }
            if let sig = attributeDict["sparkle:edSignature"], !sig.isEmpty {
                edSignature = sig
            }
            if let shortV = attributeDict["sparkle:shortVersionString"], !shortV.isEmpty {
                shortVersion = shortV
            }
            if let buildV = attributeDict["sparkle:version"], !buildV.isEmpty {
                buildVersion = buildV
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideItem {
            buffer.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard insideItem else { return }
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)

        switch elementName {
        case "title":
            if !trimmed.isEmpty { title = trimmed }
        case "sparkle:shortVersionString", "shortVersionString":
            if !trimmed.isEmpty { shortVersion = trimmed }
        case "sparkle:version", "version":
            if !trimmed.isEmpty { buildVersion = trimmed }
        case "description":
            if !trimmed.isEmpty { releaseNotes = trimmed }
        case "pubDate":
            if !trimmed.isEmpty { pubDate = trimmed }
        case "item":
            if !shortVersion.isEmpty || !downloadURL.isEmpty {
                items.append(AppcastReleaseItem(
                    title: title.isEmpty ? "Tally \(shortVersion)" : title,
                    shortVersion: shortVersion.isEmpty ? buildVersion : shortVersion,
                    buildVersion: buildVersion.isEmpty ? shortVersion : buildVersion,
                    downloadURL: downloadURL,
                    edSignature: edSignature,
                    byteLength: byteLength,
                    releaseNotes: releaseNotes,
                    pubDate: pubDate
                ))
            }
            insideItem = false
        default:
            break
        }
        buffer = ""
        currentElement = ""
    }
}

public enum UpdateBannerVisibility: String, Sendable, Equatable {
    case hidden
    case badgeOnly
    case capsuleChip
}

public enum SilentUpdatePolicy: Sendable {
    public static let defaultThrottleInterval: TimeInterval = 86_400

    public static func normalizedVersionTag(_ raw: String?) -> String {
        guard let raw else { return "" }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        return cleaned
    }

    public static func shouldPerformSilentCheck(
        lastCheckedAt: Date?,
        now: Date = Date(),
        throttleInterval: TimeInterval = SilentUpdatePolicy.defaultThrottleInterval
    ) -> Bool {
        guard let lastCheckedAt else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= throttleInterval
    }

    public static func shouldSurfaceUpdate(
        candidateVersion: String?,
        ignoredVersion: String?,
        isDistractionFreeSessionActive: Bool,
        sessionDismissed: Bool
    ) -> UpdateBannerVisibility {
        let candidate = normalizedVersionTag(candidateVersion)
        guard !candidate.isEmpty else { return .hidden }
        let ignored = normalizedVersionTag(ignoredVersion)
        if !ignored.isEmpty && candidate.caseInsensitiveCompare(ignored) == .orderedSame {
            return .hidden
        }
        if isDistractionFreeSessionActive || sessionDismissed {
            return .badgeOnly
        }
        return .capsuleChip
    }

    public static func parseSHA256Sums(_ content: String, matchingFileName: String) -> String? {
        let targetName = matchingFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty else { return nil }
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true) { ch in
                ch == " " || ch == "\t"
            }
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let filePart = String(parts[1])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            let fileBase = URL(fileURLWithPath: filePart).lastPathComponent
            if filePart == targetName || fileBase == targetName {
                if hash.count == 64 && hash.allSatisfy({ $0.isHexDigit }) {
                    return hash
                }
            }
        }
        return nil
    }
}
