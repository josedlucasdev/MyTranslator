import AVFAudio
import MyTranslationCore
import SwiftUI
import UniformTypeIdentifiers

struct VoicesSettingsTab: View {
    private static let shortSampleText = "Hello everyone, let's review the project updates for today."
    private static let longSampleText = "Good morning everyone, thank you all for joining today's call. Before we dive into the details, I want to give you a quick update on where we stand with the project. Over the past two weeks, the team completed the core integration, resolved three critical performance issues, and reduced response latency by nearly forty percent. Next week, we'll focus on final testing and preparing the release for our first group of users. Does anyone have any questions or feedback before we move on to the timeline?"

    @Bindable var coordinator: AppCoordinator

    @State private var newVoiceName = ""
    @State private var newReferenceTranscript = ""
    @State private var newStyleInstruction = "Speak naturally in a clear, steady conversational pace for a live meeting."
    @State private var sampleTestText = VoicesSettingsTab.longSampleText
    @State private var statusMessage: String?
    @State private var isDropTargeted = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                naturalVoiceSection
                localEngineSection
                GroupBox("Modelos locales Piper y RVC") {
                    VStack(alignment: .leading) {
                        Text("Piper necesita .onnx y .onnx.json juntos. RVC requiere Applio. Importa solo archivos .pth de confianza.")
                            .font(.caption)
                        HStack {
                            Button("Importar para hablar") { importModel(language: coordinator.settings.remoteLanguageCode) }
                            Button("Importar para escuchar") { importModel(language: coordinator.settings.userLanguageCode) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                importVoiceSection
                previewConfigSection
                profilesListSection
            }
            .padding()
        }
        .onAppear {
            Task { await coordinator.refreshLocalVoiceStatus() }
        }
    }

    private func importModel(language: String) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["onnx", "pth"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await coordinator.importTrainedModel(from: url, language: language)
                statusMessage = "Modelo importado. Elige el perfil en Motores."
            } catch { statusMessage = error.localizedDescription }
        }
    }

    private var naturalVoiceSection: some View {
        let userLang = coordinator.settings.userLanguageCode
        let remoteLang = coordinator.settings.remoteLanguageCode
        let incomingOptions = coordinator.naturalSystemVoiceOptions(for: userLang)
        let outgoingOptions = coordinator.naturalSystemVoiceOptions(for: remoteLang)

        return GroupBox("Voz Natural de Traducción (macOS Neural)") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Picker("Escuchar llamada (\(remoteLang.uppercased()) → \(userLang.uppercased()))", selection: Binding(
                        get: { coordinator.settings.incomingConfig.preferredSystemVoiceIdentifier },
                        set: { coordinator.updatePreferredSystemVoice(channel: .incoming, identifier: $0) }
                    )) {
                        Text("Automática (\(coordinator.bestNaturalVoiceDisplayName(for: userLang)))")
                            .tag(Optional<String>.none)
                        ForEach(incomingOptions) { opt in
                            Text(opt.displayName).tag(Optional(opt.id))
                        }
                    }

                    Button("Escuchar") {
                        previewSystemVoice(
                            identifier: coordinator.settings.incomingConfig.preferredSystemVoiceIdentifier,
                            languageCode: userLang
                        )
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()
                }

                HStack(spacing: 8) {
                    Picker("Tu voz traducida (\(userLang.uppercased()) → \(remoteLang.uppercased()))", selection: Binding(
                        get: { coordinator.settings.outgoingConfig.preferredSystemVoiceIdentifier },
                        set: { coordinator.updatePreferredSystemVoice(channel: .outgoing, identifier: $0) }
                    )) {
                        Text("Automática (\(coordinator.bestNaturalVoiceDisplayName(for: remoteLang)))")
                            .tag(Optional<String>.none)
                        ForEach(outgoingOptions) { opt in
                            Text(opt.displayName).tag(Optional(opt.id))
                        }
                    }

                    Button("Escuchar") {
                        previewSystemVoice(
                            identifier: coordinator.settings.outgoingConfig.preferredSystemVoiceIdentifier,
                            languageCode: remoteLang
                        )
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()
                }

                HStack(spacing: 8) {
                    Text("Selecciona voces Siri Natural / Mejoradas para evitar voces robóticas. Puedes descargar más en Ajustes de macOS.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Abrir Voces de macOS") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .font(.caption2)
                    .fixedSize()
                }
            }
            .padding(6)
        }
    }

    private var localEngineSection: some View {
        GroupBox("Motor Local de Voz Clonada en Apple M4 (MLX · Gratis y Offline)") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    let isRunning = coordinator.localVoiceState.isRunning
                    Circle()
                        .fill(isRunning ? .green : (coordinator.localVoiceState == .notInstalled ? .gray : .orange))
                        .frame(width: 9, height: 9)
                    Text("Estado: \(coordinator.localVoiceState.displayName)")
                        .font(.callout.weight(.semibold))
                    Spacer()

                    if case .installing = coordinator.localVoiceState {
                        ProgressView().controlSize(.small)
                    } else if coordinator.localVoiceState == .starting {
                        ProgressView().controlSize(.small)
                    }

                    if coordinator.localVoiceState == .notInstalled {
                        Button("Instalar Motor Local (uv + MLX)") {
                            Task { await coordinator.installLocalVoiceEnvironment() }
                        }
                        .buttonStyle(.borderedProminent)
                    } else if coordinator.localVoiceState.isRunning {
                        Button("Detener Servidor") {
                            Task { await coordinator.stopLocalVoiceServer() }
                        }
                    } else if case .installing = coordinator.localVoiceState {
                        EmptyView()
                    } else {
                        Button("Iniciar y Precargar Modelo") {
                            Task { await coordinator.startAndWarmupLocalVoiceServer() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                Picker("Modelo Qwen3-TTS local", selection: Binding(
                    get: { coordinator.settings.localVoice.modelID },
                    set: {
                        coordinator.settings.localVoice.modelID = $0
                        coordinator.saveSettings()
                    }
                )) {
                    ForEach(LocalVoiceCloneSettings.availableModels, id: \.id) { item in
                        Text(item.label).tag(item.id)
                    }
                }

                Toggle("Iniciar servidor MLX automáticamente al usar voz clonada local", isOn: Binding(
                    get: { coordinator.settings.localVoice.autoStartServer },
                    set: {
                        coordinator.settings.localVoice.autoStartServer = $0
                        coordinator.saveSettings()
                    }
                ))
                .font(.caption)

                if !coordinator.localVoiceInstallLog.isEmpty {
                    Text(coordinator.localVoiceInstallLog)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(6)
        }
    }

    private var importVoiceSection: some View {
        GroupBox("Importar o Traer tu Voz Clonada") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Sube una grabación limpia de tu voz (.wav, .mp3, .m4a, .opus, .webm, 5–15 s, < 10 MB) o trae una voz ya guardada/exportada (.myvoice).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("Nombre del perfil (ej. Mi Voz Principal)", text: $newVoiceName)
                    .textFieldStyle(.roundedBorder)

                TextField("Texto exacto que dices en tu audio (recomendado para clonación local M4)", text: $newReferenceTranscript)
                    .textFieldStyle(.roundedBorder)

                TextField("Instrucción de estilo opcional (para Xiaomi MiMo)", text: $newStyleInstruction)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 8) {
                    Button("Importar audio (.wav/.mp3/.m4a)...") {
                        pickAudioFile()
                    }
                    .buttonStyle(.borderedProminent)
                    .fixedSize()

                    Button("Traer voz (.myvoice)...") {
                        pickPortableVoiceFile()
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()

                    Text("o arrastra y suelta aquí (.wav / .mp3 / .m4a / .myvoice)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                        )
                        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                            handleDrop(providers)
                        }
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(statusMessage.hasPrefix("Error") ? .red : .green)
                }
            }
            .padding(6)
        }
    }

    private var previewConfigSection: some View {
        GroupBox("Texto de Prueba y Personal Voice") {
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $sampleTestText)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 88, maxHeight: 150)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1)
                    )

                HStack(spacing: 8) {
                    Button("Texto corto") {
                        sampleTestText = Self.shortSampleText
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()

                    Button("Texto largo") {
                        sampleTestText = Self.longSampleText
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()

                    Spacer()

                    if coordinator.isPreviewingVoice {
                        ProgressView()
                            .controlSize(.small)
                        Button("Detener") {
                            coordinator.stopVoicePreview()
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .fixedSize()
                    }

                    Button("Autorizar Personal Voice") {
                        Task {
                            let status = await AppleTTSProvider.requestPersonalVoiceAuthorization()
                            statusMessage = "Estado Apple Personal Voice: \(status.rawValue)"
                        }
                    }
                    .fixedSize()
                }

                if let progress = coordinator.previewProgressText {
                    Text(progress)
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
            }
            .padding(4)
        }
    }

    private var profilesListSection: some View {
        GroupBox("Perfiles de Voz Disponibles") {
            VStack(spacing: 8) {
                ForEach(coordinator.voiceProfiles) { profile in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(profile.name)
                                .font(.headline)
                                .lineLimit(1)
                            Spacer()
                            HStack(spacing: 6) {
                                Text(profile.isClonedSampleProfile ? "Muestra Clonada (Local M4 y MiMo)" : profile.kind.displayName)
                                if let dur = profile.durationSeconds {
                                    Text("· \(String(format: "%.1f", dur)) s")
                                }
                                if let bytes = profile.fileSizeBytes {
                                    Text("· \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            if profile.isClonedSampleProfile {
                                Button("Escuchar (M4)") {
                                    previewProfile(profile, engine: .localVoiceClone)
                                }
                                .fixedSize()

                                Button("Usar Local M4") {
                                    coordinator.applyPreset(.localClonedVoice)
                                    coordinator.settings.outgoingConfig.voiceProfileID = profile.id
                                    coordinator.saveSettings()
                                    statusMessage = "'\(profile.name)' activada en Modo Local M4 (Gratis y Offline)."
                                }
                                .buttonStyle(.borderedProminent)
                                .fixedSize()

                                Button("Usar MiMo") {
                                    coordinator.applyPreset(.clonedVoice)
                                    coordinator.settings.outgoingConfig.voiceProfileID = profile.id
                                    coordinator.saveSettings()
                                    statusMessage = "'\(profile.name)' activada con Xiaomi MiMo."
                                }
                                .fixedSize()

                                Button("Exportar .myvoice") {
                                    exportPortableVoice(profile)
                                }
                                .fixedSize()

                                Spacer()

                                Button(role: .destructive) {
                                    Task { await coordinator.deleteVoiceProfile(profile) }
                                } label: {
                                    Image(systemName: "trash")
                                }
                            } else {
                                Button("Escuchar") {
                                    previewProfile(profile, engine: nil)
                                }
                                .fixedSize()

                                Button("Usar al hablar") {
                                    coordinator.settings.outgoingConfig.voiceProfileID = profile.id
                                    if profile.isTrainedModelProfile {
                                        coordinator.settings.activePreset = .custom
                                        coordinator.settings.outgoingConfig.ttsEngine = profile.kind == .piperONNX ? .piperONNX : .rvcVoiceConversion
                                    } else if profile.kind == .mimoPreset {
                                        coordinator.settings.outgoingConfig.ttsEngine = .mimoPresetTTS
                                    }
                                    coordinator.saveSettings()
                                    statusMessage = "'\(profile.name)' asignada al Canal Saliente."
                                }
                                .fixedSize()

                                Spacer()
                                if profile.isTrainedModelProfile {
                                    Button(role: .destructive) {
                                        Task { await coordinator.deleteVoiceProfile(profile) }
                                    } label: { Image(systemName: "trash") }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
            }
            .padding(4)
        }
    }

    private func previewSystemVoice(identifier: String?, languageCode: String) {
        Task {
            statusMessage = "Probando voz natural macOS..."
            do {
                try await coordinator.previewSystemVoice(identifier: identifier, languageCode: languageCode)
                statusMessage = "Muestra reproducida en tus audífonos."
            } catch is CancellationError {
                statusMessage = "Reproducción detenida."
            } catch {
                statusMessage = "Error al probar voz: \(error.localizedDescription)"
            }
        }
    }

    private func previewProfile(_ profile: VoiceProfile, engine: TTSEngineKind?) {
        Task {
            statusMessage = engine == .localVoiceClone
                ? "Preparando prueba local en Apple M4..."
                : "Sintetizando muestra..."
            do {
                try await coordinator.previewVoiceProfile(
                    profile,
                    sampleText: sampleTestText,
                    languageCode: coordinator.settings.remoteLanguageCode,
                    overrideEngine: engine
                )
                statusMessage = "Muestra completa reproducida en tus audífonos."
            } catch is CancellationError {
                statusMessage = "Reproducción detenida."
            } catch {
                statusMessage = "Error al probar voz: \(error.localizedDescription)"
            }
        }
    }

    private func pickAudioFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav, .mp3, .mpeg4Audio, .audio]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            importURL(url)
        }
    }

    private func pickPortableVoiceFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "myvoice") ?? .json, .json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            importURL(url)
        }
    }

    private func exportPortableVoice(_ profile: VoiceProfile) {
        let panel = NSSavePanel()
        let safeName = profile.name.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "\(safeName).myvoice"
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    try await coordinator.exportPortableVoice(profile, to: url)
                    statusMessage = "Voz exportada a \(url.lastPathComponent)."
                } catch {
                    statusMessage = "Error exportando: \(error.localizedDescription)"
                }
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        Self.loadFileURL(from: provider) { url in
            guard let url else { return }
            Task { @MainActor in
                importURL(url)
            }
        }
        return true
    }

    nonisolated private static func loadFileURL(
        from provider: NSItemProvider,
        completion: @escaping @Sendable (URL?) -> Void
    ) {
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else {
                completion(nil)
                return
            }
            completion(url)
        }
    }

    private func importURL(_ url: URL) {
        Task {
            if url.pathExtension.lowercased() == "myvoice" {
                let result = await coordinator.importPortableVoiceFile(from: url)
                switch result {
                case .success(let profile):
                    statusMessage = "Voz portable '\(profile.name)' traída correctamente."
                case .failure(let error):
                    statusMessage = "Error: \(error.localizedDescription)"
                }
            } else {
                let result = await coordinator.importClonedVoiceFile(
                    url: url,
                    name: newVoiceName,
                    kind: .localCloned,
                    referenceTranscript: newReferenceTranscript,
                    styleInstruction: newStyleInstruction
                )
                switch result {
                case .success(let profile):
                    statusMessage = "Voz '\(profile.name)' importada correctamente."
                    newVoiceName = ""
                    newReferenceTranscript = ""
                case .failure(let error):
                    statusMessage = "Error: \(error.localizedDescription)"
                }
            }
        }
    }
}
