import AppKit
import XCTest
@testable import MDHub

@MainActor
final class WorkspaceWindowManagerTests: XCTestCase {
    private var tempDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settings: AppSettings!
    private var manager: WorkspaceWindowManager!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MDHubWindowManagerTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        suiteName = "WorkspaceWindowManagerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        settings = AppSettings(userDefaults: defaults)
        manager = WorkspaceWindowManager(settings: settings, registersSystemObservers: false, idleTimerScheduler: false)
    }

    override func tearDown() {
        manager?.closeAllWindowsWithoutPrompt()
        manager = nil
        settings = nil
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        super.tearDown()
    }

    func testOpenFolderAndOpenFileReusesCleanInitialWindowAndDeduplicatesExistingWindows() throws {
        let workspaceDir = tempDir.appendingPathComponent("NotesWorkspace", isDirectory: true)
        let outsideDir = tempDir.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let insideNote = workspaceDir.appendingPathComponent("guide.md")
        try MarkdownDocument.saveText("# Guide\n\nInside note body", to: insideNote)

        let outsideEncrypted = outsideDir.appendingPathComponent("secret.mdenc")
        let sealed = try EncryptedNoteCodec.seal(plaintext: "Top secret", password: "test-password-1")
        sealed.keyBuffer.zeroize()
        try MarkdownDocument.saveData(sealed.armoredData, to: outsideEncrypted)

        let initialController = manager.ensureInitialWindowIfNeeded()
        XCTAssertEqual(manager.windowControllers.count, 1)
        XCTAssertTrue(initialController.session.isCleanInitialUntitledSession)

        // Opening a folder reuses the untouched initial window instead of leaving two windows.
        let folderController = manager.openFolder(workspaceDir)
        XCTAssertTrue(folderController === initialController)
        XCTAssertEqual(manager.windowControllers.count, 1)
        XCTAssertEqual(canonicalPath(folderController.session.rootFolderURL), canonicalPath(workspaceDir))
        XCTAssertEqual(folderController.session.documentState, .emptyWorkspace)
        XCTAssertTrue(folderController.session.isSidebarVisible)
        XCTAssertEqual(folderController.session.sidebarTab, .files)

        // Reopening the same folder activates the existing controller.
        let reopenedFolder = manager.openFolder(workspaceDir)
        XCTAssertTrue(reopenedFolder === folderController)
        XCTAssertEqual(manager.windowControllers.count, 1)
        XCTAssertTrue(manager.activeController === folderController)

        // Opening a .md inside the open workspace folder selects it in that existing window.
        let insideController = manager.openFile(insideNote)
        XCTAssertTrue(insideController === folderController)
        XCTAssertEqual(manager.windowControllers.count, 1)
        XCTAssertEqual(canonicalPath(folderController.session.activeFileURL), canonicalPath(insideNote))
        XCTAssertEqual(folderController.session.documentState, .editingPlaintext)
        XCTAssertEqual(folderController.session.text, "# Guide\n\nInside note body")

        // Opening an .mdenc outside the workspace opens a new window in .lockedEncrypted state.
        let outsideController = try XCTUnwrap(manager.openFile(outsideEncrypted))
        XCTAssertFalse(outsideController === folderController)
        XCTAssertEqual(manager.windowControllers.count, 2)
        guard case .lockedEncrypted(let lockedURL) = outsideController.session.documentState else {
            return XCTFail("Expected .lockedEncrypted state, got \(outsideController.session.documentState)")
        }
        XCTAssertEqual(canonicalPath(lockedURL), canonicalPath(outsideEncrypted))
        XCTAssertEqual(outsideController.session.text, "")
        XCTAssertFalse(outsideController.session.isDirty)
    }

    func testManagedWindowsDisableStateRestorationAndSyncRepresentedURLAndEditedFlag() async throws {
        settings.windowTabbingPreference = .alwaysTabs

        let noteURL = tempDir.appendingPathComponent("tracked.md")
        try MarkdownDocument.saveText("Initial body", to: noteURL)

        let controller = manager.createNewPlainNoteWindow()
        let window = try XCTUnwrap(controller.window)

        XCTAssertFalse(window.isRestorable)
        XCTAssertEqual(window.tabbingMode, .preferred)
        XCTAssertNil(window.representedURL)
        XCTAssertFalse(window.isDocumentEdited)

        settings.windowTabbingPreference = .alwaysWindows
        await waitForMainRunLoop()
        XCTAssertEqual(window.tabbingMode, .disallowed)

        let openedController = try XCTUnwrap(manager.openFile(noteURL))
        XCTAssertTrue(openedController === controller)
        await waitForMainRunLoop()
        XCTAssertEqual(canonicalPath(window.representedURL), canonicalPath(noteURL))
        XCTAssertFalse(window.isDocumentEdited)

        controller.session.updateEditorText("Modified body")
        await waitForMainRunLoop()
        XCTAssertTrue(controller.session.isDirty)
        XCTAssertTrue(window.isDocumentEdited)

        XCTAssertTrue(controller.performSave())
        await waitForMainRunLoop()
        XCTAssertFalse(controller.session.isDirty)
        XCTAssertFalse(window.isDocumentEdited)
        XCTAssertEqual(try MarkdownDocument.loadText(from: noteURL), "Modified body")

        controller.session.startNewUntitledPlainNote()
        await waitForMainRunLoop()
        XCTAssertNil(window.representedURL)
        XCTAssertFalse(window.isDocumentEdited)
    }

    func testLockAllWindowsImmediatelySavesDirtyCiphertextAndLocksAcrossMultipleWindows() async throws {
        let secretURL1 = tempDir.appendingPathComponent("secret-1.mdenc")
        let secretURL2 = tempDir.appendingPathComponent("secret-2.mdenc")

        let sealed1 = try EncryptedNoteCodec.seal(plaintext: "Original 1", password: "password-one")
        sealed1.keyBuffer.zeroize()
        try MarkdownDocument.saveData(sealed1.armoredData, to: secretURL1)

        let sealed2 = try EncryptedNoteCodec.seal(plaintext: "Original 2", password: "password-two")
        sealed2.keyBuffer.zeroize()
        try MarkdownDocument.saveData(sealed2.armoredData, to: secretURL2)

        let controller1 = try XCTUnwrap(manager.openFile(secretURL1))
        let controller2 = try XCTUnwrap(manager.openFile(secretURL2))
        XCTAssertFalse(controller1 === controller2)
        XCTAssertEqual(manager.windowControllers.count, 2)

        var sanitizeCount1 = 0
        var sanitizeCount2 = 0
        controller1.session.onSanitizeEditorAndPreview = { sanitizeCount1 += 1 }
        controller2.session.onSanitizeEditorAndPreview = { sanitizeCount2 += 1 }

        let unlocked1 = await controller1.session.unlockActiveNote(password: "password-one")
        let unlocked2 = await controller2.session.unlockActiveNote(password: "password-two")
        XCTAssertTrue(unlocked1)
        XCTAssertTrue(unlocked2)

        controller1.session.updateEditorText("Updated Secret 1")
        controller2.session.updateEditorText("Updated Secret 2")
        XCTAssertTrue(controller1.session.isDirty)
        XCTAssertTrue(controller2.session.isDirty)

        manager.lockAllWindowsImmediately()
        await waitForMainRunLoop()

        XCTAssertGreaterThanOrEqual(sanitizeCount1, 1)
        XCTAssertGreaterThanOrEqual(sanitizeCount2, 1)

        guard case .lockedEncrypted(let locked1) = controller1.session.documentState,
              case .lockedEncrypted(let locked2) = controller2.session.documentState else {
            return XCTFail("Expected both windows to transition to .lockedEncrypted")
        }
        XCTAssertEqual(canonicalPath(locked1), canonicalPath(secretURL1))
        XCTAssertEqual(canonicalPath(locked2), canonicalPath(secretURL2))
        XCTAssertEqual(controller1.session.text, "")
        XCTAssertEqual(controller2.session.text, "")
        XCTAssertFalse(controller1.session.isDirty)
        XCTAssertFalse(controller2.session.isDirty)
        XCTAssertFalse(controller1.session.keyStore.isUnlocked(secretURL1))
        XCTAssertFalse(controller2.session.keyStore.isUnlocked(secretURL2))
        XCTAssertEqual(controller1.window?.isDocumentEdited, false)
        XCTAssertEqual(controller2.window?.isDocumentEdited, false)

        let reopened1 = try EncryptedNoteCodec.open(
            armoredData: try MarkdownDocument.loadData(from: secretURL1),
            password: "password-one"
        )
        defer { reopened1.keyBuffer.zeroize() }
        XCTAssertEqual(reopened1.plaintext, "Updated Secret 1")

        let reopened2 = try EncryptedNoteCodec.open(
            armoredData: try MarkdownDocument.loadData(from: secretURL2),
            password: "password-two"
        )
        defer { reopened2.keyBuffer.zeroize() }
        XCTAssertEqual(reopened2.plaintext, "Updated Secret 2")
    }

    func testSingleFileDirtyEncryptedNoteDontSaveClosesWithoutOverwritingCiphertext() async throws {
        let secretURL = tempDir.appendingPathComponent("single-secret.mdenc")
        let sealed = try EncryptedNoteCodec.seal(plaintext: "Original Secret", password: "secret-password")
        sealed.keyBuffer.zeroize()
        try MarkdownDocument.saveData(sealed.armoredData, to: secretURL)

        let controller = try XCTUnwrap(manager.openFile(secretURL))
        let window = try XCTUnwrap(controller.window)

        let unlocked = await controller.session.unlockActiveNote(password: "secret-password")
        XCTAssertTrue(unlocked)

        var sanitizerCalls = 0
        controller.setEditorSanitizer {
            sanitizerCalls += 1
        }

        controller.session.updateEditorText("Discarded Secret")
        XCTAssertTrue(controller.session.isDirty)
        controller.closeSaveDecisionHandler = { .dontSave }

        let shouldCloseImmediately = controller.windowShouldClose(window)
        XCTAssertFalse(shouldCloseImmediately)

        for _ in 0..<40 where !manager.windowControllers.isEmpty {
            await waitForMainRunLoop()
        }

        XCTAssertTrue(manager.windowControllers.isEmpty)
        XCTAssertGreaterThanOrEqual(sanitizerCalls, 1)
        guard case .lockedEncrypted(let lockedURL) = controller.session.documentState else {
            return XCTFail("Expected .lockedEncrypted state after Don't Save close")
        }
        XCTAssertEqual(canonicalPath(lockedURL), canonicalPath(secretURL))
        XCTAssertEqual(controller.session.text, "")
        XCTAssertFalse(controller.session.isDirty)
        XCTAssertFalse(controller.session.keyStore.isUnlocked(secretURL))

        let reopened = try EncryptedNoteCodec.open(
            armoredData: try MarkdownDocument.loadData(from: secretURL),
            password: "secret-password"
        )
        defer { reopened.keyBuffer.zeroize() }
        XCTAssertEqual(reopened.plaintext, "Original Secret")
    }

    func testFolderWorkspaceDirtyEncryptedNoteAutoSavesAndSanitizesOnClose() async throws {
        let workspaceDir = tempDir.appendingPathComponent("CloseWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceDir, withIntermediateDirectories: true)

        let secretURL = workspaceDir.appendingPathComponent("workspace-secret.mdenc")
        let sealed = try EncryptedNoteCodec.seal(plaintext: "Workspace Original", password: "workspace-password")
        sealed.keyBuffer.zeroize()
        try MarkdownDocument.saveData(sealed.armoredData, to: secretURL)

        let controller = manager.openFolder(workspaceDir)
        let window = try XCTUnwrap(controller.window)

        let opened = try XCTUnwrap(manager.openFile(secretURL))
        XCTAssertTrue(opened === controller)

        let unlocked = await controller.session.unlockActiveNote(password: "workspace-password")
        XCTAssertTrue(unlocked)

        var sanitizerCalls = 0
        controller.setEditorSanitizer {
            sanitizerCalls += 1
        }

        controller.session.updateEditorText("Saved Workspace Secret")
        XCTAssertTrue(controller.session.isDirty)

        XCTAssertTrue(controller.windowShouldClose(window))
        XCTAssertGreaterThanOrEqual(sanitizerCalls, 1)
        guard case .lockedEncrypted(let lockedURL) = controller.session.documentState else {
            return XCTFail("Expected .lockedEncrypted state after workspace close")
        }
        XCTAssertEqual(canonicalPath(lockedURL), canonicalPath(secretURL))
        XCTAssertEqual(controller.session.text, "")
        XCTAssertFalse(controller.session.isDirty)
        XCTAssertFalse(controller.session.keyStore.isUnlocked(secretURL))

        let reopened = try EncryptedNoteCodec.open(
            armoredData: try MarkdownDocument.loadData(from: secretURL),
            password: "workspace-password"
        )
        defer { reopened.keyBuffer.zeroize() }
        XCTAssertEqual(reopened.plaintext, "Saved Workspace Secret")
    }

    func testOpenFileRoutesImportableDocxInWorkspaceToWorkspaceSelectionHandler() throws {
        let workspaceDir = tempDir.appendingPathComponent("ImportWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceDir, withIntermediateDirectories: true)
        let docxURL = workspaceDir.appendingPathComponent("spec.docx")
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: docxURL)

        let controller = manager.openFolder(workspaceDir)
        var routedURL: URL?
        controller.onRequestSelectWorkspaceFile = { url in
            routedURL = url
        }

        let result = manager.openFile(docxURL)
        XCTAssertTrue(result === controller)
        XCTAssertEqual(canonicalPath(routedURL), canonicalPath(docxURL))
        XCTAssertEqual(controller.session.documentState, .emptyWorkspace)
    }

    func testMultiWindowTerminateDontSaveThenCancelPreservesFirstWindowDirtyEdits() async throws {
        let secretURL1 = tempDir.appendingPathComponent("quit-secret-1.mdenc")
        let secretURL2 = tempDir.appendingPathComponent("quit-secret-2.mdenc")

        let sealed1 = try EncryptedNoteCodec.seal(plaintext: "Disk Original 1", password: "pw-1")
        sealed1.keyBuffer.zeroize()
        try MarkdownDocument.saveData(sealed1.armoredData, to: secretURL1)

        let sealed2 = try EncryptedNoteCodec.seal(plaintext: "Disk Original 2", password: "pw-2")
        sealed2.keyBuffer.zeroize()
        try MarkdownDocument.saveData(sealed2.armoredData, to: secretURL2)

        let controller1 = try XCTUnwrap(manager.openFile(secretURL1))
        let controller2 = try XCTUnwrap(manager.openFile(secretURL2))

        let unlocked1 = await controller1.session.unlockActiveNote(password: "pw-1")
        let unlocked2 = await controller2.session.unlockActiveNote(password: "pw-2")
        XCTAssertTrue(unlocked1)
        XCTAssertTrue(unlocked2)

        controller1.session.updateEditorText("Unsaved Edits 1")
        controller2.session.updateEditorText("Unsaved Edits 2")

        let window2Prompted = expectation(description: "Second window close prompt runs")
        controller1.closeSaveDecisionHandler = { .dontSave }
        controller2.closeSaveDecisionHandler = {
            window2Prompted.fulfill()
            return .cancel
        }

        let reply = manager.handleApplicationShouldTerminate(NSApp)
        XCTAssertEqual(reply, .terminateLater)
        await fulfillment(of: [window2Prompted], timeout: 2.0)
        await waitForMainRunLoop()

        // Window 1 must remain unlocked with its dirty edits completely intact.
        XCTAssertEqual(controller1.session.documentState, .editingEncrypted(secretURL1.standardizedFileURL))
        XCTAssertEqual(controller1.session.text, "Unsaved Edits 1")
        XCTAssertTrue(controller1.session.isDirty)
        XCTAssertTrue(controller1.session.keyStore.isUnlocked(secretURL1))

        XCTAssertEqual(controller2.session.documentState, .editingEncrypted(secretURL2.standardizedFileURL))
        XCTAssertEqual(controller2.session.text, "Unsaved Edits 2")
        XCTAssertTrue(controller2.session.isDirty)
        XCTAssertTrue(controller2.session.keyStore.isUnlocked(secretURL2))
    }

    func testBatchOpenURLsQueuesPendingDocxSelectionUntilHandlerAttaches() throws {
        let workspaceDir = tempDir.appendingPathComponent("BatchOpenWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceDir, withIntermediateDirectories: true)
        let docxURL = workspaceDir.appendingPathComponent("report.docx")
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: docxURL)

        let controller = manager.openFolder(workspaceDir)
        // Simulate batch openURLs([folderURL, docxURL]) arriving before ContentView.onAppear wires the handler.
        controller.onRequestSelectWorkspaceFile = nil
        manager.openURLs([workspaceDir, docxURL])

        XCTAssertEqual(canonicalPath(controller.session.rootFolderURL), canonicalPath(workspaceDir))
        let pending = controller.consumePendingWorkspaceFileSelection()
        XCTAssertEqual(canonicalPath(pending), canonicalPath(docxURL))
        XCTAssertNil(controller.consumePendingWorkspaceFileSelection())
    }

    private func canonicalPath(_ url: URL?) -> String? {
        url?.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func waitForMainRunLoop() async {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 50_000_000)
        await Task.yield()
    }
}
