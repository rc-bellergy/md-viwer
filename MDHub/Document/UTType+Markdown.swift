import Foundation
import UniformTypeIdentifiers

enum WorkspaceFileKind: Equatable {
    case markdownOrText
    case encryptedNote
    case importableDocx
    case importableXlsx
    case other
}

extension UTType {
    static var markdownText: UTType {
        UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
    }

    static let encryptedMarkdownNote = UTType(
        exportedAs: "io.github.rc-bellergy.mdhub.encrypted-markdown",
        conformingTo: .data
    )

    static func workspaceFileKind(for url: URL) -> WorkspaceFileKind {
        switch url.pathExtension.lowercased() {
        case "md", "markdown", "mdown", "mkd", "txt":
            return .markdownOrText
        case "mdenc":
            return .encryptedNote
        case "docx":
            return .importableDocx
        case "xlsx":
            return .importableXlsx
        default:
            return .other
        }
    }
}
