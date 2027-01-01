import AppKit
import SwiftUI

final class MDHubAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            _ = WorkspaceWindowManager.shared.ensureInitialWindowIfNeeded()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            WorkspaceWindowManager.shared.openURLs(urls)
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated {
            _ = WorkspaceWindowManager.shared.ensureInitialWindowIfNeeded()
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            MainActor.assumeIsolated {
                _ = WorkspaceWindowManager.shared.ensureInitialWindowIfNeeded()
            }
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            WorkspaceWindowManager.shared.handleApplicationShouldTerminate(sender)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            WorkspaceWindowManager.shared.lockAllWindowsImmediately()
        }
    }
}

@main
struct MDHubApp: App {
    @NSApplicationDelegateAdaptor(MDHubAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            PreferencesView()
        }
        .commands {
            FocusedDocumentCommands()
        }
    }
}
