import Foundation

public enum PipelineChannel: String, Codable, Sendable {
    case outgoing // Usuario -> Llamada
    case incoming // Llamada -> Usuario

    public var displayName: String {
        switch self {
        case .outgoing: return "Tú → Llamada"
        case .incoming: return "Llamada → Tú"
        }
    }
}

public struct LatencyMetrics: Codable, Equatable, Sendable {
    public let sttFinalizeMs: Double
    public let translationMs: Double
    public let ttsTtfaMs: Double
    public let totalEndToEndMs: Double
    public let playbackWaitMs: Double?
    public var processingMs: Double {
        max(0, totalEndToEndMs - sttFinalizeMs - (playbackWaitMs ?? 0))
    }
    public let engineSummary: String
    public let usedFallback: Bool
    public let timestamp: Date

    public init(
        sttFinalizeMs: Double,
        translationMs: Double,
        ttsTtfaMs: Double,
        totalEndToEndMs: Double,
        engineSummary: String,
        usedFallback: Bool,
        playbackWaitMs: Double? = nil,
        timestamp: Date = Date()
    ) {
        self.sttFinalizeMs = sttFinalizeMs
        self.translationMs = translationMs
        self.ttsTtfaMs = ttsTtfaMs
        self.totalEndToEndMs = totalEndToEndMs
        self.playbackWaitMs = playbackWaitMs
        self.engineSummary = engineSummary
        self.usedFallback = usedFallback
        self.timestamp = timestamp
    }
}

public struct TranscriptSegment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sequenceID: UInt64
    public let channel: PipelineChannel
    public let sourceLanguage: String
    public let targetLanguage: String
    public var sourceText: String
    public var translatedText: String
    public var isFinal: Bool
    public var metrics: LatencyMetrics?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        sequenceID: UInt64,
        channel: PipelineChannel,
        sourceLanguage: String,
        targetLanguage: String,
        sourceText: String,
        translatedText: String = "",
        isFinal: Bool,
        metrics: LatencyMetrics? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.sequenceID = sequenceID
        self.channel = channel
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.isFinal = isFinal
        self.metrics = metrics
        self.timestamp = timestamp
    }
}
