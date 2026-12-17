import CoreGraphics
import CoreVideo
import Foundation

/// 从腾讯会议 / 飞书会议 / Zoom / Teams / Google Meet 窗口画面识别当前发言人真实姓名
public enum ActiveSpeakerNameParser {
    private static let uiChromeBlacklist: Set<String> = [
        "静音", "解除静音", "开启视频", "关闭视频", "共享屏幕", "停止共享",
        "正在录制", "录制中", "会议中", "聊天", "参会者", "主持人", "我",
        "mute", "unmute", "speaking", "talking", "you", "me", "host", "co-host", "recording"
    ]

    /// 优先解析“正在讲话：张三” / “Speaking: Alice”显式提示条
    public static func extractExplicitSpeakingName(from ocrText: String) -> String? {
        let patterns = [
            #"(?:正在讲话|正在发言|当前发言人|正在说话|发言人)[：:\s]+([^\n\r|｜]+)"#,
            #"(?:Speaking|Talking|Active Speaker)\s*[：:]\s*([^\n\r|｜]+)"#
        ]
        let ns = ocrText as NSString
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(location: 0, length: ns.length)
            if let match = regex.firstMatch(in: ocrText, options: [], range: range), match.numberOfRanges >= 2 {
                let raw = ns.substring(with: match.range(at: 1))
                if let clean = sanitizeCandidateName(raw) {
                    return clean
                }
            }
        }
        return nil
    }

    /// 清洗参会人名牌文本（去掉括号角色、状态图标噪音并过滤按钮文字）
    public static func sanitizeCandidateName(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉诸如 `(主持人)`、`(Host)`、`（我）` 尾缀
        let parenPattern = #"\s*[\(（][^)）]{1,12}[\)）]"#
        if let regex = try? NSRegularExpression(pattern: parenPattern, options: []) {
            text = regex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        }
        text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":：|｜•·")))
        guard text.count >= 1 && text.count <= 24 else { return nil }
        guard !uiChromeBlacklist.contains(text.lowercased()) else { return nil }
        // 过滤纯数字时间（如 12:30）
        if text.allSatisfy({ $0.isNumber || $0 == ":" || $0 == "-" }) { return nil }
        return text
    }

    /// 扫描画面中的绿/蓝高亮发言人边框，返回该卡片左下角姓名牌区域（Vision 左下角归一化 ROI）
    public static func detectActiveSpeakerBorderNameROI(from pixelBuffer: CVPixelBuffer) -> CGRect? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return nil
        }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width >= 64, height >= 64 else { return nil }

        let gridW = 160
        let gridH = 90
        let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)

        var minGX = gridW
        var maxGX = -1
        var minGY = gridH
        var maxGY = -1
        var highlightCount = 0

        for gy in 0..<gridH {
            let py = min(height - 1, (gy * height) / gridH)
            let rowPtr = ptr + py * bytesPerRow
            for gx in 0..<gridW {
                let px = min(width - 1, (gx * width) / gridW)
                let offset = px * 4
                let b = Int(rowPtr[offset])
                let g = Int(rowPtr[offset + 1])
                let r = Int(rowPtr[offset + 2])

                // 会议软件常用亮绿色发言框（Zoom/Tencent）或亮蓝色高亮框（Feishu/Teams）
                let isBrightGreenBorder = g >= 145 && g > r + 45 && g > b + 45
                let isVividBlueBorder = b >= 175 && g >= 95 && b > r + 60
                if isBrightGreenBorder || isVividBlueBorder {
                    highlightCount += 1
                    minGX = min(minGX, gx)
                    maxGX = max(maxGX, gx)
                    minGY = min(minGY, gy)
                    maxGY = max(maxGY, gy)
                }
            }
        }

        // 需要形成明显矩形包围框，且不能只是全屏绿色 PPT 填充
        guard highlightCount >= 18, maxGX > minGX, maxGY > minGY else { return nil }
        let normMinX = CGFloat(minGX) / CGFloat(gridW)
        let normMaxX = CGFloat(maxGX + 1) / CGFloat(gridW)
        let normMinYTopDown = CGFloat(minGY) / CGFloat(gridH)
        let normMaxYTopDown = CGFloat(maxGY + 1) / CGFloat(gridH)

        let boxW = normMaxX - normMinX
        let boxH = normMaxYTopDown - normMinYTopDown
        guard boxW >= 0.12 && boxW <= 0.90 && boxH >= 0.12 && boxH <= 0.90 else {
            return nil
        }

        // 排除大面积实心色块：边框像素占外接矩形面积比例通常较稀疏 (< 35%)
        let boxGridArea = CGFloat((maxGX - minGX + 1) * (maxGY - minGY + 1))
        let fillRatio = CGFloat(highlightCount) / max(1, boxGridArea)
        guard fillRatio <= 0.42 else { return nil }

        // 名牌条通常在卡片底部 22% 高度区域；Vision ROI 原点在左下角
        let plateHeight = min(0.08, max(0.038, boxH * 0.24))
        let plateWidth = min(0.32, boxW * 0.72)
        let visionY = max(0.0, min(1.0 - plateHeight, 1.0 - normMaxYTopDown))
        let visionX = max(0.0, min(1.0 - plateWidth, normMinX + 0.005))
        return CGRect(x: visionX, y: visionY, width: plateWidth, height: plateHeight)
    }
}
