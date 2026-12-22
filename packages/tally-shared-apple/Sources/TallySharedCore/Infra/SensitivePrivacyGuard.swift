import Foundation

/// 敏感隐私页面守护：识别银行、密码器、登录验证页等，跳过缩略图/视觉上传
public enum SensitivePrivacyGuard {
    private static let sensitiveBundleKeywords = [
        "1password", "bitwarden", "keepass", "dashlane", "keychainaccess", "lastpass", "enpass"
    ]

    private static let sensitiveTitleKeywords = [
        "1password", "keychain", "钥匙串", "密码", "password", "passkey",
        "网银", "银行", "alipay", "支付宝", "收银台", "付款", "checkout", "payment",
        "验证码", "two-factor", "sign in", "log in", "登录", "private browsing", "无痕", "incognito"
    ]

    private static let shortTokenRegex = try! NSRegularExpression(
        pattern: #"\b(?:otp|2fa|bank)\b"#,
        options: .caseInsensitive
    )

    public static func containsSensitiveText(_ text: String) -> Bool {
        let lower = text.lowercased()
        if sensitiveTitleKeywords.contains(where: lower.contains) {
            return true
        }
        let ns = text as NSString
        return shortTokenRegex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) != nil
    }

    public static func isSensitiveWindow(
        bundleID: String,
        appName: String,
        windowTitle: String,
        ocrExcerpt: String = ""
    ) -> Bool {
        let lowerBundle = bundleID.lowercased()
        if sensitiveBundleKeywords.contains(where: { lowerBundle.contains($0) }) {
            return true
        }
        let hay = "\(appName) \(windowTitle) \(String(ocrExcerpt.prefix(280)))".lowercased()
        return containsSensitiveText(hay)
    }
}
