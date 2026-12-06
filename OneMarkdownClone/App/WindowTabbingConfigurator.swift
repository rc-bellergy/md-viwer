import AppKit
import SwiftUI

enum WindowTabbingConfigurator {
    static func tabbingMode(for preference: WindowTabbingPreference) -> NSWindow.TabbingMode {
        switch preference {
        case .respectSystem:
            return .automatic
        case .alwaysTabs:
            return .preferred
        case .alwaysWindows:
            return .disallowed
        }
    }

    static func apply(preference: WindowTabbingPreference, to window: NSWindow) {
        let desiredMode = tabbingMode(for: preference)
        if window.tabbingMode != desiredMode {
            window.tabbingMode = desiredMode
        }
    }
}

struct WindowTabbingAccessor: NSViewRepresentable {
    let preference: WindowTabbingPreference

    func makeNSView(context: Context) -> WindowObserverView {
        let view = WindowObserverView()
        view.onWindowChange = { [preference] window in
            WindowTabbingConfigurator.apply(preference: preference, to: window)
        }
        return view
    }

    func updateNSView(_ nsView: WindowObserverView, context: Context) {
        nsView.onWindowChange = { [preference] window in
            WindowTabbingConfigurator.apply(preference: preference, to: window)
        }
        if let window = nsView.window {
            WindowTabbingConfigurator.apply(preference: preference, to: window)
        }
    }

    final class WindowObserverView: NSView {
        var onWindowChange: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindowChange?(window)
            }
        }
    }
}
