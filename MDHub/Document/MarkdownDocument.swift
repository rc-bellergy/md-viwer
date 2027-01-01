import SwiftUI
import UniformTypeIdentifiers

struct MarkdownDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        [.markdownText, .plainText]
    }

    static let defaultTemplate: String = """
    # Welcome to MDHub

    Write **Markdown** here and preview it live on the right.

    ## Table Example

    | Feature | Status | Notes |
    | --- | --- | --- |
    | Live Preview | Ready | Offline `marked` + `highlight.js` |
    | LaTeX Math | Ready | Inline and display equations |

    ## Math Example

    Inline energy equation: $E = mc^2$.

    $$
    \\int_{-\\infty}^{\\infty} e^{-x^2} \\, dx = \\sqrt{\\pi}
    $$
    """

    var text: String

    init(text: String = MarkdownDocument.defaultTemplate) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = try Self.decode(data: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }

    static func decode(data: Data) throws -> String {
        guard let decoded = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return decoded
    }

    static func loadData(from url: URL) throws -> Data {
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        var coordinatorError: NSError?
        var readResult: Result<Data, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
            readResult = Result {
                try Data(contentsOf: coordinatedURL)
            }
        }

        if let coordinatorError {
            throw coordinatorError
        }
        guard let readResult else {
            throw CocoaError(.fileReadUnknown)
        }
        return try readResult.get()
    }

    static func loadText(from url: URL) throws -> String {
        try decode(data: loadData(from: url))
    }

    static func saveData(_ data: Data, to url: URL) throws {
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        var coordinatorError: NSError?
        var writeResult: Result<Void, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            writeResult = Result {
                try data.write(to: coordinatedURL, options: .atomic)
            }
        }

        if let coordinatorError {
            throw coordinatorError
        }
        guard let writeResult else {
            throw CocoaError(.fileWriteUnknown)
        }
        try writeResult.get()
    }

    static func saveText(_ text: String, to url: URL) throws {
        try saveData(Data(text.utf8), to: url)
    }
}
