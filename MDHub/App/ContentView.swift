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

private enum PendingExportAction: Identifiable {
    case pdf
    case docx

    var id: String {
        switch self {
        case .pdf:
            return "pdf"
        case .docx:
            return "docx"
        }
    }
}

struct ContentView: View {
    @ObservedObject var session: WorkspaceSession
    weak var windowController: WorkspaceWindowController?

    @ObservedObject private var settings: AppSettings
    @ObservedObject private var themeManager = ThemeManager.shared
    @StateObject private var previewController = PreviewController()

    @State private var viewMode: ViewMode = .split
    @State private var showingInfoPopover = false
    @State private var lastVisibleEditorLine: (Int, Double) = (1, 0.0)
    @State private var dismissedAuthBanner = false
    @State private var editorBridge = EditorActionBridge()
    @State private var importedWorkbook: XlsxWorkbook?
    @State private var importedDocx: DocxDocument?
    @State private var showingReloadConfirmation = false
    @State private var reloadErrorMessage: String?
    @State private var workspaceErrorMessage: String?
    @State private var encryptionSheetRequest: EncryptionSheetRequest?
    @State private var pendingExportAction: PendingExportAction?

    init(session: WorkspaceSession, windowController: WorkspaceWindowController? = nil) {
        self.session = session
        self.windowController = windowController
        self._settings = ObservedObject(wrappedValue: session.settings)
    }

    private var isEditingEncrypted: Bool {
        if case .editingEncrypted = session.documentState {
            return true
        }
        return false
    }

    private var isEditingActiveDocument: Bool {
        session.documentState == .editingPlaintext || isEditingEncrypted
    }

    private var canExport: Bool {
        EncryptedExportGuard.canExport(state: session.documentState)
    }

    private var canReload: Bool {
        session.activeFileURL != nil && isEditingActiveDocument
    }

    private var effectiveAuthorizedFolders: [URL] {
        settings.effectiveAuthorizedFolders(including: session.rootFolderURL)
    }

    private var hasUnresolvedLocalImages: Bool {
        guard isEditingActiveDocument else { return false }
        return InlineImageController.hasUnresolvedLocalImages(
            in: session.text,
            documentDirectory: session.activeFileURL?.deletingLastPathComponent(),
            authorizedFolders: effectiveAuthorizedFolders
        )
    }

    private var tocHeadings: [TOCHeading] {
        guard isEditingActiveDocument else { return [] }
        return TOCHeadingExtractor.extractHeadings(from: session.text)
    }

    private var activeHeadingID: String? {
        TOCHeadingExtractor.activeHeadingID(in: tocHeadings, visibleLine: lastVisibleEditorLine.0)
    }

    private var editorTextBinding: Binding<String> {
        Binding(
            get: { session.text },
            set: { newValue in
                if session.text != newValue {
                    session.updateEditorText(newValue)
                }
            }
        )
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
                        session.userDidInteract()
                        settings.addFolder(initialDirectory: session.activeFileURL?.deletingLastPathComponent())
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("Dismiss") {
                        session.userDidInteract()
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
                if session.isSidebarVisible {
                    WorkspaceSidebarView(
                        session: session,
                        headings: tocHeadings,
                        activeHeadingID: activeHeadingID,
                        onSelectHeading: jumpToHeading,
                        onOpenFolder: {
                            presentOpenFolderPanel()
                        },
                        onOpenContainingFolder: {
                            openContainingFolder()
                        },
                        onSelectFile: { fileURL in
                            handleSidebarFileSelection(fileURL)
                        },
                        onRequestEncryptionSheet: { request in
                            encryptionSheetRequest = request
                        },
                        onResolveUnsavedUntitled: resolveUnsavedUntitled
                    )
                    .frame(minWidth: 200, idealWidth: 250, maxWidth: 360, maxHeight: .infinity)
                }

                ZStack {
                    // Keep editor and preview mounted underneath to preserve WKWebView shell and sanitization hooks.
                    HSplitView {
                        MarkdownEditorView(
                            text: isEditingActiveDocument ? editorTextBinding : .constant(""),
                            documentURL: isEditingActiveDocument ? session.activeFileURL : nil,
                            workspaceRootURL: session.rootFolderURL,
                            isCollapsed: !isEditingActiveDocument || viewMode == .previewOnly,
                            settings: settings,
                            actionBridge: editorBridge
                        ) { line, progress in
                            lastVisibleEditorLine = (line, progress)
                            if isEditingActiveDocument {
                                session.userDidInteract()
                                if viewMode != .editorOnly {
                                    previewController.syncScroll(line: line, progress: progress)
                                }
                            }
                        }
                        .frame(
                            minWidth: viewMode == .previewOnly ? 0 : 260,
                            idealWidth: viewMode == .previewOnly ? 0 : nil,
                            maxWidth: viewMode == .previewOnly ? 0 : .infinity,
                            maxHeight: .infinity
                        )
                        .opacity(viewMode == .previewOnly ? 0 : 1)
                        .allowsHitTesting(isEditingActiveDocument && viewMode != .previewOnly)
                        .accessibilityHidden(!isEditingActiveDocument || viewMode == .previewOnly)

                        MarkdownPreviewView(
                            markdown: isEditingActiveDocument ? session.text : "",
                            documentURL: isEditingActiveDocument ? session.activeFileURL : nil,
                            workspaceRootURL: session.rootFolderURL,
                            isPaused: !isEditingActiveDocument || viewMode == .editorOnly,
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
                        .allowsHitTesting(isEditingActiveDocument && viewMode != .editorOnly)
                        .accessibilityHidden(!isEditingActiveDocument || viewMode == .editorOnly)
                    }
                    .opacity(isEditingActiveDocument ? 1 : 0)
                    .allowsHitTesting(isEditingActiveDocument)
                    .accessibilityHidden(!isEditingActiveDocument)

                    switch session.documentState {
                    case .emptyWorkspace:
                        WorkspaceEmptyStateView(
                            folderName: session.rootFolderURL?.lastPathComponent,
                            onNewNote: {
                                session.startNewUntitledPlainNote()
                            },
                            onNewEncryptedNote: {
                                session.userDidInteract()
                                encryptionSheetRequest = .newEncryptedNote(directoryURL: session.rootFolderURL)
                            }
                        )
                    case .lockedEncrypted(let lockedURL):
                        EncryptedNoteLockView(session: session, fileURL: lockedURL)
                    case .editingPlaintext, .editingEncrypted:
                        EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .onAppear {
            wireWindowControllerAndSanitizer()
        }
        .onChange(of: session.activeFileURL) { _, _ in
            dismissedAuthBanner = false
        }
        .onChange(of: session.documentState) { _, newState in
            if newState != .editingPlaintext, encryptionSheetRequest == .encryptCurrentNote {
                encryptionSheetRequest = nil
            }
            switch newState {
            case .lockedEncrypted:
                showingInfoPopover = false
                pendingExportAction = nil
                showingReloadConfirmation = false
                let targetWindow = windowController?.window ?? previewController.webView?.window ?? NSApp.keyWindow
                if let window = targetWindow, let savePanel = window.attachedSheet as? NSSavePanel {
                    window.endSheet(savePanel, returnCode: .cancel)
                }
            case .emptyWorkspace:
                showingInfoPopover = false
                pendingExportAction = nil
                showingReloadConfirmation = false
            case .editingPlaintext, .editingEncrypted:
                break
            }
        }
        .background(WindowTabbingAccessor(preference: settings.windowTabbingPreference))
        .confirmationDialog(
            "Reload from Disk?",
            isPresented: $showingReloadConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reload", role: .destructive) {
                performReload()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You have unsaved changes in this document. Reloading will discard them and load the file from disk.")
        }
        .confirmationDialog(
            "Export Unencrypted File?",
            isPresented: Binding(
                get: { pendingExportAction != nil },
                set: { if !$0 { pendingExportAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Export Unencrypted Copy", role: .destructive) {
                guard let action = pendingExportAction else { return }
                pendingExportAction = nil
                switch action {
                case .pdf:
                    performPDFExport()
                case .docx:
                    performDocxExport()
                }
            }
            Button("Cancel", role: .cancel) {
                pendingExportAction = nil
            }
        } message: {
            Text("The exported PDF or Word file will not be encrypted and will be stored as plaintext on disk. Do you want to continue?")
        }
        .alert("Unable to Reload File", isPresented: Binding(
            get: { reloadErrorMessage != nil },
            set: { if !$0 { reloadErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(reloadErrorMessage ?? "")
        }
        .alert("Workspace Error", isPresented: Binding(
            get: { workspaceErrorMessage != nil },
            set: { if !$0 { workspaceErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(workspaceErrorMessage ?? "")
        }
        .alert("File Removed Externally", isPresented: Binding(
            get: { session.externalDeletionAlertFileName != nil },
            set: { if !$0 { session.externalDeletionAlertFileName = nil } }
        )) {
            Button("Save As…") {
                _ = windowController?.performSaveAs()
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text("“\(session.externalDeletionAlertFileName ?? "This file")” was removed or moved outside MDHub. Your unsaved changes are still in memory; use Save As… to keep them.")
        }
        .sheet(item: $encryptionSheetRequest) { request in
            EncryptionModalSheetView(
                session: session,
                request: request,
                resolveUnsavedUntitled: resolveUnsavedUntitled,
                onDismiss: {
                    encryptionSheetRequest = nil
                }
            )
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
            session.userDidInteract()
            if oldMode == .editorOnly, newMode != .editorOnly, isEditingActiveDocument {
                previewController.deferScrollSync(
                    line: lastVisibleEditorLine.0,
                    progress: lastVisibleEditorLine.1
                )
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    toggleSidebar()
                } label: {
                    Label("Toggle Sidebar", systemImage: "sidebar.left")
                }
                .help("Show or hide workspace sidebar (⌃⌘S)")

                Menu {
                    Button("Open Folder…") {
                        presentOpenFolderPanel()
                    }

                    Menu("Recent Folders") {
                        if settings.recentWorkspaceFolders.isEmpty {
                            Button("No Recent Folders") {}
                                .disabled(true)
                        } else {
                            ForEach(settings.recentWorkspaceFolders, id: \.path) { folderURL in
                                Button(folderURL.lastPathComponent) {
                                    openRecentFolder(folderURL)
                                }
                            }
                            Divider()
                            Button("Clear Menu") {
                                session.userDidInteract()
                                settings.clearRecentWorkspaceFolders()
                            }
                        }
                    }

                    if session.activeFileURL != nil {
                        Divider()
                        Button("Open Containing Folder") {
                            openContainingFolder()
                        }
                    }

                    if session.rootFolderURL != nil {
                        Divider()
                        Button("Close Folder") {
                            session.closeFolder()
                        }
                    }
                } label: {
                    Label(
                        "Open Folder",
                        systemImage: session.rootFolderURL == nil ? "folder.badge.plus" : "folder.fill"
                    )
                }
                .help("Open or manage workspace folder (⌥⌘O)")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                encryptionToolbarControl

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
                .disabled(!isEditingActiveDocument)

                Button {
                    session.userDidInteract()
                    showingInfoPopover.toggle()
                } label: {
                    Label("Document Info", systemImage: "info.circle")
                }
                .help("Show word, character, and line counts")
                .disabled(!isEditingActiveDocument)
                .popover(isPresented: $showingInfoPopover, arrowEdge: .bottom) {
                    DocumentInfoPopoverView(text: session.text, fileURL: session.activeFileURL)
                }

                Button {
                    triggerReload()
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .help("Reload file from disk (⌘R)")
                .disabled(!canReload)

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
                .disabled(!isEditingActiveDocument)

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
                .disabled(!canExport)
            }
        }
    }

    @ViewBuilder
    private var encryptionToolbarControl: some View {
        switch session.documentState {
        case .editingPlaintext:
            Button {
                session.userDidInteract()
                encryptionSheetRequest = .encryptCurrentNote
            } label: {
                Label("Encrypt", systemImage: "lock")
            }
            .help(session.activeFileURL == nil ? "Save this note first to encrypt it" : "Encrypt note as .mdenc")
            .disabled(session.activeFileURL == nil || session.isPerformingCryptoWork)

        case .editingEncrypted(let url):
            Menu {
                Button("Lock Now") {
                    lockActiveNote()
                }
                Divider()
                Button("Change Password…") {
                    session.userDidInteract()
                    encryptionSheetRequest = .changePassword(url: url)
                }
                Button("Remove Encryption…") {
                    session.userDidInteract()
                    encryptionSheetRequest = .removeEncryption(url: url)
                }
            } label: {
                Label("Lock", systemImage: "lock.open.fill")
                    .foregroundStyle(.orange)
            }
            .help("Lock or manage encrypted note (⌃⌘L)")
            .disabled(session.isPerformingCryptoWork)

        case .emptyWorkspace, .lockedEncrypted:
            Button {} label: {
                Label("Encrypt", systemImage: "lock")
            }
            .disabled(true)
            .help("Open or unlock a note to manage encryption")
        }
    }

    private func wireWindowControllerAndSanitizer() {
        let bridge = editorBridge
        let preview = previewController
        let sanitize: () -> Void = { [weak bridge, weak preview] in
            bridge?.resetConfidentialState?()
            preview?.clearConfidentialContentImmediately()
        }

        if let windowController {
            windowController.setEditorSanitizer(sanitize)
            windowController.onRequestToggleSidebar = { toggleSidebar() }
            windowController.onRequestReload = { triggerReload() }
            windowController.onRequestEncryptionSheet = { request in
                encryptionSheetRequest = request
            }
            windowController.onRequestImportDocx = { triggerDocxImport() }
            windowController.onRequestImportExcel = { triggerExcelImport() }
            windowController.onRequestExportPDF = { triggerPDFExport() }
            windowController.onRequestExportDocx = { triggerDocxExport() }
            windowController.onRequestFind = { action in triggerFind(action) }
            windowController.onRequestSelectWorkspaceFile = { fileURL in
                handleSidebarFileSelection(fileURL)
            }
            if let pending = windowController.consumePendingEncryptionSheet() {
                encryptionSheetRequest = pending
            }
            if let pendingFile = windowController.consumePendingWorkspaceFileSelection() {
                handleSidebarFileSelection(pendingFile)
            }
        } else {
            session.onSanitizeEditorAndPreview = sanitize
        }
    }

    private func toggleSidebar() {
        session.userDidInteract()
        withAnimation(.easeInOut(duration: 0.18)) {
            session.isSidebarVisible.toggle()
        }
    }

    private func presentOpenFolderPanel() {
        if let windowController {
            windowController.presentOpenFolderPanel()
        } else {
            WorkspaceWindowManager.shared.ensureInitialWindowIfNeeded().presentOpenFolderPanel()
        }
    }

    private func openRecentFolder(_ folderURL: URL) {
        session.userDidInteract()
        if let windowController {
            _ = WorkspaceWindowManager.shared.openFolder(folderURL, in: windowController)
        } else {
            session.openFolder(folderURL)
        }
    }

    private func openContainingFolder() {
        if let windowController {
            windowController.openContainingFolder()
        } else if let activeURL = session.activeFileURL {
            session.openFolder(activeURL.deletingLastPathComponent())
        }
    }

    private func handleSidebarFileSelection(_ fileURL: URL) {
        session.userDidInteract()
        let targetWindow = windowController?.window ?? previewController.webView?.window ?? NSApp.keyWindow
        let kind = UTType.workspaceFileKind(for: fileURL)

        switch kind {
        case .markdownOrText, .encryptedNote:
            Task { @MainActor in
                do {
                    _ = try await session.selectFileInWorkspace(
                        fileURL,
                        resolveUnsavedUntitled: resolveUnsavedUntitled
                    )
                } catch {
                    workspaceErrorMessage = error.localizedDescription
                }
            }

        case .importableDocx:
            Task { @MainActor in
                if let docx = await DocxImporter.parseDocument(at: fileURL, window: targetWindow) {
                    importedDocx = docx
                }
            }

        case .importableXlsx:
            Task { @MainActor in
                if let workbook = await ExcelImporter.parseWorkbook(at: fileURL, window: targetWindow) {
                    importedWorkbook = workbook
                }
            }

        case .other:
            break
        }
    }

    private func resolveUnsavedUntitled() async -> UnsavedDecision {
        if let windowController {
            return await windowController.resolveUnsavedUntitled()
        }
        return .cancel
    }

    private func lockActiveNote() {
        session.userDidInteract()
        do {
            try session.lockActiveNote()
        } catch {
            workspaceErrorMessage = error.localizedDescription
        }
    }

    private func jumpToHeading(_ heading: TOCHeading) {
        guard isEditingActiveDocument else { return }
        session.userDidInteract()
        lastVisibleEditorLine = (heading.line, 0.0)
        if viewMode != .previewOnly {
            editorBridge.scrollToLine?(heading.line)
        }
        if viewMode != .editorOnly {
            previewController.syncScroll(line: heading.line, progress: 0.0)
        }
    }

    private func triggerReload() {
        guard canReload else { return }
        session.userDidInteract()
        if session.isDirty {
            showingReloadConfirmation = true
            return
        }
        performReload()
    }

    private func performReload() {
        do {
            try session.reloadActiveDocumentFromDisk()
            DispatchQueue.main.async {
                if viewMode != .editorOnly, isEditingActiveDocument {
                    previewController.scheduleRender(markdown: session.text, settings: settings)
                }
            }
        } catch {
            reloadErrorMessage = error.localizedDescription
        }
    }

    private func triggerFind(_ action: NSTextFinder.Action) {
        guard isEditingActiveDocument else { return }
        session.userDidInteract()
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
        guard EncryptedExportGuard.canExport(state: session.documentState) else { return }
        session.userDidInteract()
        if EncryptedExportGuard.requiresPlaintextWarning(state: session.documentState) {
            pendingExportAction = .pdf
            return
        }
        performPDFExport()
    }

    private func performPDFExport() {
        guard EncryptedExportGuard.canExport(state: session.documentState) else { return }
        let expectedURL = session.activeFileURL
        if viewMode == .editorOnly {
            previewController.scheduleRender(markdown: session.text, settings: settings)
        }
        let suggestedName = expectedURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        Task { @MainActor in
            await PDFExporter.exportToPDF(
                controller: previewController,
                suggestedName: suggestedName,
                canProceedBeforeWrite: {
                    EncryptedExportGuard.canExport(state: session.documentState)
                        && session.activeFileURL == expectedURL
                }
            )
        }
    }

    private func triggerDocxExport() {
        guard EncryptedExportGuard.canExport(state: session.documentState) else { return }
        session.userDidInteract()
        if EncryptedExportGuard.requiresPlaintextWarning(state: session.documentState) {
            pendingExportAction = .docx
            return
        }
        performDocxExport()
    }

    private func performDocxExport() {
        guard EncryptedExportGuard.canExport(state: session.documentState) else { return }
        let expectedURL = session.activeFileURL
        let rootURL = session.rootFolderURL
        let suggestedName = expectedURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        let targetWindow = windowController?.window ?? previewController.webView?.window ?? NSApp.keyWindow
        let markdownText = session.text
        Task { @MainActor in
            await DocxExporter.exportToDocx(
                markdown: markdownText,
                documentURL: expectedURL,
                suggestedName: suggestedName,
                window: targetWindow,
                settings: settings,
                workspaceRootURL: rootURL,
                canProceedBeforeWrite: {
                    EncryptedExportGuard.canExport(state: session.documentState)
                        && session.activeFileURL == expectedURL
                }
            )
        }
    }

    private func triggerExcelImport() {
        guard isEditingActiveDocument else { return }
        session.userDidInteract()
        let targetWindow = windowController?.window ?? previewController.webView?.window ?? NSApp.keyWindow
        Task { @MainActor in
            if let workbook = await ExcelImporter.pickAndParseWorkbook(window: targetWindow) {
                importedWorkbook = workbook
            }
        }
    }

    private func triggerDocxImport() {
        guard isEditingActiveDocument else { return }
        session.userDidInteract()
        let targetWindow = windowController?.window ?? previewController.webView?.window ?? NSApp.keyWindow
        Task { @MainActor in
            if let docx = await DocxImporter.pickAndParseDocument(window: targetWindow) {
                importedDocx = docx
            }
        }
    }

    private var defaultImportDirectory: URL? {
        session.activeFileURL?.deletingLastPathComponent() ?? session.rootFolderURL
    }

    private func handleDocxImportCompletion(
        docx: DocxDocument,
        options: DocxConversionOptions,
        destination: DocxImportDestination
    ) {
        let targetWindow = windowController?.window ?? previewController.webView?.window ?? NSApp.keyWindow
        let currentURL = session.activeFileURL
        let rootURL = session.rootFolderURL
        let initialDir = defaultImportDirectory
        importedDocx = nil

        switch destination {
        case .replaceCurrent:
            guard isEditingActiveDocument else {
                workspaceErrorMessage = "Open or unlock a note before replacing its content."
                return
            }
            Task { @MainActor in
                guard let markdown = await DocxImporter.prepareMarkdownForInlineInsertion(
                    document: docx,
                    options: options,
                    currentDocumentURL: currentURL,
                    window: targetWindow,
                    settings: settings,
                    workspaceRootURL: rootURL
                ) else { return }
                session.updateEditorText(markdown)
            }

        case .appendToCurrent:
            guard isEditingActiveDocument else {
                workspaceErrorMessage = "Open or unlock a note before appending content."
                return
            }
            Task { @MainActor in
                guard let markdown = await DocxImporter.prepareMarkdownForInlineInsertion(
                    document: docx,
                    options: options,
                    currentDocumentURL: currentURL,
                    window: targetWindow,
                    settings: settings,
                    workspaceRootURL: rootURL
                ) else { return }
                let trimmedExisting = session.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedExisting.isEmpty {
                    session.updateEditorText(markdown)
                } else {
                    let separator = session.text.hasSuffix("\n\n") ? "" : (session.text.hasSuffix("\n") ? "\n" : "\n\n")
                    session.updateEditorText(session.text + separator + markdown)
                }
            }

        case .saveAsNewAndOpen:
            Task { @MainActor in
                _ = await DocxImporter.saveMarkdownAndOpen(
                    document: docx,
                    options: options,
                    window: targetWindow,
                    settings: settings,
                    initialDirectory: initialDir,
                    openFileHandler: { savedURL in
                        openImportedFile(savedURL)
                    }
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
            guard isEditingActiveDocument else {
                importedWorkbook = nil
                workspaceErrorMessage = "Open or unlock a note before replacing its content."
                return
            }
            session.updateEditorText(markdown)
            importedWorkbook = nil

        case .appendToCurrent:
            guard isEditingActiveDocument else {
                importedWorkbook = nil
                workspaceErrorMessage = "Open or unlock a note before appending content."
                return
            }
            let trimmedExisting = session.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedExisting.isEmpty {
                session.updateEditorText(markdown)
            } else {
                let separator = session.text.hasSuffix("\n\n") ? "" : (session.text.hasSuffix("\n") ? "\n" : "\n\n")
                session.updateEditorText(session.text + separator + markdown)
            }
            importedWorkbook = nil

        case .saveAsNewAndOpen:
            let targetWindow = windowController?.window ?? previewController.webView?.window ?? NSApp.keyWindow
            let initialDir = defaultImportDirectory
            importedWorkbook = nil
            Task { @MainActor in
                _ = await ExcelImporter.saveMarkdownAndOpen(
                    markdown,
                    suggestedName: workbookFileName,
                    window: targetWindow,
                    initialDirectory: initialDir,
                    openFileHandler: { savedURL in
                        openImportedFile(savedURL)
                    }
                )
            }
        }
    }

    private func openImportedFile(_ savedURL: URL) {
        if let rootURL = session.rootFolderURL,
           WorkspaceWindowManager.isURL(savedURL, equalOrInside: rootURL) {
            session.folderTree.refresh()
            session.folderTree.expandToReveal(fileURL: savedURL)
            Task { @MainActor in
                do {
                    _ = try await session.selectFileInWorkspace(
                        savedURL,
                        resolveUnsavedUntitled: resolveUnsavedUntitled
                    )
                } catch {
                    workspaceErrorMessage = error.localizedDescription
                }
            }
        } else {
            _ = WorkspaceWindowManager.shared.openFile(savedURL)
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
