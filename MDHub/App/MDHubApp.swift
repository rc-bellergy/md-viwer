import SwiftUI

@main
struct MDHubApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: MarkdownDocument()) { file in
            ContentView(document: file.$document, fileURL: file.fileURL)
        }
        .defaultSize(width: 1800, height: 1200)
        .commands {
            FocusedDocumentCommands()
        }

        Settings {
            PreferencesView()
        }
    }
}
