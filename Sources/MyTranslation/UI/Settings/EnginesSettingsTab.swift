import MyTranslationCore
import SwiftUI
@preconcurrency import Translation

struct EnginesSettingsTab: View {
    @Bindable var coordinator: AppCoordinator
    @State private var localTranslationConfig: TranslationSession.Configuration?

    var body: some View {
        Form {
            Section("Idiomas de la Llamada") {
                HStack {
                    Picker("Tu idioma", selection: Binding(
                        get: { coordinator.settings.userLanguageCode },
                        set: {
                            coordinator.settings.userLanguageCode = $0
                            coordinator.saveSettings()
                            Task { await coordinator.refreshLanguageAssetStatuses() }
                        }
                    )) {
                        ForEach(SupportedLanguageOption.common) { lang in
                            Text(lang.name).tag(lang.code)
                        }
                    }

                    Button {
                        coordinator.swapLanguages()
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                    }
                    .help("Intercambiar idiomas")

                    Picker("Idioma interlocutor", selection: Binding(
                        get: { coordinator.settings.remoteLanguageCode },
                        set: {
                            coordinator.settings.remoteLanguageCode = $0
                            coordinator.saveSettings()
                            Task { await coordinator.refreshLanguageAssetStatuses() }
                        }
                    )) {
                        ForEach(SupportedLanguageOption.common) { lang in
                            Text(lang.name).tag(lang.code)
                        }
                    }
                }

                LabeledContent("Modelos STT macOS") {
                    HStack {
                        Text(coordinator.sttAssetStatusText).font(.caption)
                        Button("Descargar") {
                            Task { await coordinator.downloadSpeechAssets() }
                        }
                    }
                }

                LabeledContent("Paquetes Apple Translation") {
                    HStack {
                        Text(coordinator.translationAssetStatusText).font(.caption)
                        Button("Preparar") {
                            localTranslationConfig = TranslationSession.Configuration(
                                source: Locale.Language(identifier: coordinator.settings.userLanguageCode),
                                target: Locale.Language(identifier: coordinator.settings.remoteLanguageCode)
                            )
                        }
                    }
                }

                if coordinator.settings.outgoingConfig.sttEngine == .localParakeetMLX ||
                    coordinator.settings.incomingConfig.sttEngine == .localParakeetMLX {
                    LabeledContent("Motor Parakeet MLX (M4)") {
                        HStack {
                            Text(coordinator.localSTTModelLoaded ? "Listo en Apple M4" : "Pendiente precarga")
                                .font(.caption)
                                .foregroundStyle(coordinator.localSTTModelLoaded ? .green : .secondary)
                            Button("Precargar Parakeet") {
                                Task { await coordinator.warmupLocalParakeetSTT() }
                            }
                        }
                    }

                    if let statusMsg = coordinator.localSTTStatusMessage {
                        Text(statusMsg)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Preset General") {
                Picker("Perfil activo", selection: Binding(
                    get: { coordinator.settings.activePreset },
                    set: { coordinator.applyPreset($0) }
                )) {
                    ForEach(EnginePreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                Text(coordinator.settings.activePreset.shortDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            channelSection(
                title: "Canal Saliente (Tú → Meet / Zoom)",
                config: Binding(
                    get: { coordinator.settings.outgoingConfig },
                    set: {
                        coordinator.settings.outgoingConfig = $0
                        coordinator.settings.activePreset = .custom
                        coordinator.saveSettings()
                    }
                )
            )

            channelSection(
                title: "Canal Entrante (Meet / Zoom → Tus Audífonos)",
                config: Binding(
                    get: { coordinator.settings.incomingConfig },
                    set: {
                        coordinator.settings.incomingConfig = $0
                        coordinator.settings.activePreset = .custom
                        coordinator.saveSettings()
                    }
                )
            )
        }
        .formStyle(.grouped)
        .padding()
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

    private func matches(_ profile: VoiceProfile, _ engine: TTSEngineKind) -> Bool {
        switch engine {
        case .piperONNX: profile.kind == .piperONNX
        case .rvcVoiceConversion: profile.kind == .rvcModel
        case .localVoiceClone, .mimoVoiceClone: profile.isClonedSampleProfile
        case .mimoPresetTTS: profile.kind == .mimoPreset
        case .applePersonalVoice: profile.kind == .applePersonalVoice
        case .appleSystem: profile.kind == .appleSystem
        }
    }

    private func channelSection(title: String, config: Binding<ChannelPipelineConfig>) -> some View {
        Section(title) {
            Picker("Voz → Texto (STT)", selection: config.sttEngine) {
                ForEach(STTEngineKind.allCases) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }

            Picker("Traducción", selection: config.translationEngine) {
                ForEach(TranslationEngineKind.allCases) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }

            Picker("Texto → Voz (TTS)", selection: config.ttsEngine) {
                ForEach(TTSEngineKind.allCases) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }

            .onChange(of: config.wrappedValue.ttsEngine) { _, _ in
                if let id = config.wrappedValue.voiceProfileID,
                   let profile = coordinator.voiceProfiles.first(where: { $0.id == id }),
                   !matches(profile, config.wrappedValue.ttsEngine) { config.voiceProfileID.wrappedValue = nil }
            }

            Picker("Modo de segmentación", selection: config.segmentationMode) {
                ForEach(SegmentationMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Picker("Perfil de voz", selection: config.voiceProfileID) {
                Text("Automático según motor").tag(Optional<UUID>.none)
                ForEach(coordinator.voiceProfiles.filter { matches($0, config.wrappedValue.ttsEngine) }) { profile in
                    Text("\(profile.name) (\(profile.kind.displayName))").tag(Optional(profile.id))
                }
            }

            LabeledContent("Velocidad de habla: \(String(format: "%.2fx", config.wrappedValue.speechRate))") {
                Slider(value: config.speechRate, in: 0.85...1.35, step: 0.05)
            }
        }
    }
}
