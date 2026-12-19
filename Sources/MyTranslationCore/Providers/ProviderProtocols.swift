import AVFAudio
import Foundation

public struct TranscriptionEvent: Sendable {
    public let id: UUID
    public let channel: PipelineChannel
    public let text: String
    public let isFinal: Bool
    public let confidence: Float?
    public let speechDetected: Bool?
    public let mediaRange: Range<Double>?
    public let audioStart: ContinuousClock.Instant?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        channel: PipelineChannel,
        text: String,
        isFinal: Bool,
        confidence: Float? = nil,
        speechDetected: Bool? = nil,
        audioStart: ContinuousClock.Instant? = nil,
        mediaRange: Range<Double>? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.channel = channel
        self.text = text
        self.isFinal = isFinal
        self.confidence = confidence
        self.speechDetected = speechDetected
        self.mediaRange = mediaRange
        self.audioStart = audioStart
        self.timestamp = timestamp
    }
}

public protocol SpeechToTextProvider: Sendable {
    var providerID: String { get }
    func prepare(language: Locale.Language) async throws
    func startStream(
        audioStream: AsyncStream<SendableAudioBuffer>,
        channel: PipelineChannel,
        language: Locale.Language
    ) -> AsyncThrowingStream<TranscriptionEvent, Error>
    func finalizeCurrentUtterance() async
    func stop() async
}

public struct ConversationPair: Equatable, Sendable {
    public let source: String
    public let target: String

    public init(source: String, target: String) {
        self.source = source
        self.target = target
    }
}

public struct TranslationContext: Sendable {
    public let sourceLanguage: Locale.Language
    public let targetLanguage: Locale.Language
    public let channel: PipelineChannel
    public let recentHistory: [ConversationPair]
    public let glossary: [GlossaryEntry]
    public let tone: TranslationTone
    public let removeFillerWords: Bool

    public init(
        sourceLanguage: Locale.Language,
        targetLanguage: Locale.Language,
        channel: PipelineChannel,
        recentHistory: [ConversationPair] = [],
        glossary: [GlossaryEntry] = [],
        tone: TranslationTone = .professional,
        removeFillerWords: Bool = true
    ) {
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.channel = channel
        self.recentHistory = recentHistory
        self.glossary = glossary
        self.tone = tone
        self.removeFillerWords = removeFillerWords
    }
}

public struct TranslationResult: Sendable {
    public let sourceText: String
    public let translatedText: String
    public let latencyMs: Double
    public let usedFallback: Bool
    public let engineUsed: String

    public init(
        sourceText: String,
        translatedText: String,
        latencyMs: Double,
        usedFallback: Bool,
        engineUsed: String
    ) {
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.latencyMs = latencyMs
        self.usedFallback = usedFallback
        self.engineUsed = engineUsed
    }
}

public protocol TranslationProvider: Sendable {
    var providerID: String { get }
    func prepare(from source: Locale.Language, to target: Locale.Language) async throws
    func translate(_ text: String, context: TranslationContext) async throws -> TranslationResult
}

public struct SynthesisRequest: Sendable {
    public let sequenceID: UInt64
    public let text: String
    public let language: Locale.Language
    public let voiceProfile: VoiceProfile
    public let speechRate: Float
    public let pitchMultiplier: Float
    public let styleInstruction: String?

    public init(
        sequenceID: UInt64,
        text: String,
        language: Locale.Language,
        voiceProfile: VoiceProfile,
        speechRate: Float = 1.0,
        pitchMultiplier: Float = 1.0,
        styleInstruction: String? = nil
    ) {
        self.sequenceID = sequenceID
        self.text = text
        self.language = language
        self.voiceProfile = voiceProfile
        self.speechRate = speechRate
        self.pitchMultiplier = pitchMultiplier
        self.styleInstruction = styleInstruction
    }
}

public enum SynthesisChunk: Sendable {
    case audioBuffer(SendableAudioBuffer)
    case completed(ttfaMs: Double, totalMs: Double, usedFallback: Bool, engineUsed: String)
}

public protocol VoiceSynthesisProvider: Sendable {
    var providerID: String { get }
    var supportsStreaming: Bool { get }
    func prepare(profile: VoiceProfile, language: Locale.Language) async throws
    func synthesize(_ request: SynthesisRequest) -> AsyncThrowingStream<SynthesisChunk, Error>
}

public enum ProviderError: Error, LocalizedError, Sendable {
    case unsupportedLanguage(String)
    case assetsNotInstalled(String)
    case missingAPIKey
    case missingVoiceReferenceFile
    case synthesisFailed(String)
    case translationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedLanguage(let lang):
            return "El idioma '\(lang)' no está soportado por el motor seleccionado."
        case .assetsNotInstalled(let detail):
            return "Faltan paquetes de idioma de macOS: \(detail)"
        case .missingAPIKey:
            return "No hay una API Key configurada para Xiaomi MiMo."
        case .missingVoiceReferenceFile:
            return "No se encontró el archivo de referencia de voz clonada."
        case .synthesisFailed(let reason):
            return "Error al sintetizar voz: \(reason)"
        case .translationFailed(let reason):
            return "Error al traducir: \(reason)"
        }
    }
}
