import AVFAudio
import AVFoundation
import AppKit
import CoreAudio
import Foundation
import NaturalLanguage
import Observation
@preconcurrency import Speech
import Synchronization
@preconcurrency import Translation

@Observable
@MainActor
public final class AppCoordinator {
    // MARK: - Observable State
    public var settings: AppSettings
    public var sessionPhase: SessionPhase = .idle
    public var isMicMuted: Bool = false
    public var isPassthroughActive: Bool = false
    public var isPushToTalkPressed: Bool = false

    public var inputDevices: [AudioDeviceInfo] = []
    public var outputHeadsetDevices: [AudioDeviceInfo] = []
    public var virtualMicDevices: [AudioDeviceInfo] = []
    public var isBlackHoleBundleInstalledOnDisk: Bool = false
    public var runningCallApps: [RunningAudioAppInfo] = []

    public var voiceProfiles: [VoiceProfile] = []
    public var transcripts: [TranscriptSegment] = []
    public var volatileOutgoingText: String = ""
    public var volatileIncomingText: String = ""

    public var micRmsDb: Float = -90.0
    public var incomingRmsDb: Float = -90.0
    public var isMicGateOpen: Bool = false
    public var systemMicrophoneMode: SystemMicrophoneModeStatus = .standard
    private var sessionID = UUID()
    private var volatileIDs: [PipelineChannel: UInt64] = [:]
    private var finalizedIDs: [PipelineChannel: UInt64] = [:]
    private var sessionStartIndex = 0
    public var headsetQueueSeconds: Double = 0
    public var headsetTempo: Float = 1
    public var latestLatencyMs: Double?
    public var p50LatencyMs: Double?
    public var recentLatencies: [LatencyMetrics] = []
    public var fallbackBannerMessage: String?
    public var echoWarningMessage: String?
    public var bluetoothAdvisoryMessage: String?
    public var audioTestStatusMessage: String?

    public var permissions: PermissionSnapshot = PermissionSnapshot()
    public var hasSavedMiMoAPIKey: Bool = false
    public var lastMiMoTestResult: MiMoConnectionTestResult?
    public var localVoiceState: LocalVoiceServerState = .notInstalled
    public var localVoiceInstallLog: String = ""
    public var localSTTModelLoaded: Bool = false
    public var localSTTStatusMessage: String?
    public var isPreviewingVoice: Bool = false
    public var previewProgressText: String?
    public var recentLogs: [String] = []

    public var appleTranslationConfigToPrepare: TranslationSession.Configuration?
    public var sttAssetStatusText: String = "Sin verificar"
    public var translationAssetStatusText: String = "Sin verificar"

    // MARK: - Services
    public let settingsStore: SettingsStore
    public let keychainStore: KeychainStore
    public let voiceAssetStore: VoiceAssetStore
    public let phraseCache: PhraseAudioCache
    public let deviceManager: AudioDeviceManager
    public let processDiscovery: AudioProcessDiscovery
    public let voiceValidator: VoiceSampleValidator
    public let latencyTracker: LatencyTracker
    public let localVoiceServerManager: LocalVoiceServerManager

    private let micEngine = MicrophoneCaptureEngine()
    private let processTapEngine = ProcessTapCaptureEngine()
    private let virtualMicSink = BlackHoleVirtualMicSink()
    private let headsetMixer = HeadsetMixerEngine()
    private let mimoClient: MiMoAPIClient

    private var outgoingOrchestrator: ChannelOrchestrator?
    private var incomingOrchestrator: ChannelOrchestrator?
    private var meteringTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var activePreviewTask: Task<Void, Error>?
    private var previewUsesTempMixer: Bool = false

    public init(
        settingsStore: SettingsStore = SettingsStore(),
        keychainStore: KeychainStore = KeychainStore(),
        voiceAssetStore: VoiceAssetStore = VoiceAssetStore()
    ) {
        self.settingsStore = settingsStore
        self.keychainStore = keychainStore
        self.voiceAssetStore = voiceAssetStore
        self.phraseCache = PhraseAudioCache(maxEntries: 50)
        self.deviceManager = AudioDeviceManager()
        self.processDiscovery = AudioProcessDiscovery()
        self.voiceValidator = VoiceSampleValidator()
        self.latencyTracker = LatencyTracker(maxEntries: 50)
        self.localVoiceServerManager = LocalVoiceServerManager()

        let loadedSettings = settingsStore.load()
        self.settings = loadedSettings

        let ks = keychainStore
        let ss = settingsStore
        self.mimoClient = MiMoAPIClient(
            secretStore: ks,
            settingsProvider: { ss.load().mimo }
        )

        self.hasSavedMiMoAPIKey = ((try? keychainStore.loadAPIKey()) ?? nil)?.isEmpty == false

        deviceManager.onDevicesChanged = { [weak self] in
            Task { @MainActor in
                self?.handleAudioTopologyChanged()
            }
        }
        deviceManager.startMonitoring()

        refreshDevicesAndApps()
        refreshPermissions()
        refreshSystemMicrophoneMode()

        Task {
            await loadVoiceProfiles()
            await refreshLanguageAssetStatuses()
            await refreshLocalVoiceStatus()
        }
    }

    // MARK: - Device & App Refresh

    public func refreshDevicesAndApps() {
        inputDevices = deviceManager.inputDevices()
        outputHeadsetDevices = deviceManager.outputHeadsetDevices()
        virtualMicDevices = deviceManager.virtualMicDevices()
        isBlackHoleBundleInstalledOnDisk = deviceManager.isBlackHoleDriverInstalledOnDisk()
        runningCallApps = processDiscovery.discoverCallApplications()

        // Auto-select defaults if unset or missing
        if settings.audio.inputMicUID == nil || !inputDevices.contains(where: { $0.uid == settings.audio.inputMicUID }) {
            settings.audio.inputMicUID = deviceManager.defaultInputDevice()?.uid ?? inputDevices.first?.uid
        }
        if settings.audio.outputHeadsetUID == nil || !outputHeadsetDevices.contains(where: { $0.uid == settings.audio.outputHeadsetUID }) {
            let preferred = outputHeadsetDevices.first(where: { !$0.isBuiltInSpeaker }) ?? deviceManager.defaultOutputDevice()
            settings.audio.outputHeadsetUID = preferred?.uid ?? outputHeadsetDevices.first?.uid
        }
        if settings.audio.virtualMicUID == nil || !virtualMicDevices.contains(where: { $0.uid == settings.audio.virtualMicUID }) {
            settings.audio.virtualMicUID = deviceManager.findBlackHoleDevice()?.uid ?? virtualMicDevices.first?.uid
        }
        if let currentTarget = settings.audio.targetAppBundleID,
           !currentTarget.isEmpty,
           currentTarget != RunningAudioAppInfo.allSystemAudioBundleID,
           !runningCallApps.contains(where: { $0.bundleIdentifier == currentTarget }),
           let firstRunning = runningCallApps.first {
            settings.audio.targetAppBundleID = firstRunning.bundleIdentifier
        }

        evaluateDeviceAdvisories()
    }

    public func evaluateDeviceAdvisories() {
        let outDev = deviceManager.device(withUID: settings.audio.outputHeadsetUID)
        let inDev = deviceManager.device(withUID: settings.audio.inputMicUID)

        if let outDev, outDev.isBuiltInSpeaker {
            echoWarningMessage = "Advertencia de eco: seleccionaste los parlantes internos del Mac. Usa audífonos / headset para evitar bucles de traducción."
        } else {
            echoWarningMessage = nil
        }

        if let inDev, inDev.isBluetoothHFP {
            bluetoothAdvisoryMessage = "Headset Bluetooth en modo llamada (HFP 16 kHz). Consejo: usa el micrófono del MacBook y tus audífonos Bluetooth para máxima fidelidad."
        } else if let inDev, let outDev, inDev.isBluetooth && outDev.isBluetooth && inDev.uid == outDev.uid {
            bluetoothAdvisoryMessage = "Entrada y salida en el mismo dispositivo Bluetooth pueden reducir la calidad a HFP. Puedes combinar audífonos Bluetooth + mic del Mac."
        } else {
            bluetoothAdvisoryMessage = nil
        }
    }

    public func importTrainedModel(from url: URL, language: String) async throws {
        _ = try await voiceAssetStore.importTrainedModel(from: url, language: language)
        await loadVoiceProfiles()
    }

    public func loadVoiceProfiles() async {
        voiceProfiles = await voiceAssetStore.loadProfiles()
    }

    public func saveSettings() {
        try? settingsStore.save(settings)
        evaluateDeviceAdvisories()
        applyLiveAudioParameters()
    }

    public func applyLiveAudioParameters() {
        headsetMixer.updateMixParameters(
            dynamicDuckingEnabled: settings.audio.dynamicDuckingEnabled,
            originalDuckingVolume: settings.audio.originalDuckingVolume,
            originalIdleVolume: settings.audio.originalIdleVolume,
            translatedVolume: settings.audio.translatedPlaybackVolume
        )
        processTapEngine.configureSilenceThreshold(endpointSilenceMs: settings.audio.endpointSilenceMs, thresholdDb: -48)
        micEngine.configure(
            enableNoiseGate: settings.audio.enableNoiseGate,
            noiseGateThresholdDb: settings.audio.noiseGateThresholdDb,
            endpointSilenceMs: settings.audio.endpointSilenceMs,
            pushToTalkEnabled: settings.audio.pushToTalkEnabled
        )
    }

    public func refreshSystemMicrophoneMode() {
        let mode: AVCaptureDevice.MicrophoneMode
        if sessionPhase.isRunningOrRecovering {
            mode = AVCaptureDevice.activeMicrophoneMode
        } else {
            let active = AVCaptureDevice.activeMicrophoneMode
            mode = (active == .voiceIsolation) ? active : AVCaptureDevice.preferredMicrophoneMode
        }
        switch mode {
        case .voiceIsolation:
            systemMicrophoneMode = .voiceIsolation
        case .standard:
            systemMicrophoneMode = .standard
        case .wideSpectrum:
            systemMicrophoneMode = .wideSpectrum
        @unknown default:
            systemMicrophoneMode = .unknown
        }
    }

    public func openSystemVoiceIsolationPicker() {
        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
        refreshSystemMicrophoneMode()
        Task { [weak self] in
            for _ in 0..<16 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                self.refreshSystemMicrophoneMode()
            }
        }
    }

    public func applyPreset(_ preset: EnginePreset) {
        let firstCloned = voiceProfiles.first(where: \.isClonedSampleProfile)?.id
        settings = settings.applying(preset: preset, clonedVoiceProfileID: firstCloned)
        if preset == .convertedLocal {
            settings.outgoingConfig.voiceProfileID = voiceProfiles.first { $0.kind == .rvcModel }?.id
        }
        saveSettings()
        log("Preset cambiado a \(preset.displayName)")
    }

    public func swapLanguages() {
        let tmp = settings.userLanguageCode
        settings.userLanguageCode = settings.remoteLanguageCode
        settings.remoteLanguageCode = tmp
        saveSettings()
        Task { await refreshLanguageAssetStatuses() }
    }

    // MARK: - Permissions & Assets

    public func refreshPermissions() {
        let micStatus: PermissionStatus
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: micStatus = .granted
        case .denied, .restricted: micStatus = .denied
        case .notDetermined: micStatus = .notDetermined
        @unknown default: micStatus = .unavailable
        }

        let speechStatus: PermissionStatus
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speechStatus = .granted
        case .denied, .restricted: speechStatus = .denied
        case .notDetermined: speechStatus = .notDetermined
        @unknown default: speechStatus = .unavailable
        }

        permissions = PermissionSnapshot(
            microphone: micStatus,
            speechRecognition: speechStatus,
            systemAudioCaptureReady: true
        )
    }

    public func requestPermissions() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        _ = await Self.requestSpeechAuthorization()
        refreshPermissions()
    }

    nonisolated private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    public private(set) var installedSpeechPair: [String] = []
    public private(set) var installedTranslationPair: [String] = []
    public private(set) var needsReverseTranslation = false

    public func refreshLanguageAssetStatuses() async {
        let src = settings.userLanguageCode
        let dst = settings.remoteLanguageCode
        let pair = [src, dst]
        let sttSrc = await AppleSpeechAnalyzerProvider.assetStatus(for: Locale(identifier: src))
        let sttTgt = await AppleSpeechAnalyzerProvider.assetStatus(for: Locale(identifier: dst))
        let out = await AppleTranslationProvider.availability(
            from: Locale.Language(identifier: src), to: Locale.Language(identifier: dst))
        let incoming = await AppleTranslationProvider.availability(
            from: Locale.Language(identifier: dst), to: Locale.Language(identifier: src))
        guard pair == [settings.userLanguageCode, settings.remoteLanguageCode] else { return }
        let speechReady = sttSrc == .installed && sttTgt == .installed
        let ready = out == .installed && incoming == .installed
        installedSpeechPair = speechReady ? pair : []
        installedTranslationPair = ready ? pair : []
        needsReverseTranslation = out == .installed && incoming != .installed
        sttAssetStatusText = speechReady ? "Instalados (\(src) y \(dst))" : "Pendiente (\(src) y \(dst))"
        translationAssetStatusText = ready ? "Instalados (\(src) ↔ \(dst))" :
            (out == .unsupported || incoming == .unsupported ? "Combinación no compatible" : "Pendiente (\(src) ↔ \(dst))")
    }

    public func downloadSpeechAssets() async {
        do {
            sttAssetStatusText = "Descargando modelos de voz..."
            try await AppleSpeechAnalyzerProvider.ensureLanguageAssets(for: Locale(identifier: settings.userLanguageCode))
            try await AppleSpeechAnalyzerProvider.ensureLanguageAssets(for: Locale(identifier: settings.remoteLanguageCode))
            await refreshLanguageAssetStatuses()
        } catch {
            sttAssetStatusText = "Error: \(error.localizedDescription)"
        }
    }

    public func triggerTranslationPackDownload() {
        appleTranslationConfigToPrepare = TranslationSession.Configuration(
            source: Locale.Language(identifier: settings.userLanguageCode),
            target: Locale.Language(identifier: settings.remoteLanguageCode)
        )
    }

    // MARK: - Session Control

    public func startSession() async {
        guard !sessionPhase.isRunningOrRecovering else { return }

        sessionID = UUID()
        let startingSession = sessionID
        sessionStartIndex = transcripts.count
        volatileIDs.removeAll()
        finalizedIDs.removeAll()
        await latencyTracker.clear()
        sessionPhase = .checkingPermissions
        fallbackBannerMessage = nil
        refreshDevicesAndApps()
        refreshPermissions()
        refreshSystemMicrophoneMode()

        if !permissions.allRequiredGranted {
            await requestPermissions()
            if !permissions.allRequiredGranted {
                sessionPhase = .error("Faltan permisos de Micrófono o Reconocimiento de Voz en Ajustes del Sistema.")
                return
            }
        }

        guard let micDev = deviceManager.device(withUID: settings.audio.inputMicUID) ?? deviceManager.defaultInputDevice() else {
            sessionPhase = .error("No se encontró un micrófono de entrada disponible.")
            return
        }
        guard let headsetDev = deviceManager.device(withUID: settings.audio.outputHeadsetUID) ?? deviceManager.defaultOutputDevice() else {
            sessionPhase = .error("No se encontró un dispositivo de salida (headset).")
            return
        }

        let virtualDev = deviceManager.device(withUID: settings.audio.virtualMicUID) ?? deviceManager.findBlackHoleDevice()
        if virtualDev == nil {
            log("Aviso: No se encontró BlackHole 2ch; el Canal Saliente no emitirá hacia Meet/Zoom hasta instalarlo.")
        }

        sessionPhase = .preparingAssets

        do {
            applyLiveAudioParameters()

            // Prepare expensive models before starting bounded capture streams.
            let userLang = Locale.Language(identifier: settings.userLanguageCode)
            let remoteLang = Locale.Language(identifier: settings.remoteLanguageCode)

            let outOrch = buildOrchestrator(
                channel: .outgoing,
                config: settings.outgoingConfig,
                sourceLang: userLang,
                targetLang: remoteLang,
                queuedDuration: { [weak self] in self?.virtualMicSink.queuedDurationSeconds ?? 0 },
                emitAudio: { [weak self] buf in self?.virtualMicSink.enqueuePCM(buf.buffer) },
                flushOutput: { [weak self] in self?.virtualMicSink.flushWithFadeOut(durationMs: 10) }
            )
            self.outgoingOrchestrator = outOrch
            try await outOrch.prepare()
            guard sessionID == startingSession else { return }
            if let bundle = settings.audio.targetAppBundleID, !bundle.isEmpty {
                let inOrch = buildOrchestrator(
                    channel: .incoming,
                    config: settings.incomingConfig,
                    sourceLang: remoteLang,
                    targetLang: userLang,
                    queuedDuration: { [weak self] in self?.headsetMixer.queuedTranslatedDurationSeconds ?? 0 },
                    emitAudio: { [weak self] buf in self?.headsetMixer.enqueueTranslatedPCM(buf.buffer) },
                    flushOutput: { [weak self] in self?.headsetMixer.flushTranslatedWithFadeOut(durationMs: 10) }
                )
                self.incomingOrchestrator = inOrch
                try await inOrch.prepare()
            }
            guard sessionID == startingSession, sessionPhase == .preparingAssets else { return }

            // 1. Start output sinks first
            if let virtualDev {
                try virtualMicSink.start(deviceID: virtualDev.deviceID, sampleRate: virtualDev.nominalSampleRate)
            }
            try headsetMixer.start(deviceID: headsetDev.deviceID, sampleRate: headsetDev.nominalSampleRate)

            // 2. Configure buffer sizes
            let micFrameSize: UInt32 = micDev.isBluetoothHFP ? 512 : 256
            deviceManager.setPreferredBufferFrameSize(micFrameSize, on: micDev.deviceID)

            processTapEngine.setRecognitionPaused(false)
            micEngine.setMuted(isMicMuted)
            // 3. Start Microphone capture (Channel A)
            let micStream = try micEngine.start(
                deviceID: micDev.deviceID,
                enableVoiceProcessing: settings.audio.enableVoiceProcessing,
                isBluetoothHFP: micDev.isBluetoothHFP
            )

            // 4. Start Process Tap capture (Channel B) if target app is selected
            var tapStream: AsyncStream<SendableAudioBuffer>?
            if let targetBundle = settings.audio.targetAppBundleID, !targetBundle.isEmpty {
                let helperObjIDs = processDiscovery.processObjectIDs(forBundleID: targetBundle)
                let selfObjIDs = processDiscovery.selfAudioProcessObjectIDs()
                do {
                    tapStream = try processTapEngine.start(
                        bundleID: targetBundle,
                        fallbackProcessObjectIDs: helperObjIDs,
                        selfProcessObjectIDs: selfObjIDs,
                        muteWhenTapped: settings.audio.enableCallDucking,
                        originalBusRingBuffer: headsetMixer.originalBusRingBuffer,
                        originalBusFormat: headsetMixer.outputFormat
                    )
                } catch {
                    log("No se pudo iniciar Process Tap para \(targetBundle): \(error.localizedDescription)")
                    fallbackBannerMessage = "Captura de app pausada: \(error.localizedDescription)"
                }
            }

            try await outOrch.start(audioStream: micStream)
            if isPassthroughActive { await outOrch.setSuspended(true) }

            micEngine.onSilenceTimeout = { [weak outOrch] in
                Task { await outOrch?.notifySilenceTimeout() }
            }

            if let tapStream, let inOrch = incomingOrchestrator {
                let tapSilenceMs = settings.audio.endpointSilenceMs
                processTapEngine.configureSilenceThreshold(
                    endpointSilenceMs: tapSilenceMs,
                    thresholdDb: -48.0
                )
                try await inOrch.start(audioStream: tapStream)

                processTapEngine.onSilenceTimeout = { [weak inOrch] in
                    Task { await inOrch?.notifySilenceTimeout() }
                }
            }

            startMeteringLoop()
            sessionPhase = isPassthroughActive ? .passthrough : .active
            log("Sesión iniciada (\(settings.activePreset.displayName)).")
        } catch {
            await stopSession()
            sessionPhase = .error(error.localizedDescription)
            log("Error al iniciar sesión: \(error.localizedDescription)")
        }
    }

    public func stopSession() async {
        sessionID = UUID()
        meteringTask?.cancel()
        meteringTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil

        micEngine.onSilenceTimeout = nil
        processTapEngine.onSilenceTimeout = nil
        micEngine.stop()
        processTapEngine.stop()

        await outgoingOrchestrator?.stop()
        await incomingOrchestrator?.stop()
        outgoingOrchestrator = nil
        incomingOrchestrator = nil

        virtualMicSink.stop()
        headsetMixer.stop()

        headsetQueueSeconds = 0
        headsetTempo = 1
        micRmsDb = -90
        incomingRmsDb = -90
        volatileOutgoingText = ""
        volatileIncomingText = ""
        sessionPhase = .idle
        log("Sesión detenida.")
    }

    public func togglePause() async {
        switch sessionPhase {
        case .active, .passthrough:
            processTapEngine.setRecognitionPaused(true)
            micEngine.setMuted(true)
            await outgoingOrchestrator?.setSuspended(true)
            await incomingOrchestrator?.setSuspended(true)
            volatileOutgoingText = ""
            volatileIncomingText = ""
            sessionPhase = .paused
        case .paused:
            await outgoingOrchestrator?.setSuspended(isPassthroughActive)
            await incomingOrchestrator?.setSuspended(false)
            processTapEngine.setRecognitionPaused(false)
            micEngine.setMuted(isMicMuted)
            sessionPhase = isPassthroughActive ? .passthrough : .active
        case .idle, .error:
            await startSession()
        default:
            break
        }
    }

    public func toggleMute() {
        isMicMuted.toggle()
        micEngine.setMuted(isMicMuted || sessionPhase == .paused)
    }

    public func togglePassthrough() async {
        isPassthroughActive.toggle()
        if isPassthroughActive {
            await outgoingOrchestrator?.setSuspended(true)
            volatileOutgoingText = ""
            micEngine.setPassthrough(true, sink: virtualMicSink)
            if sessionPhase == .active {
                sessionPhase = .passthrough
            }
        } else {
            await outgoingOrchestrator?.setSuspended(sessionPhase == .paused)
            micEngine.setPassthrough(false, sink: virtualMicSink)
            if sessionPhase == .passthrough {
                sessionPhase = .active
            }
        }
    }

    public func setPushToTalkPressed(_ pressed: Bool) {
        guard settings.audio.pushToTalkEnabled else { return }
        isPushToTalkPressed = pressed
        micEngine.setPushToTalkPressed(pressed)
    }

    public func toggleIncomingSimultaneousMode() {
        let next: SegmentationMode = settings.incomingConfig.segmentationMode == .simultaneous
            ? .fullSentence
            : .simultaneous
        settings.incomingConfig.segmentationMode = next
        saveSettings()

        let tapSilenceMs = settings.audio.endpointSilenceMs
        processTapEngine.configureSilenceThreshold(
            endpointSilenceMs: tapSilenceMs,
            thresholdDb: -48.0
        )
        if let inOrch = incomingOrchestrator {
            Task { await inOrch.updateSegmentationMode(next) }
        }
        log("Modo entrante cambiado a \(next.displayName).")
    }

    public func toggleRemoveFillerWords() {
        setRemoveFillerWords(!settings.audio.removeFillerWords)
    }

    public func setRemoveFillerWords(_ enabled: Bool) {
        guard settings.audio.removeFillerWords != enabled else { return }
        settings.audio.removeFillerWords = enabled
        saveSettings()
        if let outOrch = outgoingOrchestrator {
            Task { await outOrch.updateRemoveFillerWords(enabled) }
        }
        if let inOrch = incomingOrchestrator {
            Task { await inOrch.updateRemoveFillerWords(enabled) }
        }
        log(enabled ? "Filtro anti-muletillas activado." : "Filtro anti-muletillas desactivado.")
    }

    public func naturalSystemVoiceOptions(for languageCode: String) -> [AppleTTSProvider.SystemVoiceOption] {
        AppleTTSProvider.naturalVoiceOptions(for: languageCode)
    }

    public func bestNaturalVoiceDisplayName(for languageCode: String) -> String {
        AppleTTSProvider.naturalVoiceOptions(for: languageCode).first?.displayName ?? "Voz macOS"
    }

    public func updatePreferredSystemVoice(channel: PipelineChannel, identifier: String?) {
        switch channel {
        case .outgoing:
            settings.outgoingConfig.preferredSystemVoiceIdentifier = identifier
            saveSettings()
            if let outOrch = outgoingOrchestrator {
                let profile = resolveVoiceProfile(for: settings.outgoingConfig, targetLanguageCode: settings.remoteLanguageCode)
                let glossary = settings.glossary
                let tone = settings.tone
                let rate = settings.outgoingConfig.speechRate
                Task { await outOrch.updateContext(glossary: glossary, tone: tone, speechRate: rate, voiceProfile: profile) }
            }
        case .incoming:
            settings.incomingConfig.preferredSystemVoiceIdentifier = identifier
            saveSettings()
            if let inOrch = incomingOrchestrator {
                let profile = resolveVoiceProfile(for: settings.incomingConfig, targetLanguageCode: settings.userLanguageCode)
                let glossary = settings.glossary
                let tone = settings.tone
                let rate = settings.incomingConfig.speechRate
                Task { await inOrch.updateContext(glossary: glossary, tone: tone, speechRate: rate, voiceProfile: profile) }
            }
        }
        log("Voz natural actualizada para \(channel.displayName).")
    }

    public func previewSystemVoice(identifier: String?, languageCode: String) async throws {
        let resolvedID = identifier ?? AppleTTSProvider.bestNaturalVoice(for: languageCode)?.identifier
        let profile = VoiceProfile(
            name: "Voz Natural macOS",
            kind: .appleSystem,
            languageCode: languageCode,
            systemVoiceIdentifier: resolvedID
        )
        let sample = languageCode.lowercased().hasPrefix("es")
            ? "Hola, esta es la voz natural que escucharás al traducir tus llamadas."
            : "Hello, this is the natural voice you will hear during live translations."
        try await previewVoiceProfile(
            profile,
            sampleText: sample,
            languageCode: languageCode,
            overrideEngine: .appleSystem
        )
    }

    public func restartAudioSubsystem() async {
        let wasRunning = sessionPhase.isRunningOrRecovering
        await stopSession()
        refreshDevicesAndApps()
        if wasRunning {
            await startSession()
        }
    }

    public func switchTargetCallApp(bundleID: String) async {
        settings.audio.targetAppBundleID = bundleID
        saveSettings()
        if sessionPhase.isRunningOrRecovering {
            await restartAudioSubsystem()
        }
    }

    // MARK: - Testing & Utilities

    public func testHeadsetOutputTone() {
        Task {
            guard let headsetDev = deviceManager.device(withUID: settings.audio.outputHeadsetUID) ?? deviceManager.defaultOutputDevice() else {
                audioTestStatusMessage = "❌ No se encontró ningún dispositivo de salida (headset)."
                return
            }

            let wasIdle = !sessionPhase.isRunningOrRecovering
            do {
                if wasIdle {
                    headsetMixer.updateMixParameters(
                        dynamicDuckingEnabled: settings.audio.dynamicDuckingEnabled,
                        originalDuckingVolume: settings.audio.originalDuckingVolume,
                        originalIdleVolume: settings.audio.originalIdleVolume,
                        translatedVolume: settings.audio.translatedPlaybackVolume
                    )
                    try headsetMixer.start(deviceID: headsetDev.deviceID, sampleRate: headsetDev.nominalSampleRate)
                }
                audioTestStatusMessage = "🔊 Reproduciendo tono de prueba en \(headsetDev.name)..."
                headsetMixer.playTestChime()
                log("Tono de prueba reproducido en audífonos: \(headsetDev.name).")
                if wasIdle {
                    try? await Task.sleep(for: .milliseconds(1100))
                    headsetMixer.stop()
                }
                audioTestStatusMessage = "✅ Tono enviado a \(headsetDev.name). Si lo escuchaste, tus audífonos están listos."
            } catch {
                if wasIdle { headsetMixer.stop() }
                audioTestStatusMessage = "❌ Error reproduciendo en \(headsetDev.name): \(error.localizedDescription)"
                log("Error prueba audífonos: \(error.localizedDescription)")
            }
        }
    }

    public func playVirtualMicTestTone() {
        Task {
            guard let virtualDev = deviceManager.device(withUID: settings.audio.virtualMicUID) ?? deviceManager.findBlackHoleDevice() else {
                audioTestStatusMessage = "❌ No se detectó BlackHole 2ch activo en Core Audio. Vuelve al paso del micrófono virtual y pulsa Comprobar."
                return
            }

            let wasIdle = !sessionPhase.isRunningOrRecovering
            do {
                if wasIdle {
                    try virtualMicSink.start(deviceID: virtualDev.deviceID, sampleRate: virtualDev.nominalSampleRate)
                }
                audioTestStatusMessage = "🎙️ Enviando señal a \(virtualDev.name) (nota: va al micrófono virtual para Meet/Zoom, no a tus audífonos)..."

                let sink = virtualMicSink
                let peak = await Self.measureLoopbackPeak(deviceID: virtualDev.deviceID, durationMs: 850) {
                    sink.playTestTone(frequencyHz: 523.25, durationSeconds: 0.6)
                }

                if wasIdle {
                    virtualMicSink.stop()
                }

                if peak > 0.01 {
                    let db = 20.0 * log10(peak)
                    audioTestStatusMessage = "✅ Señal verificada en \(virtualDev.name) (\(String(format: "%.1f", db)) dBFS). Meet y Zoom recibirán tu voz correctamente."
                    log("Loopback verificado en \(virtualDev.name): \(String(format: "%.1f", db)) dBFS.")
                } else {
                    audioTestStatusMessage = "⚠️ Tono enviado a \(virtualDev.name), pero el loopback no registró señal (revisa permiso de Micrófono o volumen de BlackHole en Audio MIDI Setup)."
                    log("Loopback sin señal en \(virtualDev.name).")
                }
            } catch {
                if wasIdle { virtualMicSink.stop() }
                audioTestStatusMessage = "❌ Error al probar \(virtualDev.name): \(error.localizedDescription)"
                log("Error prueba Mic Virtual: \(error.localizedDescription)")
            }
        }
    }

    nonisolated private static func measureLoopbackPeak(
        deviceID: AudioDeviceID,
        durationMs: Int,
        triggerTone: @escaping @Sendable () -> Void
    ) async -> Float {
        var probeIOProcID: AudioDeviceIOProcID?
        var probeStarted = false
        let peakAmplitude = Atomic<UInt32>(Float(0.0).bitPattern)

        let createStatus = AudioDeviceCreateIOProcIDWithBlock(&probeIOProcID, deviceID, nil) { _, inInputData, _, _, _ in
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            var maxVal: Float = 0
            for buf in abl {
                if let ptr = buf.mData?.assumingMemoryBound(to: Float.self) {
                    let count = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                    for i in 0..<count {
                        let a = abs(ptr[i])
                        if a > maxVal { maxVal = a }
                    }
                }
            }
            let currentPeak = Float(bitPattern: peakAmplitude.load(ordering: .relaxed))
            if maxVal > currentPeak {
                peakAmplitude.store(maxVal.bitPattern, ordering: .relaxed)
            }
        }

        if createStatus == noErr, let procID = probeIOProcID {
            if AudioDeviceStart(deviceID, procID) == noErr {
                probeStarted = true
            }
        }

        triggerTone()
        try? await Task.sleep(for: .milliseconds(durationMs))

        if probeStarted, let procID = probeIOProcID {
            AudioDeviceStop(deviceID, procID)
        }
        if let procID = probeIOProcID {
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }

        return Float(bitPattern: peakAmplitude.load(ordering: .relaxed))
    }

    public func testMiMoConnection(apiKeyDraft: String? = nil) async {
        if let apiKeyDraft {
            try? keychainStore.saveAPIKey(apiKeyDraft)
            hasSavedMiMoAPIKey = !apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        do {
            let result = try await mimoClient.testConnection()
            lastMiMoTestResult = result
            log(result.message)
        } catch {
            lastMiMoTestResult = MiMoConnectionTestResult(
                success: false,
                rttMs: 0,
                availableModels: [],
                message: error.localizedDescription
            )
            log("Error test MiMo: \(error.localizedDescription)")
        }
    }

    // MARK: - Local Voice Server (Apple M4 MLX)

    public func refreshLocalVoiceStatus() async {
        localVoiceState = await localVoiceServerManager.currentStatus(port: settings.localVoice.serverPort)
        localSTTModelLoaded = await localVoiceServerManager.isSTTModelLoaded(port: settings.localVoice.serverPort)
    }

    public func warmupLocalParakeetSTT() async {
        guard localVoiceServerManager.isEnvironmentInstalled() else {
            localSTTStatusMessage = "Primero instala el motor local MLX en Voces y Clonación."
            return
        }
        localSTTStatusMessage = "Descargando / cargando Parakeet TDT 0.6B v3 en Apple M4 (primera vez ~1.2 GB)..."
        do {
            try await localVoiceServerManager.warmUpSTTModel(settings: settings.localVoice)
            await refreshLocalVoiceStatus()
            localSTTStatusMessage = "Parakeet TDT 0.6B v3 listo en Apple M4."
            log("Modelo STT local Parakeet TDT 0.6B v3 cargado en Apple M4.")
        } catch {
            localSTTStatusMessage = "Error cargando Parakeet: \(error.localizedDescription)"
            log("Error precargando Parakeet MLX: \(error.localizedDescription)")
        }
    }

    public func installLocalVoiceEnvironment() async {
        localVoiceState = .installing("Preparando uv y mlx-audio...")
        localVoiceInstallLog = "Iniciando instalación en ~/Library/Application Support/MyTranslation/mlx-venv..."
        do {
            try await localVoiceServerManager.installEnvironment { [weak self] line in
                Task { @MainActor in
                    self?.localVoiceInstallLog = line
                }
            }
            await refreshLocalVoiceStatus()
            log("Motor local MLX (mlx-audio) instalado correctamente.")
        } catch {
            localVoiceState = .error(error.localizedDescription)
            localVoiceInstallLog = error.localizedDescription
            log("Error instalando motor local MLX: \(error.localizedDescription)")
        }
    }

    public func startAndWarmupLocalVoiceServer() async {
        localVoiceState = .starting
        localVoiceInstallLog = "Iniciando servidor y cargando \(settings.localVoice.modelID)..."
        do {
            try await localVoiceServerManager.warmUpModel(settings: settings.localVoice)
            await refreshLocalVoiceStatus()
            localVoiceInstallLog = "Modelo \(settings.localVoice.modelID) cargado en memoria del Apple M4."
            log("Servidor local MLX listo.")
        } catch {
            localVoiceState = .error(error.localizedDescription)
            localVoiceInstallLog = error.localizedDescription
            log("Error iniciando servidor MLX: \(error.localizedDescription)")
        }
    }

    public func stopLocalVoiceServer() async {
        await localVoiceServerManager.stopServer()
        await refreshLocalVoiceStatus()
        localVoiceInstallLog = "Servidor MLX detenido."
    }

    public func importClonedVoiceFile(
        url: URL,
        name: String,
        kind: VoiceProfileKind = .localCloned,
        referenceTranscript: String? = nil,
        styleInstruction: String? = nil
    ) async -> Result<VoiceProfile, Error> {
        let report = voiceValidator.validate(fileURL: url)
        guard report.isValid else {
            return .failure(NSError(domain: "VoiceSampleValidator", code: 1, userInfo: [
                NSLocalizedDescriptionKey: report.rejectionReason ?? "Archivo de audio inválido."
            ]))
        }
        do {
            let profile = try await voiceAssetStore.importClonedVoiceFile(
                sourceURL: url,
                displayName: name.isEmpty ? url.deletingPathExtension().lastPathComponent : name,
                kind: kind,
                languageCode: nil,
                referenceTranscript: referenceTranscript,
                styleInstruction: styleInstruction,
                validationReport: report
            )
            await loadVoiceProfiles()
            log("Voz clonada importada: \(profile.name) (\(String(format: "%.1f", report.durationSeconds)) s)")
            return .success(profile)
        } catch {
            return .failure(error)
        }
    }

    public func importPortableVoiceFile(from url: URL) async -> Result<VoiceProfile, Error> {
        do {
            let profile = try await voiceAssetStore.importPortableVoice(from: url, validator: voiceValidator)
            await loadVoiceProfiles()
            log("Voz portable (.myvoice) importada: \(profile.name)")
            return .success(profile)
        } catch {
            return .failure(error)
        }
    }

    public func exportPortableVoice(_ profile: VoiceProfile, to url: URL) async throws {
        try await voiceAssetStore.exportPortableVoice(profile, to: url)
        log("Voz '\(profile.name)' exportada a \(url.lastPathComponent).")
    }

    public func updateVoiceProfile(_ profile: VoiceProfile) async {
        try? await voiceAssetStore.updateProfile(profile)
        await loadVoiceProfiles()
    }

    public func deleteVoiceProfile(_ profile: VoiceProfile) async {
        try? await voiceAssetStore.deleteProfile(id: profile.id)
        if settings.outgoingConfig.voiceProfileID == profile.id {
            settings.outgoingConfig.voiceProfileID = nil
        }
        if settings.incomingConfig.voiceProfileID == profile.id {
            settings.incomingConfig.voiceProfileID = nil
        }
        saveSettings()
        await loadVoiceProfiles()
    }

    public nonisolated static func splitPreviewSentences(_ text: String, maxChunkChars: Int = 200) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let limit = max(20, maxChunkChars)
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = trimmed

        var rawSentences: [String] = []
        tokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { range, _ in
            let piece = trimmed[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty {
                rawSentences.append(piece)
            }
            return true
        }

        if rawSentences.isEmpty {
            rawSentences = [trimmed]
        }

        var result: [String] = []
        for sentence in rawSentences {
            if sentence.count <= limit {
                result.append(sentence)
                continue
            }

            let words = sentence.split(separator: " ", omittingEmptySubsequences: true)
            var current = ""
            for wordSub in words {
                let word = String(wordSub)
                if current.isEmpty {
                    current = word
                } else if current.count + 1 + word.count <= limit {
                    current += " " + word
                } else {
                    result.append(current)
                    current = word
                }
            }
            if !current.isEmpty {
                result.append(current)
            }
        }
        return result
    }

    public func stopVoicePreview() {
        activePreviewTask?.cancel()
        activePreviewTask = nil
        isPreviewingVoice = false
        previewProgressText = nil
        if previewUsesTempMixer && !sessionPhase.isRunningOrRecovering {
            headsetMixer.stop()
        }
        previewUsesTempMixer = false
    }

    public func previewVoiceProfile(
        _ profile: VoiceProfile,
        sampleText: String,
        languageCode: String,
        overrideEngine: TTSEngineKind? = nil,
        pitchMultiplier: Float = 1.0
    ) async throws {
        stopVoicePreview()

        let sentences = Self.splitPreviewSentences(sampleText)
        guard !sentences.isEmpty else {
            throw NSError(domain: "AppCoordinator", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Escribe un texto de prueba antes de reproducir."
            ])
        }

        guard let headsetDev = deviceManager.device(withUID: settings.audio.outputHeadsetUID) ?? deviceManager.defaultOutputDevice() else {
            throw NSError(domain: "AppCoordinator", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No hay un dispositivo de salida seleccionado."
            ])
        }

        let needsTempMixer = !sessionPhase.isRunningOrRecovering
        if needsTempMixer {
            try headsetMixer.start(deviceID: headsetDev.deviceID, sampleRate: headsetDev.nominalSampleRate)
            previewUsesTempMixer = true
        }

        let resolvedKind: TTSEngineKind = overrideEngine ?? {
            switch profile.kind {
            case .appleSystem: return .appleSystem
            case .applePersonalVoice: return .applePersonalVoice
            case .mimoPreset: return .mimoPresetTTS
            case .mimoCloned: return .mimoVoiceClone
            case .localCloned: return .localVoiceClone
            case .piperONNX: return .piperONNX
            case .rvcModel: return .rvcVoiceConversion
            }
        }()
        let provider = buildTTSProvider(kind: resolvedKind)
        let lang = Locale.Language(identifier: languageCode)
        isPreviewingVoice = true

        let task = Task<Void, Error> { @MainActor in
            defer {
                self.isPreviewingVoice = false
                self.previewProgressText = nil
                self.activePreviewTask = nil
                if self.previewUsesTempMixer && !self.sessionPhase.isRunningOrRecovering {
                    self.headsetMixer.stop()
                }
                self.previewUsesTempMixer = false
            }

            if resolvedKind == .localVoiceClone {
                self.previewProgressText = "Preparando motor local Apple M4..."
                try await provider.prepare(profile: profile, language: lang)
                self.localVoiceState = await self.localVoiceServerManager.currentStatus(port: self.settings.localVoice.serverPort)
            }

            for (index, sentence) in sentences.enumerated() {
                try Task.checkCancellation()
                self.previewProgressText = sentences.count > 1
                    ? "Sintetizando y reproduciendo frase \(index + 1) de \(sentences.count)..."
                    : "Sintetizando voz..."

                let req = SynthesisRequest(
                    sequenceID: UInt64(index + 1),
                    text: sentence,
                    language: lang,
                    voiceProfile: profile,
                    speechRate: 1.0,
                    pitchMultiplier: pitchMultiplier,
                    styleInstruction: profile.styleInstruction
                )

                for try await chunk in provider.synthesize(req) {
                    try Task.checkCancellation()
                    if case .audioBuffer(let buf) = chunk {
                        while self.headsetMixer.queuedTranslatedDurationSeconds > 25.0 {
                            try Task.checkCancellation()
                            try await Task.sleep(for: .milliseconds(100))
                        }
                        self.headsetMixer.enqueueTranslatedPCM(buf.buffer)
                    }
                }
            }

            self.previewProgressText = "Reproduciendo hasta el final..."
            while self.headsetMixer.queuedTranslatedDurationSeconds > 0.05 {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(100))
            }
            try await Task.sleep(for: .milliseconds(350))
        }

        activePreviewTask = task
        try await task.value
    }

    public func clearTranscripts() {
        sessionStartIndex = 0
        transcripts.removeAll()
        volatileOutgoingText = ""
        volatileIncomingText = ""
    }

    public func exportTranscriptMarkdown() -> String {
        var lines = [
            "# Transcripción — MyTranslation",
            "Fecha: \(ISO8601DateFormatter().string(from: Date()))",
            "Idiomas: \(settings.userLanguageCode) ↔ \(settings.remoteLanguageCode)",
            ""
        ]
        for seg in transcripts where seg.isFinal {
            let speaker = seg.channel == .outgoing ? "Tú" : "Llamada"
            lines.append("- **[\(speaker)]** \(seg.sourceText) → *\(seg.translatedText)*")
        }
        return lines.joined(separator: "\n")
    }

    public func buildDiagnosticsJSON() -> Data? {
        let bh = deviceManager.findBlackHoleDevice()
        let snap = DiagnosticSnapshot(
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            activePreset: settings.activePreset.rawValue,
            userLanguage: settings.userLanguageCode,
            remoteLanguage: settings.remoteLanguageCode,
            targetAppBundleID: settings.audio.targetAppBundleID,
            virtualMicName: bh?.name,
            virtualMicUnderruns: virtualMicSink.underrunCount,
            virtualMicOverruns: virtualMicSink.overrunCount,
            mixerOriginalUnderruns: headsetMixer.originalUnderruns,
            mixerTranslatedUnderruns: headsetMixer.translatedUnderruns,
            recentLatencies: recentLatencies,
            p50TotalMs: p50LatencyMs,
            recentLogs: recentLogs
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(snap)
    }

    // MARK: - Private Builders & Helpers

    private func buildOrchestrator(
        channel: PipelineChannel,
        config: ChannelPipelineConfig,
        sourceLang: Locale.Language,
        targetLang: Locale.Language,
        queuedDuration: @escaping @Sendable () -> Double,
        emitAudio: @escaping @Sendable (SendableAudioBuffer) -> Void,
        flushOutput: @escaping @Sendable () -> Void
    ) -> ChannelOrchestrator {
        let currentSession = sessionID
        let stt = buildSTTProvider(kind: config.sttEngine)
        let trans = buildTranslationProvider(kind: config.translationEngine)
        let fbTrans: (any TranslationProvider)? = (config.translationEngine == .appleTranslation) ? nil : AppleTranslationProvider()
        let tts = buildTTSProvider(kind: config.ttsEngine)
        let fbTTS: (any VoiceSynthesisProvider)? = (config.ttsEngine == .appleSystem) ? nil : AppleTTSProvider()

        let resolvedProfile = resolveVoiceProfile(for: config, targetLanguageCode: targetLang.minimalIdentifier)

        return ChannelOrchestrator(
            channel: channel,
            sourceLanguage: sourceLang,
            targetLanguage: targetLang,
            voiceProfile: resolvedProfile,
            speechRate: config.speechRate,
            glossary: settings.glossary,
            tone: settings.tone,
            maxClauseWords: settings.audio.maxClauseWords,
            segmentationMode: config.segmentationMode,
            autoFallbackToLocal: settings.mimo.autoFallbackToLocal,
            removeFillerWords: settings.audio.removeFillerWords,
            sttProvider: stt,
            translationProvider: trans,
            fallbackTranslationProvider: fbTrans,
            ttsProvider: tts,
            fallbackTTSProvider: fbTTS,
            latencyTracker: latencyTracker,
            queuedDurationProvider: queuedDuration,
            onEmitAudio: emitAudio,
            onFlushOutput: flushOutput,
            onTranscriptEvent: { [weak self] segment in
                Task { @MainActor in
                    guard self?.sessionID == currentSession else { return }
                    self?.handleTranscriptUpdate(segment)
                }
            },
            onFallbackTriggered: { [weak self] msg in
                Task { @MainActor in
                    self?.fallbackBannerMessage = msg
                    self?.log(msg)
                }
            }
        )
    }

    private func buildSTTProvider(kind: STTEngineKind) -> any SpeechToTextProvider {
        switch kind {
        case .appleSpeechAnalyzer:
            return AppleSpeechAnalyzerProvider(sensitivity: settings.audio.vadSensitivity)
        case .localParakeetMLX:
            let local = settings.localVoice
            return LocalParakeetSTTProvider(
                serverManager: localVoiceServerManager,
                silenceMs: settings.audio.endpointSilenceMs,
                report: { [weak self] message in
                    Task { @MainActor in
                        self?.fallbackBannerMessage = message
                        self?.log(message)
                    }
                },
                settingsProvider: { local }
            )
        case .mimoASR:
            return MiMoASRProvider(client: mimoClient)
        }
    }

    private func buildTranslationProvider(kind: TranslationEngineKind) -> any TranslationProvider {
        let ss = settingsStore
        switch kind {
        case .appleTranslation:
            return AppleTranslationProvider()
        case .mimoFlash:
            return MiMoTranslationProvider(
                modelID: "mimo-v2.6-flash",
                client: mimoClient,
                timeoutMsProvider: { ss.load().mimo.translationTimeoutMs }
            )
        case .mimoPro:
            return MiMoTranslationProvider(
                modelID: "mimo-v2.6-pro",
                client: mimoClient,
                timeoutMsProvider: { ss.load().mimo.translationTimeoutMs }
            )
        }
    }

    private func buildTTSProvider(kind: TTSEngineKind) -> any VoiceSynthesisProvider {
        let ss = settingsStore
        switch kind {
        case .appleSystem, .applePersonalVoice:
            return AppleTTSProvider()
        case .mimoPresetTTS:
            return MiMoTTSProvider(
                client: mimoClient,
                defaultVoiceProvider: { ss.load().mimo.defaultPresetVoice }
            )
        case .mimoVoiceClone:
            return MiMoVoiceCloneProvider(
                client: mimoClient,
                assetStore: voiceAssetStore,
                phraseCache: phraseCache,
                timeoutMsProvider: { ss.load().mimo.voiceCloneTimeoutMs },
                cacheEnabledProvider: { ss.load().mimo.enablePhraseCache }
            )
        case .localVoiceClone, .piperONNX, .rvcVoiceConversion:
            return LocalVoiceCloneProvider(
                engine: kind,
                serverManager: localVoiceServerManager,
                assetStore: voiceAssetStore,
                phraseCache: phraseCache,
                settingsProvider: { ss.load().localVoice },
                cacheEnabledProvider: { ss.load().mimo.enablePhraseCache }
            )
        }
    }

    private func resolveVoiceProfile(for config: ChannelPipelineConfig, targetLanguageCode: String) -> VoiceProfile {
        if config.ttsEngine == .piperONNX || config.ttsEngine == .rvcVoiceConversion {
            let kind: VoiceProfileKind = config.ttsEngine == .piperONNX ? .piperONNX : .rvcModel
            let candidates = voiceProfiles.filter { $0.kind == kind }
            return candidates.first { $0.id == config.voiceProfileID }
                ?? candidates.first { $0.languageCode == targetLanguageCode }
                ?? VoiceProfile(name: "Automático", kind: kind, languageCode: targetLanguageCode)
        }
        if let id = config.voiceProfileID,
           let matched = voiceProfiles.first(where: { $0.id == id }) {
            return matched
        }
        switch config.ttsEngine {
        case .mimoVoiceClone, .localVoiceClone:
            if let cloned = voiceProfiles.first(where: \.isClonedSampleProfile) {
                return cloned
            }
            return VoiceProfile.defaultMiMoPresets.first!
        case .mimoPresetTTS:
            return voiceProfiles.first(where: { $0.kind == .mimoPreset }) ?? VoiceProfile.defaultMiMoPresets.first!
        case .applePersonalVoice:
            return VoiceProfile(name: "Personal Voice", kind: .applePersonalVoice, languageCode: targetLanguageCode)
        case .appleSystem, .piperONNX, .rvcVoiceConversion:
            let preferredID = config.preferredSystemVoiceIdentifier
                ?? AppleTTSProvider.bestNaturalVoice(for: targetLanguageCode)?.identifier
            return VoiceProfile(
                name: "Voz Natural macOS",
                kind: .appleSystem,
                languageCode: targetLanguageCode,
                systemVoiceIdentifier: preferredID
            )
        }
    }

    private func handleTranscriptUpdate(_ segment: TranscriptSegment) {
        let channel = segment.channel
        let id = segment.sequenceID
        if !segment.isFinal {
            guard id > (finalizedIDs[channel] ?? 0), id >= (volatileIDs[channel] ?? 0) else { return }
            volatileIDs[channel] = id
            let display = segment.translatedText.isEmpty ? segment.sourceText : "\(segment.sourceText)\n≈ \(segment.translatedText)"
            if channel == .outgoing { volatileOutgoingText = display }
            else { volatileIncomingText = display }
            return
        }
        finalizedIDs[channel] = max(id, finalizedIDs[channel] ?? 0)
        if (volatileIDs[channel] ?? 0) <= id {
            if channel == .outgoing { volatileOutgoingText = "" }
            else { volatileIncomingText = "" }
        }
        if let idx = transcripts[sessionStartIndex...].lastIndex(where: { $0.sequenceID == id && $0.channel == channel }) {
            guard segment.translatedText != "…" else { return }
            transcripts[idx].translatedText = segment.translatedText
            transcripts[idx].metrics = segment.metrics
        } else {
            transcripts.append(segment)
            if transcripts.count > 200 {
                sessionStartIndex = max(0, sessionStartIndex - 1)
                transcripts.removeFirst()
            }
        }
    }

    private func startMeteringLoop() {
        meteringTask?.cancel()
        meteringTask = Task { [weak self] in
            var tickCount = 0
            while !Task.isCancelled {
                guard let self else { break }
                self.headsetMixer.updatePlaybackRate()
                self.headsetTempo = self.headsetMixer.playbackRate
                self.headsetQueueSeconds = self.headsetMixer.queuedTranslatedDurationSeconds
                self.micRmsDb = self.micEngine.rmsLevelDb
                self.incomingRmsDb = self.processTapEngine.rmsLevelDb
                self.isMicGateOpen = self.micEngine.isNoiseGateOpen
                if tickCount % 12 == 0 {
                    self.refreshSystemMicrophoneMode()
                }
                tickCount &+= 1
                self.latestLatencyMs = await self.latencyTracker.latestTotalMs()
                self.p50LatencyMs = await self.latencyTracker.p50TotalMs()
                self.recentLatencies = await self.latencyTracker.recent()
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func handleAudioTopologyChanged() {
        let wasActive = sessionPhase == .active || sessionPhase == .paused || sessionPhase == .passthrough
        refreshDevicesAndApps()
        guard wasActive else { return }

        let micStillAlive = deviceManager.device(withUID: settings.audio.inputMicUID) != nil
        let headsetStillAlive = deviceManager.device(withUID: settings.audio.outputHeadsetUID) != nil

        if !micStillAlive || !headsetStillAlive {
            sessionPhase = .recoveringAudio
            log("Cambio/desconexión de dispositivo de audio detectado; intentando recuperar...")
            recoveryTask?.cancel()
            recoveryTask = Task {
                for _ in 0..<15 {
                    try? await Task.sleep(for: .seconds(1))
                    if Task.isCancelled { return }
                    refreshDevicesAndApps()
                    if deviceManager.device(withUID: settings.audio.inputMicUID) != nil &&
                        deviceManager.device(withUID: settings.audio.outputHeadsetUID) != nil {
                        await restartAudioSubsystem()
                        return
                    }
                }
                await stopSession()
                sessionPhase = .error("El headset o micrófono se desconectó por más de 15 s.")
            }
        }
    }

    private func log(_ message: String) {
        let ts = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        recentLogs.append("[\(ts)] \(message)")
        if recentLogs.count > 120 {
            recentLogs.removeFirst(recentLogs.count - 120)
        }
    }
}
