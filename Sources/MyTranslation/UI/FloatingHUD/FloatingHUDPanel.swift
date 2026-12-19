import AppKit
import SwiftUI

/// Configures the single main SwiftUI `Window` to float above Meet/Zoom when pinned (`isAlwaysOnTop`),
/// without spawning any duplicate secondary panels.
struct MainWindowConfigurator: NSViewRepresentable {
    let isAlwaysOnTop: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            apply(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            apply(to: nsView.window)
        }
    }

    private func apply(to window: NSWindow?) {
        guard let window else { return }
        window.level = isAlwaysOnTop ? .floating : .normal
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        if isAlwaysOnTop {
            window.collectionBehavior.insert(.canJoinAllSpaces)
        } else {
            window.collectionBehavior.remove(.canJoinAllSpaces)
        }
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 680, height: 420)
    }
}
