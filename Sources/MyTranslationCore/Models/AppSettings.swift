import Foundation

public enum EnginePreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case turboLocal
    case precisionLocal, fastLocal, convertedLocal
    case hybridSmart
    case localClonedVoice
    case clonedVoice
    case fullMiMo
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .precisionLocal: return "Precisión local · Parakeet"
        case .fastLocal: return "Voz rápida · Piper"
        case .convertedLocal: return "Mi voz · Piper + RVC"
        case .turboLocal: return "Turbo Local (100% macOS)"
        case .hybridSmart: return "Híbrido Inteligente (Recomendado)"
        case .localClonedVoice: return "Mi Voz Clonada Local (M4 · Gratis)"
        case .clonedVoice: return "Mi Voz Clonada (MiMo)"
        case .fullMiMo: return "Full Xiaomi MiMo"
        case .custom: return "Personalizado"
        }
    }

    public var shortDescription: String {
        switch self {
        case .precisionLocal: return "Parakeet MLX con traducción y voz de Apple"
        case .fastLocal: return "Reconocimiento y traducción Apple con voces Piper locales"
        case .convertedLocal: return "Requiere Applio y un perfil RVC de confianza para el canal saliente"
        case .turboLocal: return "Offline, latencia mínima, $0 API"
        case .hybridSmart: return "STT/TTS local + traducción MiMo Flash"
        case .localClonedVoice: return "Tu voz clonada gratis y offline en Apple M4 (MLX)"
        case .clonedVoice: return "Tu voz clonada en salida (MiMo) + TTS rápido en entrada"
        case .fullMiMo: return "Traducción y voces neuronales MiMo en ambos canales"
        case .custom: return "Configuración granular por canal y etapa"
        }
    }
}

public enum STTEngineKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case appleSpeechAnalyzer
    case localParakeetMLX
    case mimoASR

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleSpeechAnalyzer: return "Apple SpeechAnalyzer (Local M4)"
        case .localParakeetMLX: return "NVIDIA Parakeet TDT 0.6B v3 (Local M4 · MLX)"
        case .mimoASR: return "Xiaomi MiMo ASR (mimo-v2.5-asr)"
        }
    }
}

public enum TranslationEngineKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case appleTranslation
    case mimoFlash
    case mimoPro

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleTranslation: return "Apple Translation (Local M4)"
        case .mimoFlash: return "Xiaomi MiMo Flash (mimo-v2.6-flash)"
        case .mimoPro: return "Xiaomi MiMo Pro (mimo-v2.6-pro)"
        }
    }
}

public enum TTSEngineKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case appleSystem
    case applePersonalVoice
    case mimoPresetTTS
    case mimoVoiceClone
    case localVoiceClone
    case piperONNX
    case rvcVoiceConversion

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleSystem: return "Apple AVSpeechSynthesizer (Local)"
        case .applePersonalVoice: return "Apple Personal Voice (Local)"
        case .mimoPresetTTS: return "Xiaomi MiMo TTS (mimo-v2.5-tts)"
        case .mimoVoiceClone: return "Xiaomi MiMo Voz Clonada (voiceclone)"
        case .localVoiceClone: return "Qwen3-TTS Clonación Local (M4)"
        case .piperONNX: return "Piper TTS Local (.onnx · Ultra rápido)"
        case .rvcVoiceConversion: return "Applio / RVC Local (.pth · Tu Voz)"
        }
    }
}

public enum VADSensitivity: String, Codable, CaseIterable, Sendable, Identifiable {
    case low
    case medium
    case high

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .low: return "Baja"
        case .medium: return "Media"
        case .high: return "Alta"
        }
    }
}

public enum TranslationTone: String, Codable, CaseIterable, Sendable, Identifiable {
    case professional
    case casual
    case technical

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .professional: return "Profesional / Reunión"
        case .casual: return "Casual / Cercano"
        case .technical: return "Técnico / Directo"
        }
    }
}

public enum SegmentationMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case simultaneous
    case fullSentence

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .simultaneous: return "Simultáneo (Rápido)"
        case .fullSentence: return "Frase completa (Preciso)"
        }
    }
}

public struct ChannelPipelineConfig: Codable, Equatable, Sendable {
    public var sttEngine: STTEngineKind
    public var translationEngine: TranslationEngineKind
    public var ttsEngine: TTSEngineKind
    public var voiceProfileID: UUID?
    public var speechRate: Float // 0.85 ... 1.35
    public var segmentationMode: SegmentationMode
    public var preferredSystemVoiceIdentifier: String?

    enum CodingKeys: String, CodingKey {
        case sttEngine
        case translationEngine
        case ttsEngine
        case voiceProfileID
        case speechRate
        case segmentationMode
        case preferredSystemVoiceIdentifier
    }

    public init(
        sttEngine: STTEngineKind = .appleSpeechAnalyzer,
        translationEngine: TranslationEngineKind = .appleTranslation,
        ttsEngine: TTSEngineKind = .appleSystem,
        voiceProfileID: UUID? = nil,
        speechRate: Float = 1.0,
        segmentationMode: SegmentationMode = .fullSentence,
        preferredSystemVoiceIdentifier: String? = nil
    ) {
        self.sttEngine = sttEngine
        self.translationEngine = translationEngine
        self.ttsEngine = ttsEngine
        self.voiceProfileID = voiceProfileID
        self.speechRate = min(max(speechRate, 0.85), 1.35)
        self.segmentationMode = segmentationMode
        self.preferredSystemVoiceIdentifier = preferredSystemVoiceIdentifier
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sttEngine = try container.decodeIfPresent(STTEngineKind.self, forKey: .sttEngine) ?? .appleSpeechAnalyzer
        self.translationEngine = try container.decodeIfPresent(TranslationEngineKind.self, forKey: .translationEngine) ?? .appleTranslation
        self.ttsEngine = try container.decodeIfPresent(TTSEngineKind.self, forKey: .ttsEngine) ?? .appleSystem
        self.voiceProfileID = try container.decodeIfPresent(UUID.self, forKey: .voiceProfileID)
        let rate = try container.decodeIfPresent(Float.self, forKey: .speechRate) ?? 1.0
        self.speechRate = min(max(rate, 0.85), 1.35)
        self.segmentationMode = try container.decodeIfPresent(SegmentationMode.self, forKey: .segmentationMode) ?? .fullSentence
        self.preferredSystemVoiceIdentifier = try container.decodeIfPresent(String.self, forKey: .preferredSystemVoiceIdentifier)
    }
}

public enum SystemMicrophoneModeStatus: String, Equatable, Sendable {
    case voiceIsolation
    case standard
    case wideSpectrum
    case unknown

    public var displayName: String {
        switch self {
        case .voiceIsolation: return "Aislamiento de voz (macOS IA)"
        case .standard: return "Estándar"
        case .wideSpectrum: return "Espectro amplio"
        case .unknown: return "Desconocido"
        }
    }

    public var isVoiceIsolated: Bool {
        self == .voiceIsolation
    }
}

public struct AudioRoutingSettings: Codable, Equatable, Sendable {
    public var inputMicUID: String?
    public var outputHeadsetUID: String?
    public var virtualMicUID: String?
    public var targetAppBundleID: String?
    public var enableVoiceProcessing: Bool
    public var enableCallDucking: Bool
    public var dynamicDuckingEnabled: Bool
    public var originalDuckingVolume: Float
    public var originalIdleVolume: Float
    public var translatedPlaybackVolume: Float
    public var enableNoiseGate: Bool
    public var noiseGateThresholdDb: Float
    public var removeFillerWords: Bool
    public var vadSensitivity: VADSensitivity
    public var endpointSilenceMs: Int
    public var maxClauseWords: Int
    public var pushToTalkEnabled: Bool
    public var pushToTalkKeyCode: UInt16?
    public var pushToTalkModifiers: UInt?

    enum CodingKeys: String, CodingKey {
        case inputMicUID
        case outputHeadsetUID
        case virtualMicUID
        case targetAppBundleID
        case enableVoiceProcessing
        case enableCallDucking
        case dynamicDuckingEnabled
        case originalDuckingVolume
        case originalIdleVolume
        case translatedPlaybackVolume
        case enableNoiseGate
        case noiseGateThresholdDb
        case removeFillerWords
        case vadSensitivity
        case endpointSilenceMs
        case maxClauseWords
        case pushToTalkEnabled
        case pushToTalkKeyCode
        case pushToTalkModifiers
    }

    public init(
        inputMicUID: String? = nil,
        outputHeadsetUID: String? = nil,
        virtualMicUID: String? = nil,
        targetAppBundleID: String? = "us.zoom.xos",
        enableVoiceProcessing: Bool = true,
        enableCallDucking: Bool = true,
        dynamicDuckingEnabled: Bool = true,
        originalDuckingVolume: Float = 0.15,
        originalIdleVolume: Float = 1.0,
        translatedPlaybackVolume: Float = 1.0,
        enableNoiseGate: Bool = true,
        noiseGateThresholdDb: Float = -40.0,
        removeFillerWords: Bool = true,
        vadSensitivity: VADSensitivity = .medium,
        endpointSilenceMs: Int = 320,
        maxClauseWords: Int = 18,
        pushToTalkEnabled: Bool = false,
        pushToTalkKeyCode: UInt16? = 49, // Space
        pushToTalkModifiers: UInt? = nil
    ) {
        self.inputMicUID = inputMicUID
        self.outputHeadsetUID = outputHeadsetUID
        self.virtualMicUID = virtualMicUID
        self.targetAppBundleID = targetAppBundleID
        self.enableVoiceProcessing = enableVoiceProcessing
        self.enableCallDucking = enableCallDucking
        self.dynamicDuckingEnabled = dynamicDuckingEnabled
        self.originalDuckingVolume = min(max(originalDuckingVolume, 0), 1)
        self.originalIdleVolume = min(max(originalIdleVolume, 0), 1)
        self.translatedPlaybackVolume = min(max(translatedPlaybackVolume, 0), 1.5)
        self.enableNoiseGate = enableNoiseGate
        self.noiseGateThresholdDb = min(max(noiseGateThresholdDb, -65.0), -15.0)
        self.removeFillerWords = removeFillerWords
        self.vadSensitivity = vadSensitivity
        self.endpointSilenceMs = min(max(endpointSilenceMs, 250), 1000)
        self.maxClauseWords = min(max(maxClauseWords, 8), 35)
        self.pushToTalkEnabled = pushToTalkEnabled
        self.pushToTalkKeyCode = pushToTalkKeyCode
        self.pushToTalkModifiers = pushToTalkModifiers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.inputMicUID = try c.decodeIfPresent(String.self, forKey: .inputMicUID)
        self.outputHeadsetUID = try c.decodeIfPresent(String.self, forKey: .outputHeadsetUID)
        self.virtualMicUID = try c.decodeIfPresent(String.self, forKey: .virtualMicUID)
        self.targetAppBundleID = try c.decodeIfPresent(String.self, forKey: .targetAppBundleID) ?? "us.zoom.xos"
        self.enableVoiceProcessing = try c.decodeIfPresent(Bool.self, forKey: .enableVoiceProcessing) ?? true
        self.enableCallDucking = try c.decodeIfPresent(Bool.self, forKey: .enableCallDucking) ?? true
        self.dynamicDuckingEnabled = try c.decodeIfPresent(Bool.self, forKey: .dynamicDuckingEnabled) ?? true
        self.originalDuckingVolume = min(max(try c.decodeIfPresent(Float.self, forKey: .originalDuckingVolume) ?? 0.15, 0), 1)
        self.originalIdleVolume = min(max(try c.decodeIfPresent(Float.self, forKey: .originalIdleVolume) ?? 1.0, 0), 1)
        self.translatedPlaybackVolume = min(max(try c.decodeIfPresent(Float.self, forKey: .translatedPlaybackVolume) ?? 1.0, 0), 1.5)
        self.enableNoiseGate = try c.decodeIfPresent(Bool.self, forKey: .enableNoiseGate) ?? true
        let gateDb = try c.decodeIfPresent(Float.self, forKey: .noiseGateThresholdDb) ?? -40.0
        self.noiseGateThresholdDb = min(max(gateDb, -65.0), -15.0)
        self.removeFillerWords = try c.decodeIfPresent(Bool.self, forKey: .removeFillerWords) ?? true
        self.vadSensitivity = try c.decodeIfPresent(VADSensitivity.self, forKey: .vadSensitivity) ?? .medium
        let silenceMs = try c.decodeIfPresent(Int.self, forKey: .endpointSilenceMs) ?? 450
        self.endpointSilenceMs = min(max(silenceMs, 250), 1000)
        let clauseWords = try c.decodeIfPresent(Int.self, forKey: .maxClauseWords) ?? 18
        self.maxClauseWords = min(max(clauseWords, 8), 35)
        self.pushToTalkEnabled = try c.decodeIfPresent(Bool.self, forKey: .pushToTalkEnabled) ?? false
        self.pushToTalkKeyCode = try c.decodeIfPresent(UInt16.self, forKey: .pushToTalkKeyCode) ?? 49
        self.pushToTalkModifiers = try c.decodeIfPresent(UInt.self, forKey: .pushToTalkModifiers)
    }
}

public struct MiMoSettings: Codable, Equatable, Sendable {
    public var baseURL: String
    public var sendAlternateApiKeyHeader: Bool
    public var translationTimeoutMs: Int
    public var voiceCloneTimeoutMs: Int
    public var autoFallbackToLocal: Bool
    public var enablePhraseCache: Bool
    public var defaultPresetVoice: String

    public init(
        baseURL: String = "https://api.xiaomimimo.com/v1",
        sendAlternateApiKeyHeader: Bool = false,
        translationTimeoutMs: Int = 2500,
        voiceCloneTimeoutMs: Int = 4000,
        autoFallbackToLocal: Bool = true,
        enablePhraseCache: Bool = true,
        defaultPresetVoice: String = "Milo"
    ) {
        self.baseURL = baseURL
        self.sendAlternateApiKeyHeader = sendAlternateApiKeyHeader
        self.translationTimeoutMs = min(max(translationTimeoutMs, 800), 10000)
        self.voiceCloneTimeoutMs = min(max(voiceCloneTimeoutMs, 1000), 15000)
        self.autoFallbackToLocal = autoFallbackToLocal
        self.enablePhraseCache = enablePhraseCache
        self.defaultPresetVoice = defaultPresetVoice
    }
}

public struct SupportedLanguageOption: Identifiable, Hashable, Sendable {
    public let code: String
    public let name: String

    public var id: String { code }

    public init(code: String, name: String) {
        self.code = code
        self.name = name
    }

    public static let common: [SupportedLanguageOption] = [
        .init(code: "es", name: "Español"),
        .init(code: "en", name: "English (Inglés)"),
        .init(code: "pt", name: "Português"),
        .init(code: "fr", name: "Français"),
        .init(code: "de", name: "Deutsch"),
        .init(code: "it", name: "Italiano"),
        .init(code: "zh-Hans", name: "中文 (简体)"),
        .init(code: "ja", name: "日本語")
    ]
}

public struct LocalVoiceCloneSettings: Codable, Equatable, Sendable {
    public var modelID: String
    public var sttModelID: String
    public var serverPort: Int
    public var timeoutMs: Int
    public var autoStartServer: Bool

    public static let availableModels: [(id: String, label: String)] = [
        ("mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16", "Qwen3-TTS 0.6B Base (Rápido · ~1.2 GB)"),
        ("mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16", "Qwen3-TTS 1.7B Base (Alta fidelidad · ~3.4 GB)")
    ]

    enum CodingKeys: String, CodingKey {
        case modelID
        case sttModelID
        case serverPort
        case timeoutMs
        case autoStartServer
    }

    public init(
        modelID: String = "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16",
        sttModelID: String = "mlx-community/parakeet-tdt-0.6b-v3",
        serverPort: Int = 18421,
        timeoutMs: Int = 15000,
        autoStartServer: Bool = true
    ) {
        self.modelID = modelID
        self.sttModelID = sttModelID
        self.serverPort = min(max(serverPort, 1024), 65535)
        self.timeoutMs = min(max(timeoutMs, 1500), 90000)
        self.autoStartServer = autoStartServer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.modelID = try c.decodeIfPresent(String.self, forKey: .modelID) ?? "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16"
        self.sttModelID = try c.decodeIfPresent(String.self, forKey: .sttModelID) ?? "mlx-community/parakeet-tdt-0.6b-v3"
        let port = try c.decodeIfPresent(Int.self, forKey: .serverPort) ?? 18421
        self.serverPort = min(max(port, 1024), 65535)
        let t = try c.decodeIfPresent(Int.self, forKey: .timeoutMs) ?? 15000
        self.timeoutMs = min(max(t, 1500), 90000)
        self.autoStartServer = try c.decodeIfPresent(Bool.self, forKey: .autoStartServer) ?? true
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var userLanguageCode: String
    public var remoteLanguageCode: String
    public var activePreset: EnginePreset
    public var outgoingConfig: ChannelPipelineConfig
    public var incomingConfig: ChannelPipelineConfig
    public var audio: AudioRoutingSettings
    public var mimo: MiMoSettings
    public var localVoice: LocalVoiceCloneSettings
    public var tone: TranslationTone
    public var glossary: [GlossaryEntry]
    public var hasCompletedOnboarding: Bool

    enum CodingKeys: String, CodingKey {
        case userLanguageCode
        case remoteLanguageCode
        case activePreset
        case outgoingConfig
        case incomingConfig
        case audio
        case mimo
        case localVoice
        case tone
        case glossary
        case hasCompletedOnboarding
    }

    public init(
        userLanguageCode: String = "es",
        remoteLanguageCode: String = "en",
        activePreset: EnginePreset = .turboLocal,
        outgoingConfig: ChannelPipelineConfig = ChannelPipelineConfig(
            sttEngine: .appleSpeechAnalyzer,
            translationEngine: .appleTranslation,
            ttsEngine: .appleSystem,
            voiceProfileID: nil,
            speechRate: 1.0,
            segmentationMode: .simultaneous
        ),
        incomingConfig: ChannelPipelineConfig = ChannelPipelineConfig(
            sttEngine: .appleSpeechAnalyzer,
            translationEngine: .appleTranslation,
            ttsEngine: .appleSystem,
            voiceProfileID: nil,
            speechRate: 1.10,
            segmentationMode: .simultaneous
        ),
        audio: AudioRoutingSettings = AudioRoutingSettings(),
        mimo: MiMoSettings = MiMoSettings(),
        localVoice: LocalVoiceCloneSettings = LocalVoiceCloneSettings(),
        tone: TranslationTone = .professional,
        glossary: [GlossaryEntry] = [],
        hasCompletedOnboarding: Bool = false
    ) {
        self.userLanguageCode = userLanguageCode
        self.remoteLanguageCode = remoteLanguageCode
        self.activePreset = activePreset
        self.outgoingConfig = outgoingConfig
        self.incomingConfig = incomingConfig
        self.audio = audio
        self.mimo = mimo
        self.localVoice = localVoice
        self.tone = tone
        self.glossary = glossary
        self.hasCompletedOnboarding = hasCompletedOnboarding
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.userLanguageCode = try c.decodeIfPresent(String.self, forKey: .userLanguageCode) ?? "es"
        self.remoteLanguageCode = try c.decodeIfPresent(String.self, forKey: .remoteLanguageCode) ?? "en"
        self.activePreset = try c.decodeIfPresent(EnginePreset.self, forKey: .activePreset) ?? .turboLocal
        self.outgoingConfig = try c.decodeIfPresent(ChannelPipelineConfig.self, forKey: .outgoingConfig) ?? ChannelPipelineConfig()
        self.incomingConfig = try c.decodeIfPresent(ChannelPipelineConfig.self, forKey: .incomingConfig) ?? ChannelPipelineConfig(speechRate: 1.10, segmentationMode: .simultaneous)
        self.audio = try c.decodeIfPresent(AudioRoutingSettings.self, forKey: .audio) ?? AudioRoutingSettings()
        self.mimo = try c.decodeIfPresent(MiMoSettings.self, forKey: .mimo) ?? MiMoSettings()
        self.localVoice = try c.decodeIfPresent(LocalVoiceCloneSettings.self, forKey: .localVoice) ?? LocalVoiceCloneSettings()
        self.tone = try c.decodeIfPresent(TranslationTone.self, forKey: .tone) ?? .professional
        self.glossary = try c.decodeIfPresent([GlossaryEntry].self, forKey: .glossary) ?? []
        self.hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
    }

    public func applying(preset: EnginePreset, clonedVoiceProfileID: UUID? = nil) -> AppSettings {
        var copy = self
        copy.activePreset = preset
        switch preset {
        case .precisionLocal, .fastLocal, .convertedLocal:
            let stt: STTEngineKind = preset == .precisionLocal ? .localParakeetMLX : .appleSpeechAnalyzer
            let voice: TTSEngineKind = preset == .precisionLocal ? .appleSystem : .piperONNX
            copy.outgoingConfig = ChannelPipelineConfig(sttEngine: stt,
                ttsEngine: preset == .convertedLocal ? .rvcVoiceConversion : voice,
                speechRate: outgoingConfig.speechRate, segmentationMode: .simultaneous)
            copy.incomingConfig = ChannelPipelineConfig(sttEngine: stt, ttsEngine: voice,
                speechRate: incomingConfig.speechRate, segmentationMode: .simultaneous)
        case .turboLocal:
            copy.outgoingConfig = ChannelPipelineConfig(
                sttEngine: .appleSpeechAnalyzer,
                translationEngine: .appleTranslation,
                ttsEngine: .appleSystem,
                voiceProfileID: nil,
                speechRate: outgoingConfig.speechRate,
                segmentationMode: .simultaneous
            )
            copy.incomingConfig = ChannelPipelineConfig(
                sttEngine: .appleSpeechAnalyzer,
                translationEngine: .appleTranslation,
                ttsEngine: .appleSystem,
                voiceProfileID: nil,
                speechRate: max(incomingConfig.speechRate, 1.08),
                segmentationMode: .simultaneous
            )
        case .hybridSmart:
            copy.outgoingConfig = ChannelPipelineConfig(
                sttEngine: .appleSpeechAnalyzer,
                translationEngine: .mimoFlash,
                ttsEngine: .appleSystem,
                voiceProfileID: nil,
                speechRate: outgoingConfig.speechRate,
                segmentationMode: outgoingConfig.segmentationMode
            )
            copy.incomingConfig = ChannelPipelineConfig(
                sttEngine: .appleSpeechAnalyzer,
                translationEngine: .mimoFlash,
                ttsEngine: .appleSystem,
                voiceProfileID: nil,
                speechRate: max(incomingConfig.speechRate, 1.08),
                segmentationMode: incomingConfig.segmentationMode
            )
        case .localClonedVoice:
            copy.outgoingConfig = ChannelPipelineConfig(
                sttEngine: .appleSpeechAnalyzer,
                translationEngine: .appleTranslation,
                ttsEngine: .localVoiceClone,
                voiceProfileID: clonedVoiceProfileID ?? outgoingConfig.voiceProfileID,
                speechRate: outgoingConfig.speechRate,
                segmentationMode: outgoingConfig.segmentationMode
            )
            copy.incomingConfig = ChannelPipelineConfig(
                sttEngine: .appleSpeechAnalyzer,
                translationEngine: .appleTranslation,
                ttsEngine: .appleSystem,
                voiceProfileID: nil,
                speechRate: max(incomingConfig.speechRate, 1.08),
                segmentationMode: incomingConfig.segmentationMode
            )
        case .clonedVoice:
            copy.outgoingConfig = ChannelPipelineConfig(
                sttEngine: .appleSpeechAnalyzer,
                translationEngine: .mimoFlash,
                ttsEngine: .mimoVoiceClone,
                voiceProfileID: clonedVoiceProfileID ?? outgoingConfig.voiceProfileID,
                speechRate: outgoingConfig.speechRate,
                segmentationMode: outgoingConfig.segmentationMode
            )
            copy.incomingConfig = ChannelPipelineConfig(
                sttEngine: .appleSpeechAnalyzer,
                translationEngine: .mimoFlash,
                ttsEngine: .appleSystem,
                voiceProfileID: nil,
                speechRate: max(incomingConfig.speechRate, 1.08),
                segmentationMode: incomingConfig.segmentationMode
            )
        case .fullMiMo:
            copy.outgoingConfig = ChannelPipelineConfig(
                sttEngine: .appleSpeechAnalyzer,
                translationEngine: .mimoFlash,
                ttsEngine: .mimoPresetTTS,
                voiceProfileID: outgoingConfig.voiceProfileID,
                speechRate: outgoingConfig.speechRate,
                segmentationMode: outgoingConfig.segmentationMode
            )
            copy.incomingConfig = ChannelPipelineConfig(
                sttEngine: .appleSpeechAnalyzer,
                translationEngine: .mimoFlash,
                ttsEngine: .mimoPresetTTS,
                voiceProfileID: incomingConfig.voiceProfileID,
                speechRate: max(incomingConfig.speechRate, 1.08),
                segmentationMode: incomingConfig.segmentationMode
            )
        case .custom:
            break
        }
        return copy
    }
}

extension AppSettings {
    /// Configure new installations only. Imported voice references stay on this Mac.
    public mutating func configureFirstLaunch(cloneID: UUID?) {
        guard !hasCompletedOnboarding else { return }
        activePreset = .custom
        let piperLanguages = ["en", "es"]
        incomingConfig = ChannelPipelineConfig(
            sttEngine: piperLanguages.contains(remoteLanguageCode) ? .localParakeetMLX : .appleSpeechAnalyzer,
            ttsEngine: piperLanguages.contains(userLanguageCode) ? .piperONNX : .appleSystem,
            speechRate: 1.25, segmentationMode: .simultaneous)
        outgoingConfig = ChannelPipelineConfig(
            ttsEngine: cloneID != nil ? .localVoiceClone :
                (piperLanguages.contains(remoteLanguageCode) ? .piperONNX : .appleSystem),
            voiceProfileID: cloneID, segmentationMode: .fullSentence)
        audio.endpointSilenceMs = 400
        audio.maxClauseWords = 10
    }
}
