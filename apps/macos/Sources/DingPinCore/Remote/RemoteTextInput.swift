import CoreGraphics

public enum RemoteTextInput {
    /// macOS supplies cursor artwork at several resolutions, including 10×.
    /// Sample a fixed number of points across the stem at three heights.
    public static func hasInsertionStem(width: Int, height: Int, opaque: (Int, Int) -> Bool) -> Bool {
        guard width >= 8, height >= 8 else { return false }
        for y in [height / 3, height / 2, height * 2 / 3] {
            var ink = 0
            for x in stride(from: 0, to: width, by: max(1, width / 32)) where opaque(x, y) {
                guard abs(x - width / 2) <= width / 6 else { return false }
                ink += 1
            }
            guard ink > 0 else { return false }
        }
        return true
    }

    /// Some web editors expose an editable group instead of an AXTextArea. Selection
    /// support alone is also present on read-only web content and is insufficient.
    public static func isEditable(role: String, enabled: Bool?, editable: Bool?,
                                  valueSettable: Bool, supportsSelection: Bool) -> Bool {
        guard enabled != false, editable != false else { return false }
        switch role {
        case "AXComboBox", "AXSearchField", "AXSecureTextField": return true
        case "AXTextArea", "AXTextField": return editable == true || valueSettable
        case "AXGroup", "AXGenericElement", "AXUnknown":
            return editable == true || (valueSettable && supportsSelection)
        default: return false
        }
    }

    /// Identifies password / secure text inputs so mobile clients disable autocorrect,
    /// predictive learning, and accidental voice dictation.
    public static func isSecureField(
        role: String,
        subrole: String?,
        secureEventInputActive: Bool = false
    ) -> Bool {
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" {
            return true
        }
        return secureEventInputActive
    }

    /// Restrict the I-beam fallback to the composer of a chat client with opaque controls.
    /// Locations are window points, not video pixels or a fraction of the phone screen.
    public static func isChatComposer(bundleID: String, point: CGPoint, frame: CGRect) -> Bool {
        guard ["com.tencent.xinwechat", "com.tencent.weworkmac", "com.tencent.qq"].contains(bundleID.lowercased()),
              frame.width >= 680, frame.height >= 400, frame.contains(point) else { return false }
        let bottom = frame.maxY - point.y
        let right = frame.maxX - point.x
        return point.x - frame.minX >= 285 && right >= 12 && bottom >= 10 &&
            bottom <= min(320, frame.height * 0.40) && !(right < 125 && bottom < 48)
    }
}
