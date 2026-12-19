import MyTranslationCore
import SwiftUI

enum AppScreen: Equatable {
    case translator
    case settings
    case onboarding
}

@main
struct MyTranslationApp: App {
    @State private var coordinator = AppCoordinator()
    @State private var hotkeyMonitor = GlobalHotkeyMonitor()
    @State private var isAlwaysOnTop = true
    @State private var activeScreen: AppScreen = .translator
    @State private var didInitializeLaunch = false

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("MyTranslation", id: "main") {
            VStack(spacing: 0) {
                switch activeScreen {
                case .translator:
                    FloatingHUDView(
                        coordinator: coordinator,
                        isAlwaysOnTop: $isAlwaysOnTop,
                        onOpenSettings: { withAnimation(.easeInOut(duration: 0.15)) { activeScreen = .settings } },
                        onOpenOnboarding: { withAnimation(.easeInOut(duration: 0.15)) { activeScreen = .onboarding } }
                    )
                case .settings:
                    subscreenHeader(title: "Configuración") {
                        Button("Asistente") {
                            withAnimation(.easeInOut(duration: 0.15)) { activeScreen = .onboarding }
                        }
                        .buttonStyle(.bordered)
                    }
                    SettingsWindowView(coordinator: coordinator)
                case .onboarding:
                    subscreenHeader(title: "Asistente de Configuración") {
                        EmptyView()
                    }
                    OnboardingWizardView(coordinator: coordinator) {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            activeScreen = .translator
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.ultraThinMaterial)
            .background(MainWindowConfigurator(isAlwaysOnTop: isAlwaysOnTop))
            .onAppear {
                setupAppOnLaunchIfNeeded()
            }
        }
        .defaultSize(width: 780, height: 560)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Configuración...") {
                    focusMainWindowAndNavigate(.settings)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarContentView(
                coordinator: coordinator,
                onToggleHUD: { focusMainWindowAndNavigate(.translator) },
                onOpenSettings: { focusMainWindowAndNavigate(.settings) },
                onOpenOnboarding: { focusMainWindowAndNavigate(.onboarding) }
            )
        } label: {
            Label {
                Text("MyTranslation")
            } icon: {
                Image(systemName: menuBarIconName)
            }
        }
    }

    private func subscreenHeader<Trailing: View>(
        title: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        activeScreen = .translator
                    }
                } label: {
                    Label("Volver al Traductor", systemImage: "chevron.left")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Text(title)
                    .font(.headline)

                Spacer()

                if coordinator.sessionPhase.isRunningOrRecovering {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(coordinator.sessionPhase == .active ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(coordinator.sessionPhase.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
                }

                trailing()

                Button {
                    isAlwaysOnTop.toggle()
                } label: {
                    Image(systemName: isAlwaysOnTop ? "pin.fill" : "pin.slash")
                        .foregroundStyle(isAlwaysOnTop ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(isAlwaysOnTop ? "Ventana fija encima de Meet/Zoom" : "Fijar ventana encima de Meet/Zoom")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
        }
    }

    private var menuBarIconName: String {
        switch coordinator.sessionPhase {
        case .active: return "waveform.circle.fill"
        case .passthrough: return "mic.circle.fill"
        case .paused, .recoveringAudio: return "pause.circle"
        case .error: return "exclamationmark.triangle.fill"
        default: return "translate"
        }
    }

    private func setupAppOnLaunchIfNeeded() {
        guard !didInitializeLaunch else { return }
        didInitializeLaunch = true
        hotkeyMonitor.register { pressed in
            coordinator.setPushToTalkPressed(pressed)
        }
        if !coordinator.settings.hasCompletedOnboarding {
            activeScreen = .onboarding
        }
    }

    private func focusMainWindowAndNavigate(_ screen: AppScreen) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        openWindow(id: "main")
        withAnimation(.easeInOut(duration: 0.15)) {
            activeScreen = screen
        }
    }
}
