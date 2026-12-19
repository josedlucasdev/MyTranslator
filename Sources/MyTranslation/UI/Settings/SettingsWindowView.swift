import MyTranslationCore
import SwiftUI

struct SettingsWindowView: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        TabView {
            AudioSettingsTab(coordinator: coordinator)
                .tabItem { Label("Audio", systemImage: "headphones") }

            EnginesSettingsTab(coordinator: coordinator)
                .tabItem { Label("Motores e Idiomas", systemImage: "cpu") }

            VoicesSettingsTab(coordinator: coordinator)
                .tabItem { Label("Voces y Clonación", systemImage: "waveform") }

            MiMoSettingsTab(coordinator: coordinator)
                .tabItem { Label("Xiaomi MiMo", systemImage: "sparkles") }

            GlossarySettingsTab(coordinator: coordinator)
                .tabItem { Label("Glosario", systemImage: "book.closed") }

            DiagnosticsSettingsTab(coordinator: coordinator)
                .tabItem { Label("Diagnóstico", systemImage: "gauge.with.dots.needle.33percent") }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
