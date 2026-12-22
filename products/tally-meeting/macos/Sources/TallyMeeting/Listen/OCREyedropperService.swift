import AppKit
import CoreVideo
import TallyMeetingCore
import TallySharedUI
import Foundation
@preconcurrency import Vision

/// On-demand on-device Apple Vision OCR extractor for Full-Frame OCR and Drag Eyedropper.
public final class OCREyedropperService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.tally.ocr-eyedropper", qos: .userInitiated)

    public init() {}

    public func extractText(
        from pixelBuffer: SendablePixelBuffer,
        visionROI: CGRect? = nil
    ) async -> String {
        await withCheckedContinuation { continuation in
            queue.async {
                let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer.buffer, orientation: .up, options: [:])
                Self.performOCR(with: handler, visionROI: visionROI, continuation: continuation)
            }
        }
    }

    public func extractText(
        from cgImage: CGImage,
        visionROI: CGRect? = nil
    ) async -> String {
        await withCheckedContinuation { continuation in
            queue.async {
                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
                Self.performOCR(with: handler, visionROI: visionROI, continuation: continuation)
            }
        }
    }

    private static func performOCR(
        with handler: VNImageRequestHandler,
        visionROI: CGRect?,
        continuation: CheckedContinuation<String, Never>
    ) {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if let roi = visionROI {
            request.regionOfInterest = roi
        }

        do {
            try handler.perform([request])
            let text = request.results?
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            continuation.resume(returning: text)
        } catch {
            DiagnosticLogger.ui.warning("OCR Eyedropper failed: \(error.localizedDescription)")
            continuation.resume(returning: "")
        }
    }
}
