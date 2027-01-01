import SwiftUI
import UniformTypeIdentifiers

enum MarkdownDocumentError: LocalizedError, Equatable {
    case fileTooLarge(actualBytes: Int, maxBytes: Int)

    var errorDescription: String? {
        switch self {
        case .fileTooLarge(let actualBytes, let maxBytes):
            let actualStr = ByteCountFormatter.string(fromByteCount: Int64(actualBytes), countStyle: .file)
            let maxStr = ByteCountFormatter.string(fromByteCount: Int64(maxBytes), countStyle: .file)
            return "File is too large to open (\(actualStr); maximum supported size is \(maxStr))."
        }
    }
}

struct MarkdownDocument: FileDocument {
    static let maxFileSizeBytes = 32 * 1024 * 1024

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

    static func decode(data: Data, maxBytes: Int = maxFileSizeBytes) throws -> String {
        guard data.count <= maxBytes else {
            throw MarkdownDocumentError.fileTooLarge(actualBytes: data.count, maxBytes: maxBytes)
        }
        guard let decoded = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return decoded
    }

    static func loadData(from url: URL, maxBytes: Int = maxFileSizeBytes) throws -> Data {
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
                if let values = try? coordinatedURL.resourceValues(forKeys: [.fileSizeKey]),
                   let fileSize = values.fileSize,
                   fileSize > maxBytes {
                    throw MarkdownDocumentError.fileTooLarge(actualBytes: fileSize, maxBytes: maxBytes)
                }
                let data = try Data(contentsOf: coordinatedURL)
                if data.count > maxBytes {
                    throw MarkdownDocumentError.fileTooLarge(actualBytes: data.count, maxBytes: maxBytes)
                }
                return data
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

    static func loadText(from url: URL, maxBytes: Int = maxFileSizeBytes) throws -> String {
        try decode(data: loadData(from: url, maxBytes: maxBytes), maxBytes: maxBytes)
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
