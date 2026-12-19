import MyTranslationCore
import SwiftUI
@preconcurrency import Translation

struct FloatingHUDView: View {
    @Bindable var coordinator: AppCoordinator
    @Binding var isAlwaysOnTop: Bool
    let onOpenSettings: () -> Void
    let onOpenOnboarding: () -> Void

    @State private var localTranslationConfig: TranslationSession.Configuration?

    var body: some View {
        VStack(spacing: 10) {
            headerBar
            advisoryBanners

            SubtitleStreamView(
                transcripts: coordinator.transcripts,
                volatileOutgoing: coordinator.volatileOutgoingText,
                volatileIncoming: coordinator.volatileIncomingText,
                userLanguage: coordinator.settings.userLanguageCode,
                remoteLanguage: coordinator.settings.remoteLanguageCode
            )

            controlsBar
        }
        .padding(12)
        .frame(minWidth: 660, minHeight: 350)
        .background(.ultraThinMaterial)
        .translationTask(localTranslationConfig) { session in
            do {
                try await session.prepareTranslation()
                await coordinator.refreshLanguageAssetStatuses()
                await MainActor.run {
                    if case .error = coordinator.sessionPhase {
                        coordinator.sessionPhase = .idle
                    }
                }
            } catch {
                await MainActor.run {
                    coordinator.translationAssetStatusText = "Error: \(error.localizedDescription)"
                    coordinator.sessionPhase = .error("No se pudo descargar el idioma: \(error.localizedDescription)")
                }
            }
            await MainActor.run {
                localTranslationConfig = nil
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            statusPill

            Picker("App", selection: Binding(
                get: { coordinator.settings.audio.targetAppBundleID ?? "" },
                set: { newVal in
                    Task { await coordinator.switchTargetCallApp(bundleID: newVal) }
                }
            )) {
                Text("Sin captura app").tag("")
                Text("🌐 Todo el audio del sistema (YouTube / Meet / Zoom)").tag(RunningAudioAppInfo.allSystemAudioBundleID)
                Divider()
                ForEach(coordinator.runningCallApps) { app in
                    Text(app.isCurrentlyProducingAudio ? "● \(app.displayName)" : app.displayName)
                        .tag(app.bundleIdentifier)
                }
                if let selectedID = coordinator.settings.audio.targetAppBundleID,
                   !selectedID.isEmpty,
                   selectedID != RunningAudioAppInfo.allSystemAudioBundleID,
                   !coordinator.runningCallApps.contains(where: { $0.bundleIdentifier == selectedID }) {
                    Text("\(selectedID) (cerrada)").tag(selectedID)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 195)

            Picker("Preset", selection: Binding(
                get: { coordinator.settings.activePreset },
                set: { coordinator.applyPreset($0) }
            )) {
                ForEach(EnginePreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 155)

            Spacer()

            if let ms = coordinator.latestLatencyMs {
                Text("\(Int(ms)) ms")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
                    .help("Latencia total de la última frase")
            }

            Button {
                coordinator.openSystemVoiceIsolationPicker()
            } label: {
                Image(systemName: coordinator.systemMicrophoneMode.isVoiceIsolated ? "person.wave.2.fill" : "person.wave.2")
                    .foregroundStyle(coordinator.systemMicrophoneMode.isVoiceIsolated ? Color.green : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help("Modo micrófono macOS: \(coordinator.systemMicrophoneMode.displayName) — clic para cambiar a Aislamiento de voz")

            Button {
                isAlwaysOnTop.toggle()
            } label: {
                Image(systemName: isAlwaysOnTop ? "pin.fill" : "pin.slash")
                    .foregroundStyle(isAlwaysOnTop ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(isAlwaysOnTop ? "Ventana siempre visible encima de Meet/Zoom (clic para soltar)" : "Fijar ventana encima de Meet/Zoom")

            Button {
                coordinator.clearTranscripts()
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Limpiar subtítulos en pantalla")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape.fill")
            }
            .buttonStyle(.borderless)
            .help("Configuración (⌘,)")
        }
    }

    private var statusPill: some View {
        let color: Color = {
            switch coordinator.sessionPhase {
            case .active: return .green
            case .paused, .preparingAssets, .checkingPermissions, .recoveringAudio: return .orange
            case .passthrough: return .blue
            case .error: return .red
            case .idle: return .gray
            }
        }()

        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(coordinator.sessionPhase.displayName)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private var advisoryBanners: some View {
        if let echo = coordinator.echoWarningMessage {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(echo)
                    .font(.caption2)
                Spacer()
            }
            .padding(6)
            .background(.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
        }

        if let fb = coordinator.fallbackBannerMessage {
            HStack(spacing: 6) {
                Image(systemName: "bolt.slash.fill")
                    .foregroundStyle(.orange)
                Text(fb)
                    .font(.caption2)
                Spacer()
                Button("Cerrar") { coordinator.fallbackBannerMessage = nil }
                    .font(.caption2)
                    .buttonStyle(.borderless)
            }
            .padding(6)
            .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
        }

        if case .error(let msg) = coordinator.sessionPhase {
            HStack(spacing: 6) {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                Text(msg)
                    .font(.caption2)
                Spacer()
                if msg.localizedCaseInsensitiveContains("paquete") || msg.localizedCaseInsensitiveContains("idioma") {
                    Button("Descargar idiomas") {
                        localTranslationConfig = TranslationSession.Configuration(
                            source: Locale.Language(identifier: coordinator.settings.userLanguageCode),
                            target: Locale.Language(identifier: coordinator.settings.remoteLanguageCode)
                        )
                    }
                    .font(.caption2)
                    .buttonStyle(.borderedProminent)
                }
                Button("Asistente") { onOpenOnboarding() }
                    .font(.caption2)
            }
            .padding(6)
            .background(.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var controlsBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    Task {
                        if coordinator.sessionPhase.isRunningOrRecovering {
                            await coordinator.stopSession()
                        } else {
                            await coordinator.startSession()
                        }
                    }
                } label: {
                    Label(
                        coordinator.sessionPhase.isRunningOrRecovering ? "Detener" : "Iniciar",
                        systemImage: coordinator.sessionPhase.isRunningOrRecovering ? "stop.fill" : "play.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(coordinator.sessionPhase.isRunningOrRecovering ? .red : .accentColor)
                .fixedSize()

                if coordinator.sessionPhase.isRunningOrRecovering {
                    Button {
                        Task { await coordinator.togglePause() }
                    } label: {
                        Image(systemName: coordinator.sessionPhase == .paused ? "play.circle" : "pause.circle")
                    }
                    .help(coordinator.sessionPhase == .paused ? "Reanudar" : "Pausar")
                    .fixedSize()
                }

                Button {
                    coordinator.toggleMute()
                } label: {
                    Label(
                        coordinator.isMicMuted ? "Muted" : "Mic",
                        systemImage: coordinator.isMicMuted ? "mic.slash.fill" : "mic.fill"
                    )
                }
                .tint(coordinator.isMicMuted ? .red : .secondary)
                .fixedSize()

                Button {
                    Task { await coordinator.togglePassthrough() }
                } label: {
                    Label("Directo", systemImage: "waveform.path")
                }
                .tint(coordinator.isPassthroughActive ? .blue : .secondary)
                .help("Passthrough: hablar directo sin traducir")
                .fixedSize()

                Toggle(isOn: Binding(
                    get: { coordinator.settings.audio.pushToTalkEnabled },
                    set: {
                        coordinator.settings.audio.pushToTalkEnabled = $0
                        coordinator.saveSettings()
                    }
                )) {
                    Text(coordinator.settings.audio.pushToTalkEnabled ? "PTT (⌥Space)" : "Auto VAD")
                        .font(.caption)
                }
                .toggleStyle(.button)
                .tint(coordinator.isPushToTalkPressed ? .green : .secondary)
                .fixedSize()

                Button {
                    coordinator.toggleIncomingSimultaneousMode()
                } label: {
                    let isSim = coordinator.settings.incomingConfig.segmentationMode == .simultaneous
                    Text(isSim ? "⚡ Simultáneo" : "Frase")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .tint(coordinator.settings.incomingConfig.segmentationMode == .simultaneous ? .purple : .secondary)
                .help("Traduce y reproduce fragmentos estables mientras la otra persona sigue hablando.")
                .fixedSize()

                Button {
                    coordinator.toggleRemoveFillerWords()
                } label: {
                    Text(coordinator.settings.audio.removeFillerWords ? "✨ Sin muletillas" : "Muletillas")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .tint(coordinator.settings.audio.removeFillerWords ? .mint : .secondary)
                .help("Omite muletillas y tartamudeos (um, uh, like, you know, eh, este, o sea) antes de traducir")
                .fixedSize()

                Spacer()

                DualVUMeterView(
                    micDb: coordinator.micRmsDb,
                    callDb: coordinator.incomingRmsDb
                )
            }

            HStack(spacing: 8) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Audio original llamada:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { Double(coordinator.settings.audio.originalDuckingVolume) },
                        set: {
                            coordinator.settings.audio.originalDuckingVolume = Float($0)
                            coordinator.saveSettings()
                        }
                    ),
                    in: 0.0...1.0,
                    step: 0.05
                )
                Text("\(Int((coordinator.settings.audio.originalDuckingVolume * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 36, alignment: .trailing)

                Button("0%") {
                    coordinator.settings.audio.originalDuckingVolume = 0
                    coordinator.saveSettings()
                }
                .font(.caption2)
                .buttonStyle(.bordered)
            }
        }
    }
}
