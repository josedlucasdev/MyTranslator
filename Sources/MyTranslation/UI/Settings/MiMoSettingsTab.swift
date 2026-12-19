import MyTranslationCore
import SwiftUI

struct MiMoSettingsTab: View {
    @Bindable var coordinator: AppCoordinator
    @State private var apiKeyDraft = ""
    @State private var keychainStatus: String?

    var body: some View {
        Form {
            Section("Credenciales (macOS Keychain)") {
                HStack {
                    SecureField(
                        coordinator.hasSavedMiMoAPIKey ? "•••••••••••••••••••• (Guardada en Keychain)" : "Pega tu MIMO_API_KEY",
                        text: $apiKeyDraft
                    )
                    Button("Guardar y Probar") {
                        Task {
                            await coordinator.testMiMoConnection(apiKeyDraft: apiKeyDraft)
                            apiKeyDraft = ""
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    if coordinator.hasSavedMiMoAPIKey {
                        Button("Eliminar Key", role: .destructive) {
                            try? coordinator.keychainStore.deleteAPIKey()
                            coordinator.hasSavedMiMoAPIKey = false
                            keychainStatus = "API Key eliminada del Keychain."
                        }
                    }
                }

                if let test = coordinator.lastMiMoTestResult {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(test.message)
                            .font(.caption)
                            .foregroundStyle(test.success ? .green : .red)
                        if !test.availableModels.isEmpty {
                            Text("Modelos: \(test.availableModels.prefix(8).joined(separator: ", "))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let keychainStatus {
                    Text(keychainStatus).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Endpoint y Parámetros") {
                TextField("Base URL", text: Binding(
                    get: { coordinator.settings.mimo.baseURL },
                    set: {
                        coordinator.settings.mimo.baseURL = $0
                        coordinator.saveSettings()
                    }
                ))

                Toggle("Enviar también cabecera alternativa 'api-key'", isOn: Binding(
                    get: { coordinator.settings.mimo.sendAlternateApiKeyHeader },
                    set: {
                        coordinator.settings.mimo.sendAlternateApiKeyHeader = $0
                        coordinator.saveSettings()
                    }
                ))

                Picker("Voz preset MiMo por defecto", selection: Binding(
                    get: { coordinator.settings.mimo.defaultPresetVoice },
                    set: {
                        coordinator.settings.mimo.defaultPresetVoice = $0
                        coordinator.saveSettings()
                    }
                )) {
                    ForEach(["Milo", "Mia", "Chloe", "Dean", "mimo_default"], id: \.self) { voice in
                        Text(voice).tag(voice)
                    }
                }
            }

            Section("Resiliencia y Caché") {
                Stepper(
                    "Timeout de traducción: \(coordinator.settings.mimo.translationTimeoutMs) ms",
                    value: Binding(
                        get: { coordinator.settings.mimo.translationTimeoutMs },
                        set: {
                            coordinator.settings.mimo.translationTimeoutMs = $0
                            coordinator.saveSettings()
                        }
                    ),
                    in: 800...10000,
                    step: 250
                )

                Stepper(
                    "Timeout de voz clonada: \(coordinator.settings.mimo.voiceCloneTimeoutMs) ms",
                    value: Binding(
                        get: { coordinator.settings.mimo.voiceCloneTimeoutMs },
                        set: {
                            coordinator.settings.mimo.voiceCloneTimeoutMs = $0
                            coordinator.saveSettings()
                        }
                    ),
                    in: 1000...15000,
                    step: 500
                )

                Toggle("Fallback automático a motores locales Apple si MiMo falla o vence timeout", isOn: Binding(
                    get: { coordinator.settings.mimo.autoFallbackToLocal },
                    set: {
                        coordinator.settings.mimo.autoFallbackToLocal = $0
                        coordinator.saveSettings()
                    }
                ))

                Toggle("Caché LRU en RAM para frases cortas frecuentes (Voz Clonada)", isOn: Binding(
                    get: { coordinator.settings.mimo.enablePhraseCache },
                    set: {
                        coordinator.settings.mimo.enablePhraseCache = $0
                        coordinator.saveSettings()
                    }
                ))
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}
