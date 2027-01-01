import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum DocxImporter {
    static var docxContentType: UTType {
        UTType(filenameExtension: "docx")
            ?? UTType(importedAs: "org.openxmlformats.wordprocessingml.document")
    }

    static func needsExternalImageExtraction(
        document: DocxDocument,
        options: DocxConversionOptions
    ) -> Bool {
        options.imageMode == .extractToAssetsFolder && !document.orderedMediaIDs.isEmpty
    }

    static func sanitizedBaseMarkdownFileName(from docxFileName: String) -> String {
        let stripped = docxFileName
            .replacingOccurrences(of: ".docx", with: "", options: [.caseInsensitive, .anchored, .backwards])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = sanitizePathSegment(stripped)
        return safe.isEmpty ? "Imported" : safe
    }

    static func sanitizedAssetsFolderName(_ rawName: String, fallbackFileName: String) -> String {
        let cleaned = sanitizePathSegment(rawName)
        if !cleaned.isEmpty {
            return cleaned
        }
        return DocxParser.defaultAssetsFolderName(for: fallbackFileName)
    }

    /// Writes all embedded media files referenced by `document` into `<parentDirectory>/<assetsFolderName>/`.
    @discardableResult
    static func writeMediaFiles(
        from document: DocxDocument,
        into parentDirectory: URL,
        assetsFolderName: String
    ) throws -> URL {
        let folderName = sanitizedAssetsFolderName(assetsFolderName, fallbackFileName: document.fileName)
        let assetsDir = parentDirectory.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        for mediaID in document.orderedMediaIDs {
            guard let item = document.media[mediaID] else { continue }
            let safeFileName = (item.suggestedFileName as NSString).lastPathComponent
            let ext = (safeFileName as NSString).pathExtension.lowercased()
            guard !safeFileName.isEmpty,
                  safeFileName != ".",
                  safeFileName != "..",
                  DocxParser.allowedMediaMIMEType(forExtension: ext) != nil,
                  item.data.count <= DocxParser.maxSingleMediaBytes else {
                continue
            }
            let targetURL = assetsDir.appendingPathComponent(safeFileName)
            try item.data.write(to: targetURL, options: .atomic)
        }

        return assetsDir
    }

    // MARK: - File Picking & Parsing

    @MainActor
    static func pickAndParseDocument(window: NSWindow?) async -> DocxDocument? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [docxContentType]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.title = "Import Word (.docx)"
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

        return await parseDocument(at: fileURL, window: window)
    }

    /// Parses a `.docx` file directly from a workspace or picked URL without presenting `NSOpenPanel`.
    @MainActor
    static func parseDocument(at fileURL: URL, window: NSWindow?) async -> DocxDocument? {
        let didStartScope = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let parsed = try await Task.detached(priority: .userInitiated) {
                try DocxParser.parse(url: fileURL)
            }.value
            return parsed
        } catch {
            await presentErrorAlert(
                on: window,
                title: "Word Import Failed",
                message: "Could not read \"\(fileURL.lastPathComponent)\": \(error.localizedDescription)"
            )
            return nil
        }
    }

    // MARK: - Inline Insertion (Append / Replace)

    @MainActor
    static func prepareMarkdownForInlineInsertion(
        document: DocxDocument,
        options: DocxConversionOptions,
        currentDocumentURL: URL?,
        window: NSWindow?,
        settings: AppSettings = .shared,
        workspaceRootURL: URL? = nil
    ) async -> String? {
        guard needsExternalImageExtraction(document: document, options: options) else {
            return DocxMarkdownConverter.convert(document: document, options: options)
        }

        let assetsFolderName = sanitizedAssetsFolderName(
            options.assetsFolderName,
            fallbackFileName: document.fileName
        )

        // If the current document already lives inside a sandbox-authorized folder or active workspace, extract directly there.
        let authorizedFolders = settings.effectiveAuthorizedFolders(including: workspaceRootURL)
        if let docDir = currentDocumentURL?.deletingLastPathComponent(),
           isDirectoryAuthorized(docDir, authorizedFolders: authorizedFolders) {
            do {
                _ = try writeMediaFiles(from: document, into: docDir, assetsFolderName: assetsFolderName)
                return DocxMarkdownConverter.convert(
                    document: document,
                    options: options,
                    assetsPathPrefix: assetsFolderName
                )
            } catch {
                await presentErrorAlert(
                    on: window,
                    title: "Image Extraction Failed",
                    message: "Could not write images to \"\(docDir.path)\": \(error.localizedDescription)"
                )
                return nil
            }
        }

        // Otherwise prompt the user for a destination folder to satisfy macOS App Sandbox and authorize it.
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = currentDocumentURL?.deletingLastPathComponent()
        panel.title = "Select Folder for Extracted Images"
        panel.message = "Choose a destination where \"\(assetsFolderName)/\" will be created. MDHub will authorize only \"\(assetsFolderName)/\" so extracted images render immediately."
        panel.prompt = "Extract Images"

        let response: NSApplication.ModalResponse
        if let window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }

        guard response == .OK, let targetFolder = panel.url else {
            return nil
        }

        do {
            let assetsDir = try writeMediaFiles(from: document, into: targetFolder, assetsFolderName: assetsFolderName)
            settings.addAuthorizedFolders([assetsDir])

            let prefix = relativeAssetsPrefix(
                targetFolder: targetFolder,
                assetsFolderName: assetsFolderName,
                documentDirectory: currentDocumentURL?.deletingLastPathComponent()
            )
            return DocxMarkdownConverter.convert(
                document: document,
                options: options,
                assetsPathPrefix: prefix
            )
        } catch {
            await presentErrorAlert(
                on: window,
                title: "Image Extraction Failed",
                message: "Could not save images to \"\(targetFolder.lastPathComponent)\": \(error.localizedDescription)"
            )
            return nil
        }
    }

    // MARK: - Save as .md & Open

    @MainActor
    static func saveMarkdownAndOpen(
        document: DocxDocument,
        options: DocxConversionOptions,
        window: NSWindow?,
        settings: AppSettings = .shared,
        initialDirectory: URL? = nil,
        openFileHandler: ((URL) -> Void)? = nil
    ) async -> Bool {
        if needsExternalImageExtraction(document: document, options: options) {
            return await saveMarkdownWithAssetsAndOpen(
                document: document,
                options: options,
                window: window,
                settings: settings,
                initialDirectory: initialDirectory,
                openFileHandler: openFileHandler
            )
        }

        let markdown = DocxMarkdownConverter.convert(document: document, options: options)
        return await savePlainMarkdownAndOpen(
            markdown,
            suggestedName: document.fileName,
            window: window,
            initialDirectory: initialDirectory,
            openFileHandler: openFileHandler
        )
    }

    @MainActor
    private static func saveMarkdownWithAssetsAndOpen(
        document: DocxDocument,
        options: DocxConversionOptions,
        window: NSWindow?,
        settings: AppSettings,
        initialDirectory: URL?,
        openFileHandler: ((URL) -> Void)?
    ) async -> Bool {
        let baseName = sanitizedBaseMarkdownFileName(from: document.fileName)
        let defaultFileName = baseName.lowercased().hasSuffix(".md") ? baseName : "\(baseName).md"
        let assetsFolderName = sanitizedAssetsFolderName(
            options.assetsFolderName,
            fallbackFileName: document.fileName
        )

        let accessoryState = DocxFolderExportAccessoryState(
            fileName: defaultFileName,
            assetsFolderName: assetsFolderName,
            imageCount: document.orderedMediaIDs.count
        )

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let initialDirectory {
            panel.directoryURL = initialDirectory
        }
        panel.title = "Choose Folder for Markdown & Images"
        panel.message = "MDHub will save the converted Markdown file and its extracted image folder inside the selected directory."
        panel.prompt = "Save & Open"

        let accessoryView = NSHostingView(rootView: DocxFolderExportAccessoryView(state: accessoryState))
        accessoryView.frame = NSRect(x: 0, y: 0, width: 460, height: 74)
        panel.accessoryView = accessoryView

        let response: NSApplication.ModalResponse
        if let window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }

        guard response == .OK, let folderURL = panel.url else {
            return false
        }

        let chosenName = sanitizePathSegment(accessoryState.fileName)
        let finalFileName: String
        if chosenName.isEmpty {
            finalFileName = defaultFileName
        } else if chosenName.lowercased().hasSuffix(".md") || chosenName.lowercased().hasSuffix(".markdown") {
            finalFileName = chosenName
        } else {
            finalFileName = "\(chosenName).md"
        }

        let targetMarkdownURL = folderURL.appendingPathComponent(finalFileName)
        if FileManager.default.fileExists(atPath: targetMarkdownURL.path) {
            let shouldOverwrite = await presentOverwriteConfirmation(
                on: window,
                fileName: finalFileName
            )
            guard shouldOverwrite else { return false }
        }

        do {
            let assetsDir = try writeMediaFiles(from: document, into: folderURL, assetsFolderName: assetsFolderName)
            settings.addAuthorizedFolders([assetsDir])

            let markdown = DocxMarkdownConverter.convert(
                document: document,
                options: options,
                assetsPathPrefix: assetsFolderName
            )
            try Data(markdown.utf8).write(to: targetMarkdownURL, options: .atomic)
            openSavedDocument(at: targetMarkdownURL, window: window, openFileHandler: openFileHandler)
            return true
        } catch {
            await presentErrorAlert(
                on: window,
                title: "Save Failed",
                message: "Could not save \"\(finalFileName)\": \(error.localizedDescription)"
            )
            return false
        }
    }

    @MainActor
    private static func savePlainMarkdownAndOpen(
        _ markdown: String,
        suggestedName: String,
        window: NSWindow?,
        initialDirectory: URL?,
        openFileHandler: ((URL) -> Void)?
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

        let safeBase = sanitizedBaseMarkdownFileName(from: suggestedName)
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
            openSavedDocument(at: targetURL, window: window, openFileHandler: openFileHandler)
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
    private static func openSavedDocument(
        at targetURL: URL,
        window: NSWindow?,
        openFileHandler: ((URL) -> Void)?
    ) {
        if let openFileHandler {
            openFileHandler(targetURL)
            return
        }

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

    // MARK: - Alerts & Path Helpers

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

    @MainActor
    private static func presentOverwriteConfirmation(on window: NSWindow?, fileName: String) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\"\(fileName)\" already exists."
        alert.informativeText = "Do you want to replace the existing Markdown file?"
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        let response: NSApplication.ModalResponse
        if let window {
            response = await alert.beginSheetModal(for: window)
        } else {
            response = alert.runModal()
        }
        return response == .alertFirstButtonReturn
    }

    private static func sanitizePathSegment(_ input: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let parts = input.components(separatedBy: forbidden).filter { !$0.isEmpty }
        return parts
            .joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    }

    private static func isDirectoryAuthorized(_ directory: URL, authorizedFolders: [URL]) -> Bool {
        let targetPath = directory.standardizedFileURL.resolvingSymlinksInPath().path
        for folder in authorizedFolders {
            let root = folder.standardizedFileURL.resolvingSymlinksInPath().path
            if targetPath == root {
                return true
            }
            let prefix = root == "/" ? "/" : root + "/"
            if targetPath.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    private static func relativeAssetsPrefix(
        targetFolder: URL,
        assetsFolderName: String,
        documentDirectory: URL?
    ) -> String {
        guard let documentDirectory else {
            return assetsFolderName
        }
        let docPath = documentDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let targetPath = targetFolder.standardizedFileURL.resolvingSymlinksInPath().path
        if targetPath == docPath {
            return assetsFolderName
        }
        let docPrefix = docPath == "/" ? "/" : docPath + "/"
        if targetPath.hasPrefix(docPrefix) {
            let subPath = String(targetPath.dropFirst(docPrefix.count))
            return subPath.isEmpty ? assetsFolderName : "\(subPath)/\(assetsFolderName)"
        }
        return assetsFolderName
    }
}

@MainActor
private final class DocxFolderExportAccessoryState: ObservableObject {
    @Published var fileName: String
    let assetsFolderName: String
    let imageCount: Int

    init(fileName: String, assetsFolderName: String, imageCount: Int) {
        self.fileName = fileName
        self.assetsFolderName = assetsFolderName
        self.imageCount = imageCount
    }
}

private struct DocxFolderExportAccessoryView: View {
    @ObservedObject var state: DocxFolderExportAccessoryState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Markdown File:")
                    .font(.callout)
                TextField("Document.md", text: $state.fileName)
                    .textFieldStyle(.roundedBorder)
            }
            Text("Creates \(state.assetsFolderName)/ with \(state.imageCount) \(state.imageCount == 1 ? "image" : "images") alongside the file.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 460)
    }
}
