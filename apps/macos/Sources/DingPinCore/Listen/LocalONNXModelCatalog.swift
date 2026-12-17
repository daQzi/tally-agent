import Foundation

/// 本地 ONNX 语音大模型架构类型（对应 `sherpa-onnx-offline-websocket-server` 启动参数族）
public enum LocalONNXArchitecture: String, Codable, Sendable {
    case senseVoice
    case paraformer
    case nemoTransducer
    case whisper
    case qwen3ASR
}

/// 按需下载的 3D-Speaker CAM++ 中文深度声纹模型预设
public struct LocalONNXSpeakerModelPreset: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let summary: String
    public let approxSizeMB: Int
    public let fileName: String
    public let downloadURLString: String

    public init(
        id: String,
        name: String,
        summary: String,
        approxSizeMB: Int,
        fileName: String,
        downloadURLString: String
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.approxSizeMB = approxSizeMB
        self.fileName = fileName
        self.downloadURLString = downloadURLString
    }
}

/// 按用户当前设置的语音语言动态评估模型适用性与推荐标记
public struct LocalONNXQualityAssessment: Sendable, Equatable {
    public let label: String
    public let isSupported: Bool
    public let isRecommendedForLocale: Bool

    public init(label: String, isSupported: Bool, isRecommendedForLocale: Bool) {
        self.label = label
        self.isSupported = isSupported
        self.isRecommendedForLocale = isRecommendedForLocale
    }
}

public struct LocalONNXModelPreset: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let shortName: String
    public let badge: String
    public let languages: String
    public let supportedLanguageCodes: [String]
    public let baseQualityLabel: String
    public let summary: String
    public let approxSizeMB: Int
    public let architecture: LocalONNXArchitecture
    public let archiveFileName: String
    public let downloadURLString: String
    public let isRecommended: Bool
    public let preferInt8: Bool

    public init(
        id: String,
        name: String,
        shortName: String,
        badge: String,
        languages: String,
        supportedLanguageCodes: [String] = [],
        baseQualityLabel: String = "良好",
        summary: String,
        approxSizeMB: Int,
        architecture: LocalONNXArchitecture,
        archiveFileName: String,
        downloadURLString: String,
        isRecommended: Bool = false,
        preferInt8: Bool = true
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.badge = badge
        self.languages = languages
        self.supportedLanguageCodes = supportedLanguageCodes
        self.baseQualityLabel = baseQualityLabel
        self.summary = summary
        self.approxSizeMB = approxSizeMB
        self.architecture = architecture
        self.archiveFileName = archiveFileName
        self.downloadURLString = downloadURLString
        self.isRecommended = isRecommended
        self.preferInt8 = preferInt8
    }

    /// 按当前选定语种计算列表「质量」列文案与「推荐」徽标（对齐 Orca 语音表）
    public func qualityAssessment(forLocale localeIdentifier: String) -> LocalONNXQualityAssessment {
        let trimmed = localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == "auto" {
            let supportsBilingual = supportedLanguageCodes.isEmpty
                || (supportedLanguageCodes.contains("zh") && supportedLanguageCodes.contains("en"))
            if !supportsBilingual {
                return LocalONNXQualityAssessment(
                    label: "不支持中英双语",
                    isSupported: false,
                    isRecommendedForLocale: false
                )
            }
            return LocalONNXQualityAssessment(
                label: baseQualityLabel,
                isSupported: true,
                isRecommendedForLocale: (id == "sensevoice-small-int8")
            )
        }

        let lang = LocalONNXModelCatalog.normalizedShortLanguageCode(forLocale: trimmed) ?? "zh"
        if !supportedLanguageCodes.isEmpty && !supportedLanguageCodes.contains(lang) {
            return LocalONNXQualityAssessment(
                label: "不支持你的语言",
                isSupported: false,
                isRecommendedForLocale: false
            )
        }

        let isRecForLang: Bool
        if lang == "en" {
            isRecForLang = (id == "parakeet-tdt-v2-int8")
        } else if ["zh", "ja", "ko", "yue"].contains(lang) {
            isRecForLang = (id == "sensevoice-small-int8")
        } else {
            isRecForLang = (id == "whisper-turbo-onnx")
        }
        return LocalONNXQualityAssessment(
            label: baseQualityLabel,
            isSupported: true,
            isRecommendedForLocale: isRecForLang
        )
    }
}

/// 扫描本地解包目录得到的 ONNX 权重与词表文件路径
public struct DiscoveredModelFiles: Sendable, Equatable {
    public let tokensPath: String
    public let singleModelPath: String?
    public let encoderPath: String?
    public let decoderPath: String?
    public let joinerPath: String?
    public let convFrontendPath: String?
    public let tokenizerDirectoryPath: String?

    public init(
        tokensPath: String,
        singleModelPath: String? = nil,
        encoderPath: String? = nil,
        decoderPath: String? = nil,
        joinerPath: String? = nil,
        convFrontendPath: String? = nil,
        tokenizerDirectoryPath: String? = nil
    ) {
        self.tokensPath = tokensPath
        self.singleModelPath = singleModelPath
        self.encoderPath = encoderPath
        self.decoderPath = decoderPath
        self.joinerPath = joinerPath
        self.convFrontendPath = convFrontendPath
        self.tokenizerDirectoryPath = tokenizerDirectoryPath
    }
}

/// 按需可下载开源 ONNX 语音大模型目录（零打包体积，运行时按需下载至 Application Support）
public enum LocalONNXModelCatalog {
    public static let runtimeVersion = "v2.0.3"

    public static let defaultFallbackMirrorPrefixes: [String] = []

    public static let speakerEmbeddingPreset = LocalONNXSpeakerModelPreset(
        id: "3dspeaker-campplus-zh",
        name: "3D-Speaker CAM++ 中文声纹",
        summary: "使用 192 维声纹特征区分多人会议和课堂中的发言人",
        approxSizeMB: 28,
        fileName: "3dspeaker_speech_campplus_sv_zh-cn_16k-common.onnx",
        downloadURLString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh-cn_16k-common.onnx"
    )

    public static func runtimeArchiveURL(isARM64: Bool) -> String {
        if isARM64 {
            return "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.3/sherpa-onnx-v2.0.3-osx-arm64-shared-no-tts.tar.bz2"
        }
        return "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.3/sherpa-onnx-v2.0.3-osx-x64-shared-no-tts.tar.bz2"
    }

    public static func candidateDownloadURLs(for rawURL: String, mirrorPrefix: String) -> [URL] {
        let trimmed = mirrorPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        var urls: [URL] = []
        func appendUnique(_ url: URL?) {
            guard let url, !urls.contains(url) else { return }
            urls.append(url)
        }
        if !trimmed.isEmpty {
            appendUnique(applyMirror(to: rawURL, mirrorPrefix: trimmed))
            appendUnique(applyMirror(to: rawURL, mirrorPrefix: ""))
        } else {
            appendUnique(applyMirror(to: rawURL, mirrorPrefix: ""))
            defaultFallbackMirrorPrefixes.forEach { appendUnique(applyMirror(to: rawURL, mirrorPrefix: $0)) }
        }
        return urls
    }

    public static func recommendedThreads(
        for preset: LocalONNXModelPreset,
        processorCount: Int,
        onBattery: Bool
    ) -> Int {
        if onBattery { return 2 }
        return min(4, max(2, processorCount / 2))
    }

    /// 校验已下载文件头是否为有效 bzip2 压缩包（防镜像站返回 HTTP 200 HTML 拦截页）
    public static func isValidBZip2Header(_ prefixData: Data) -> Bool {
        guard prefixData.count >= 3 else { return false }
        return prefixData[0] == 0x42 && prefixData[1] == 0x5A && prefixData[2] == 0x68 // "BZh"
    }

    /// 检测下载内容是否误返回了 HTML/XML 错误页（用于 .onnx 单文件校验）
    public static func isLikelyHTMLPayload(_ prefixData: Data) -> Bool {
        guard !prefixData.isEmpty else { return true }
        let snippet = String(decoding: prefixData.prefix(128), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return snippet.hasPrefix("<!doctype") || snippet.hasPrefix("<html") || snippet.hasPrefix("<?xml")
    }

    public static let presets: [LocalONNXModelPreset] = [
        LocalONNXModelPreset(
            id: "whisper-tiny-onnx",
            name: "Whisper Tiny",
            shortName: "Whisper Tiny",
            badge: "轻量试用",
            languages: "多语种（轻量尝鲜）",
            supportedLanguageCodes: [],
            baseQualityLabel: "差",
            summary: "下载最小，适合快速试用本地离线听写",
            approxSizeMB: 111,
            architecture: .whisper,
            archiveFileName: "sherpa-onnx-whisper-tiny.tar.bz2",
            downloadURLString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-tiny.tar.bz2"
        ),
        LocalONNXModelPreset(
            id: "sensevoice-small-int8",
            name: "SenseVoice-Small (int8)",
            shortName: "SenseVoice",
            badge: "轻量快速",
            languages: "中文 / 英文 / 粤语 / 日语 / 韩语",
            supportedLanguageCodes: ["zh", "en", "ja", "ko", "yue"],
            baseQualityLabel: "极佳",
            summary: "速度快，适用于中文、英文、粤语、日语和韩语（自带标点）",
            approxSizeMB: 158,
            architecture: .senseVoice,
            archiveFileName: "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2",
            downloadURLString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2",
            isRecommended: true
        ),
        LocalONNXModelPreset(
            id: "sensevoice-small-fp32",
            name: "SenseVoice-Small (高精度 fp32)",
            shortName: "SenseVoice 高精度",
            badge: "中英高精度",
            languages: "中文 / 英文 / 粤语 / 日语 / 韩语",
            supportedLanguageCodes: ["zh", "en", "ja", "ko", "yue"],
            baseQualityLabel: "极佳",
            summary: "未量化版本，自带标点。比 int8 占用更多内存，适合用自己的音频对比识别效果",
            approxSizeMB: 1048,
            architecture: .senseVoice,
            archiveFileName: "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17.tar.bz2",
            downloadURLString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17.tar.bz2",
            isRecommended: false,
            preferInt8: false
        ),
        LocalONNXModelPreset(
            id: "qwen3-asr-0.6b-int8",
            name: "Qwen3-ASR 0.6B (千问离线)",
            shortName: "Qwen3-ASR",
            badge: "千问大模型",
            languages: "中文 / 英文 / 粤语 / 日语 / 韩语等 30+ 语种",
            supportedLanguageCodes: ["zh", "en", "ja", "ko", "yue", "de", "fr", "es", "it", "pt"],
            baseQualityLabel: "极佳",
            summary: "支持专有热词，适合有项目名、术语的会议和课程。出字比 SenseVoice 慢",
            approxSizeMB: 879,
            architecture: .qwen3ASR,
            archiveFileName: "sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25.tar.bz2",
            downloadURLString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25.tar.bz2",
            isRecommended: false
        ),
        LocalONNXModelPreset(
            id: "whisper-turbo-onnx",
            name: "Whisper Large v3 Turbo",
            shortName: "Whisper Turbo",
            badge: "多语通用",
            languages: "约 100 种语言",
            supportedLanguageCodes: [],
            baseQualityLabel: "良好",
            summary: "语言最多（约 100 种），重口音与多语通用，无 GPU 略慢",
            approxSizeMB: 538,
            architecture: .whisper,
            archiveFileName: "sherpa-onnx-whisper-turbo.tar.bz2",
            downloadURLString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-turbo.tar.bz2"
        ),
        LocalONNXModelPreset(
            id: "paraformer-zh-int8",
            name: "Paraformer 中英双语",
            shortName: "Paraformer",
            badge: "中文长句",
            languages: "中文普通话 + 英文词",
            supportedLanguageCodes: ["zh", "en"],
            baseQualityLabel: "良好",
            summary: "中文长句会议极稳，连续发言低幻觉重复",
            approxSizeMB: 223,
            architecture: .paraformer,
            archiveFileName: "sherpa-onnx-paraformer-zh-2023-09-14.tar.bz2",
            downloadURLString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-paraformer-zh-2023-09-14.tar.bz2"
        ),
        LocalONNXModelPreset(
            id: "parakeet-tdt-v3-int8",
            name: "Parakeet TDT v3",
            shortName: "Parakeet v3",
            badge: "欧洲 25 语",
            languages: "英语与 25 种欧洲语言",
            supportedLanguageCodes: ["en", "de", "fr", "es", "it", "pt", "nl", "pl"],
            baseQualityLabel: "极佳",
            summary: "速度快，支持英语与 25 种欧洲语言",
            approxSizeMB: 465,
            architecture: .nemoTransducer,
            archiveFileName: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2",
            downloadURLString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2"
        ),
        LocalONNXModelPreset(
            id: "parakeet-tdt-v2-int8",
            name: "Parakeet TDT v2",
            shortName: "Parakeet v2",
            badge: "纯英极准",
            languages: "仅英语",
            supportedLanguageCodes: ["en"],
            baseQualityLabel: "极佳",
            summary: "速度快，仅支持英语，纯英文技术面试最准确",
            approxSizeMB: 460,
            architecture: .nemoTransducer,
            archiveFileName: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2",
            downloadURLString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2"
        )
    ]

    public static func preset(id: String) -> LocalONNXModelPreset {
        presets.first(where: { $0.id == id })
            ?? presets.first(where: { $0.id == "sensevoice-small-int8" })
            ?? presets[0]
    }

    public static func applyMirror(to rawURL: String, mirrorPrefix: String) -> URL? {
        let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return nil }
        var prefix = mirrorPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if prefix.isEmpty {
            return URL(string: trimmedURL)
        }
        if !prefix.hasSuffix("/") {
            prefix += "/"
        }
        return URL(string: prefix + trimmedURL)
    }

    /// 提取规范化短语种代码（例如 `"zh-CN"` -> `"zh"`、`"en_US"` -> `"en"`）；若为 `"auto"` 或空则返回 `nil`
    public static func normalizedShortLanguageCode(forLocale localeIdentifier: String) -> String? {
        let trimmed = localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed != "auto" else { return nil }
        let code = trimmed
            .components(separatedBy: CharacterSet(charactersIn: "-_"))
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !code.isEmpty, code != "auto" else { return nil }
        return code
    }

    /// 检测本地解包目录是否为曾误配的 `2025-09-09` 粤语专项微调包（会导致英文识别退化与丢标点）
    public static func isLegacyYueSenseVoiceDirectory(_ directory: URL) -> Bool {
        let fm = FileManager.default
        let resolvedRoot = directory.resolvingSymlinksInPath()
        let baseCount = resolvedRoot.pathComponents.count

        func scan(_ dir: URL, depth: Int) -> Bool {
            guard depth <= 2 else { return false }
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                return false
            }
            for item in items {
                let name = item.lastPathComponent
                if name == "__MACOSX" { continue }
                if name.lowercased().contains("2025-09-09") {
                    return true
                }
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values?.isDirectory == true {
                    if item.resolvingSymlinksInPath().pathComponents.count - baseCount <= 2,
                       scan(item, depth: depth + 1) {
                        return true
                    }
                } else if values?.isRegularFile == true,
                          name.lowercased() == "readme.md",
                          let readme = try? String(contentsOf: item, encoding: .utf8),
                          readme.lowercased().contains("sensevoice_small_yue") {
                    return true
                }
            }
            return false
        }

        return scan(directory, depth: 0)
    }

    /// 递归（限深 3 层）在解包目录内识别 `.onnx` 权重、词表或 tokenizer 目录
    public static func discoverModelFiles(
        in directory: URL,
        architecture: LocalONNXArchitecture,
        preferInt8: Bool = true
    ) -> DiscoveredModelFiles? {
        let candidateFiles = collectRegularFiles(in: directory, maxDepth: 3)
        guard !candidateFiles.isEmpty else { return nil }

        let onnxFiles = candidateFiles.filter {
            $0.lastPathComponent.lowercased().hasSuffix(".onnx")
        }

        func pickONNX(matching keyword: String?) -> String? {
            let matched = onnxFiles.filter { url in
                guard let keyword else { return true }
                return url.lastPathComponent.lowercased().contains(keyword)
            }
            if preferInt8 {
                if let int8 = matched.first(where: { $0.lastPathComponent.lowercased().contains(".int8.onnx") }) {
                    return int8.path
                }
                if let exactModel = matched.first(where: { $0.lastPathComponent.lowercased() == "model.onnx" }) {
                    return exactModel.path
                }
            } else {
                if let exactModel = matched.first(where: { $0.lastPathComponent.lowercased() == "model.onnx" }) {
                    return exactModel.path
                }
                return matched.first(where: { !$0.lastPathComponent.lowercased().contains(".int8.onnx") })?.path
            }
            return matched.sorted { $0.path.count < $1.path.count }.first?.path
        }

        if architecture == .qwen3ASR {
            guard let convFrontend = pickONNX(matching: "conv_frontend"),
                  let encoder = pickONNX(matching: "encoder"),
                  let decoder = pickONNX(matching: "decoder") else {
                return nil
            }
            // sherpa-onnx 要求三个文件在同一目录，只有 vocab.json 时服务会直接退出。
            let paths = Set(candidateFiles.map(\.path))
            guard let tokenizerDir = candidateFiles.first(where: { file in
                guard file.lastPathComponent == "vocab.json" else { return false }
                let parent = file.deletingLastPathComponent()
                return paths.contains(parent.appendingPathComponent("merges.txt").path)
                    && paths.contains(parent.appendingPathComponent("tokenizer_config.json").path)
            })?.deletingLastPathComponent().path else { return nil }
            return DiscoveredModelFiles(
                tokensPath: "",
                encoderPath: encoder,
                decoderPath: decoder,
                convFrontendPath: convFrontend,
                tokenizerDirectoryPath: tokenizerDir
            )
        }

        let tokenURL = candidateFiles
            .filter {
                let name = $0.lastPathComponent.lowercased()
                return name.contains("tokens") && name.hasSuffix(".txt")
            }
            .sorted { $0.path.count < $1.path.count }
            .first
        guard let tokenURL else { return nil }

        switch architecture {
        case .senseVoice, .paraformer:
            guard let modelPath = pickONNX(matching: nil) else { return nil }
            return DiscoveredModelFiles(tokensPath: tokenURL.path, singleModelPath: modelPath)

        case .nemoTransducer:
            guard let encoder = pickONNX(matching: "encoder"),
                  let decoder = pickONNX(matching: "decoder"),
                  let joiner = pickONNX(matching: "joiner") else {
                return nil
            }
            return DiscoveredModelFiles(
                tokensPath: tokenURL.path,
                encoderPath: encoder,
                decoderPath: decoder,
                joinerPath: joiner
            )

        case .whisper:
            guard let encoder = pickONNX(matching: "encoder"),
                  let decoder = pickONNX(matching: "decoder") else {
                return nil
            }
            return DiscoveredModelFiles(
                tokensPath: tokenURL.path,
                encoderPath: encoder,
                decoderPath: decoder
            )

        case .qwen3ASR:
            return nil
        }
    }

    /// 自动嗅探手动导入的本地解包目录对应哪个模型预设
    public static func inferPreset(forExtractedDirectory directory: URL) -> LocalONNXModelPreset? {
        let files = collectRegularFiles(in: directory, maxDepth: 3)
        let joinedNames = files.map { $0.path.lowercased() }.joined(separator: "\n")

        if discoverModelFiles(in: directory, architecture: .qwen3ASR) != nil {
            return preset(id: "qwen3-asr-0.6b-int8")
        }
        if discoverModelFiles(in: directory, architecture: .nemoTransducer) != nil {
            if joinedNames.contains("v2") {
                return preset(id: "parakeet-tdt-v2-int8")
            }
            return preset(id: "parakeet-tdt-v3-int8")
        }
        if discoverModelFiles(in: directory, architecture: .whisper) != nil {
            if joinedNames.contains("tiny") {
                return preset(id: "whisper-tiny-onnx")
            }
            return preset(id: "whisper-turbo-onnx")
        }
        if joinedNames.contains("paraformer"), discoverModelFiles(in: directory, architecture: .paraformer) != nil {
            return preset(id: "paraformer-zh-int8")
        }
        if discoverModelFiles(in: directory, architecture: .senseVoice) != nil {
            // 官方全量包同时包含 model.onnx 和 model.int8.onnx，精简包只有后者。
            if files.contains(where: { $0.lastPathComponent.lowercased() == "model.onnx" }) {
                return preset(id: "sensevoice-small-fp32")
            }
            return preset(id: "sensevoice-small-int8")
        }
        return nil
    }

    /// 热词、音频和输出共享 Qwen3 的上下文。按 UTF-8 字节保守限额，避免截断单个词或挤掉音频。
    public static func qwenHotwords(_ terms: [String]) -> String {
        var seen = Set<String>()
        var result = ""
        let separators = CharacterSet(charactersIn: ",，、").union(.controlCharacters)
        for raw in terms.prefix(80) {
            for part in raw.components(separatedBy: separators) {
                let word = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !word.isEmpty, !word.contains("<|"), !word.contains("|>"),
                      seen.insert(word.lowercased()).inserted else { continue }
                let addition = result.isEmpty ? word : "," + word
                if result.utf8.count + addition.utf8.count <= 96 { result += addition }
            }
        }
        return result
    }

    public static func buildServerArguments(
        preset: LocalONNXModelPreset,
        files: DiscoveredModelFiles,
        port: Int,
        localeIdentifier: String,
        numThreads: Int = 4,
        dictionaryTerms: [String] = []
    ) -> [String] {
        var args = [
            "--port=\(port)",
            "--num-io-threads=1",
            "--num-work-threads=2",
            "--num-threads=\(max(1, numThreads))"
        ]
        if !files.tokensPath.isEmpty {
            args.append("--tokens=\(files.tokensPath)")
        }

        switch preset.architecture {
        case .senseVoice:
            if let model = files.singleModelPath, !model.isEmpty {
                args.append("--sense-voice-model=\(model)")
            }
            args.append("--sense-voice-use-itn=true")
            let svLang: String
            if let code = normalizedShortLanguageCode(forLocale: localeIdentifier),
               ["zh", "en", "ja", "ko", "yue"].contains(code) {
                svLang = code
            } else {
                svLang = "auto"
            }
            args.append("--sense-voice-language=\(svLang)")

        case .paraformer:
            if let model = files.singleModelPath, !model.isEmpty {
                args.append("--paraformer=\(model)")
            }

        case .nemoTransducer:
            if let enc = files.encoderPath { args.append("--encoder=\(enc)") }
            if let dec = files.decoderPath { args.append("--decoder=\(dec)") }
            if let joi = files.joinerPath { args.append("--joiner=\(joi)") }
            args.append("--model-type=nemo_transducer")

        case .whisper:
            if let enc = files.encoderPath { args.append("--whisper-encoder=\(enc)") }
            if let dec = files.decoderPath { args.append("--whisper-decoder=\(dec)") }
            args.append("--whisper-task=transcribe")
            if let code = normalizedShortLanguageCode(forLocale: localeIdentifier) {
                args.append("--whisper-language=\(code)")
            }

        case .qwen3ASR:
            if let conv = files.convFrontendPath { args.append("--qwen3-asr-conv-frontend=\(conv)") }
            if let enc = files.encoderPath { args.append("--qwen3-asr-encoder=\(enc)") }
            if let dec = files.decoderPath { args.append("--qwen3-asr-decoder=\(dec)") }
            if let tok = files.tokenizerDirectoryPath { args.append("--qwen3-asr-tokenizer=\(tok)") }
            args.append("--qwen3-asr-max-total-len=512")
            args.append("--qwen3-asr-max-new-tokens=128")
            args.append("--qwen3-asr-temperature=1e-6")
            args.append("--qwen3-asr-top-p=0.8")
            args.append("--qwen3-asr-seed=42")
            let hotwords = qwenHotwords(dictionaryTerms)
            if !hotwords.isEmpty { args.append("--qwen3-asr-hotwords=\(hotwords)") }
        }
        return args
    }

    /// 超过阈值的部分才压缩，避免振幅刚越过 0.92 就突然降到 0.73。
    @inlinable public static func softLimit(_ sample: Float) -> Float {
        let magnitude = abs(sample)
        guard magnitude > 0.92 else { return sample }
        let limited: Float = 0.92 + 0.08 * tanh((magnitude - 0.92) / 0.08)
        return sample < 0 ? -limited : limited
    }

    /// 整段推理前质量门控与温和 RMS 归一化：
    /// - 拒绝过静音、纯底噪或有效有声帧占比过低的片段，显著减少 SenseVoice/Whisper 幻觉；
    /// - 以整段为单位做温和增益归一化（上限 2.5x）+ `tanh` 软限幅，避免逐帧 AGC 抽吸效应。
    public static func prepareSegmentForInference(
        samples: [Float],
        sampleRate: Int = 16_000,
        appendTrailingSilence: Bool = false
    ) -> [Float]? {
        guard !samples.isEmpty else { return nil }
        let frameSize = max(160, sampleRate / 50) // 20ms
        var firstVoicedFrame: Int?
        var lastVoicedFrame = 0
        var voicedFrames = 0
        var voicedSumSq: Float = 0
        var voicedSamples = 0
        var peak: Float = 0

        var idx = 0
        while idx + frameSize <= samples.count {
            var frameSumSq: Float = 0
            for j in idx..<(idx + frameSize) {
                let v = samples[j]
                let av = abs(v)
                if av > peak { peak = av }
                frameSumSq += v * v
            }
            let frameRMS = sqrt(frameSumSq / Float(frameSize))
            if frameRMS >= 0.0055 {
                if firstVoicedFrame == nil { firstVoicedFrame = idx / frameSize }
                lastVoicedFrame = idx / frameSize
                voicedFrames += 1
                voicedSumSq += frameSumSq
                voicedSamples += frameSize
            }
            idx += frameSize
        }

        // 分段器附加的句首预录和句尾静音不应稀释“好”“对”等短回答。仍过滤瞬态和稀疏噪声。
        guard let firstVoicedFrame, peak >= 0.015 else { return nil }
        let voicedRatio = Float(voicedFrames) / Float(lastVoicedFrame - firstVoicedFrame + 1)
        guard voicedFrames >= 6, voicedRatio >= 0.14 else { return nil }

        let activeRMS = sqrt(voicedSumSq / Float(max(1, voicedSamples)))
        let targetRMS: Float = 0.075
        let gain: Float = activeRMS > 0.005 ? min(2.5, max(0.85, targetRMS / activeRMS)) : 1.0

        let padCount = appendTrailingSilence ? Int(Double(sampleRate) * 0.12) : 0
        var output = [Float]()
        output.reserveCapacity(samples.count + padCount)
        for s in samples {
            output.append(softLimit(s * gain))
        }
        if padCount > 0 {
            output.append(contentsOf: repeatElement(0, count: padCount))
        }
        return output
    }

    /// 过滤 Whisper / SenseVoice 常见幻觉字幕词及退化重复循环句（如“是的，是的，是的…”）
    public static func isLikelyHallucinationOrLoop(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let blacklist = [
            "thanks for watching",
            "thank you for watching",
            "subtitles by",
            "subtitle by",
            "subtitles by amara.org",
            "subtitle by amara.org",
            "amara.org",
            "请不吝点赞",
            "欢迎订阅",
            "字幕提供",
            "字幕由",
            "优优独播剧场",
            "感谢收看",
            "谢谢观看",
            "ご視聴ありがとうございました",
            "mbc 뉴스"
        ]
        let stripped = trimmed.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines).union(.symbols))
        if stripped.isEmpty { return true }
        if blacklist.contains(stripped.lowercased()) { return true }

        let parts = trimmed
            .components(separatedBy: CharacterSet(charactersIn: "，,。.！!？?、 "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        // 只过滤整段都在重复的情况；结巴或连说几次“对”后面的正文应保留。
        return parts.count >= 4 && parts.allSatisfy { $0 == parts[0] }
    }

    /// 构造 `sherpa-onnx-offline-websocket-server` 约定的二进制帧：
    /// `[4B little-endian sampleRate] + [4B little-endian Float32 byteLength] + [little-endian Float32 PCM]`
    public static func encodeWebSocketPayload(sampleRate: Int, samples: [Float]) -> Data {
        let byteLen = UInt32(samples.count * MemoryLayout<Float>.size)
        var bytes = [UInt8]()
        bytes.reserveCapacity(8 + Int(byteLen))

        var srLE = UInt32(max(8000, sampleRate)).littleEndian
        var lenLE = byteLen.littleEndian
        withUnsafeBytes(of: &srLE) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: &lenLE) { bytes.append(contentsOf: $0) }

        for sample in samples {
            var bits = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
        }
        return Data(bytes)
    }

    /// 解析服务返回的 JSON `{"text": "..."}`，并剥离 SenseVoice 输出的 `<|zh|><|NEUTRAL|>...` 控制标签
    public static func parseServerResponseText(_ raw: String) -> String {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = candidate.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            candidate = text
        }

        if let tagRegex = try? NSRegularExpression(pattern: #"<\|[^>]+\|>"#, options: []) {
            let range = NSRange(location: 0, length: (candidate as NSString).length)
            candidate = tagRegex.stringByReplacingMatches(in: candidate, options: [], range: range, withTemplate: "")
        }
        if let spaceRegex = try? NSRegularExpression(pattern: #" {2,}"#, options: []) {
            let range = NSRange(location: 0, length: (candidate as NSString).length)
            candidate = spaceRegex.stringByReplacingMatches(in: candidate, options: [], range: range, withTemplate: " ")
        }
        return candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func collectRegularFiles(in directory: URL, maxDepth: Int) -> [URL] {
        let fm = FileManager.default
        let resolvedRoot = directory.resolvingSymlinksInPath()
        let baseComponentsCount = resolvedRoot.pathComponents.count
        var result: [URL] = []

        func visit(_ dir: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                return
            }
            for item in items {
                let name = item.lastPathComponent
                if name == "__MACOSX" { continue }
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values?.isDirectory == true {
                    if item.resolvingSymlinksInPath().pathComponents.count - baseComponentsCount <= maxDepth {
                        visit(item, depth: depth + 1)
                    }
                } else if values?.isRegularFile == true {
                    result.append(item)
                }
            }
        }

        visit(directory, depth: 0)
        return result
    }
}
