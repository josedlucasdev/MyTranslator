import MyTranslationCore
import SwiftUI
@preconcurrency import Translation
import UniformTypeIdentifiers

struct OnboardingWizardView: View {
    @Bindable var coordinator: AppCoordinator
    let onFinish: () -> Void

    @State private var currentStep = 0
    @State private var engineReady = false
    @State private var loading = false
    @State private var engineError: String?
    @State private var driverError: String?
    @State private var selectedClone: UUID?
    @State private var importing = false

    private var pair: [String] { [coordinator.settings.userLanguageCode, coordinator.settings.remoteLanguageCode] }
    private var languagesReady: Bool {
        pair[0] != pair[1] && coordinator.installedTranslationPair == pair && coordinator.installedSpeechPair == pair
    }
    private var blackHole: AudioDeviceInfo? {
        coordinator.virtualMicDevices.first { $0.isBlackHole && $0.inputChannels == 2 && $0.outputChannels == 2 }
    }
    private var audioReady: Bool {
        coordinator.inputDevices.contains { $0.uid == coordinator.settings.audio.inputMicUID } &&
        coordinator.outputHeadsetDevices.contains { $0.uid == coordinator.settings.audio.outputHeadsetUID }
    }
    private var canContinue: Bool {
        switch currentStep {
        case 0: engineReady && coordinator.permissions.allRequiredGranted
        case 1: languagesReady && !isDownloadingAssets && localTranslationConfig == nil
        case 2: blackHole != nil
        case 3: audioReady
        default: !importing && engineReady && coordinator.permissions.allRequiredGranted &&
            languagesReady && blackHole != nil && audioReady
        }
    }

    private func checkEngine() async {
        guard !loading else { return }
        loading = true
        engineError = nil
        defer { loading = false }
        do {
            try await coordinator.localVoiceServerManager.warmUpSTTModel(settings: coordinator.settings.localVoice)
            engineReady = true
        } catch {
            engineError = error.localizedDescription
        }
    }
    @State private var importError: String?
    @State private var previewStatus: String?
    @State private var isDownloadingAssets = false
    @State private var localTranslationConfig: TranslationSession.Configuration?

    private let totalSteps = 5

    var body: some View {
        VStack(spacing: 0) {
            // Header progress
            HStack {
                Text("Configuración Inicial — MyTranslation")
                    .font(.title3.bold())
                Spacer()
                Text("Paso \(currentStep + 1) de \(totalSteps)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()

            ProgressView(value: Double(currentStep + 1), total: Double(totalSteps))
                .padding(.horizontal)

            Divider().padding(.top, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch currentStep {
                    case 0: permissionsStep
                    case 1: applePacksStep
                    case 2: virtualMicStep
                    case 3: headsetAndTestStep
                    default: localVoiceStep
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                if currentStep > 0 {
                    Button("Anterior") {
                        currentStep -= 1
                    }
                }
                Spacer()
                if currentStep < totalSteps - 1 {
                    Button("Siguiente") {
                        coordinator.saveSettings()
                        currentStep += 1
                    }
                    .disabled(!canContinue)
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Finalizar y abrir traductor") {
                        coordinator.settings.audio.virtualMicUID = blackHole?.uid
                        coordinator.settings.configureFirstLaunch(cloneID: selectedClone)
                        if coordinator.settings.hasCompletedOnboarding, let selectedClone {
                            coordinator.settings.activePreset = .custom
                            coordinator.settings.outgoingConfig.ttsEngine = .localVoiceClone
                            coordinator.settings.outgoingConfig.voiceProfileID = selectedClone
                        }
                        coordinator.settings.hasCompletedOnboarding = true
                        coordinator.saveSettings()
                        onFinish()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canContinue)
                }
            }
            .padding()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            coordinator.refreshPermissions()
            coordinator.refreshDevicesAndApps()
        }
        .task { await checkEngine() }
        .task(id: pair) { await coordinator.refreshLanguageAssetStatuses() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            coordinator.refreshPermissions()
            coordinator.refreshDevicesAndApps()
        }
        .translationTask(localTranslationConfig) { session in
            do {
                try await session.prepareTranslation()
                await coordinator.refreshLanguageAssetStatuses()
            } catch {
                await MainActor.run {
                    coordinator.translationAssetStatusText = "Error: \(error.localizedDescription)"
                }
            }
            await MainActor.run {
                localTranslationConfig = nil
            }
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("1. Motores locales y permisos")
                .font(.headline)
            GroupBox {
                HStack {
                    if loading { ProgressView().controlSize(.small) }
                    Label(engineReady ? "Parakeet listo" : "Preparando el reconocimiento local",
                          systemImage: engineReady ? "checkmark.circle.fill" : "waveform")
                    Spacer()
                    if engineError != nil { Button("Reintentar") { Task { await checkEngine() } } }
                }
                if let engineError { Text(engineError).foregroundStyle(.red) }
                Text("Piper proporciona las voces en español e inglés. Qwen3-TTS permite usar tu propia voz en el último paso.").font(.callout)
            }
            Text("Para capturar tu micrófono, transcribir localmente y capturar el audio de Zoom o Google Meet sin eco, necesitamos los siguientes permisos:")
                .foregroundStyle(.secondary)

            permissionRow(title: "Micrófono", status: coordinator.permissions.microphone.displayName, ok: coordinator.permissions.microphone == .granted)
            permissionRow(title: "Reconocimiento de Voz", status: coordinator.permissions.speechRecognition.displayName, ok: coordinator.permissions.speechRecognition == .granted)
            permissionRow(title: "Captura de Audio por App (Process Tap)", status: "Se solicitará al iniciar llamada", ok: true)

            HStack {
                Button("Solicitar Permisos") {
                    Task { await coordinator.requestPermissions() }
                }
                .buttonStyle(.borderedProminent)

                Button("Abrir Ajustes de Privacidad") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }

    private var applePacksStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("2. Idiomas de la conversación")
                .font(.headline)
            Text("Elige dos idiomas distintos. Si faltan idiomas de Apple, macOS pedirá conexión y tu autorización para descargarlos aquí.")
                .foregroundStyle(.secondary)

            HStack {
                Picker("Tu idioma", selection: $coordinator.settings.userLanguageCode) {
                    ForEach(SupportedLanguageOption.common) { lang in
                        Text(lang.name).tag(lang.code)
                    }
                }
                Button {
                    coordinator.swapLanguages()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                Picker("Idioma de la llamada", selection: $coordinator.settings.remoteLanguageCode) {
                    ForEach(SupportedLanguageOption.common) { lang in
                        Text(lang.name).tag(lang.code)
                    }
                }
            }

            .disabled(isDownloadingAssets || localTranslationConfig != nil)
            if pair[0] == pair[1] { Text("Selecciona idiomas diferentes.").foregroundStyle(.orange) }
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("SpeechAnalyzer (Voz a Texto): \(coordinator.sttAssetStatusText)")
                        .font(.callout)
                    Text("Apple Translation: \(coordinator.translationAssetStatusText)")
                        .font(.callout)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            HStack {
                Button("Descargar modelos de voz") {
                    isDownloadingAssets = true
                    Task {
                        await coordinator.downloadSpeechAssets()
                        isDownloadingAssets = false
                    }
                }
                .disabled(isDownloadingAssets || coordinator.installedSpeechPair == pair || localTranslationConfig != nil || pair[0] == pair[1])

                Button("Preparar paquete de traducción") {
                    let codes = coordinator.needsReverseTranslation ? [pair[1], pair[0]] : pair
                    localTranslationConfig = TranslationSession.Configuration(
                        source: Locale.Language(identifier: codes[0]),
                        target: Locale.Language(identifier: codes[1])
                    )
                }
                .buttonStyle(.borderedProminent)

                .disabled(isDownloadingAssets || localTranslationConfig != nil || coordinator.installedTranslationPair == pair || pair[0] == pair[1])
                Button("Verificar de nuevo") {
                    Task { await coordinator.refreshLanguageAssetStatuses() }
                }
            }
        }
    }

    private var virtualMicStep: some View {
        return VStack(alignment: .leading, spacing: 12) {
            Text("3. Micrófono Virtual (BlackHole 2ch)")
                .font(.headline)
            Text("Google Meet y Zoom necesitan un micrófono virtual para escuchar tu voz traducida.")
                .foregroundStyle(.secondary)

            GroupBox {
                HStack {
                    Image(systemName: blackHole != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(blackHole != nil ? .green : .orange)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(blackHole != nil ? "BlackHole 2ch detectado: \(blackHole!.name)" : (coordinator.isBlackHoleBundleInstalledOnDisk ? "BlackHole 2ch instalado en disco, falta activarlo en macOS" : "No se detectó BlackHole 2ch"))
                            .font(.callout.bold())
                        if blackHole == nil {
                            if coordinator.isBlackHoleBundleInstalledOnDisk {
                                Text("Si no aparece al comprobar, reinicia el Mac y vuelve a abrir MyTranslation.")
                                    .font(.caption)
                            }
                            Text("El instalador incluido requiere una cuenta de administrador y puede interrumpir el audio. Al terminar, vuelve aquí.")
                                .font(.caption)
                            Button("Abrir instalador de BlackHole 2ch") {
                                guard let url = Bundle.main.url(forResource: "BlackHole2ch", withExtension: "pkg", subdirectory: "Offline"),
                                      NSWorkspace.shared.open(url) else {
                                    driverError = "No se pudo abrir el instalador. Comprueba que tienes la edición completa."
                                    return
                                }
                                driverError = nil
                            }
                            .buttonStyle(.borderedProminent)
                            if let driverError { Text(driverError).foregroundStyle(.red) }
                        }
                    }
                    Spacer()
                    Button("Comprobar") {
                        coordinator.refreshDevicesAndApps()
                    }
                }
                .padding(4)
            }

            GroupBox("Qué seleccionar dentro de Google Meet / Zoom") {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Micrófono en Meet/Zoom: BlackHole 2ch", systemImage: "mic.badge.plus")
                    Label("Altavoz en Meet/Zoom: Tus Audífonos / Headset (NUNCA BlackHole)", systemImage: "headphones")
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
        }
    }

    private var headsetAndTestStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("4. Selecciona el audio de la llamada")
                .font(.headline)
            Text("Usa audífonos/headset para aislar el español traducido de tu micrófono y evitar eco.")
                .foregroundStyle(.secondary)

            Picker("Traducir desde", selection: $coordinator.settings.audio.targetAppBundleID) {
                Text("Solo mi micrófono").tag(Optional<String>.none)
                Text("Todo el audio del sistema").tag(Optional(RunningAudioAppInfo.allSystemAudioBundleID))
                ForEach(coordinator.runningCallApps) { app in
                    Text(app.displayName).tag(Optional(app.bundleIdentifier))
                }
                if let id = coordinator.settings.audio.targetAppBundleID, id != RunningAudioAppInfo.allSystemAudioBundleID,
                   !coordinator.runningCallApps.contains(where: { $0.bundleIdentifier == id }) {
                    Text("\(id) · sin abrir").tag(Optional(id))
                }
            }
            HStack {
                Text("Abre la aplicación de llamadas para seleccionarla.").font(.caption)
                Button("Actualizar dispositivos y aplicaciones") { coordinator.refreshDevicesAndApps() }
            }
            Picker("Tu Micrófono", selection: Binding(
                get: { coordinator.settings.audio.inputMicUID },
                set: {
                    coordinator.settings.audio.inputMicUID = $0
                    coordinator.saveSettings()
                }
            )) {
                ForEach(coordinator.inputDevices) { dev in
                    Text(dev.name).tag(Optional(dev.uid))
                }
            }

            Picker("Tus Audífonos / Headset", selection: Binding(
                get: { coordinator.settings.audio.outputHeadsetUID },
                set: {
                    coordinator.settings.audio.outputHeadsetUID = $0
                    coordinator.saveSettings()
                }
            )) {
                ForEach(coordinator.outputHeadsetDevices) { dev in
                    Text(dev.isBuiltInSpeaker ? "⚠️ \(dev.name) (Altavoz)" : dev.name).tag(Optional(dev.uid))
                }
            }

            if let echo = coordinator.echoWarningMessage {
                Text(echo).font(.caption).foregroundStyle(.red)
            }
            if let bt = coordinator.bluetoothAdvisoryMessage {
                Text(bt).font(.caption).foregroundStyle(.orange)
            }

            HStack(spacing: 10) {
                Button("Probar Audífonos (escuchar tono)") {
                    coordinator.testHeadsetOutputTone()
                }
                .buttonStyle(.borderedProminent)

                Button("Probar Mic Virtual (BlackHole 2ch)") {
                    coordinator.playVirtualMicTestTone()
                }
                .buttonStyle(.bordered)
            }

            if let testMsg = coordinator.audioTestStatusMessage {
                Text(testMsg)
                    .font(.caption)
                    .foregroundStyle(testMsg.hasPrefix("❌") ? .red : (testMsg.hasPrefix("⚠️") ? .orange : .secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var localVoiceStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("5. Tu voz de salida").font(.headline)
            Text("Puedes empezar con la voz predeterminada o importar una grabación propia para usar Qwen3-TTS en este Mac.")
            Picker("Voz", selection: $selectedClone) {
                Text(coordinator.settings.hasCompletedOnboarding ? "Mantener mi configuración" : "Predeterminada").tag(Optional<UUID>.none)
                ForEach(coordinator.voiceProfiles.filter(\.isClonedSampleProfile)) { profile in
                    Text(profile.name).tag(Optional(profile.id))
                }
            }
            if !canContinue && !importing {
                Text("Revisa los permisos, idiomas y dispositivos en los pasos anteriores.").foregroundStyle(.orange)
            }
            Divider()

            HStack {
                Button("Cargar audio de voz (.wav/.mp3/.m4a)...") {
                    pickVoiceFile()
                }
                Button("Traer voz (.myvoice)...") {
                    pickPortableVoiceFile()
                }
                if let cloned = coordinator.voiceProfiles.first(where: { $0.id == selectedClone }) {
                    Button("Probar voz local") {
                        Task {
                            previewStatus = "Sintetizando muestra..."
                            do {
                                try await coordinator.previewVoiceProfile(
                                    cloned,
                                    sampleText: "Hello! This is how my cloned voice sounds in a live meeting.",
                                    languageCode: "en", overrideEngine: .localVoiceClone
                                )
                                previewStatus = "Reproduciendo en tus audífonos."
                            } catch {
                                previewStatus = "Error: \(error.localizedDescription)"
                            }
                        }
                    }
                }
            }

            .disabled(importing)
            if let importError {
                Text(importError).font(.caption).foregroundStyle(.red)
            }
            if let previewStatus {
                Text(previewStatus).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func permissionRow(title: String, status: String, ok: Bool) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? .green : .orange)
            Text(title)
            Spacer()
            Text(status)
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func pickVoiceFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.wav, UTType.mp3, UTType.mpeg4Audio, UTType.audio]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            importing = true
            Task {
                defer { importing = false }
                let result = await coordinator.importClonedVoiceFile(
                    url: url,
                    name: url.deletingPathExtension().lastPathComponent,
                    kind: .localCloned,
                    styleInstruction: nil
                )
                switch result {
                case .success(let profile):
                    importError = nil
                    selectedClone = profile.id
                case .failure(let error):
                    importError = error.localizedDescription
                }
            }
        }
    }

    private func pickPortableVoiceFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "myvoice") ?? .json, .json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            importing = true
            Task {
                defer { importing = false }
                let result = await coordinator.importPortableVoiceFile(from: url)
                switch result {
                case .success(let profile):
                    importError = nil
                    selectedClone = profile.id
                case .failure(let error):
                    importError = error.localizedDescription
                }
            }
        }
    }
}
