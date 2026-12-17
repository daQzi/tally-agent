import CoreImage
import Foundation

/// App-wide shared `CIContext` to avoid allocating separate 10-30MB Metal/GPU contexts per module.
public enum SharedCIContext {
    public static let shared = CIContext(options: [
        .cacheIntermediates: false,
        .useSoftwareRenderer: false
    ])
}
