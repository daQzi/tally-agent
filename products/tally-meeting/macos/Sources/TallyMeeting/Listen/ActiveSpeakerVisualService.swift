import CoreGraphics
import TallyMeetingCore
import TallySharedUI
import Foundation

/// 视听联动发言人姓名探测服务：
/// 1) 优先从画面已识别文字中匹配腾讯/飞书/Zoom/Teams 的「正在讲话：XXX / Speaking: XXX」提示条；
/// 2) 否则扫描窗口画面中的亮绿/亮蓝高亮边框，并仅对该卡片名牌区做轻量 Apple Vision OCR。
public final class ActiveSpeakerVisualService: Sendable {
    private let ocrService: OCREyedropperService

    public init(ocrService: OCREyedropperService) {
        self.ocrService = ocrService
    }

    public func detectActiveSpeakerName(
        from pixelBuffer: SendablePixelBuffer?,
        cachedFullFrameOCR: String
    ) async -> String? {
        if let explicit = ActiveSpeakerNameParser.extractExplicitSpeakingName(from: cachedFullFrameOCR) {
            return explicit
        }

        guard let pixelBuffer else { return nil }
        guard let namePlateROI = ActiveSpeakerNameParser.detectActiveSpeakerBorderNameROI(from: pixelBuffer.buffer) else {
            return nil
        }

        let plateText = await ocrService.extractText(from: pixelBuffer, visionROI: namePlateROI)
        guard !plateText.isEmpty else { return nil }

        for line in plateText.components(separatedBy: .newlines) {
            if let clean = ActiveSpeakerNameParser.sanitizeCandidateName(line) {
                return clean
            }
        }
        return nil
    }
}
