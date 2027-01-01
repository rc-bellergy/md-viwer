import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum DocxExporter {
    static func buildDocxData(
        _ markdown: String,
        documentURL: URL?,
        authorizedFolders: [URL],
        templateURL: URL?,
        breaks: Bool
    ) throws -> Data {
        let blocks = try MarkdownASTParser.parse(markdown, breaks: breaks)

        let inspectedTemplate: InspectedDocxTemplate?
        if let templateURL {
            let archive = try ZipArchive(contentsOf: templateURL)
            inspectedTemplate = try DocxTemplateInspector.inspect(archive: archive)
        } else {
            inspectedTemplate = nil
        }

        let outputArchive = try DocxOOXMLBuilder.buildArchive(
            blocks: blocks,
            template: inspectedTemplate,
            documentDirectory: documentURL?.deletingLastPathComponent(),
            authorizedFolders: authorizedFolders
        )
        return try outputArchive.encode()
    }

    static func exportMarkdown(
        _ markdown: String,
        documentURL: URL?,
        authorizedFolders: [URL],
        templateURL: URL?,
        breaks: Bool,
        savingTo targetURL: URL
    ) throws {
        let data = try buildDocxData(
            markdown,
            documentURL: documentURL,
            authorizedFolders: authorizedFolders,
            templateURL: templateURL,
            breaks: breaks
        )
        try data.write(to: targetURL, options: .atomic)
    }

    static func buildDocxDataOffMainThread(
        _ markdown: String,
        documentURL: URL?,
        authorizedFolders: [URL],
        templateURL: URL?,
        breaks: Bool
    ) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            try buildDocxData(
                markdown,
                documentURL: documentURL,
                authorizedFolders: authorizedFolders,
                templateURL: templateURL,
                breaks: breaks
            )
        }.value
    }

    @MainActor
    static func exportToDocx(
        markdown: String,
        documentURL: URL?,
        suggestedName: String,
        window: NSWindow?,
        settings: AppSettings = .shared,
        templateManager: DocxTemplateManager = .shared,
        workspaceRootURL: URL? = nil,
        canProceedBeforeWrite: (@MainActor () -> Bool)? = nil
    ) async {
        templateManager.refreshTemplates()

        let selectionState = DocxExportAccessoryState(
            selectedTemplateID: settings.selectedDocxTemplateID,
            templateManager: templateManager
        )

        let panel = NSSavePanel()
        if let docxType = UTType(filenameExtension: "docx") {
            panel.allowedContentTypes = [docxType]
        }
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = "Export as Word (.docx)"
        panel.prompt = "Export"

        let trimmed = suggestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = trimmed.isEmpty ? "Untitled" : trimmed
        panel.nameFieldStringValue = baseName.lowercased().hasSuffix(".docx")
            ? baseName
            : "\(baseName).docx"

        let accessoryView = NSHostingView(rootView: DocxExportAccessoryView(state: selectionState))
        accessoryView.frame = NSRect(x: 0, y: 0, width: 440, height: 84)
        panel.accessoryView = accessoryView

        let response: NSApplication.ModalResponse
        if let window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }

        guard response == .OK, let targetURL = panel.url else { return }

        if let canProceedBeforeWrite, !canProceedBeforeWrite() {
            return
        }

        settings.selectedDocxTemplateID = selectionState.selectedTemplateID
        let selectedTemplateURL = templateManager.template(withID: selectionState.selectedTemplateID)?.fileURL
        let authorizedFolders = settings.effectiveAuthorizedFolders(including: workspaceRootURL)
        let breaks = settings.singleNewlineBreaks

        do {
            let docxData = try await buildDocxDataOffMainThread(
                markdown,
                documentURL: documentURL,
                authorizedFolders: authorizedFolders,
                templateURL: selectedTemplateURL,
                breaks: breaks
            )
            if let canProceedBeforeWrite, !canProceedBeforeWrite() {
                return
            }
            try await Task.detached(priority: .userInitiated) {
                try docxData.write(to: targetURL, options: .atomic)
            }.value
        } catch {
            await presentExportFailureAlert(on: window, targetURL: targetURL, error: error)
        }
    }

    @MainActor
    static func presentExportFailureAlert(on window: NSWindow?, targetURL: URL, error: Error) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Word Export Failed"
        alert.informativeText = "Could not export \"\(targetURL.lastPathComponent)\": \(error.localizedDescription)"
        alert.addButton(withTitle: "OK")
        if let window {
            await alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

@MainActor
private final class DocxExportAccessoryState: ObservableObject {
    @Published var selectedTemplateID: String
    @Published var errorMessage: String?
    let templateManager: DocxTemplateManager

    init(selectedTemplateID: String, templateManager: DocxTemplateManager) {
        self.templateManager = templateManager
        if !selectedTemplateID.isEmpty && templateManager.template(withID: selectedTemplateID) != nil {
            self.selectedTemplateID = selectedTemplateID
        } else {
            self.selectedTemplateID = ""
        }
    }

    var selectedTemplate: DocxTemplateDescriptor? {
        templateManager.template(withID: selectedTemplateID)
    }

    func uploadTemplate() {
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.allowedContentTypes = DocxTemplateManager.supportedContentTypes
        openPanel.prompt = "Upload"
        openPanel.message = "Select a Word Master Template (.docx or .dotx)."

        guard openPanel.runModal() == .OK, let url = openPanel.url else { return }

        do {
            let imported = try templateManager.importTemplate(from: url)
            selectedTemplateID = imported.id
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct DocxExportAccessoryView: View {
    @ObservedObject var state: DocxExportAccessoryState
    @ObservedObject private var templateManager: DocxTemplateManager

    init(state: DocxExportAccessoryState) {
        self.state = state
        self.templateManager = state.templateManager
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Master Template:")
                    .font(.callout)
                Picker("", selection: $state.selectedTemplateID) {
                    Text("Built-in Default").tag("")
                    if !templateManager.availableTemplates.isEmpty {
                        Divider()
                        ForEach(templateManager.availableTemplates) { template in
                            Text(template.displayName).tag(template.id)
                        }
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)

                Button("Upload Template…") {
                    state.uploadTemplate()
                }
                .controlSize(.small)
            }

            if let errorMessage = state.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if let template = state.selectedTemplate {
                let badges = template.summary.preservedBadges
                let summaryText = badges.isEmpty
                    ? "Ready to apply template"
                    : "Preserves: " + badges.joined(separator: " · ")
                Text(summaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text("Exports clean A4 Word formatting, or upload a .docx/.dotx Master Template.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 440)
    }
}
