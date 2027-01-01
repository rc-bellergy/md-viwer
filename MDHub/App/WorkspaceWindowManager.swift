import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate {
    let session: WorkspaceSession
    private weak var manager: WorkspaceWindowManager?

    private var cancellables: Set<AnyCancellable> = []
    private var bypassClosePrompt = false
    private var isClosePromptActive = false
    private var editorSanitizer: (() -> Void)?
    private var pendingEncryptionSheet: EncryptionSheetRequest?
    private var pendingWorkspaceFileSelection: URL?

    enum CloseSaveDecision {
        case save
        case dontSave
        case cancel
    }

    enum PromptCloseOutcome {
        case savedOrClean
        case pendingDiscard
        case cancelled
    }

    var onRequestToggleSidebar: (() -> Void)?
    var onRequestReload: (() -> Void)?
    var onRequestEncryptionSheet: ((EncryptionSheetRequest) -> Void)?
    var onRequestImportDocx: (() -> Void)?
    var onRequestImportExcel: (() -> Void)?
    var onRequestExportPDF: (() -> Void)?
    var onRequestExportDocx: (() -> Void)?
    var onRequestFind: ((NSTextFinder.Action) -> Void)?
    var onRequestSelectWorkspaceFile: ((URL) -> Void)?
    var closeSaveDecisionHandler: (() async -> CloseSaveDecision)?

    init(session: WorkspaceSession, manager: WorkspaceWindowManager) {
        self.session = session
        self.manager = manager

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1800, height: 1200),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.toolbarStyle = .unified
        window.isRestorable = false
        window.minSize = NSSize(width: 640, height: 420)
        WindowTabbingConfigurator.apply(preference: session.settings.windowTabbingPreference, to: window)

        super.init(window: window)

        // Route session sanitization through the controller so tests overwriting session.onSanitizeEditorAndPreview aren't clobbered by delayed SwiftUI onAppear.
        session.onSanitizeEditorAndPreview = { [weak self] in
            self?.editorSanitizer?()
        }

        let hostingController = NSHostingController(
            rootView: ContentView(session: session, windowController: self)
        )
        hostingController.sizingOptions = [.minSize]
        window.contentViewController = hostingController
        window.setContentSize(Self.initialWindowSize())
        window.center()
        window.delegate = self

        bindObservers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - ContentView Wiring

    func setEditorSanitizer(_ sanitizer: @escaping () -> Void) {
        editorSanitizer = sanitizer
    }

    func consumePendingEncryptionSheet() -> EncryptionSheetRequest? {
        let request = pendingEncryptionSheet
        pendingEncryptionSheet = nil
        return request
    }

    func consumePendingWorkspaceFileSelection() -> URL? {
        let url = pendingWorkspaceFileSelection
        pendingWorkspaceFileSelection = nil
        return url
    }

    func dispatchWorkspaceFileSelection(_ url: URL) {
        if let onRequestSelectWorkspaceFile {
            onRequestSelectWorkspaceFile(url)
        } else {
            pendingWorkspaceFileSelection = url
        }
    }

    // MARK: - Menu & Toolbar Actions

    func presentOpenFilePanel() {
        session.userDidInteract()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.markdownText, .plainText, .encryptedMarkdownNote]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = session.activeFileURL?.deletingLastPathComponent() ?? session.rootFolderURL
        panel.title = "Open Note"
        panel.prompt = "Open"

        if let window, window.isVisible {
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK else { return }
                let urls = panel.urls
                Task { @MainActor [weak self] in
                    self?.manager?.openURLs(urls)
                }
            }
        } else if panel.runModal() == .OK {
            manager?.openURLs(panel.urls)
        }
    }

    func presentOpenFolderPanel() {
        session.userDidInteract()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = session.rootFolderURL ?? session.activeFileURL?.deletingLastPathComponent()
        panel.title = "Open Folder"
        panel.prompt = "Open Folder"

        if let window, window.isVisible {
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let folderURL = panel.url else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let manager = self.manager {
                        _ = manager.openFolder(folderURL, in: self)
                    } else {
                        self.session.openFolder(folderURL)
                    }
                }
            }
        } else if panel.runModal() == .OK, let folderURL = panel.url {
            if let manager {
                _ = manager.openFolder(folderURL, in: self)
            } else {
                session.openFolder(folderURL)
            }
        }
    }

    func openContainingFolder() {
        guard let activeURL = session.activeFileURL else { return }
        session.userDidInteract()
        let folderURL = activeURL.deletingLastPathComponent()
        if let manager {
            _ = manager.openFolder(folderURL, in: self)
        } else {
            session.openFolder(folderURL)
        }
    }

    @discardableResult
    func performSave() -> Bool {
        session.userDidInteract()
        switch session.documentState {
        case .emptyWorkspace, .lockedEncrypted:
            return false

        case .editingPlaintext:
            if session.activeFileURL != nil {
                do {
                    try session.saveActiveDocument()
                    return true
                } catch {
                    presentErrorAlert(title: "Unable to Save File", message: error.localizedDescription)
                    return false
                }
            }

            guard let destinationURL = runPlaintextSavePanel(suggestedName: "Untitled.md") else {
                return false
            }
            do {
                try session.saveActiveDocument(destinationURLIfUntitled: destinationURL)
                refreshFolderTreeIfNeeded(for: destinationURL)
                return true
            } catch {
                presentErrorAlert(title: "Unable to Save File", message: error.localizedDescription)
                return false
            }

        case .editingEncrypted:
            do {
                try session.saveActiveDocument()
                return true
            } catch {
                presentErrorAlert(title: "Unable to Save Encrypted Note", message: error.localizedDescription)
                return false
            }
        }
    }

    @discardableResult
    func performSaveAs() -> Bool {
        session.userDidInteract()
        switch session.documentState {
        case .emptyWorkspace, .lockedEncrypted:
            return false

        case .editingPlaintext:
            let suggestedName = session.activeFileURL?.lastPathComponent ?? "Untitled.md"
            guard let destinationURL = runPlaintextSavePanel(suggestedName: suggestedName) else {
                return false
            }
            do {
                try session.saveActiveDocumentAs(to: destinationURL)
                refreshFolderTreeIfNeeded(for: destinationURL)
                return true
            } catch {
                presentErrorAlert(title: "Unable to Save File", message: error.localizedDescription)
                return false
            }

        case .editingEncrypted(let currentURL):
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.encryptedMarkdownNote]
            panel.allowsOtherFileTypes = false
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            panel.nameFieldStringValue = currentURL.lastPathComponent
            panel.directoryURL = currentURL.deletingLastPathComponent()
            panel.title = "Save Encrypted Note As"
            panel.prompt = "Save"

            guard panel.runModal() == .OK, let destinationURL = panel.url else {
                return false
            }
            do {
                try session.saveActiveDocumentAs(to: destinationURL)
                refreshFolderTreeIfNeeded(for: destinationURL)
                return true
            } catch {
                presentErrorAlert(title: "Unable to Save Encrypted Note", message: error.localizedDescription)
                return false
            }
        }
    }

    func requestNewEncryptedNote() {
        session.userDidInteract()
        dispatchEncryptionSheet(.newEncryptedNote(directoryURL: session.rootFolderURL))
    }

    func requestEncryptCurrentNote() {
        guard session.documentState == .editingPlaintext,
              session.activeFileURL != nil,
              !session.isPerformingCryptoWork else {
            return
        }
        session.userDidInteract()
        dispatchEncryptionSheet(.encryptCurrentNote)
    }

    func requestLockActiveNote() {
        guard case .editingEncrypted = session.documentState else { return }
        session.userDidInteract()
        do {
            try session.lockActiveNote()
        } catch {
            presentErrorAlert(title: "Unable to Lock Note", message: error.localizedDescription)
        }
    }

    func requestChangePassword(for url: URL) {
        guard !session.isPerformingCryptoWork else { return }
        session.userDidInteract()
        dispatchEncryptionSheet(.changePassword(url: url))
    }

    func requestRemoveEncryption(for url: URL) {
        guard !session.isPerformingCryptoWork else { return }
        session.userDidInteract()
        dispatchEncryptionSheet(.removeEncryption(url: url))
    }

    func requestToggleSidebar() {
        session.userDidInteract()
        if let onRequestToggleSidebar {
            onRequestToggleSidebar()
        } else {
            session.isSidebarVisible.toggle()
        }
    }

    func requestReload() {
        session.userDidInteract()
        onRequestReload?()
    }

    func requestImportDocx() {
        session.userDidInteract()
        onRequestImportDocx?()
    }

    func requestImportExcel() {
        session.userDidInteract()
        onRequestImportExcel?()
    }

    func requestExportPDF() {
        session.userDidInteract()
        onRequestExportPDF?()
    }

    func requestExportDocx() {
        session.userDidInteract()
        onRequestExportDocx?()
    }

    func requestFind(_ action: NSTextFinder.Action) {
        session.userDidInteract()
        onRequestFind?(action)
    }

    func resolveUnsavedUntitled() async -> UnsavedDecision {
        guard let window else { return .cancel }
        let alert = NSAlert()
        alert.alertStyle = .warning
        let displayName = session.activeFileURL?.lastPathComponent ?? "Untitled"
        alert.messageText = "Do you want to save the changes made to “\(displayName)”?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save…")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        alert.buttons[1].keyEquivalent = "\u{1b}"
        alert.buttons.last?.hasDestructiveAction = true

        let sheetHost = window.attachedSheet ?? window
        let response = await alert.beginSheetModal(for: sheetHost)
        switch response {
        case .alertFirstButtonReturn:
            let suggestedName = session.activeFileURL?.lastPathComponent ?? "Untitled.md"
            guard let destinationURL = await presentPlaintextSavePanelSheet(suggestedName: suggestedName) else {
                return .cancel
            }
            return .save(destinationURL: destinationURL)
        case .alertThirdButtonReturn:
            return .discard
        default:
            return .cancel
        }
    }

    func needsCloseConfirmationPrompt() -> Bool {
        guard session.isDirty else { return false }
        switch session.documentState {
        case .emptyWorkspace, .lockedEncrypted:
            return false
        case .editingPlaintext, .editingEncrypted:
            return session.rootFolderURL == nil || session.activeFileURL == nil
        }
    }

    func saveAutomaticallyIfDiskBackedInWorkspace() -> Bool {
        guard session.isDirty,
              session.rootFolderURL != nil,
              session.activeFileURL != nil else {
            return true
        }
        switch session.documentState {
        case .emptyWorkspace, .lockedEncrypted:
            return true
        case .editingPlaintext, .editingEncrypted:
            do {
                try session.saveActiveDocument()
                return true
            } catch {
                presentErrorAlert(title: "Unable to Save File", message: error.localizedDescription)
                return false
            }
        }
    }

    func resolveCloseDecisionForClosingOrQuitting() async -> PromptCloseOutcome {
        guard needsCloseConfirmationPrompt(), let window else {
            return saveAutomaticallyIfDiskBackedInWorkspace() ? .savedOrClean : .cancelled
        }

        let decision: CloseSaveDecision
        if let closeSaveDecisionHandler {
            decision = await closeSaveDecisionHandler()
        } else {
            window.makeKeyAndOrderFront(nil)
            let alert = NSAlert()
            alert.alertStyle = .warning
            let displayName = session.activeFileURL?.lastPathComponent ?? "Untitled"
            alert.messageText = "Do you want to save the changes made to “\(displayName)”?"
            alert.informativeText = "Your changes will be lost if you don't save them."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Don't Save")
            alert.buttons[1].keyEquivalent = "\u{1b}"
            alert.buttons.last?.hasDestructiveAction = true

            let response = await alert.beginSheetModal(for: window)
            switch response {
            case .alertFirstButtonReturn:
                decision = .save
            case .alertThirdButtonReturn:
                decision = .dontSave
            default:
                decision = .cancel
            }
        }

        switch decision {
        case .save:
            if session.activeFileURL != nil {
                do {
                    try session.saveActiveDocument()
                    return .savedOrClean
                } catch {
                    presentErrorAlert(title: "Unable to Save File", message: error.localizedDescription)
                    return .cancelled
                }
            }
            guard let destinationURL = await presentPlaintextSavePanelSheet(suggestedName: "Untitled.md") else {
                return .cancelled
            }
            do {
                try session.saveActiveDocument(destinationURLIfUntitled: destinationURL)
                refreshFolderTreeIfNeeded(for: destinationURL)
                return .savedOrClean
            } catch {
                presentErrorAlert(title: "Unable to Save File", message: error.localizedDescription)
                return .cancelled
            }

        case .dontSave:
            return .pendingDiscard

        case .cancel:
            return .cancelled
        }
    }

    func promptToSaveBeforeClosingOrQuitting() async -> Bool {
        switch await resolveCloseDecisionForClosingOrQuitting() {
        case .savedOrClean:
            return true
        case .pendingDiscard:
            session.discardUnsavedChangesAndLockAll()
            return true
        case .cancelled:
            return false
        }
    }

    func closeWithoutPrompt() {
        bypassClosePrompt = true
        window?.close()
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        manager?.controllerDidBecomeActive(self)
    }

    func windowDidBecomeMain(_ notification: Notification) {
        manager?.controllerDidBecomeActive(self)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if bypassClosePrompt {
            return true
        }
        if session.isPerformingCryptoWork {
            NSSound.beep()
            return false
        }
        if isClosePromptActive {
            return false
        }

        if needsCloseConfirmationPrompt() {
            isClosePromptActive = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                let shouldClose = await self.promptToSaveBeforeClosingOrQuitting()
                self.isClosePromptActive = false
                if shouldClose {
                    self.session.lockAllNotesImmediately()
                    self.bypassClosePrompt = true
                    self.window?.close()
                }
            }
            return false
        }

        guard saveAutomaticallyIfDiskBackedInWorkspace() else {
            return false
        }
        session.lockAllNotesImmediately()
        return true
    }

    func windowWillClose(_ notification: Notification) {
        session.lockAllNotesImmediately()
        manager?.controllerDidClose(self)
    }

    // MARK: - Private Helpers

    private static func initialWindowSize() -> NSSize {
        let desired = NSSize(width: 1800, height: 1200)
        guard let visibleFrame = NSScreen.main?.visibleFrame else {
            return desired
        }
        return NSSize(
            width: min(desired.width, max(640, visibleFrame.width - 40)),
            height: min(desired.height, max(420, visibleFrame.height - 40))
        )
    }

    private func bindObservers() {
        Publishers.CombineLatest4(
            session.$activeFileURL,
            session.$documentState,
            session.$isDirty,
            session.folderTree.$rootURL
        )
        .sink { [weak self] activeFileURL, documentState, isDirty, rootFolderURL in
            self?.applyWindowMetadata(
                activeFileURL: activeFileURL,
                documentState: documentState,
                isDirty: isDirty,
                rootFolderURL: rootFolderURL
            )
        }
        .store(in: &cancellables)

        session.settings.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    self?.syncWindowTabbing()
                }
            }
            .store(in: &cancellables)
    }

    private func applyWindowMetadata(
        activeFileURL: URL?,
        documentState: ActiveDocumentState,
        isDirty: Bool,
        rootFolderURL: URL?
    ) {
        guard let window else { return }

        window.isRestorable = false
        window.isDocumentEdited = isDirty

        let rootSuffix = rootFolderURL.map { " — \($0.lastPathComponent)" } ?? ""

        switch documentState {
        case .emptyWorkspace:
            window.representedURL = nil
            window.title = rootFolderURL?.lastPathComponent ?? "MDHub"

        case .editingPlaintext:
            window.representedURL = activeFileURL
            let name = activeFileURL?.lastPathComponent ?? "Untitled"
            window.title = name + rootSuffix

        case .lockedEncrypted(let url):
            window.representedURL = url
            window.title = "\(url.lastPathComponent) (Locked)" + rootSuffix

        case .editingEncrypted(let url):
            window.representedURL = url
            window.title = url.lastPathComponent + rootSuffix
        }
    }

    private func syncWindowTabbing() {
        guard let window else { return }
        WindowTabbingConfigurator.apply(preference: session.settings.windowTabbingPreference, to: window)
    }

    private func dispatchEncryptionSheet(_ request: EncryptionSheetRequest) {
        if let onRequestEncryptionSheet {
            onRequestEncryptionSheet(request)
        } else {
            pendingEncryptionSheet = request
        }
    }

    private func runPlaintextSavePanel(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.markdownText, .plainText]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = suggestedName
        panel.directoryURL = session.activeFileURL?.deletingLastPathComponent() ?? session.rootFolderURL
        panel.title = "Save Note"
        panel.prompt = "Save"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func presentPlaintextSavePanelSheet(suggestedName: String) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.markdownText, .plainText]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = suggestedName
        panel.directoryURL = session.activeFileURL?.deletingLastPathComponent() ?? session.rootFolderURL
        panel.title = "Save Note"
        panel.prompt = "Save"

        let response: NSApplication.ModalResponse
        if let window {
            let sheetHost = window.attachedSheet ?? window
            response = await panel.beginSheetModal(for: sheetHost)
        } else {
            response = panel.runModal()
        }
        return response == .OK ? panel.url : nil
    }

    private func refreshFolderTreeIfNeeded(for url: URL) {
        guard let rootURL = session.rootFolderURL,
              WorkspaceWindowManager.isURL(url, equalOrInside: rootURL) else {
            return
        }
        session.folderTree.refresh()
        session.folderTree.expandToReveal(fileURL: url)
    }

    fileprivate func presentErrorAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }
}

@MainActor
final class WorkspaceWindowManager: ObservableObject {
    static let shared = WorkspaceWindowManager()

    @Published private(set) var windowControllers: [WorkspaceWindowController] = []
    @Published private(set) var activeController: WorkspaceWindowController?

    private let settings: AppSettings
    private let idleTimerScheduler: Bool
    private var activeSessionCancellable: AnyCancellable?
    private var settingsCancellable: AnyCancellable?
    private var systemObserverTokens: [NSObjectProtocol] = []
    private var distributedObserverTokens: [NSObjectProtocol] = []
    private var appObserverTokens: [NSObjectProtocol] = []
    private var isTerminationPromptInProgress = false

    init(
        settings: AppSettings = .shared,
        registersSystemObservers: Bool = true,
        idleTimerScheduler: Bool = true
    ) {
        self.settings = settings
        self.idleTimerScheduler = idleTimerScheduler

        settingsCancellable = settings.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }

        if registersSystemObservers {
            registerSystemObservers()
        }
    }

    deinit {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for token in systemObserverTokens {
            workspaceCenter.removeObserver(token)
        }
        let distributedCenter = DistributedNotificationCenter.default()
        for token in distributedObserverTokens {
            distributedCenter.removeObserver(token)
        }
        let defaultCenter = NotificationCenter.default
        for token in appObserverTokens {
            defaultCenter.removeObserver(token)
        }
    }

    // MARK: - Window Creation & Routing

    @discardableResult
    func ensureInitialWindowIfNeeded() -> WorkspaceWindowController {
        if let existing = activeController ?? windowControllers.first {
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        return createNewPlainNoteWindow()
    }

    @discardableResult
    func createNewPlainNoteWindow() -> WorkspaceWindowController {
        let session = WorkspaceSession(settings: settings, idleTimerScheduler: idleTimerScheduler)
        let controller = makeAndRegisterController(session: session)
        activateController(controller)
        return controller
    }

    func openURLs(_ urls: [URL]) {
        for url in urls {
            if Self.isDirectoryURL(url) {
                _ = openFolder(url)
            } else {
                _ = openFile(url)
            }
        }
    }

    @discardableResult
    func openFolder(_ url: URL) -> WorkspaceWindowController {
        let normalizedFolder = url.standardizedFileURL

        if let existing = windowControllers.first(where: { controller in
            guard let rootURL = controller.session.rootFolderURL else { return false }
            return Self.isSameCanonicalPath(rootURL, normalizedFolder)
        }) {
            activateController(existing)
            return existing
        }

        if let reusable = reusableCleanInitialWindow() {
            reusable.session.openFolder(url)
            activateController(reusable)
            return reusable
        }

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: idleTimerScheduler)
        session.openFolder(url)
        let controller = makeAndRegisterController(session: session)
        activateController(controller)
        return controller
    }

    @discardableResult
    func openFolder(_ url: URL, in targetController: WorkspaceWindowController) -> WorkspaceWindowController {
        let normalizedFolder = url.standardizedFileURL

        if let existing = windowControllers.first(where: { controller in
            guard controller !== targetController,
                  let rootURL = controller.session.rootFolderURL else {
                return false
            }
            return Self.isSameCanonicalPath(rootURL, normalizedFolder)
        }) {
            activateController(existing)
            return existing
        }

        targetController.session.openFolder(url)
        activateController(targetController)
        return targetController
    }

    @discardableResult
    func openFile(_ url: URL) -> WorkspaceWindowController? {
        let normalizedFile = url.standardizedFileURL

        // Activate an existing window already displaying this file.
        if let existing = windowControllers.first(where: { controller in
            guard let activeURL = controller.session.activeFileURL else { return false }
            return Self.isSameCanonicalPath(activeURL, normalizedFile)
        }) {
            activateController(existing)
            return existing
        }

        // Reuse the workspace window that owns this file's containing folder.
        if let workspaceController = windowControllers.first(where: { controller in
            guard let rootURL = controller.session.rootFolderURL else { return false }
            return Self.isURL(normalizedFile, equalOrInside: rootURL)
        }) {
            activateController(workspaceController)
            let kind = UTType.workspaceFileKind(for: normalizedFile)
            switch kind {
            case .importableDocx, .importableXlsx:
                workspaceController.dispatchWorkspaceFileSelection(normalizedFile)
                return workspaceController

            case .other:
                NSWorkspace.shared.open(normalizedFile)
                return workspaceController

            case .markdownOrText, .encryptedNote:
                break
            }

            if workspaceController.session.isPerformingCryptoWork {
                NSSound.beep()
                return nil
            }

            let hasDirtyUntitled = workspaceController.session.activeFileURL == nil
                && workspaceController.session.isDirty
            if hasDirtyUntitled {
                Task { @MainActor [weak workspaceController] in
                    guard let workspaceController else { return }
                    do {
                        _ = try await workspaceController.session.selectFileInWorkspace(
                            normalizedFile,
                            resolveUnsavedUntitled: { [weak workspaceController] in
                                guard let workspaceController else { return .cancel }
                                return await workspaceController.resolveUnsavedUntitled()
                            }
                        )
                        workspaceController.session.folderTree.expandToReveal(fileURL: normalizedFile)
                    } catch {
                        workspaceController.presentErrorAlert(
                            title: "Unable to Open File",
                            message: error.localizedDescription
                        )
                    }
                }
                return workspaceController
            }

            // Save any dirty disk-backed active note first so save failures aren't misattributed to normalizedFile.
            if workspaceController.session.activeFileURL != nil,
               workspaceController.session.isDirty {
                switch workspaceController.session.documentState {
                case .editingPlaintext, .editingEncrypted:
                    do {
                        try workspaceController.session.saveActiveDocument()
                    } catch {
                        workspaceController.presentErrorAlert(
                            title: "Unable to Save Current Note",
                            message: error.localizedDescription
                        )
                        return nil
                    }
                case .emptyWorkspace, .lockedEncrypted:
                    break
                }
            }

            do {
                try workspaceController.session.openSingleFile(normalizedFile)
                return workspaceController
            } catch let cryptoError as EncryptedNoteError {
                // Clear stale unlocked key and transition the note back to locked state if re-opening fails.
                try? workspaceController.session.lockNote(at: normalizedFile)
                try? workspaceController.session.openSingleFile(normalizedFile)
                workspaceController.presentErrorAlert(
                    title: "Unable to Decrypt Note",
                    message: cryptoError.localizedDescription
                )
                return workspaceController
            } catch {
                workspaceController.presentErrorAlert(
                    title: "Unable to Open File",
                    message: error.localizedDescription
                )
                return nil
            }
        }

        // Reuse the untouched initial untitled window instead of leaving an extra blank window.
        if let reusable = reusableCleanInitialWindow() {
            do {
                try reusable.session.openSingleFile(normalizedFile)
                activateController(reusable)
                return reusable
            } catch {
                reusable.presentErrorAlert(title: "Unable to Open File", message: error.localizedDescription)
                return nil
            }
        }

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: idleTimerScheduler)
        do {
            try session.openSingleFile(normalizedFile)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Unable to Open File"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return nil
        }

        let controller = makeAndRegisterController(session: session)
        activateController(controller)
        return controller
    }

    // MARK: - Locking & Termination

    func lockAllWindowsImmediately() {
        for controller in windowControllers {
            controller.session.lockAllNotesImmediately()
        }
    }

    func handleApplicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let snapshot = windowControllers
        if snapshot.contains(where: { $0.session.isPerformingCryptoWork }) {
            NSSound.beep()
            return .terminateCancel
        }

        for controller in snapshot where !controller.needsCloseConfirmationPrompt() {
            guard controller.saveAutomaticallyIfDiskBackedInWorkspace() else {
                return .terminateCancel
            }
        }

        let controllersNeedingPrompt = snapshot.filter { $0.needsCloseConfirmationPrompt() }
        guard !controllersNeedingPrompt.isEmpty else {
            lockAllWindowsImmediately()
            return .terminateNow
        }

        guard !isTerminationPromptInProgress else {
            return .terminateLater
        }
        isTerminationPromptInProgress = true

        Task { @MainActor [weak self] in
            guard let self else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            defer { self.isTerminationPromptInProgress = false }

            var pendingDiscardControllers: [WorkspaceWindowController] = []
            for controller in controllersNeedingPrompt {
                let outcome = await controller.resolveCloseDecisionForClosingOrQuitting()
                switch outcome {
                case .savedOrClean:
                    continue
                case .pendingDiscard:
                    pendingDiscardControllers.append(controller)
                case .cancelled:
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
            }

            for controller in pendingDiscardControllers {
                controller.session.discardUnsavedChangesAndLockAll()
            }
            self.lockAllWindowsImmediately()
            sender.reply(toApplicationShouldTerminate: true)
        }

        return .terminateLater
    }

    func closeAllWindowsWithoutPrompt() {
        let snapshot = windowControllers
        windowControllers.removeAll()
        activeController = nil
        activeSessionCancellable = nil
        for controller in snapshot {
            controller.closeWithoutPrompt()
        }
    }

    // MARK: - Delegate Notifications

    fileprivate func controllerDidBecomeActive(_ controller: WorkspaceWindowController) {
        guard windowControllers.contains(where: { $0 === controller }) else { return }
        setActiveController(controller)
    }

    fileprivate func controllerDidClose(_ controller: WorkspaceWindowController) {
        windowControllers.removeAll { $0 === controller }
        if activeController === controller {
            let nextActive = (NSApp?.keyWindow?.windowController as? WorkspaceWindowController)
                .flatMap { candidate in windowControllers.contains(where: { $0 === candidate }) ? candidate : nil }
                ?? windowControllers.first
            setActiveController(nextActive)
        }
    }

    // MARK: - Path Helpers

    nonisolated static func isURL(_ candidate: URL, equalOrInside ancestor: URL) -> Bool {
        let candidateComponents = canonicalURL(for: candidate).pathComponents
        let ancestorComponents = canonicalURL(for: ancestor).pathComponents
        guard candidateComponents.count >= ancestorComponents.count else {
            return false
        }
        return Array(candidateComponents.prefix(ancestorComponents.count)) == ancestorComponents
    }

    nonisolated static func isSameCanonicalPath(_ lhs: URL, _ rhs: URL) -> Bool {
        canonicalPath(for: lhs) == canonicalPath(for: rhs)
    }

    // MARK: - Private Helpers

    private func makeAndRegisterController(session: WorkspaceSession) -> WorkspaceWindowController {
        let controller = WorkspaceWindowController(session: session, manager: self)
        if let previousWindow = windowControllers.last?.window, let newWindow = controller.window {
            let cascadedOrigin = previousWindow.cascadeTopLeft(from: .zero)
            newWindow.setFrameTopLeftPoint(cascadedOrigin)
        }
        windowControllers.append(controller)
        return controller
    }

    private func activateController(_ controller: WorkspaceWindowController) {
        setActiveController(controller)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp?.activate(ignoringOtherApps: true)
    }

    private func setActiveController(_ controller: WorkspaceWindowController?) {
        activeController = controller
        activeSessionCancellable = controller?.session.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
    }

    private func reusableCleanInitialWindow() -> WorkspaceWindowController? {
        if windowControllers.count == 1,
           let only = windowControllers.first,
           only.session.rootFolderURL == nil,
           only.session.isCleanInitialUntitledSession {
            return only
        }
        return nil
    }

    private func registerSystemObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let sleepNames: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification
        ]
        for name in sleepNames {
            let token = workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.lockAllWindowsImmediately()
                }
            }
            systemObserverTokens.append(token)
        }

        let lockToken = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lockAllWindowsImmediately()
            }
        }
        distributedObserverTokens.append(lockToken)

        let terminateToken = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lockAllWindowsImmediately()
            }
        }
        appObserverTokens.append(terminateToken)
    }

    nonisolated private static func isDirectoryURL(_ url: URL) -> Bool {
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
           let isDirectory = values.isDirectory {
            return isDirectory
        }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    nonisolated private static func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    nonisolated private static func canonicalURL(for url: URL) -> URL {
        URL(fileURLWithPath: canonicalPath(for: url), isDirectory: false)
    }
}
