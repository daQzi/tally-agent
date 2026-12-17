import Accelerate
import Darwin
import Foundation

/// 通过运行时 `dlopen` 加载按需下载的 `libsherpa-onnx-c-api.dylib`，
/// 直接在进程内运行 3D-Speaker CAM++，声纹维度由模型提供。
/// 零打包体积开销；未下载运行时或声纹模型时自动返回 `nil`，由 `RemoteSpeakerTracker` 透明回退至 Accelerate 16 维特征。
public final class SherpaONNXSpeakerEmbedder: @unchecked Sendable {
    private typealias FnCreateExtractor = @convention(c) (UnsafeRawPointer?) -> OpaquePointer?
    private typealias FnDestroyExtractor = @convention(c) (OpaquePointer?) -> Void
    private typealias FnExtractorDim = @convention(c) (OpaquePointer?) -> Int32
    private typealias FnCreateStream = @convention(c) (OpaquePointer?) -> OpaquePointer?
    private typealias FnAcceptWaveform = @convention(c) (OpaquePointer?, Int32, UnsafePointer<Float>?, Int32) -> Void
    private typealias FnInputFinished = @convention(c) (OpaquePointer?) -> Void
    private typealias FnIsReady = @convention(c) (OpaquePointer?, OpaquePointer?) -> Int32
    private typealias FnComputeEmbedding = @convention(c) (OpaquePointer?, OpaquePointer?) -> UnsafePointer<Float>?
    private typealias FnDestroyEmbedding = @convention(c) (UnsafePointer<Float>?) -> Void
    private typealias FnDestroyStream = @convention(c) (OpaquePointer?) -> Void

    private let lock = NSLock()
    private let dylibHandle: UnsafeMutableRawPointer
    private let onnxRuntimeHandle: UnsafeMutableRawPointer?
    private var extractor: OpaquePointer?
    public let dimension: Int

    private let fnDestroyExtractor: FnDestroyExtractor
    private let fnCreateStream: FnCreateStream
    private let fnAcceptWaveform: FnAcceptWaveform
    private let fnInputFinished: FnInputFinished
    private let fnIsReady: FnIsReady
    private let fnComputeEmbedding: FnComputeEmbedding
    private let fnDestroyEmbedding: FnDestroyEmbedding
    private let fnDestroyStream: FnDestroyStream

    public init?(libDirectory: URL, modelFileURL: URL, numThreads: Int = 2) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: modelFileURL.path) else { return nil }

        // 先尝试预加载同目录的 libonnxruntime*.dylib，避免 libsherpa-onnx-c-api.dylib 的 @rpath 解析失败
        var ortHandle: UnsafeMutableRawPointer?
        if let items = try? fm.contentsOfDirectory(at: libDirectory, includingPropertiesForKeys: nil) {
            if let ortURL = items.first(where: {
                let name = $0.lastPathComponent.lowercased()
                return name.hasPrefix("libonnxruntime") && name.hasSuffix(".dylib")
            }) {
                ortHandle = dlopen(ortURL.path, RTLD_NOW | RTLD_LOCAL)
            }
        }

        let cApiPath = libDirectory.appendingPathComponent("libsherpa-onnx-c-api.dylib").path
        guard fm.fileExists(atPath: cApiPath),
              let handle = dlopen(cApiPath, RTLD_NOW | RTLD_LOCAL) else {
            if let ortHandle { dlclose(ortHandle) }
            return nil
        }

        func loadSymbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let sym = dlsym(handle, name) else { return nil }
            return unsafeBitCast(sym, to: T.self)
        }

        guard let fnCreate = loadSymbol("SherpaOnnxCreateSpeakerEmbeddingExtractor", as: FnCreateExtractor.self),
              let fnDestroy = loadSymbol("SherpaOnnxDestroySpeakerEmbeddingExtractor", as: FnDestroyExtractor.self),
              let fnDim = loadSymbol("SherpaOnnxSpeakerEmbeddingExtractorDim", as: FnExtractorDim.self),
              let fnCreateStream = loadSymbol("SherpaOnnxSpeakerEmbeddingExtractorCreateStream", as: FnCreateStream.self),
              let fnAccept = loadSymbol("SherpaOnnxOnlineStreamAcceptWaveform", as: FnAcceptWaveform.self),
              let fnFinish = loadSymbol("SherpaOnnxOnlineStreamInputFinished", as: FnInputFinished.self),
              let fnReady = loadSymbol("SherpaOnnxSpeakerEmbeddingExtractorIsReady", as: FnIsReady.self),
              let fnCompute = loadSymbol("SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding", as: FnComputeEmbedding.self),
              let fnDestroyEmb = loadSymbol("SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding", as: FnDestroyEmbedding.self),
              let fnDestroyStream = loadSymbol("SherpaOnnxDestroyOnlineStream", as: FnDestroyStream.self) else {
            dlclose(handle)
            if let ortHandle { dlclose(ortHandle) }
            return nil
        }

        let createdExtractor: OpaquePointer? = modelFileURL.path.withCString { modelCStr in
            "cpu".withCString { providerCStr in
                // C ABI layout of SherpaOnnxSpeakerEmbeddingExtractorConfig (64-bit macOS):
                // offset 0:  const char *model        (8 bytes)
                // offset 8:  int32_t num_threads      (4 bytes)
                // offset 12: int32_t debug            (4 bytes)
                // offset 16: const char *provider     (8 bytes)
                let cfgBuf = UnsafeMutableRawPointer.allocate(byteCount: 24, alignment: 8)
                defer { cfgBuf.deallocate() }
                cfgBuf.initializeMemory(as: UInt8.self, repeating: 0, count: 24)
                cfgBuf.storeBytes(of: modelCStr, toByteOffset: 0, as: UnsafePointer<CChar>?.self)
                cfgBuf.storeBytes(of: Int32(max(1, min(4, numThreads))), toByteOffset: 8, as: Int32.self)
                cfgBuf.storeBytes(of: Int32(0), toByteOffset: 12, as: Int32.self)
                cfgBuf.storeBytes(of: providerCStr, toByteOffset: 16, as: UnsafePointer<CChar>?.self)
                return fnCreate(UnsafeRawPointer(cfgBuf))
            }
        }

        guard let createdExtractor else {
            dlclose(handle)
            if let ortHandle { dlclose(ortHandle) }
            return nil
        }

        let dim = Int(fnDim(createdExtractor))
        guard dim >= 64 else {
            fnDestroy(createdExtractor)
            dlclose(handle)
            if let ortHandle { dlclose(ortHandle) }
            return nil
        }

        self.dylibHandle = handle
        self.onnxRuntimeHandle = ortHandle
        self.extractor = createdExtractor
        self.dimension = dim
        self.fnDestroyExtractor = fnDestroy
        self.fnCreateStream = fnCreateStream
        self.fnAcceptWaveform = fnAccept
        self.fnInputFinished = fnFinish
        self.fnIsReady = fnReady
        self.fnComputeEmbedding = fnCompute
        self.fnDestroyEmbedding = fnDestroyEmb
        self.fnDestroyStream = fnDestroyStream
    }

    deinit {
        lock.withLock {
            if let ex = extractor {
                fnDestroyExtractor(ex)
                extractor = nil
            }
        }
        dlclose(dylibHandle)
        if let ort = onnxRuntimeHandle {
            dlclose(ort)
        }
    }

    /// 提取 L2 归一化后的深度声纹向量（至少需要约 0.5 秒 16kHz 音频）
    public func extractEmbedding(samples: [Float], sampleRate: Double = 16_000) -> [Float]? {
        let minSamples = Int(sampleRate * 0.5)
        guard samples.count >= minSamples else { return nil }

        return lock.withLock {
            guard let ex = extractor else { return nil }
            guard let stream = fnCreateStream(ex) else { return nil }
            defer { fnDestroyStream(stream) }

            samples.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                fnAcceptWaveform(stream, Int32(sampleRate), base, Int32(buf.count))
            }
            fnInputFinished(stream)

            guard fnIsReady(ex, stream) != 0 else { return nil }
            guard let rawPtr = fnComputeEmbedding(ex, stream) else { return nil }
            defer { fnDestroyEmbedding(rawPtr) }

            var vec = Array(UnsafeBufferPointer(start: rawPtr, count: dimension))
            var sqSum: Float = 0
            vDSP_svesq(vec, 1, &sqSum, vDSP_Length(vec.count))
            let norm = sqrt(sqSum)
            guard norm > 1e-6 else { return nil }
            var divisor = norm
            vDSP_vsdiv(vec, 1, &divisor, &vec, 1, vDSP_Length(vec.count))
            return vec
        }
    }
}
