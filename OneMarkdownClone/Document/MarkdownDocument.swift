import SwiftUI
import UniformTypeIdentifiers

struct MarkdownDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        [.markdownText, .plainText]
    }

    static let defaultTemplate: String = """
    # Welcome to OneMarkdownClone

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
}
