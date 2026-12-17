import Foundation

/// Builds Tally browser Web client links and pairing QR payloads without leaking PINs in shareable URLs.
public enum WebDirectLinkBuilder {
    public static var defaultBaseURL: String {
        if let env = ProcessInfo.processInfo.environment["TALLY_WEB_CLIENT_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        if let plist = Bundle.main.infoDictionary?["TallyWebClientURL"] as? String {
            let trimmed = plist.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return ""
    }

    /// Keeps only ASCII decimal digits from a formatted device code such as "123 456 789".
    public static func normalizedDeviceCode(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 })
    }

    /// Builds a QR payload targeting the Web client, embedding `#pin=` only for camera scan convenience.
    public static func buildQRURL(
        deviceCode: String,
        pin: String,
        baseURL: String = defaultBaseURL,
        offlineFallback: String? = nil
    ) -> String? {
        guard let shareURL = buildShareURL(deviceCode: deviceCode, baseURL: baseURL, offlineFallback: nil) else {
            return offlineFallback
        }
        let trimmedPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPin.isEmpty else {
            return shareURL
        }
        var allowed = CharacterSet.urlFragmentAllowed
        allowed.remove(charactersIn: "&=#")
        let encodedPin = trimmedPin.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmedPin
        return "\(shareURL)#pin=\(encodedPin)"
    }

    /// Builds a shareable Web client URL containing only `?code=` and never embedding the access PIN.
    public static func buildShareURL(
        deviceCode: String,
        baseURL: String = defaultBaseURL,
        offlineFallback: String? = nil
    ) -> String? {
        let code = normalizedDeviceCode(deviceCode)
        guard !code.isEmpty else {
            return offlineFallback
        }
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty {
            base = defaultBaseURL
        }
        guard !base.isEmpty else {
            return offlineFallback
        }
        if !base.hasSuffix("/") {
            base += "/"
        }
        return "\(base)?code=\(code)"
    }
}
