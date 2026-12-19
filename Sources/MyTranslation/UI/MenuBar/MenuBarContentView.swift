import MyTranslationCore
import SwiftUI

struct MenuBarContentView: View {
    @Bindable var coordinator: AppCoordinator
    let onToggleHUD: () -> Void
    let onOpenSettings: () -> Void
    let onOpenOnboarding: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("MyTranslation · \(coordinator.sessionPhase.displayName)")
                .font(.headline)

            if let ms = coordinator.latestLatencyMs {
                Text("Última latencia: \(Int(ms)) ms")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Button(coordinator.sessionPhase.isRunningOrRecovering ? "Detener traducción" : "Iniciar traducción") {
                Task {
                    if coordinator.sessionPhase.isRunningOrRecovering {
                        await coordinator.stopSession()
                    } else {
                        await coordinator.startSession()
                    }
                }
            }

            if coordinator.sessionPhase.isRunningOrRecovering {
                Button(coordinator.sessionPhase == .paused ? "Reanudar" : "Pausar") {
                    Task { await coordinator.togglePause() }
                }
                Button(coordinator.isPassthroughActive ? "Desactivar Passthrough" : "Activar Passthrough (Directo)") {
                    Task { await coordinator.togglePassthrough() }
                }
            }

            Divider()

            Menu("Preset de motores") {
                ForEach(EnginePreset.allCases) { preset in
                    Button {
                        coordinator.applyPreset(preset)
                    } label: {
                        HStack {
                            Text(preset.displayName)
                            if coordinator.settings.activePreset == preset {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            Divider()

            Button("Mostrar ventana principal") {
                onToggleHUD()
            }

            Button("Asistente de Configuración...") {
                onOpenOnboarding()
            }

            Button("Configuración Avanzada...") {
                onOpenSettings()
            }

            Divider()

            Button("Salir") {
                Task {
                    await coordinator.stopSession()
                    await coordinator.stopLocalVoiceServer()
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding(4)
    }
}
