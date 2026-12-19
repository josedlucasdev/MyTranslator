import CoreAudio
import Foundation

public enum SessionPhase: Equatable, Sendable {
    case idle
    case checkingPermissions
    case preparingAssets
    case active
    case paused
    case passthrough
    case recoveringAudio
    case error(String)

    public var displayName: String {
        switch self {
        case .idle: return "Inactivo"
        case .checkingPermissions: return "Verificando permisos"
        case .preparingAssets: return "Preparando modelos"
        case .active: return "En vivo"
        case .paused: return "Pausado"
        case .passthrough: return "Passthrough (Directo)"
        case .recoveringAudio: return "Reconectando audio"
        case .error: return "Error"
        }
    }

    public var isRunningOrRecovering: Bool {
        switch self {
        case .active, .paused, .passthrough, .recoveringAudio, .checkingPermissions, .preparingAssets:
            return true
        case .idle, .error:
            return false
        }
    }
}

public struct AudioDeviceInfo: Identifiable, Equatable, Hashable, Sendable {
    public let deviceID: AudioDeviceID
    public let uid: String
    public let name: String
    public let transportType: UInt32
    public let inputChannels: Int
    public let outputChannels: Int
    public let nominalSampleRate: Double
    public let isVirtual: Bool
    public let isBlackHole: Bool
    public let isBluetooth: Bool
    public let isBuiltInSpeaker: Bool

    public var id: String { uid }

    public var isInputCapable: Bool { inputChannels > 0 }
    public var isOutputCapable: Bool { outputChannels > 0 }

    public var isBluetoothHFP: Bool {
        isBluetooth && nominalSampleRate > 0 && nominalSampleRate <= 24_000
    }

    public init(
        deviceID: AudioDeviceID,
        uid: String,
        name: String,
        transportType: UInt32,
        inputChannels: Int,
        outputChannels: Int,
        nominalSampleRate: Double,
        isVirtual: Bool,
        isBlackHole: Bool,
        isBluetooth: Bool,
        isBuiltInSpeaker: Bool
    ) {
        self.deviceID = deviceID
        self.uid = uid
        self.name = name
        self.transportType = transportType
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
        self.nominalSampleRate = nominalSampleRate
        self.isVirtual = isVirtual
        self.isBlackHole = isBlackHole
        self.isBluetooth = isBluetooth
        self.isBuiltInSpeaker = isBuiltInSpeaker
    }
}

public struct RunningAudioAppInfo: Identifiable, Equatable, Hashable, Sendable {
    public let bundleIdentifier: String
    public let displayName: String
    public let pids: [pid_t]
    public let processObjectIDs: [AudioObjectID]
    public let isCurrentlyProducingAudio: Bool

    public var id: String { bundleIdentifier }

    public init(
        bundleIdentifier: String,
        displayName: String,
        pids: [pid_t],
        processObjectIDs: [AudioObjectID],
        isCurrentlyProducingAudio: Bool
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.pids = pids
        self.processObjectIDs = processObjectIDs
        self.isCurrentlyProducingAudio = isCurrentlyProducingAudio
    }

    public static let allSystemAudioBundleID = "__ALL_SYSTEM_AUDIO__"

    public static let knownMeetingBundleIDs: [(bundleID: String, label: String)] = [
        ("us.zoom.xos", "Zoom"),
        ("com.google.Chrome", "Google Chrome (Meet / YouTube)"),
        ("com.apple.Safari", "Safari (Meet / YouTube)"),
        ("company.thebrowser.Browser", "Arc (Meet / YouTube)"),
        ("com.microsoft.edgemac", "Microsoft Edge (Meet / YouTube)"),
        ("com.brave.Browser", "Brave (Meet / YouTube)"),
        ("org.mozilla.firefox", "Firefox (Meet / YouTube)"),
        ("com.microsoft.teams2", "Microsoft Teams")
    ]
}

public enum PermissionStatus: String, Sendable {
    case granted
    case denied
    case notDetermined
    case unavailable

    public var displayName: String {
        switch self {
        case .granted: return "Concedido"
        case .denied: return "Denegado"
        case .notDetermined: return "Pendiente"
        case .unavailable: return "No disponible"
        }
    }
}

public struct PermissionSnapshot: Equatable, Sendable {
    public var microphone: PermissionStatus
    public var speechRecognition: PermissionStatus
    public var systemAudioCaptureReady: Bool

    public init(
        microphone: PermissionStatus = .notDetermined,
        speechRecognition: PermissionStatus = .notDetermined,
        systemAudioCaptureReady: Bool = true
    ) {
        self.microphone = microphone
        self.speechRecognition = speechRecognition
        self.systemAudioCaptureReady = systemAudioCaptureReady
    }

    public var allRequiredGranted: Bool {
        microphone == .granted && speechRecognition == .granted
    }
}

public struct DiagnosticSnapshot: Codable, Sendable {
    public let generatedAt: Date
    public let macOSVersion: String
    public let activePreset: String
    public let userLanguage: String
    public let remoteLanguage: String
    public let targetAppBundleID: String?
    public let virtualMicName: String?
    public let virtualMicUnderruns: Int
    public let virtualMicOverruns: Int
    public let mixerOriginalUnderruns: Int
    public let mixerTranslatedUnderruns: Int
    public let recentLatencies: [LatencyMetrics]
    public let p50TotalMs: Double?
    public let recentLogs: [String]

    public init(
        generatedAt: Date = Date(),
        macOSVersion: String,
        activePreset: String,
        userLanguage: String,
        remoteLanguage: String,
        targetAppBundleID: String?,
        virtualMicName: String?,
        virtualMicUnderruns: Int,
        virtualMicOverruns: Int,
        mixerOriginalUnderruns: Int,
        mixerTranslatedUnderruns: Int,
        recentLatencies: [LatencyMetrics],
        p50TotalMs: Double?,
        recentLogs: [String]
    ) {
        self.generatedAt = generatedAt
        self.macOSVersion = macOSVersion
        self.activePreset = activePreset
        self.userLanguage = userLanguage
        self.remoteLanguage = remoteLanguage
        self.targetAppBundleID = targetAppBundleID
        self.virtualMicName = virtualMicName
        self.virtualMicUnderruns = virtualMicUnderruns
        self.virtualMicOverruns = virtualMicOverruns
        self.mixerOriginalUnderruns = mixerOriginalUnderruns
        self.mixerTranslatedUnderruns = mixerTranslatedUnderruns
        self.recentLatencies = recentLatencies
        self.p50TotalMs = p50TotalMs
        self.recentLogs = recentLogs
    }
}
