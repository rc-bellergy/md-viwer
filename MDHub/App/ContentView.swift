import SwiftUI
import UniformTypeIdentifiers

enum ViewMode: String, CaseIterable, Identifiable {
    case split
    case editorOnly
    case previewOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .split:
            return "Split View"
        case .editorOnly:
            return "Editor Only"
        case .previewOnly:
            return "Preview Only"
        }
    }
}

struct DocumentStats: Equatable {
    let words: Int
    let characters: Int
    let lines: Int

    static func compute(from text: String) -> DocumentStats {
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        let characters = text.count
        let lines = text.isEmpty ? 1 : text.split(separator: "\n", omittingEmptySubsequences: false).count
        return DocumentStats(words: words, characters: characters, lines: lines)
    }
}

struct ContentView: View {
    @Binding var document: MarkdownDocument
    let fileURL: URL?

    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @StateObject private var previewController = PreviewController()

    @State private var viewMode: ViewMode = .split
    @State private var isSidebarVisible = false
    @State private var showingInfoPopover = false
    @State private var lastVisibleEditorLine: (Int, Double) = (1, 0.0)
    @State private var dismissedAuthBanner = false
    @State private var editorBridge = EditorActionBridge()
    @State private var importedWorkbook: XlsxWorkbook?
    @State private var importedDocx: DocxDocument?
    @State private var showingReloadConfirmation = false
    @State private var reloadErrorMessage: String?

    private var hasUnresolvedLocalImages: Bool {
        InlineImageController.hasUnresolvedLocalImages(
            in: document.text,
            documentDirectory: fileURL?.deletingLastPathComponent(),
            authorizedFolders: settings.authorizedFolders
        )
    }

    private var tocHeadings: [TOCHeading] {
        TOCHeadingExtractor.extractHeadings(from: document.text)
    }

    private var activeHeadingID: String? {
        TOCHeadingExtractor.activeHeadingID(in: tocHeadings, visibleLine: lastVisibleEditorLine.0)
    }

    var body: some View {
        VStack(spacing: 0) {
            if hasUnresolvedLocalImages && !dismissedAuthBanner {
                HStack(spacing: 10) {
                    Image(systemName: "folder.badge.questionmark")
                        .foregroundStyle(.secondary)
                    Text("Local images could not be loaded. Authorize their folder so macOS Sandbox allows access.")
                        .font(.callout)
                        .lineLimit(2)
                    Spacer()
                    Button("Authorize Folder…") {
                        settings.addFolder(initialDirectory: fileURL?.deletingLastPathComponent())
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("Dismiss") {
                        dismissedAuthBanner = true
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
                Divider()
            }

            HSplitView {
            if isSidebarVisible {
                SidebarTOCView(
                    headings: tocHeadings,
                    activeHeadingID: activeHeadingID,
                    onSelectHeading: jumpToHeading
                )
                .frame(minWidth: 180, idealWidth: 230, maxWidth: 340, maxHeight: .infinity)
            }

            MarkdownEditorView(
                text: $document.text,
                documentURL: fileURL,
                isCollapsed: viewMode == .previewOnly,
                settings: settings,
                actionBridge: editorBridge
            ) { line, progress in
                lastVisibleEditorLine = (line, progress)
                if viewMode != .editorOnly {
                    previewController.syncScroll(line: line, progress: progress)
                }
            }
            .frame(
                minWidth: viewMode == .previewOnly ? 0 : 260,
                idealWidth: viewMode == .previewOnly ? 0 : nil,
                maxWidth: viewMode == .previewOnly ? 0 : .infinity,
                maxHeight: .infinity
            )
            .opacity(viewMode == .previewOnly ? 0 : 1)
            .allowsHitTesting(viewMode != .previewOnly)
            .accessibilityHidden(viewMode == .previewOnly)

            MarkdownPreviewView(
                markdown: document.text,
                documentURL: fileURL,
                isPaused: viewMode == .editorOnly,
                settings: settings,
                controller: previewController
            )
            .frame(
                minWidth: viewMode == .editorOnly ? 0 : 260,
                idealWidth: viewMode == .editorOnly ? 0 : nil,
                maxWidth: viewMode == .editorOnly ? 0 : .infinity,
                maxHeight: .infinity
            )
            .opacity(viewMode == .editorOnly ? 0 : 1)
            .allowsHitTesting(viewMode != .editorOnly)
            .accessibilityHidden(viewMode == .editorOnly)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .onChange(of: fileURL) { _, _ in
            dismissedAuthBanner = false
        }
        .background(WindowTabbingAccessor(preference: settings.windowTabbingPreference))
        .focusedValue(\.exportPDFAction, triggerPDFExport)
        .focusedValue(\.exportDocxAction, triggerDocxExport)
        .focusedValue(\.importExcelAction, triggerExcelImport)
        .focusedValue(\.importDocxAction, triggerDocxImport)
        .focusedValue(\.findAction, triggerFind)
        .focusedValue(\.reloadDocumentAction, fileURL == nil ? nil : triggerReload)
        .focusedValue(\.toggleSidebarAction, toggleSidebar)
        .confirmationDialog(
            "Reload from Disk?",
            isPresented: $showingReloadConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reload", role: .destructive) {
                if let fileURL {
                    performReload(fileURL: fileURL)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You have unsaved changes in this document. Reloading will discard them and load the file from disk.")
        }
        .alert("Unable to Reload File", isPresented: Binding(
            get: { reloadErrorMessage != nil },
            set: { if !$0 { reloadErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(reloadErrorMessage ?? "")
        }
        .sheet(item: $importedWorkbook) { workbook in
            ExcelImportSheet(
                workbook: workbook,
                onCancel: {
                    importedWorkbook = nil
                },
                onComplete: { markdown, destination in
                    handleExcelImportCompletion(
                        markdown: markdown,
                        destination: destination,
                        workbookFileName: workbook.fileName
                    )
                }
            )
        }
        .sheet(item: $importedDocx) { docx in
            DocxImportSheet(
                document: docx,
                onCancel: {
                    importedDocx = nil
                },
                onComplete: { options, destination in
                    handleDocxImportCompletion(
                        docx: docx,
                        options: options,
                        destination: destination
                    )
                }
            )
        }
        .onChange(of: viewMode) { oldMode, newMode in
            if oldMode == .editorOnly, newMode != .editorOnly {
                previewController.deferScrollSync(
                    line: lastVisibleEditorLine.0,
                    progress: lastVisibleEditorLine.1
                )
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    toggleSidebar()
                } label: {
                    Label("Toggle Sidebar", systemImage: "sidebar.left")
                }
                .help("Show or hide Table of Contents sidebar (⌃⌘S)")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Picker("View Mode", selection: $viewMode) {
                        ForEach(ViewMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("View Mode", systemImage: "eye")
                }
                .help("Switch between Split View, Editor Only, and Preview Only")

                Menu {
                    Picker("Preview Theme", selection: $settings.selectedThemeID) {
                        ForEach(themeManager.availableThemes) { theme in
                            Text(theme.displayName).tag(theme.id)
                        }
                    }
                    Divider()
                    Toggle("Table of Contents", isOn: $settings.enableTOC)
                    Toggle("Enable LaTeX", isOn: $settings.enableLaTeX)
                } label: {
                    Label("Render Settings", systemImage: "textformat")
                }
                .help("Configure Preview Theme, Table of Contents, and LaTeX")

                Button {
                    triggerFind(.showFindInterface)
                } label: {
                    Label("Find", systemImage: "magnifyingglass")
                }
                .help("Find in document (⌘F)")

                Button {
                    showingInfoPopover.toggle()
                } label: {
                    Label("Document Info", systemImage: "info.circle")
                }
                .help("Show word, character, and line counts")
                .popover(isPresented: $showingInfoPopover, arrowEdge: .bottom) {
                    DocumentInfoPopoverView(text: document.text, fileURL: fileURL)
                }

                Button {
                    triggerReload()
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .help("Reload file from disk (⌘R)")
                .disabled(fileURL == nil)

                Menu {
                    Button("Import Word (.docx)…") {
                        triggerDocxImport()
                    }
                    Button("Import Excel (.xlsx)…") {
                        triggerExcelImport()
                    }
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .help("Import Word (.docx) or Excel (.xlsx) as Markdown")

                Menu {
                    Button("Export as PDF…") {
                        triggerPDFExport()
                    }
                    Button("Export as Word (.docx)…") {
                        triggerDocxExport()
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Export rendered Markdown")
            }
        }
    }

    private func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.18)) {
            isSidebarVisible.toggle()
        }
    }

    private func jumpToHeading(_ heading: TOCHeading) {
        lastVisibleEditorLine = (heading.line, 0.0)
        if viewMode != .previewOnly {
            editorBridge.scrollToLine?(heading.line)
        }
        if viewMode != .editorOnly {
            previewController.syncScroll(line: heading.line, progress: 0.0)
        }
    }

    private func triggerReload() {
        guard let fileURL else { return }
        if let nsDocument = NSDocumentController.shared.document(for: fileURL),
           nsDocument.isDocumentEdited {
            showingReloadConfirmation = true
            return
        }
        performReload(fileURL: fileURL)
    }

    private func performReload(fileURL: URL) {
        do {
            if let nsDocument = NSDocumentController.shared.document(for: fileURL) {
                let typeName = nsDocument.fileType ?? UTType.markdownText.identifier
                try nsDocument.revert(toContentsOf: fileURL, ofType: typeName)
            } else {
                document.text = try MarkdownDocument.loadText(from: fileURL)
            }
            DispatchQueue.main.async {
                if viewMode != .editorOnly {
                    previewController.scheduleRender(markdown: document.text, settings: settings)
                }
            }
        } catch {
            reloadErrorMessage = error.localizedDescription
        }
    }

    private func triggerFind(_ action: NSTextFinder.Action) {
        if viewMode == .previewOnly {
            viewMode = .split
            DispatchQueue.main.async {
                editorBridge.performFind?(action)
            }
        } else {
            editorBridge.performFind?(action)
        }
    }

    private func triggerPDFExport() {
        if viewMode == .editorOnly {
            previewController.scheduleRender(markdown: document.text, settings: settings)
        }
        let suggestedName = fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        Task { @MainActor in
            await PDFExporter.exportToPDF(controller: previewController, suggestedName: suggestedName)
        }
    }

    private func triggerDocxExport() {
        let suggestedName = fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        let targetWindow = previewController.webView?.window ?? NSApp.keyWindow
        let markdownText = document.text
        let docURL = fileURL
        Task { @MainActor in
            await DocxExporter.exportToDocx(
                markdown: markdownText,
                documentURL: docURL,
                suggestedName: suggestedName,
                window: targetWindow,
                settings: settings
            )
        }
    }

    private func triggerExcelImport() {
        let targetWindow = previewController.webView?.window ?? NSApp.keyWindow
        Task { @MainActor in
            if let workbook = await ExcelImporter.pickAndParseWorkbook(window: targetWindow) {
                importedWorkbook = workbook
            }
        }
    }

    private func triggerDocxImport() {
        let targetWindow = previewController.webView?.window ?? NSApp.keyWindow
        Task { @MainActor in
            if let docx = await DocxImporter.pickAndParseDocument(window: targetWindow) {
                importedDocx = docx
            }
        }
    }

    private func handleDocxImportCompletion(
        docx: DocxDocument,
        options: DocxConversionOptions,
        destination: DocxImportDestination
    ) {
        let targetWindow = previewController.webView?.window ?? NSApp.keyWindow
        let currentURL = fileURL
        importedDocx = nil

        switch destination {
        case .replaceCurrent:
            Task { @MainActor in
                guard let markdown = await DocxImporter.prepareMarkdownForInlineInsertion(
                    document: docx,
                    options: options,
                    currentDocumentURL: currentURL,
                    window: targetWindow,
                    settings: settings
                ) else { return }
                document.text = markdown
            }

        case .appendToCurrent:
            Task { @MainActor in
                guard let markdown = await DocxImporter.prepareMarkdownForInlineInsertion(
                    document: docx,
                    options: options,
                    currentDocumentURL: currentURL,
                    window: targetWindow,
                    settings: settings
                ) else { return }
                let trimmedExisting = document.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedExisting.isEmpty {
                    document.text = markdown
                } else {
                    let separator = document.text.hasSuffix("\n\n") ? "" : (document.text.hasSuffix("\n") ? "\n" : "\n\n")
                    document.text += separator + markdown
                }
            }

        case .saveAsNewAndOpen:
            Task { @MainActor in
                _ = await DocxImporter.saveMarkdownAndOpen(
                    document: docx,
                    options: options,
                    window: targetWindow,
                    settings: settings
                )
            }
        }
    }

    private func handleExcelImportCompletion(
        markdown: String,
        destination: ExcelImportDestination,
        workbookFileName: String
    ) {
        switch destination {
        case .replaceCurrent:
            document.text = markdown
            importedWorkbook = nil

        case .appendToCurrent:
            let trimmedExisting = document.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedExisting.isEmpty {
                document.text = markdown
            } else {
                let separator = document.text.hasSuffix("\n\n") ? "" : (document.text.hasSuffix("\n") ? "\n" : "\n\n")
                document.text += separator + markdown
            }
            importedWorkbook = nil

        case .saveAsNewAndOpen:
            let targetWindow = previewController.webView?.window ?? NSApp.keyWindow
            importedWorkbook = nil
            Task { @MainActor in
                _ = await ExcelImporter.saveMarkdownAndOpen(
                    markdown,
                    suggestedName: workbookFileName,
                    window: targetWindow
                )
            }
        }
    }
}

private struct DocumentInfoPopoverView: View {
    let text: String
    let fileURL: URL?

    var body: some View {
        let stats = DocumentStats.compute(from: text)
        VStack(alignment: .leading, spacing: 8) {
            Text("Document Info")
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    Text("Words")
                        .foregroundStyle(.secondary)
                    Text("\(stats.words)")
                        .monospacedDigit()
                }
                GridRow {
                    Text("Characters")
                        .foregroundStyle(.secondary)
                    Text("\(stats.characters)")
                        .monospacedDigit()
                }
                GridRow {
                    Text("Lines")
                        .foregroundStyle(.secondary)
                    Text("\(stats.lines)")
                        .monospacedDigit()
                }
            }

            if let fileURL {
                Divider()
                Text(fileURL.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
        .padding(14)
        .frame(minWidth: 200, maxWidth: 300)
    }
}
