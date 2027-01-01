import AppKit
import Foundation
import UniformTypeIdentifiers

enum ExcelImporter {
    static var xlsxContentType: UTType {
        UTType(filenameExtension: "xlsx")
            ?? UTType(importedAs: "org.openxmlformats.spreadsheetml.sheet")
    }

    @MainActor
    static func pickAndParseWorkbook(window: NSWindow?) async -> XlsxWorkbook? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [xlsxContentType]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.title = "Import Excel (.xlsx)"
        panel.prompt = "Import"

        let response: NSApplication.ModalResponse
        if let window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }

        guard response == .OK, let fileURL = panel.url else {
            return nil
        }

        return await parseWorkbook(at: fileURL, window: window)
    }

    /// Parses an `.xlsx` file directly from a workspace or picked URL without presenting `NSOpenPanel`.
    @MainActor
    static func parseWorkbook(at fileURL: URL, window: NSWindow?) async -> XlsxWorkbook? {
        let didStartScope = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let workbook = try await Task.detached(priority: .userInitiated) {
                try XlsxParser.parse(url: fileURL)
            }.value
            return workbook
        } catch {
            await presentErrorAlert(
                on: window,
                title: "Excel Import Failed",
                message: "Could not read \"\(fileURL.lastPathComponent)\": \(error.localizedDescription)"
            )
            return nil
        }
    }

    @MainActor
    static func saveMarkdownAndOpen(
        _ markdown: String,
        suggestedName: String,
        window: NSWindow?,
        initialDirectory: URL? = nil,
        openFileHandler: ((URL) -> Void)? = nil
    ) async -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.markdownText, .plainText]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let initialDirectory {
            panel.directoryURL = initialDirectory
        }
        panel.title = "Save Converted Markdown"
        panel.prompt = "Save & Open"

        let base = suggestedName
            .replacingOccurrences(of: ".xlsx", with: "", options: [.caseInsensitive, .anchored, .backwards])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = base.isEmpty ? "Imported" : base
        panel.nameFieldStringValue = safeBase.lowercased().hasSuffix(".md") ? safeBase : "\(safeBase).md"

        let response: NSApplication.ModalResponse
        if let window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }

        guard response == .OK, let targetURL = panel.url else {
            return false
        }

        do {
            try Data(markdown.utf8).write(to: targetURL, options: .atomic)
            if let openFileHandler {
                openFileHandler(targetURL)
            } else {
                NSDocumentController.shared.openDocument(
                    withContentsOf: targetURL,
                    display: true
                ) { _, _, openError in
                    if let openError {
                        Task { @MainActor in
                            await presentErrorAlert(
                                on: window,
                                title: "Could Not Open Saved File",
                                message: openError.localizedDescription
                            )
                        }
                    }
                }
            }
            return true
        } catch {
            await presentErrorAlert(
                on: window,
                title: "Save Failed",
                message: "Could not save \"\(targetURL.lastPathComponent)\": \(error.localizedDescription)"
            )
            return false
        }
    }

    @MainActor
    static func presentErrorAlert(on window: NSWindow?, title: String, message: String) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let window {
            await alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
