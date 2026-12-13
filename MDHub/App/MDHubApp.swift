import SwiftUI

@main
struct MDHubApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: MarkdownDocument()) { file in
            ContentView(document: file.$document, fileURL: file.fileURL)
        }
        .commands {
            FocusedDocumentCommands()
        }

        Settings {
            PreferencesView()
        }
    }
}
