import CoreImage
import CoreVideo
import Foundation
import Vision

public struct BotFrame: Sendable {
    public var text: String
    public var rows: [BotSignals.Row]
    public var jpeg: Data?
    public let grid: [UInt8]
    public let signature: UInt64
    public let dots: [CGPoint]

    public init(text: String, rows: [BotSignals.Row], jpeg: Data? = nil, grid: [UInt8] = [], signature: UInt64 = 0, dots: [CGPoint] = []) {
        self.text = text
        self.rows = rows
        self.jpeg = jpeg
        self.grid = grid
        self.signature = signature
        self.dots = dots
    }

    public enum Exposure { case normal, signalsOnly, hidden }

    public struct RecognitionUnavailable: Error {}

    // Vision's reader can reject an otherwise valid capture during a resize.
    // Never treat a failed privacy scan as a successful, empty transcript.
    static func recognize<T>(_ attempt: (_ compatibility: Bool) throws -> T) throws -> T {
        do { return try attempt(false) }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            do { return try attempt(true) }
            catch is CancellationError { throw CancellationError() }
            catch { throw RecognitionUnavailable() }
        }
    }

    /// Classify OCR separately from the application and window-title gate. A coding
    /// discussion can mention login or git checkout without being a login form.
    public static func exposure(text: String, profile: BotProfile) -> Exposure {
        let lower = text.lowercased()
        if ["验证码", "一次性密码", "verification code", "one-time password", "enter your password",
            "输入密码", "输入你的密码", "密码：", "密码:", "password:", "password=", "••••"].contains(where: lower.contains) {
            return .hidden
        }
        guard SensitivePrivacyGuard.containsSensitiveText(lower) else { return .normal }
        return profile.screen ? .signalsOnly : .hidden
    }

    /// Only retain known status words and non-sensitive row labels (or non-sensitive lines for
    /// non-row templates). Never forward the original image or sensitive lines to AI.
    public func localSignals(for profile: BotProfile) -> (text: String, rows: [BotSignals.Row]) {
        let lines = text.components(separatedBy: .newlines).filter { !SensitivePrivacyGuard.containsSensitiveText($0) }
        let safeRows = rows.filter { !SensitivePrivacyGuard.containsSensitiveText($0.title) }
        if profile.supports("sessionRows") {
            let terms = profile.template?.terms ?? []
            let matched = lines.compactMap { BotSignals.status(in: $0, terms: terms) }
            return (matched.joined(separator: "\n"), safeRows)
        }
        return (lines.joined(separator: "\n"), safeRows)
    }

    public static func read(
        _ pixel: CVPixelBuffer,
        profile: BotProfile,
        previous: UInt64?,
        manual: Bool = false,
        previousGrid: [UInt8]? = nil,
        previousDots: [CGPoint]? = nil,
        allowMinorJitterSkip: Bool = false,
        skipTopChromeFraction: CGFloat = 0
    ) throws -> BotFrame? {
        guard let probe = BotFrameProbe(pixel, area: profile.area, list: profile.supports("sessionRows")) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let strictPixelGate = manual
            || profile.area.width < 0.95
            || profile.area.height < 0.95
            || profile.supports("threshold")
            || profile.supports("regionChange")
        let change = BotFrameProbe.classifyChange(
            previousSignature: previous,
            previousGrid: previousGrid,
            previousDots: previousDots,
            current: probe,
            strictPixelGate: strictPixelGate
        )
        switch change {
        case .unchanged:
            return nil
        case .minorJitter where allowMinorJitterSkip && !manual:
            return nil
        case .minorJitter, .meaningfulChange:
            break
        }

        return try autoreleasepool {
            let rect = probe.rect
            let maxOCRDim: CGFloat = profile.supports("sessionRows") ? 1600.0 : 1280.0
            let isFullFrame = rect.minX <= 0.5 && rect.minY <= 0.5
                && abs(rect.width - probe.size.width) <= 1.0
                && abs(rect.height - probe.size.height) <= 1.0

            let bounds = CGRect(x: rect.minX, y: probe.size.height - rect.maxY, width: rect.width, height: rect.height)
            lazy var cropped = CIImage(cvPixelBuffer: pixel).cropped(to: bounds)
                .transformed(by: .init(translationX: -bounds.minX, y: -bounds.minY))
            let observations = try recognize { compatibility in
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = !compatibility
                let longest = max(bounds.width, bounds.height)
                if !compatibility && isFullFrame && longest <= maxOCRDim {
                    try VNImageRequestHandler(cvPixelBuffer: pixel, orientation: .up, options: [:]).perform([request])
                } else {
                    let scale = min(1, (compatibility ? 1024 : maxOCRDim) / longest)
                    let source = cropped.transformed(by: .init(scaleX: scale, y: scale))
                    let image = compatibility
                        ? SharedCIContext.shared.createCGImage(source, from: source.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                        : SharedCIContext.shared.createCGImage(source, from: source.extent)
                    guard let image else { throw CocoaError(.fileReadCorruptFile) }
                    try VNImageRequestHandler(cgImage: image).perform([request])
                }
                return request.results ?? []
            }

            var rows: [BotSignals.Row] = []
            var group = ""
            let custom = profile.area.width < 0.95
            let edge = custom ? rect.maxX : min(1024, probe.size.width * 0.58)
            let clampedSkip = min(max(skipTopChromeFraction, 0), 0.3)
            let items = observations.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            let lineItems: [VNRecognizedTextObservation]
            if clampedSkip > 0 {
                let filtered = items.filter { $0.boundingBox.midY <= (1.0 - clampedSkip) }
                lineItems = filtered.isEmpty ? items : filtered
            } else {
                lineItems = items
            }
            let lines = lineItems.compactMap { $0.topCandidates(1).first?.string }
            let leading = items.filter { $0.boundingBox.maxX * rect.width < edge && $0.boundingBox.midY < 0.90 && $0.boundingBox.minX > 0.024 }.map { $0.boundingBox.minX * rect.width }.min() ?? 0
            for item in items {
                guard let label = item.topCandidates(1).first?.string else { continue }
                let box = item.boundingBox
                let left = rect.minX + box.minX * rect.width, right = rect.minX + box.maxX * rect.width
                let y = rect.minY + (1 - box.midY) * rect.height
                let h = box.height * rect.height
                guard right <= edge, label.count >= 2, custom || (y > 0.085 * rect.height && left > h * 2) else { continue }
                if !custom && left < leading + max(8, h * 0.55) {
                    group = label.trimmingCharacters(in: CharacterSet(charactersIn: "• "))
                    continue
                }
                if !custom && (left > leading + h * 3 || group.isEmpty) { continue }
                let unread = probe.dots.contains { $0.x > right && $0.x <= edge && abs($0.y-y) < max(4,h*0.65) }
                rows.append(.init(group.isEmpty ? label : group + " / " + label, unread: unread))
            }
            if !manual && profile.local && !profile.pictures {
                return BotFrame(text: lines.joined(separator: "\n"), rows: rows, jpeg: nil, grid: probe.grid, signature: probe.signature, dots: probe.dots)
            }
            let scale = min(1, 1440 / rect.width)
            let jpeg = SharedCIContext.shared.jpegRepresentation(
                of: cropped.transformed(by: .init(scaleX: scale, y: scale)),
                colorSpace: CGColorSpaceCreateDeviceRGB(),
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.75]
            )
            return BotFrame(text: lines.joined(separator: "\n"), rows: rows, jpeg: jpeg, grid: probe.grid, signature: probe.signature, dots: probe.dots)
        }
    }
}
