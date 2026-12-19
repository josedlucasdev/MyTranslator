import MyTranslationCore
import SwiftUI

struct GlossarySettingsTab: View {
    @Bindable var coordinator: AppCoordinator

    @State private var newTerm = ""
    @State private var newPreferred = ""
    @State private var caseSensitive = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                Picker("Tono de interpretación", selection: Binding(
                    get: { coordinator.settings.tone },
                    set: {
                        coordinator.settings.tone = $0
                        coordinator.saveSettings()
                    }
                )) {
                    ForEach(TranslationTone.allCases) { tone in
                        Text(tone.displayName).tag(tone)
                    }
                }
            }
            .formStyle(.grouped)

            GroupBox("Agregar Término al Glosario") {
                HStack {
                    TextField("Término origen (ej. Kubernetes)", text: $newTerm)
                    TextField("Traducción fija (ej. Kubernetes)", text: $newPreferred)
                    Toggle("Exacto (Aa)", isOn: $caseSensitive)
                    Button("Agregar") {
                        let t = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
                        let p = newPreferred.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty else { return }
                        let entry = GlossaryEntry(
                            term: t,
                            preferredTranslation: p.isEmpty ? t : p,
                            caseSensitive: caseSensitive
                        )
                        coordinator.settings.glossary.append(entry)
                        coordinator.saveSettings()
                        newTerm = ""
                        newPreferred = ""
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(4)
            }

            List {
                ForEach(coordinator.settings.glossary) { entry in
                    HStack {
                        Text(entry.term).bold()
                        Image(systemName: "arrow.right")
                            .foregroundStyle(.secondary)
                        Text(entry.preferredTranslation)
                        Spacer()
                        if entry.caseSensitive {
                            Text("Aa").font(.caption).padding(3).background(.quaternary, in: Capsule())
                        }
                        Button(role: .destructive) {
                            coordinator.settings.glossary.removeAll { $0.id == entry.id }
                            coordinator.saveSettings()
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
        .padding()
    }
}
