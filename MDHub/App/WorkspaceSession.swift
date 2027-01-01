import Combine
import Foundation
import UniformTypeIdentifiers

enum SidebarTab: String, CaseIterable, Identifiable {
    case files = "Files"
    case outline = "Outline"

    var id: String { rawValue }
}

enum ActiveDocumentState: Equatable {
    case emptyWorkspace
    case editingPlaintext
    case lockedEncrypted(URL)
    case editingEncrypted(URL)
}

enum UnsavedDecision {
    case save(destinationURL: URL?)
    case discard
    case cancel
}

enum WorkspaceSessionError: LocalizedError, Equatable {
    case missingSaveDestination
    case targetFileAlreadyExists(String)
    case activeDocumentLocked
    case notAnEncryptedDocument
    case notAPlaintextDocument
    case cryptoOperationInProgress
    case staleCryptoOperation

    var errorDescription: String? {
        switch self {
        case .missingSaveDestination:
            return "Choose a destination file before saving this untitled note."
        case .targetFileAlreadyExists(let fileName):
            return "A file named '\(fileName)' already exists."
        case .activeDocumentLocked:
            return "Unlock this encrypted note before performing this action."
        case .notAnEncryptedDocument:
            return "This action requires an encrypted note (.mdenc)."
        case .notAPlaintextDocument:
            return "This action requires a saved plaintext Markdown or text note."
        case .cryptoOperationInProgress:
            return "Another encryption or decryption operation is already in progress."
        case .staleCryptoOperation:
            return "The workspace changed while the cryptographic operation was running. Please try again."
        }
    }
}

@MainActor
final class WorkspaceSession: ObservableObject {
    @Published var text: String
    @Published private(set) var activeFileURL: URL?
    @Published private(set) var documentState: ActiveDocumentState
    @Published private(set) var isDirty: Bool
    @Published var sidebarTab: SidebarTab
    @Published var isSidebarVisible: Bool
    @Published private(set) var unlockErrorMessage: String?
    @Published private(set) var isPerformingCryptoWork: Bool
    @Published private(set) var keyStoreRevision: UInt64 = 0
    @Published var externalDeletionAlertFileName: String?

    let folderTree: FolderTreeController
    let keyStore: UnlockedKeyStore
    let settings: AppSettings

    var onSanitizeEditorAndPreview: (() -> Void)?

    var rootFolderURL: URL? { folderTree.rootURL }

    var isCleanInitialUntitledSession: Bool {
        activeFileURL == nil
            && documentState == .editingPlaintext
            && !isDirty
            && isInitialUntitledTemplate
            && text == initialTemplateText
    }

    private static let idleCheckIntervalNanoseconds: UInt64 = 15_000_000_000

    private let initialTemplateText: String
    private var isInitialUntitledTemplate: Bool
    private var lastInteractionDate: Date
    private var trackedEncryptedURLs: Set<URL> = []
    private var activeRootSecurityScopedURL: URL?
    private var idleTimerTask: Task<Void, Never>?
    private var folderTreeCancellable: AnyCancellable?
    private var activeCryptoOperationCount: Int = 0
    private var lockGeneration: UInt64 = 0
    private var stateRevision: UInt64 = 0

    init(
        initialText: String = MarkdownDocument.defaultTemplate,
        settings: AppSettings = .shared,
        idleTimerScheduler: Bool = true
    ) {
        self.initialTemplateText = initialText
        self.isInitialUntitledTemplate = true
        self.text = initialText
        self.activeFileURL = nil
        self.documentState = .editingPlaintext
        self.isDirty = false
        self.sidebarTab = .outline
        self.isSidebarVisible = false
        self.unlockErrorMessage = nil
        self.isPerformingCryptoWork = false
        self.externalDeletionAlertFileName = nil
        self.folderTree = FolderTreeController()
        self.keyStore = UnlockedKeyStore()
        self.settings = settings
        self.lastInteractionDate = Date()

        self.folderTreeCancellable = self.folderTree.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }

        self.folderTree.onRefreshCompleted = { [weak self] in
            self?.checkForExternalDeletionOfActiveFile()
        }

        if idleTimerScheduler {
            startIdleTimer()
        }
    }

    deinit {
        idleTimerTask?.cancel()
        activeRootSecurityScopedURL?.stopAccessingSecurityScopedResource()
    }

    // MARK: - Interaction & Idle Auto-Lock

    func userDidInteract() {
        lastInteractionDate = Date()
    }

    func checkIdleAutoLock(now: Date = Date()) {
        guard now.timeIntervalSince(lastInteractionDate) >= settings.autoLockInterval.seconds else {
            return
        }
        guard isEditingEncrypted || hasTrackedUnlockedKeys() else {
            return
        }
        lockAllNotesImmediately()
    }

    // MARK: - Editor & Workspace State

    func updateEditorText(_ newText: String) {
        guard documentState == .editingPlaintext || isEditingEncrypted else {
            return
        }
        if newText != text {
            text = newText
            isDirty = true
            isInitialUntitledTemplate = false
            stateRevision &+= 1
        }
        userDidInteract()
    }

    func startNewUntitledPlainNote() {
        sanitizeAndOptionallyLockIfLeavingEncrypted(targetURL: nil)

        activeFileURL = nil
        documentState = .editingPlaintext
        text = ""
        isDirty = false
        isInitialUntitledTemplate = false
        unlockErrorMessage = nil
        externalDeletionAlertFileName = nil
        stateRevision &+= 1
        userDidInteract()
    }

    func openFolder(_ folderURL: URL) {
        let standardizedFolder = standardized(folderURL)
        let needsNewScope = activeRootSecurityScopedURL.map { !isSamePath($0, standardizedFolder) } ?? true
        if needsNewScope {
            // Start access on the original URL so macOS preserves its security-scope token.
            let didStart = folderURL.startAccessingSecurityScopedResource()
            stopActiveRootSecurityScope()
            if didStart {
                activeRootSecurityScopedURL = folderURL
            }
        }

        settings.recordRecentWorkspaceFolder(folderURL)

        let wasCleanUntitled = isCleanInitialUntitledSession
        folderTree.setRootFolder(standardizedFolder)

        if let currentURL = activeFileURL, isURL(currentURL, equalOrInside: standardizedFolder) {
            folderTree.expandToReveal(fileURL: currentURL)
        } else if wasCleanUntitled {
            activeFileURL = nil
            documentState = .emptyWorkspace
            text = ""
            isDirty = false
            isInitialUntitledTemplate = false
            unlockErrorMessage = nil
            externalDeletionAlertFileName = nil
        }

        isSidebarVisible = true
        sidebarTab = .files
        stateRevision &+= 1
        userDidInteract()
    }

    func closeFolder() {
        stopActiveRootSecurityScope()
        folderTree.setRootFolder(nil)
        if documentState == .emptyWorkspace {
            startNewUntitledPlainNote()
            return
        }
        stateRevision &+= 1
        userDidInteract()
    }

    // MARK: - Opening & Switching Files

    func openSingleFile(_ fileURL: URL) throws {
        let normalizedURL = standardized(fileURL)
        let isSwitchingFile = activeFileURL.map { !isSamePath($0, normalizedURL) } ?? true

        if isSwitchingFile, activeFileURL != nil, isDirty {
            switch documentState {
            case .editingPlaintext, .editingEncrypted:
                try saveActiveDocument()
            case .emptyWorkspace, .lockedEncrypted:
                break
            }
        }

        let kind = UTType.workspaceFileKind(for: normalizedURL)

        switch kind {
        case .encryptedNote:
            if let existingSession = keyStore.session(for: normalizedURL) {
                let armoredData = try MarkdownDocument.loadData(from: normalizedURL)
                let opened = try EncryptedNoteCodec.open(armoredData: armoredData, keyBuffer: existingSession.keyBuffer)

                sanitizeAndOptionallyLockIfLeavingEncrypted(targetURL: normalizedURL)
                keyStore.store(
                    keyBuffer: existingSession.keyBuffer,
                    salt: opened.salt,
                    iterations: opened.iterations,
                    for: normalizedURL
                )
                keyStoreRevision &+= 1
                trackEncryptedURL(normalizedURL)
                activeFileURL = normalizedURL
                documentState = .editingEncrypted(normalizedURL)
                text = opened.plaintext
                isDirty = false
                isInitialUntitledTemplate = false
                unlockErrorMessage = nil
                externalDeletionAlertFileName = nil
                stateRevision &+= 1
            } else {
                let wasEditingEncrypted = isEditingEncrypted
                sanitizeAndOptionallyLockIfLeavingEncrypted(targetURL: normalizedURL)
                if !wasEditingEncrypted {
                    onSanitizeEditorAndPreview?()
                }
                activeFileURL = normalizedURL
                documentState = .lockedEncrypted(normalizedURL)
                text = ""
                isDirty = false
                isInitialUntitledTemplate = false
                unlockErrorMessage = nil
                externalDeletionAlertFileName = nil
                stateRevision &+= 1
            }

        case .markdownOrText, .importableDocx, .importableXlsx, .other:
            let content = try MarkdownDocument.loadText(from: normalizedURL)
            sanitizeAndOptionallyLockIfLeavingEncrypted(targetURL: normalizedURL)
            activeFileURL = normalizedURL
            documentState = .editingPlaintext
            text = content
            isDirty = false
            isInitialUntitledTemplate = false
            unlockErrorMessage = nil
            externalDeletionAlertFileName = nil
            stateRevision &+= 1
        }

        if let rootFolderURL, isURL(normalizedURL, equalOrInside: rootFolderURL) {
            folderTree.expandToReveal(fileURL: normalizedURL)
        }
        userDidInteract()
    }

    func selectFileInWorkspace(
        _ fileURL: URL,
        resolveUnsavedUntitled: (() async -> UnsavedDecision)? = nil
    ) async throws -> WorkspaceFileKind {
        let normalizedTarget = standardized(fileURL)
        let targetKind = UTType.workspaceFileKind(for: normalizedTarget)

        switch targetKind {
        case .importableDocx, .importableXlsx, .other:
            return targetKind
        case .markdownOrText, .encryptedNote:
            break
        }

        if let currentURL = activeFileURL, isSamePath(currentURL, normalizedTarget) {
            userDidInteract()
            return targetKind
        }

        // Persist or resolve the currently active document before tearing down its state.
        switch documentState {
        case .editingPlaintext:
            if isDirty {
                if activeFileURL == nil {
                    if let resolveUnsavedUntitled {
                        let startLockGeneration = lockGeneration
                        let startStateRevision = stateRevision
                        let decision = await resolveUnsavedUntitled()
                        if case .cancel = decision {
                            return targetKind
                        }
                        guard lockGeneration == startLockGeneration,
                              stateRevision == startStateRevision,
                              documentState == .editingPlaintext,
                              activeFileURL == nil else {
                            throw WorkspaceSessionError.staleCryptoOperation
                        }
                        switch decision {
                        case .cancel:
                            return targetKind
                        case .discard:
                            break
                        case .save(let destinationURL):
                            try saveActiveDocument(destinationURLIfUntitled: destinationURL)
                        }
                    } else {
                        try saveActiveDocument()
                    }
                } else {
                    try saveActiveDocument()
                }
            }

        case .editingEncrypted:
            if isDirty {
                try saveActiveDocument()
            }

        case .emptyWorkspace, .lockedEncrypted:
            break
        }

        // Load target data before sanitizing or updating state so read errors preserve the active note.
        switch targetKind {
        case .markdownOrText:
            let targetPlaintext = try MarkdownDocument.loadText(from: normalizedTarget)
            sanitizeAndOptionallyLockIfLeavingEncrypted(targetURL: normalizedTarget)

            activeFileURL = normalizedTarget
            documentState = .editingPlaintext
            text = targetPlaintext
            isDirty = false
            isInitialUntitledTemplate = false
            unlockErrorMessage = nil
            externalDeletionAlertFileName = nil
            stateRevision &+= 1
            userDidInteract()
            return .markdownOrText

        case .encryptedNote:
            if let existingSession = keyStore.session(for: normalizedTarget) {
                let armoredData = try MarkdownDocument.loadData(from: normalizedTarget)
                do {
                    let opened = try EncryptedNoteCodec.open(
                        armoredData: armoredData,
                        keyBuffer: existingSession.keyBuffer
                    )
                    sanitizeAndOptionallyLockIfLeavingEncrypted(targetURL: normalizedTarget)

                    keyStore.store(
                        keyBuffer: existingSession.keyBuffer,
                        salt: opened.salt,
                        iterations: opened.iterations,
                        for: normalizedTarget
                    )
                    keyStoreRevision &+= 1
                    trackEncryptedURL(normalizedTarget)
                    activeFileURL = normalizedTarget
                    documentState = .editingEncrypted(normalizedTarget)
                    text = opened.plaintext
                    isDirty = false
                    isInitialUntitledTemplate = false
                    unlockErrorMessage = nil
                    externalDeletionAlertFileName = nil
                    stateRevision &+= 1
                    userDidInteract()
                    return .encryptedNote
                } catch let cryptoError as EncryptedNoteError {
                    sanitizeAndOptionallyLockIfLeavingEncrypted(targetURL: normalizedTarget)
                    lockGeneration &+= 1
                    lockKeyAndUntrack(for: normalizedTarget)
                    onSanitizeEditorAndPreview?()

                    activeFileURL = normalizedTarget
                    documentState = .lockedEncrypted(normalizedTarget)
                    text = ""
                    isDirty = false
                    isInitialUntitledTemplate = false
                    unlockErrorMessage = cryptoError.localizedDescription
                    externalDeletionAlertFileName = nil
                    stateRevision &+= 1
                    userDidInteract()
                    return .encryptedNote
                }
            } else {
                let wasEditingEncrypted = isEditingEncrypted
                sanitizeAndOptionallyLockIfLeavingEncrypted(targetURL: normalizedTarget)
                if !wasEditingEncrypted {
                    onSanitizeEditorAndPreview?()
                }

                activeFileURL = normalizedTarget
                documentState = .lockedEncrypted(normalizedTarget)
                text = ""
                isDirty = false
                isInitialUntitledTemplate = false
                unlockErrorMessage = nil
                externalDeletionAlertFileName = nil
                stateRevision &+= 1
                userDidInteract()
                return .encryptedNote
            }

        case .importableDocx, .importableXlsx, .other:
            return targetKind
        }
    }

    // MARK: - Saving & Reloading

    func saveActiveDocument(destinationURLIfUntitled: URL? = nil) throws {
        switch documentState {
        case .emptyWorkspace:
            return

        case .lockedEncrypted:
            throw WorkspaceSessionError.activeDocumentLocked

        case .editingPlaintext:
            guard let destination = activeFileURL ?? destinationURLIfUntitled else {
                throw WorkspaceSessionError.missingSaveDestination
            }
            let normalizedDestination = standardized(destination)
            try ensureWritableIfExists(at: normalizedDestination)
            try MarkdownDocument.saveText(text, to: normalizedDestination)
            activeFileURL = normalizedDestination
            isDirty = false
            isInitialUntitledTemplate = false
            externalDeletionAlertFileName = nil
            stateRevision &+= 1
            userDidInteract()

        case .editingEncrypted(let currentURL):
            guard let session = keyStore.session(for: currentURL) else {
                throw WorkspaceSessionError.activeDocumentLocked
            }
            try ensureWritableIfExists(at: currentURL)
            let armoredData = try EncryptedNoteCodec.seal(
                plaintext: text,
                keyBuffer: session.keyBuffer,
                salt: session.salt,
                iterations: session.iterations
            )
            try MarkdownDocument.saveData(armoredData, to: currentURL)
            isDirty = false
            externalDeletionAlertFileName = nil
            stateRevision &+= 1
            userDidInteract()
        }
    }

    func saveActiveDocumentAs(to destinationURL: URL) throws {
        let normalizedDestination = standardized(destinationURL)

        switch documentState {
        case .emptyWorkspace:
            return

        case .lockedEncrypted:
            throw WorkspaceSessionError.activeDocumentLocked

        case .editingPlaintext:
            try MarkdownDocument.saveText(text, to: normalizedDestination)
            activeFileURL = normalizedDestination
            documentState = .editingPlaintext
            isDirty = false
            isInitialUntitledTemplate = false
            externalDeletionAlertFileName = nil
            stateRevision &+= 1
            if rootFolderURL != nil {
                folderTree.refresh()
            }
            userDidInteract()

        case .editingEncrypted(let currentURL):
            guard let session = keyStore.session(for: currentURL) else {
                throw WorkspaceSessionError.activeDocumentLocked
            }
            let finalURL = normalizedEncryptedURL(for: normalizedDestination)
            let armoredData = try EncryptedNoteCodec.seal(
                plaintext: text,
                keyBuffer: session.keyBuffer,
                salt: session.salt,
                iterations: session.iterations
            )
            try MarkdownDocument.saveData(armoredData, to: finalURL)

            if !isSamePath(currentURL, finalURL) {
                // Give the copied URL its own key buffer so locking one file never zeroizes the other.
                let clonedKey = try session.keyBuffer.withRawBytes { SecureKeyBuffer(bytes: $0) }
                keyStore.store(
                    keyBuffer: clonedKey,
                    salt: session.salt,
                    iterations: session.iterations,
                    for: finalURL
                )
                keyStoreRevision &+= 1
                trackEncryptedURL(finalURL)
            }

            activeFileURL = finalURL
            documentState = .editingEncrypted(finalURL)
            isDirty = false
            externalDeletionAlertFileName = nil
            stateRevision &+= 1
            if rootFolderURL != nil {
                folderTree.refresh()
            }
            userDidInteract()
        }
    }

    func reloadActiveDocumentFromDisk() throws {
        guard let currentURL = activeFileURL else {
            return
        }

        switch documentState {
        case .emptyWorkspace:
            return

        case .lockedEncrypted:
            throw WorkspaceSessionError.activeDocumentLocked

        case .editingPlaintext:
            let loadedText = try MarkdownDocument.loadText(from: currentURL)
            text = loadedText
            isDirty = false
            externalDeletionAlertFileName = nil
            stateRevision &+= 1
            userDidInteract()

        case .editingEncrypted:
            guard let session = keyStore.session(for: currentURL) else {
                throw WorkspaceSessionError.activeDocumentLocked
            }
            let armoredData = try MarkdownDocument.loadData(from: currentURL)
            let opened = try EncryptedNoteCodec.open(armoredData: armoredData, keyBuffer: session.keyBuffer)
            keyStore.store(
                keyBuffer: session.keyBuffer,
                salt: opened.salt,
                iterations: opened.iterations,
                for: currentURL
            )
            keyStoreRevision &+= 1
            trackEncryptedURL(currentURL)
            text = opened.plaintext
            isDirty = false
            externalDeletionAlertFileName = nil
            stateRevision &+= 1
            userDidInteract()
        }
    }

    // MARK: - Encryption Lifecycle

    func unlockActiveNote(password: String) async -> Bool {
        guard case .lockedEncrypted(let noteURL) = documentState else {
            return false
        }
        guard beginCryptoOperation() else {
            unlockErrorMessage = WorkspaceSessionError.cryptoOperationInProgress.localizedDescription
            return false
        }
        defer { endCryptoOperation() }

        let startLockGeneration = lockGeneration
        unlockErrorMessage = nil

        let armoredData: Data
        do {
            armoredData = try MarkdownDocument.loadData(from: noteURL)
        } catch {
            unlockErrorMessage = error.localizedDescription
            return false
        }

        do {
            let output = try await Task.detached(priority: .userInitiated) {
                try EncryptedNoteCodec.open(armoredData: armoredData, password: password)
            }.value

            // Zeroize and discard if a lock occurred or the user switched away while PBKDF2 was running.
            guard lockGeneration == startLockGeneration,
                  case .lockedEncrypted(let currentURL) = documentState,
                  isSamePath(currentURL, noteURL) else {
                output.keyBuffer.zeroize()
                return false
            }

            keyStore.store(
                keyBuffer: output.keyBuffer,
                salt: output.salt,
                iterations: output.iterations,
                for: noteURL
            )
            keyStoreRevision &+= 1
            trackEncryptedURL(noteURL)
            activeFileURL = noteURL
            documentState = .editingEncrypted(noteURL)
            text = output.plaintext
            isDirty = false
            isInitialUntitledTemplate = false
            unlockErrorMessage = nil
            externalDeletionAlertFileName = nil
            stateRevision &+= 1
            userDidInteract()
            return true
        } catch {
            if lockGeneration == startLockGeneration,
               case .lockedEncrypted(let currentURL) = documentState,
               isSamePath(currentURL, noteURL) {
                unlockErrorMessage = error.localizedDescription
            }
            return false
        }
    }

    func lockActiveNote() throws {
        guard case .editingEncrypted(let currentURL) = documentState else {
            return
        }

        if isDirty {
            try saveActiveDocument()
        }

        lockGeneration &+= 1
        stateRevision &+= 1
        onSanitizeEditorAndPreview?()
        lockKeyAndUntrack(for: currentURL)
        text = ""
        isDirty = false
        unlockErrorMessage = nil
        documentState = .lockedEncrypted(currentURL)
        activeFileURL = currentURL
        userDidInteract()
    }

    func lockNote(at url: URL) throws {
        let normalizedURL = standardized(url)
        if case .editingEncrypted(let currentURL) = documentState,
           isSamePath(currentURL, normalizedURL) {
            try lockActiveNote()
            return
        }
        lockGeneration &+= 1
        lockKeyAndUntrack(for: normalizedURL)
    }

    func lockAllNotesImmediately() {
        lockGeneration &+= 1
        stateRevision &+= 1

        var saveFailureMessage: String?

        if case .editingEncrypted(let currentURL) = documentState {
            if isDirty {
                do {
                    try saveActiveDocument()
                } catch {
                    saveFailureMessage = error.localizedDescription
                }
            }
            onSanitizeEditorAndPreview?()
            text = ""
            isDirty = false
            unlockErrorMessage = saveFailureMessage.map { "Auto-save before lock failed: \($0)" }
            documentState = .lockedEncrypted(currentURL)
            activeFileURL = currentURL
        } else if case .lockedEncrypted = documentState {
            onSanitizeEditorAndPreview?()
            text = ""
            isDirty = false
        } else if hasTrackedUnlockedKeys() {
            onSanitizeEditorAndPreview?()
        }

        keyStore.lockAll()
        keyStoreRevision &+= 1
        trackedEncryptedURLs.removeAll()
    }

    func discardUnsavedChangesAndLockAll() {
        lockGeneration &+= 1
        stateRevision &+= 1

        if case .editingEncrypted(let currentURL) = documentState {
            onSanitizeEditorAndPreview?()
            text = ""
            isDirty = false
            unlockErrorMessage = nil
            externalDeletionAlertFileName = nil
            documentState = .lockedEncrypted(currentURL)
            activeFileURL = currentURL
        } else if case .lockedEncrypted = documentState {
            onSanitizeEditorAndPreview?()
            text = ""
            isDirty = false
            unlockErrorMessage = nil
        } else if documentState == .editingPlaintext {
            if hasTrackedUnlockedKeys() {
                onSanitizeEditorAndPreview?()
            }
            text = ""
            isDirty = false
            unlockErrorMessage = nil
            externalDeletionAlertFileName = nil
        } else if hasTrackedUnlockedKeys() {
            onSanitizeEditorAndPreview?()
        }

        keyStore.lockAll()
        keyStoreRevision &+= 1
        trackedEncryptedURLs.removeAll()
    }

    func createNewEncryptedNote(
        at targetURL: URL,
        password: String,
        initialText: String = "",
        resolveUnsavedUntitled: (() async -> UnsavedDecision)? = nil
    ) async throws {
        let normalizedTarget = normalizedEncryptedURL(for: targetURL)
        guard !FileManager.default.fileExists(atPath: normalizedTarget.path) else {
            throw WorkspaceSessionError.targetFileAlreadyExists(normalizedTarget.lastPathComponent)
        }
        guard beginCryptoOperation() else {
            throw WorkspaceSessionError.cryptoOperationInProgress
        }
        defer { endCryptoOperation() }

        // Save or resolve unsaved active edits before starting PBKDF2 or replacing the active buffer.
        if activeFileURL != nil, isDirty {
            switch documentState {
            case .editingPlaintext, .editingEncrypted:
                try saveActiveDocument()
            case .emptyWorkspace, .lockedEncrypted:
                break
            }
        } else if documentState == .editingPlaintext, activeFileURL == nil, isDirty {
            guard let resolveUnsavedUntitled else {
                throw WorkspaceSessionError.missingSaveDestination
            }
            let prePromptLockGeneration = lockGeneration
            let prePromptStateRevision = stateRevision
            let decision = await resolveUnsavedUntitled()
            if case .cancel = decision {
                return
            }
            guard lockGeneration == prePromptLockGeneration,
                  stateRevision == prePromptStateRevision,
                  documentState == .editingPlaintext,
                  activeFileURL == nil else {
                throw WorkspaceSessionError.staleCryptoOperation
            }
            switch decision {
            case .cancel:
                return
            case .discard:
                break
            case .save(let destinationURL):
                try saveActiveDocument(destinationURLIfUntitled: destinationURL)
            }
        }

        guard !FileManager.default.fileExists(atPath: normalizedTarget.path) else {
            throw WorkspaceSessionError.targetFileAlreadyExists(normalizedTarget.lastPathComponent)
        }

        let startLockGeneration = lockGeneration
        let startStateRevision = stateRevision

        let sealed = try await Task.detached(priority: .userInitiated) {
            try EncryptedNoteCodec.seal(plaintext: initialText, password: password)
        }.value

        guard lockGeneration == startLockGeneration,
              stateRevision == startStateRevision else {
            sealed.keyBuffer.zeroize()
            throw WorkspaceSessionError.staleCryptoOperation
        }
        guard !FileManager.default.fileExists(atPath: normalizedTarget.path) else {
            sealed.keyBuffer.zeroize()
            throw WorkspaceSessionError.targetFileAlreadyExists(normalizedTarget.lastPathComponent)
        }

        do {
            try MarkdownDocument.saveData(sealed.armoredData, to: normalizedTarget)
        } catch {
            sealed.keyBuffer.zeroize()
            throw error
        }

        sanitizeAndOptionallyLockIfLeavingEncrypted(targetURL: normalizedTarget)
        keyStore.store(
            keyBuffer: sealed.keyBuffer,
            salt: sealed.salt,
            iterations: EncryptedNoteCodec.defaultIterations,
            for: normalizedTarget
        )
        keyStoreRevision &+= 1
        trackEncryptedURL(normalizedTarget)
        activeFileURL = normalizedTarget
        documentState = .editingEncrypted(normalizedTarget)
        text = initialText
        isDirty = false
        isInitialUntitledTemplate = false
        unlockErrorMessage = nil
        externalDeletionAlertFileName = nil
        stateRevision &+= 1

        if rootFolderURL != nil {
            folderTree.refresh()
            folderTree.expandToReveal(fileURL: normalizedTarget)
        }
        userDidInteract()
    }

    func encryptActivePlaintextNote(password: String) async throws -> URL {
        guard documentState == .editingPlaintext, let oldURL = activeFileURL else {
            throw WorkspaceSessionError.notAPlaintextDocument
        }

        let targetURL = oldURL.deletingPathExtension().appendingPathExtension("mdenc").standardizedFileURL
        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            throw WorkspaceSessionError.targetFileAlreadyExists(targetURL.lastPathComponent)
        }
        guard beginCryptoOperation() else {
            throw WorkspaceSessionError.cryptoOperationInProgress
        }
        defer { endCryptoOperation() }

        let startLockGeneration = lockGeneration
        let startStateRevision = stateRevision
        let plaintextSnapshot = text

        let sealed = try await Task.detached(priority: .userInitiated) {
            try EncryptedNoteCodec.seal(plaintext: plaintextSnapshot, password: password)
        }.value

        guard lockGeneration == startLockGeneration,
              stateRevision == startStateRevision,
              documentState == .editingPlaintext,
              let currentURL = activeFileURL,
              isSamePath(currentURL, oldURL),
              FileManager.default.fileExists(atPath: oldURL.path) else {
            sealed.keyBuffer.zeroize()
            throw WorkspaceSessionError.staleCryptoOperation
        }
        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            sealed.keyBuffer.zeroize()
            throw WorkspaceSessionError.targetFileAlreadyExists(targetURL.lastPathComponent)
        }

        var didWriteTarget = false
        var didVerifyTarget = false
        do {
            try MarkdownDocument.saveData(sealed.armoredData, to: targetURL)
            didWriteTarget = true
            let reloadedData = try MarkdownDocument.loadData(from: targetURL)
            let verified = try EncryptedNoteCodec.open(armoredData: reloadedData, keyBuffer: sealed.keyBuffer)
            guard verified.plaintext == plaintextSnapshot else {
                throw EncryptedNoteError.cryptoFailure
            }
            didVerifyTarget = true
            // Permanently remove plaintext file instead of moving it to Trash.
            try FileManager.default.removeItem(at: oldURL)
        } catch {
            if didWriteTarget && !didVerifyTarget {
                try? FileManager.default.removeItem(at: targetURL)
            }
            sealed.keyBuffer.zeroize()
            throw error
        }

        onSanitizeEditorAndPreview?()
        keyStore.store(
            keyBuffer: sealed.keyBuffer,
            salt: sealed.salt,
            iterations: EncryptedNoteCodec.defaultIterations,
            for: targetURL
        )
        keyStoreRevision &+= 1
        trackEncryptedURL(targetURL)
        activeFileURL = targetURL
        documentState = .editingEncrypted(targetURL)
        text = plaintextSnapshot
        isDirty = false
        isInitialUntitledTemplate = false
        unlockErrorMessage = nil
        externalDeletionAlertFileName = nil
        stateRevision &+= 1
        folderTree.refresh()
        userDidInteract()
        return targetURL
    }

    func changePasswordForEncryptedNote(
        at url: URL,
        currentPassword: String,
        newPassword: String
    ) async throws {
        let normalizedURL = standardized(url)
        guard UTType.workspaceFileKind(for: normalizedURL) == .encryptedNote else {
            throw WorkspaceSessionError.notAnEncryptedDocument
        }
        guard beginCryptoOperation() else {
            throw WorkspaceSessionError.cryptoOperationInProgress
        }
        defer { endCryptoOperation() }

        let isActiveEditing: Bool
        if case .editingEncrypted(let currentURL) = documentState, isSamePath(currentURL, normalizedURL) {
            isActiveEditing = true
            if isDirty {
                try saveActiveDocument()
            }
        } else {
            isActiveEditing = false
        }

        let wasUnlocked = keyStore.isUnlocked(normalizedURL)
        let startLockGeneration = lockGeneration
        let startStateRevision = stateRevision
        let armoredData = try MarkdownDocument.loadData(from: normalizedURL)
        let sourcePlaintextOverride = isActiveEditing ? text : nil

        let rekeyed = try await Task.detached(priority: .userInitiated) {
            let unlocked = try EncryptedNoteCodec.open(armoredData: armoredData, password: currentPassword)
            defer { unlocked.keyBuffer.zeroize() }
            let plaintextToSeal = sourcePlaintextOverride ?? unlocked.plaintext
            return try EncryptedNoteCodec.seal(plaintext: plaintextToSeal, password: newPassword)
        }.value

        guard lockGeneration == startLockGeneration,
              stateRevision == startStateRevision,
              FileManager.default.fileExists(atPath: normalizedURL.path) else {
            rekeyed.keyBuffer.zeroize()
            throw WorkspaceSessionError.staleCryptoOperation
        }
        if isActiveEditing {
            guard case .editingEncrypted(let currentURL) = documentState,
                  isSamePath(currentURL, normalizedURL) else {
                rekeyed.keyBuffer.zeroize()
                throw WorkspaceSessionError.staleCryptoOperation
            }
        }

        do {
            try MarkdownDocument.saveData(rekeyed.armoredData, to: normalizedURL)
        } catch {
            rekeyed.keyBuffer.zeroize()
            throw error
        }

        if lockGeneration == startLockGeneration && (wasUnlocked || isActiveEditing) {
            keyStore.store(
                keyBuffer: rekeyed.keyBuffer,
                salt: rekeyed.salt,
                iterations: EncryptedNoteCodec.defaultIterations,
                for: normalizedURL
            )
            keyStoreRevision &+= 1
            trackEncryptedURL(normalizedURL)
        } else {
            rekeyed.keyBuffer.zeroize()
        }

        if isActiveEditing && lockGeneration == startLockGeneration && stateRevision == startStateRevision {
            isDirty = false
            unlockErrorMessage = nil
            stateRevision &+= 1
        }
        userDidInteract()
    }

    func removeEncryptionPermanently(at url: URL, password: String) async throws -> URL {
        let normalizedURL = standardized(url)
        guard UTType.workspaceFileKind(for: normalizedURL) == .encryptedNote else {
            throw WorkspaceSessionError.notAnEncryptedDocument
        }

        let targetURL = normalizedURL.deletingPathExtension().appendingPathExtension("md").standardizedFileURL
        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            throw WorkspaceSessionError.targetFileAlreadyExists(targetURL.lastPathComponent)
        }
        guard beginCryptoOperation() else {
            throw WorkspaceSessionError.cryptoOperationInProgress
        }
        defer { endCryptoOperation() }

        let isActive = activeFileURL.map { isSamePath($0, normalizedURL) } ?? false
        let isActiveEncrypted: Bool
        if case .editingEncrypted(let currentURL) = documentState, isSamePath(currentURL, normalizedURL) {
            isActiveEncrypted = true
            if isDirty {
                try saveActiveDocument()
            }
        } else {
            isActiveEncrypted = false
        }

        let startLockGeneration = lockGeneration
        let startStateRevision = stateRevision
        let armoredData = try MarkdownDocument.loadData(from: normalizedURL)

        let decryptedPlaintext = try await Task.detached(priority: .userInitiated) {
            let unlocked = try EncryptedNoteCodec.open(armoredData: armoredData, password: password)
            defer { unlocked.keyBuffer.zeroize() }
            return unlocked.plaintext
        }.value

        guard lockGeneration == startLockGeneration,
              stateRevision == startStateRevision,
              FileManager.default.fileExists(atPath: normalizedURL.path) else {
            throw WorkspaceSessionError.staleCryptoOperation
        }
        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            throw WorkspaceSessionError.targetFileAlreadyExists(targetURL.lastPathComponent)
        }
        if isActive {
            guard let currentURL = activeFileURL,
                  isSamePath(currentURL, normalizedURL) else {
                throw WorkspaceSessionError.staleCryptoOperation
            }
        }

        try MarkdownDocument.saveText(decryptedPlaintext, to: targetURL)
        try FileManager.default.removeItem(at: normalizedURL)

        lockKeyAndUntrack(for: normalizedURL)

        if isActiveEncrypted || isActive {
            onSanitizeEditorAndPreview?()
            activeFileURL = targetURL
            documentState = .editingPlaintext
            text = decryptedPlaintext
            isDirty = false
            isInitialUntitledTemplate = false
            unlockErrorMessage = nil
            externalDeletionAlertFileName = nil
            stateRevision &+= 1
        }

        folderTree.refresh()
        userDidInteract()
        return targetURL
    }

    // MARK: - File System Transitions

    func handleItemRenamed(from oldURL: URL, to newURL: URL) {
        let normalizedOld = standardized(oldURL)
        let normalizedNew = standardized(newURL)

        let existingTracked = trackedEncryptedURLs
        var updatedTracked: Set<URL> = []
        for trackedURL in existingTracked {
            if let migrated = relocatedURL(for: trackedURL, from: normalizedOld, to: normalizedNew) {
                keyStore.migrate(from: trackedURL, to: migrated)
                keyStoreRevision &+= 1
                updatedTracked.insert(migrated)
            } else {
                updatedTracked.insert(trackedURL)
            }
        }
        trackedEncryptedURLs = updatedTracked

        if let current = activeFileURL,
           let migratedActive = relocatedURL(for: current, from: normalizedOld, to: normalizedNew) {
            activeFileURL = migratedActive
            switch documentState {
            case .lockedEncrypted:
                documentState = .lockedEncrypted(migratedActive)
            case .editingEncrypted:
                documentState = .editingEncrypted(migratedActive)
            case .editingPlaintext, .emptyWorkspace:
                break
            }
        }
        stateRevision &+= 1
    }

    func handleItemTrashed(at trashedURL: URL) {
        let normalizedTrashed = standardized(trashedURL)
        var didLockAnyKey = false

        for trackedURL in Array(trackedEncryptedURLs) {
            if relocatedURL(for: trackedURL, from: normalizedTrashed, to: normalizedTrashed) != nil {
                lockKeyAndUntrack(for: trackedURL)
                didLockAnyKey = true
            }
        }
        if keyStore.isUnlocked(normalizedTrashed) {
            keyStore.lock(url: normalizedTrashed)
            keyStoreRevision &+= 1
            didLockAnyKey = true
        }
        if didLockAnyKey {
            lockGeneration &+= 1
        }

        if let current = activeFileURL,
           relocatedURL(for: current, from: normalizedTrashed, to: normalizedTrashed) != nil {
            switch documentState {
            case .editingEncrypted, .lockedEncrypted:
                lockGeneration &+= 1
                onSanitizeEditorAndPreview?()
            case .editingPlaintext, .emptyWorkspace:
                break
            }
            activeFileURL = nil
            documentState = .emptyWorkspace
            text = ""
            isDirty = false
            isInitialUntitledTemplate = false
            unlockErrorMessage = nil
            externalDeletionAlertFileName = nil
        }
        stateRevision &+= 1
    }

    // MARK: - Private Helpers

    private var isEditingEncrypted: Bool {
        if case .editingEncrypted = documentState {
            return true
        }
        return false
    }

    private func beginCryptoOperation() -> Bool {
        guard activeCryptoOperationCount == 0 else {
            return false
        }
        activeCryptoOperationCount += 1
        isPerformingCryptoWork = activeCryptoOperationCount > 0
        return true
    }

    private func endCryptoOperation() {
        activeCryptoOperationCount = max(0, activeCryptoOperationCount - 1)
        isPerformingCryptoWork = activeCryptoOperationCount > 0
    }

    private func sanitizeAndOptionallyLockIfLeavingEncrypted(targetURL: URL?) {
        guard case .editingEncrypted(let previousURL) = documentState else {
            return
        }
        if let targetURL, isSamePath(previousURL, targetURL) {
            return
        }
        onSanitizeEditorAndPreview?()
        if settings.lockOnFileSwitch {
            lockGeneration &+= 1
            lockKeyAndUntrack(for: previousURL)
        }
    }

    private func checkForExternalDeletionOfActiveFile() {
        guard let activeFileURL else { return }
        guard documentState == .editingPlaintext || isEditingEncrypted else { return }
        guard !FileManager.default.fileExists(atPath: activeFileURL.path) else {
            return
        }
        if isDirty {
            externalDeletionAlertFileName = activeFileURL.lastPathComponent
        }
    }

    private func startIdleTimer() {
        idleTimerTask?.cancel()
        idleTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: Self.idleCheckIntervalNanoseconds)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.checkIdleAutoLock(now: Date())
            }
        }
    }

    private func stopActiveRootSecurityScope() {
        activeRootSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeRootSecurityScopedURL = nil
    }

    private func trackEncryptedURL(_ url: URL) {
        trackedEncryptedURLs.insert(standardized(url))
    }

    private func lockKeyAndUntrack(for url: URL) {
        let normalizedURL = standardized(url)
        let wasUnlocked = keyStore.isUnlocked(normalizedURL)
        keyStore.lock(url: normalizedURL)
        if wasUnlocked {
            keyStoreRevision &+= 1
        }
        trackedEncryptedURLs = trackedEncryptedURLs.filter { !isSamePath($0, normalizedURL) }
    }

    private func hasTrackedUnlockedKeys() -> Bool {
        var stillUnlocked: Set<URL> = []
        for url in trackedEncryptedURLs where keyStore.isUnlocked(url) {
            stillUnlocked.insert(url)
        }
        trackedEncryptedURLs = stillUnlocked
        return !stillUnlocked.isEmpty
    }

    private func ensureWritableIfExists(at url: URL) throws {
        let path = url.path
        guard FileManager.default.fileExists(atPath: path) else {
            return
        }
        guard FileManager.default.isWritableFile(atPath: path) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: path])
        }
    }

    private func normalizedEncryptedURL(for url: URL) -> URL {
        let standardizedURL = standardized(url)
        if standardizedURL.pathExtension.lowercased() == "mdenc" {
            return standardizedURL
        }
        if UTType.workspaceFileKind(for: standardizedURL) == .markdownOrText {
            return standardizedURL.deletingPathExtension().appendingPathExtension("mdenc")
        }
        return standardizedURL.appendingPathExtension("mdenc")
    }

    private func standardized(_ url: URL) -> URL {
        url.standardizedFileURL
    }

    private func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func isSamePath(_ lhs: URL, _ rhs: URL) -> Bool {
        canonicalPath(for: lhs) == canonicalPath(for: rhs)
    }

    private func isURL(_ candidate: URL, equalOrInside ancestor: URL) -> Bool {
        let canonicalCandidate = URL(fileURLWithPath: canonicalPath(for: candidate), isDirectory: false)
        let canonicalAncestor = URL(fileURLWithPath: canonicalPath(for: ancestor), isDirectory: false)
        return Self.relativePathComponents(of: canonicalCandidate, inside: canonicalAncestor) != nil
    }

    private func relocatedURL(for candidate: URL, from oldBase: URL, to newBase: URL) -> URL? {
        let standardizedCandidate = standardized(candidate)
        let standardizedOld = standardized(oldBase)
        let standardizedNew = standardized(newBase)
        let isCaseOnlyRename = standardizedOld.path.caseInsensitiveCompare(standardizedNew.path) == .orderedSame
            && standardizedOld.path != standardizedNew.path

        if let relative = Self.relativePathComponents(
            of: standardizedCandidate,
            inside: standardizedOld,
            caseInsensitive: isCaseOnlyRename
        ) {
            return relative.reduce(standardizedNew) { partial, component in
                partial.appendingPathComponent(component)
            }.standardizedFileURL
        }

        let canonicalCandidate = URL(fileURLWithPath: canonicalPath(for: standardizedCandidate), isDirectory: false)
        let canonicalOld = URL(fileURLWithPath: canonicalPath(for: standardizedOld), isDirectory: false)
        if let relative = Self.relativePathComponents(
            of: canonicalCandidate,
            inside: canonicalOld,
            caseInsensitive: isCaseOnlyRename
        ) {
            return relative.reduce(standardizedNew) { partial, component in
                partial.appendingPathComponent(component)
            }.standardizedFileURL
        }

        return nil
    }

    private static func relativePathComponents(
        of target: URL,
        inside ancestor: URL,
        caseInsensitive: Bool = false
    ) -> [String]? {
        let targetComponents = target.standardizedFileURL.pathComponents
        let ancestorComponents = ancestor.standardizedFileURL.pathComponents
        guard targetComponents.count >= ancestorComponents.count else {
            return nil
        }
        let prefixMatches: Bool
        if caseInsensitive {
            prefixMatches = zip(targetComponents.prefix(ancestorComponents.count), ancestorComponents).allSatisfy {
                $0.caseInsensitiveCompare($1) == .orderedSame
            }
        } else {
            prefixMatches = Array(targetComponents.prefix(ancestorComponents.count)) == ancestorComponents
        }
        guard prefixMatches else {
            return nil
        }
        return Array(targetComponents.dropFirst(ancestorComponents.count))
    }
}
