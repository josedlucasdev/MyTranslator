import MyTranslationCore
import SwiftUI

struct AudioSettingsTab: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        Form {
            Section("Dispositivos de Audio") {
                Picker("Micrófono de entrada (Headset)", selection: Binding(
                    get: { coordinator.settings.audio.inputMicUID },
                    set: {
                        coordinator.settings.audio.inputMicUID = $0
                        coordinator.saveSettings()
                    }
                )) {
                    ForEach(coordinator.inputDevices) { dev in
                        Text("\(dev.name) (\(Int(dev.nominalSampleRate)) Hz)").tag(Optional(dev.uid))
                    }
                }

                Picker("Audífonos / Headset (Salida)", selection: Binding(
                    get: { coordinator.settings.audio.outputHeadsetUID },
                    set: {
                        coordinator.settings.audio.outputHeadsetUID = $0
                        coordinator.saveSettings()
                    }
                )) {
                    ForEach(coordinator.outputHeadsetDevices) { dev in
                        Text(dev.isBuiltInSpeaker ? "⚠️ \(dev.name) (Altavoz)" : "\(dev.name) (\(Int(dev.nominalSampleRate)) Hz)")
                            .tag(Optional(dev.uid))
                    }
                }

                Picker("Micrófono Virtual (Meet / Zoom)", selection: Binding(
                    get: { coordinator.settings.audio.virtualMicUID },
                    set: {
                        coordinator.settings.audio.virtualMicUID = $0
                        coordinator.saveSettings()
                    }
                )) {
                    Text("Ninguno detectado").tag(Optional<String>.none)
                    ForEach(coordinator.virtualMicDevices) { dev in
                        Text(dev.name).tag(Optional(dev.uid))
                    }
                }

                Picker("Aplicación de llamada a capturar", selection: Binding(
                    get: { coordinator.settings.audio.targetAppBundleID },
                    set: {
                        coordinator.settings.audio.targetAppBundleID = $0
                        coordinator.saveSettings()
                    }
                )) {
                    Text("Ninguna").tag(Optional<String>.none)
                    Text("🌐 Todo el audio del sistema (YouTube / Meet / Zoom)").tag(Optional(RunningAudioAppInfo.allSystemAudioBundleID))
                    ForEach(coordinator.runningCallApps) { app in
                        Text(app.displayName).tag(Optional(app.bundleIdentifier))
                    }
                }

                HStack {
                    Button("Actualizar lista de dispositivos/apps") {
                        coordinator.refreshDevicesAndApps()
                    }
                    Button("Probar Audífonos") {
                        coordinator.testHeadsetOutputTone()
                    }
                    Button("Probar Mic Virtual") {
                        coordinator.playVirtualMicTestTone()
                    }
                }

                if let testMsg = coordinator.audioTestStatusMessage {
                    Text(testMsg)
                        .font(.caption)
                        .foregroundStyle(testMsg.hasPrefix("❌") ? .red : (testMsg.hasPrefix("⚠️") ? .orange : .secondary))
                }

                if let echo = coordinator.echoWarningMessage {
                    Text(echo).font(.caption).foregroundStyle(.red)
                }
                if let bt = coordinator.bluetoothAdvisoryMessage {
                    Text(bt).font(.caption).foregroundStyle(.orange)
                }
            }

            Section("Mezcla y Ducking en Audífonos") {
                Toggle("Interceptar y atenuar audio original de la llamada (Process Tap Muted)", isOn: Binding(
                    get: { coordinator.settings.audio.enableCallDucking },
                    set: {
                        coordinator.settings.audio.enableCallDucking = $0
                        coordinator.saveSettings()
                    }
                ))

                Toggle("Ducking dinámico (recuperar volumen en pausas)", isOn: Binding(
                    get: { coordinator.settings.audio.dynamicDuckingEnabled },
                    set: {
                        coordinator.settings.audio.dynamicDuckingEnabled = $0
                        coordinator.saveSettings()
                    }
                ))

                LabeledContent("Audio original durante traducción: \(Int(coordinator.settings.audio.originalDuckingVolume * 100))%") {
                    Slider(
                        value: Binding(
                            get: { Double(coordinator.settings.audio.originalDuckingVolume) },
                            set: {
                                coordinator.settings.audio.originalDuckingVolume = Float($0)
                                coordinator.saveSettings()
                            }
                        ),
                        in: 0...1,
                        step: 0.05
                    )
                }

                LabeledContent("Volumen voz traducida: \(Int(coordinator.settings.audio.translatedPlaybackVolume * 100))%") {
                    Slider(
                        value: Binding(
                            get: { Double(coordinator.settings.audio.translatedPlaybackVolume) },
                            set: {
                                coordinator.settings.audio.translatedPlaybackVolume = Float($0)
                                coordinator.saveSettings()
                            }
                        ),
                        in: 0...1.5,
                        step: 0.05
                    )
                }
            }

            Section("Aislamiento de Voz y Ruido de Fondo") {
                HStack(spacing: 10) {
                    Image(systemName: coordinator.systemMicrophoneMode.isVoiceIsolated ? "person.wave.2.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(coordinator.systemMicrophoneMode.isVoiceIsolated ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Modo micrófono macOS: \(coordinator.systemMicrophoneMode.displayName)")
                            .font(.callout.weight(.medium))
                        Text("Activa 'Aislamiento de voz' en el menú de macOS (Neural Engine M4) para eliminar voces lejanas, TV y teclado.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Configurar Aislamiento de voz (macOS)...") {
                        coordinator.openSystemVoiceIsolationPicker()
                    }
                }

                Toggle("Voice Processing / Cancelación de eco hardware", isOn: Binding(
                    get: { coordinator.settings.audio.enableVoiceProcessing },
                    set: {
                        coordinator.settings.audio.enableVoiceProcessing = $0
                        coordinator.saveSettings()
                    }
                ))

                Toggle("Omitir muletillas y tartamudeos (um, uh, like, eh, este, o sea)", isOn: Binding(
                    get: { coordinator.settings.audio.removeFillerWords },
                    set: { coordinator.setRemoveFillerWords($0) }
                ))

                Toggle("Noise Gate real (silenciar sonido ambiente bajo el umbral)", isOn: Binding(
                    get: { coordinator.settings.audio.enableNoiseGate },
                    set: {
                        coordinator.settings.audio.enableNoiseGate = $0
                        coordinator.saveSettings()
                    }
                ))

                if coordinator.settings.audio.enableNoiseGate {
                    LabeledContent("Umbral del Noise Gate: \(Int(coordinator.settings.audio.noiseGateThresholdDb)) dB") {
                        Slider(
                            value: Binding(
                                get: { Double(coordinator.settings.audio.noiseGateThresholdDb) },
                                set: {
                                    coordinator.settings.audio.noiseGateThresholdDb = Float($0)
                                    coordinator.saveSettings()
                                }
                            ),
                            in: -60...(-20),
                            step: 1
                        )
                    }

                    HStack(spacing: 8) {
                        Button("Suave (-46 dB)") {
                            coordinator.settings.audio.noiseGateThresholdDb = -46
                            coordinator.saveSettings()
                        }
                        .buttonStyle(.bordered)
                        Button("Equilibrado (-38 dB)") {
                            coordinator.settings.audio.noiseGateThresholdDb = -38
                            coordinator.saveSettings()
                        }
                        .buttonStyle(.bordered)
                        Button("Estricto (-30 dB)") {
                            coordinator.settings.audio.noiseGateThresholdDb = -30
                            coordinator.saveSettings()
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                    }

                    micGateLivePreviewRow
                }
            }

            Section("Detección de Voz (VAD) y Push-to-Talk") {
                Picker("Sensibilidad SpeechDetector", selection: Binding(
                    get: { coordinator.settings.audio.vadSensitivity },
                    set: {
                        coordinator.settings.audio.vadSensitivity = $0
                        coordinator.saveSettings()
                    }
                )) {
                    ForEach(VADSensitivity.allCases) { level in
                        Text(level.displayName).tag(level)
                    }
                }

                Stepper(
                    "Silencio de fin de frase: \(coordinator.settings.audio.endpointSilenceMs) ms",
                    value: Binding(
                        get: { coordinator.settings.audio.endpointSilenceMs },
                        set: {
                            coordinator.settings.audio.endpointSilenceMs = $0
                            coordinator.saveSettings()
                        }
                    ),
                    in: 250...1000,
                    step: 50
                )

                Stepper(
                    "Máximo de palabras por cláusula continua: \(coordinator.settings.audio.maxClauseWords)",
                    value: Binding(
                        get: { coordinator.settings.audio.maxClauseWords },
                        set: {
                            coordinator.settings.audio.maxClauseWords = $0
                            coordinator.saveSettings()
                        }
                    ),
                    in: 8...35,
                    step: 1
                )

                Toggle("Modo Push-to-Talk global (⌥ + Space)", isOn: Binding(
                    get: { coordinator.settings.audio.pushToTalkEnabled },
                    set: {
                        coordinator.settings.audio.pushToTalkEnabled = $0
                        coordinator.saveSettings()
                    }
                ))
            }
        }
        .formStyle(.grouped)
        .padding()
        .onAppear {
            coordinator.refreshSystemMicrophoneMode()
        }
    }

    private var micGateLivePreviewRow: some View {
        let rms = coordinator.micRmsDb
        let threshold = coordinator.settings.audio.noiseGateThresholdDb
        let minDb: Float = -65.0
        let maxDb: Float = -10.0
        let levelFrac = CGFloat(min(max((rms - minDb) / (maxDb - minDb), 0), 1))
        let thresholdFrac = CGFloat(min(max((threshold - minDb) / (maxDb - minDb), 0), 1))
        let isRunning = coordinator.sessionPhase.isRunningOrRecovering

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Nivel actual del micrófono: \(Int(rms)) dB")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if isRunning {
                    Text(coordinator.isMicGateOpen ? "Voz pasando" : "Ruido bloqueado")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            (coordinator.isMicGateOpen ? Color.green : Color.secondary).opacity(0.18),
                            in: Capsule()
                        )
                        .foregroundStyle(coordinator.isMicGateOpen ? .green : .secondary)
                } else {
                    Text("Inicia la traducción para calibrar en vivo")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.secondary.opacity(0.2))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(coordinator.isMicGateOpen ? Color.green : Color.orange)
                        .frame(width: max(2, geo.size.width * levelFrac))
                    Rectangle()
                        .fill(Color.primary)
                        .frame(width: 2, height: 12)
                        .offset(x: max(0, min(geo.size.width - 2, geo.size.width * thresholdFrac - 1)))
                }
            }
            .frame(height: 10)
        }
        .padding(.top, 2)
    }
}
