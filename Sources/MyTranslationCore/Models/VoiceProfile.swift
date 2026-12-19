import Foundation

public enum VoiceProfileKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case appleSystem
    case applePersonalVoice
    case mimoPreset
    case mimoCloned
    case localCloned
    case piperONNX
    case rvcModel

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleSystem: return "Voz macOS"
        case .applePersonalVoice: return "Apple Personal Voice"
        case .mimoPreset: return "Xiaomi MiMo Preset"
        case .mimoCloned: return "Xiaomi MiMo Voz Clonada"
        case .localCloned: return "Voz Clonada Local (M4)"
        case .piperONNX: return "Piper TTS (.onnx)"
        case .rvcModel: return "Applio / RVC (.pth)"
        }
    }
}

public struct VoiceProfile: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var kind: VoiceProfileKind
    public var languageCode: String?
    public var systemVoiceIdentifier: String?
    public var mimoPresetVoiceName: String?
    public var referenceAudioFilename: String?
    public var referenceMimeType: String?
    public var referenceTranscript: String?
    public var durationSeconds: Double?
    public var fileSizeBytes: Int?
    public var styleInstruction: String?
    public var modelFilename: String?
    public var companionFilename: String?
    public var rvcPitchSemitones: Int?
    public var rvcIndexRate: Float?
    public var createdAt: Date

    public var isClonedSampleProfile: Bool {
        kind == .mimoCloned || kind == .localCloned
    }

    public var isTrainedModelProfile: Bool {
        kind == .piperONNX || kind == .rvcModel
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case kind
        case languageCode
        case systemVoiceIdentifier
        case mimoPresetVoiceName
        case referenceAudioFilename
        case referenceMimeType
        case referenceTranscript
        case durationSeconds
        case fileSizeBytes
        case styleInstruction
        case modelFilename
        case companionFilename
        case rvcPitchSemitones
        case rvcIndexRate
        case createdAt
    }

    public init(
        id: UUID = UUID(),
        name: String,
        kind: VoiceProfileKind,
        languageCode: String? = nil,
        systemVoiceIdentifier: String? = nil,
        mimoPresetVoiceName: String? = nil,
        referenceAudioFilename: String? = nil,
        referenceMimeType: String? = nil,
        referenceTranscript: String? = nil,
        durationSeconds: Double? = nil,
        fileSizeBytes: Int? = nil,
        styleInstruction: String? = nil,
        modelFilename: String? = nil,
        companionFilename: String? = nil,
        rvcPitchSemitones: Int? = nil,
        rvcIndexRate: Float? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.languageCode = languageCode
        self.systemVoiceIdentifier = systemVoiceIdentifier
        self.mimoPresetVoiceName = mimoPresetVoiceName
        self.referenceAudioFilename = referenceAudioFilename
        self.referenceMimeType = referenceMimeType
        self.referenceTranscript = referenceTranscript
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
        self.styleInstruction = styleInstruction
        self.modelFilename = modelFilename
        self.companionFilename = companionFilename
        self.rvcPitchSemitones = rvcPitchSemitones
        self.rvcIndexRate = rvcIndexRate
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.kind = try c.decode(VoiceProfileKind.self, forKey: .kind)
        self.languageCode = try c.decodeIfPresent(String.self, forKey: .languageCode)
        self.systemVoiceIdentifier = try c.decodeIfPresent(String.self, forKey: .systemVoiceIdentifier)
        self.mimoPresetVoiceName = try c.decodeIfPresent(String.self, forKey: .mimoPresetVoiceName)
        self.referenceAudioFilename = try c.decodeIfPresent(String.self, forKey: .referenceAudioFilename)
        self.referenceMimeType = try c.decodeIfPresent(String.self, forKey: .referenceMimeType)
        self.referenceTranscript = try c.decodeIfPresent(String.self, forKey: .referenceTranscript)
        self.durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        self.fileSizeBytes = try c.decodeIfPresent(Int.self, forKey: .fileSizeBytes)
        self.styleInstruction = try c.decodeIfPresent(String.self, forKey: .styleInstruction)
        self.modelFilename = try c.decodeIfPresent(String.self, forKey: .modelFilename)
        self.companionFilename = try c.decodeIfPresent(String.self, forKey: .companionFilename)
        self.rvcPitchSemitones = try c.decodeIfPresent(Int.self, forKey: .rvcPitchSemitones)
        self.rvcIndexRate = try c.decodeIfPresent(Float.self, forKey: .rvcIndexRate)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    public static let defaultMiMoPresets: [VoiceProfile] = [
        VoiceProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111101")!,
            name: "MiMo Milo (Natural EN/ES)",
            kind: .mimoPreset,
            mimoPresetVoiceName: "Milo",
            styleInstruction: "Speak clearly in a natural conversational meeting tone."
        ),
        VoiceProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111102")!,
            name: "MiMo Mia (Cálida)",
            kind: .mimoPreset,
            mimoPresetVoiceName: "Mia",
            styleInstruction: "Speak clearly and warmly at a steady meeting pace."
        ),
        VoiceProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111103")!,
            name: "MiMo Chloe",
            kind: .mimoPreset,
            mimoPresetVoiceName: "Chloe",
            styleInstruction: "Speak clearly and professionally."
        ),
        VoiceProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111104")!,
            name: "MiMo Dean",
            kind: .mimoPreset,
            mimoPresetVoiceName: "Dean",
            styleInstruction: "Speak clearly and confidently."
        )
    ]
}

public struct VoiceValidationReport: Equatable, Sendable {
    public let isValid: Bool
    public let durationSeconds: Double
    public let sampleRate: Double
    public let channels: Int
    public let fileSizeBytes: Int
    public let rmsDb: Float
    public let peakAmplitude: Float
    public let clippingRatio: Float
    public let mimeType: String
    public let warnings: [String]
    public let rejectionReason: String?

    public init(
        isValid: Bool,
        durationSeconds: Double,
        sampleRate: Double,
        channels: Int,
        fileSizeBytes: Int,
        rmsDb: Float,
        peakAmplitude: Float,
        clippingRatio: Float,
        mimeType: String,
        warnings: [String],
        rejectionReason: String?
    ) {
        self.isValid = isValid
        self.durationSeconds = durationSeconds
        self.sampleRate = sampleRate
        self.channels = channels
        self.fileSizeBytes = fileSizeBytes
        self.rmsDb = rmsDb
        self.peakAmplitude = peakAmplitude
        self.clippingRatio = clippingRatio
        self.mimeType = mimeType
        self.warnings = warnings
        self.rejectionReason = rejectionReason
    }
}

/// Self-contained portable voice file (`.myvoice`) allowing users to back up and re-import cloned voices across Macs/reinstalls.
public struct PortableVoiceArchive: Codable, Sendable {
    public let formatVersion: Int
    public let name: String
    public let languageCode: String?
    public let referenceTranscript: String?
    public let styleInstruction: String?
    public let mimeType: String
    public let fileExtension: String
    public let audioBase64: String
    public let durationSeconds: Double?
    public let exportedAt: Date

    public init(
        formatVersion: Int = 1,
        name: String,
        languageCode: String? = nil,
        referenceTranscript: String? = nil,
        styleInstruction: String? = nil,
        mimeType: String,
        fileExtension: String,
        audioBase64: String,
        durationSeconds: Double? = nil,
        exportedAt: Date = Date()
    ) {
        self.formatVersion = formatVersion
        self.name = name
        self.languageCode = languageCode
        self.referenceTranscript = referenceTranscript
        self.styleInstruction = styleInstruction
        self.mimeType = mimeType
        self.fileExtension = fileExtension
        self.audioBase64 = audioBase64
        self.durationSeconds = durationSeconds
        self.exportedAt = exportedAt
    }
}
