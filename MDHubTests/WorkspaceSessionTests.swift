import Combine
import Darwin
import Foundation
import XCTest
@testable import MDHub

@MainActor
final class WorkspaceSessionTests: XCTestCase {
    private let armorBegin = "-----BEGIN MDHUB ENCRYPTED NOTE-----"

    private var tempRoot: URL!
    private var defaultsSuiteName: String!
    private var userDefaults: UserDefaults!
    private var settings: AppSettings!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MDHubWorkspaceSessionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        defaultsSuiteName = "io.github.rc-bellergy.mdhub.tests.workspace-session.\(UUID().uuidString)"
        userDefaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
        userDefaults.removePersistentDomain(forName: defaultsSuiteName)
        settings = AppSettings(userDefaults: userDefaults)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            // Ensure any chmod 0444 test fixtures are writable before cleanup.
            if let enumerator = FileManager.default.enumerator(at: tempRoot, includingPropertiesForKeys: nil) {
                for case let fileURL as URL in enumerator {
                    _ = chmod(fileURL.path, 0o644)
                }
            }
            try? FileManager.default.removeItem(at: tempRoot)
        }
        if let defaultsSuiteName {
            userDefaults?.removePersistentDomain(forName: defaultsSuiteName)
        }
        settings = nil
        userDefaults = nil
        defaultsSuiteName = nil
        tempRoot = nil
        try super.tearDownWithError()
    }

    func testCreateNewEncryptedNoteWritesOnlyCiphertextFromByteZeroAndSavesRotateNonce() async throws {
        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        let secretURL = tempRoot.appendingPathComponent("secret.mdenc")
        let copyURL = tempRoot.appendingPathComponent("copy.mdenc")
        let initialPlaintext = "UNIQUE_INITIAL_SECRET_ALPHA"
        let updatedPlaintext = "UNIQUE_UPDATED_SECRET_BETA"
        let password = "strong-passphrase-1!"

        try await session.createNewEncryptedNote(at: secretURL, password: password, initialText: initialPlaintext)

        XCTAssertEqual(session.activeFileURL, secretURL.standardizedFileURL)
        XCTAssertEqual(session.documentState, .editingEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(session.text, initialPlaintext)
        XCTAssertFalse(session.isDirty)
        XCTAssertTrue(session.keyStore.isUnlocked(secretURL))

        let initialDiskBytes = try Data(contentsOf: secretURL)
        let initialDiskText = try XCTUnwrap(String(data: initialDiskBytes, encoding: .utf8))
        XCTAssertTrue(initialDiskText.hasPrefix(armorBegin))
        XCTAssertFalse(initialDiskText.contains(initialPlaintext))

        session.updateEditorText(updatedPlaintext)
        XCTAssertTrue(session.isDirty)
        try session.saveActiveDocument()
        XCTAssertFalse(session.isDirty)

        let savedDiskBytes = try Data(contentsOf: secretURL)
        let savedDiskText = try XCTUnwrap(String(data: savedDiskBytes, encoding: .utf8))
        XCTAssertTrue(savedDiskText.hasPrefix(armorBegin))
        XCTAssertFalse(savedDiskText.contains(initialPlaintext))
        XCTAssertFalse(savedDiskText.contains(updatedPlaintext))
        XCTAssertNotEqual(initialDiskBytes, savedDiskBytes)

        try session.saveActiveDocumentAs(to: copyURL)
        XCTAssertEqual(session.activeFileURL, copyURL.standardizedFileURL)
        XCTAssertEqual(session.documentState, .editingEncrypted(copyURL.standardizedFileURL))
        XCTAssertFalse(session.isDirty)
        XCTAssertTrue(session.keyStore.isUnlocked(copyURL))

        let copyDiskBytes = try Data(contentsOf: copyURL)
        let copyDiskText = try XCTUnwrap(String(data: copyDiskBytes, encoding: .utf8))
        XCTAssertTrue(copyDiskText.hasPrefix(armorBegin))
        XCTAssertFalse(copyDiskText.contains(updatedPlaintext))
        XCTAssertNotEqual(savedDiskBytes, copyDiskBytes)

        // Locking the original file must not zeroize the copy's independent key buffer.
        try session.lockNote(at: secretURL)
        XCTAssertFalse(session.keyStore.isUnlocked(secretURL))
        XCTAssertTrue(session.keyStore.isUnlocked(copyURL))

        // Verify both files open as locked in a fresh session and decrypt cleanly.
        let freshForOriginal = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        try freshForOriginal.openSingleFile(secretURL)
        XCTAssertEqual(freshForOriginal.documentState, .lockedEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(freshForOriginal.text, "")
        let unlockedOriginal = await freshForOriginal.unlockActiveNote(password: password)
        XCTAssertTrue(unlockedOriginal)
        XCTAssertEqual(freshForOriginal.documentState, .editingEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(freshForOriginal.text, updatedPlaintext)

        let freshForCopy = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        try freshForCopy.openSingleFile(copyURL)
        XCTAssertEqual(freshForCopy.documentState, .lockedEncrypted(copyURL.standardizedFileURL))
        let unlockedCopy = await freshForCopy.unlockActiveNote(password: password)
        XCTAssertTrue(unlockedCopy)
        XCTAssertEqual(freshForCopy.documentState, .editingEncrypted(copyURL.standardizedFileURL))
        XCTAssertEqual(freshForCopy.text, updatedPlaintext)
    }

    func testEncryptActivePlaintextNoteDeletesOriginalWithoutTrashAndAbortsOnCollision() async throws {
        let draftURL = tempRoot.appendingPathComponent("draft.md")
        let expectedEncryptedURL = tempRoot.appendingPathComponent("draft.mdenc")
        let originalContent = "# Draft"
        let editedContent = "# Final Secret Draft\n\nSensitive body content."
        let password = "convert-password-42"

        try Data(originalContent.utf8).write(to: draftURL)

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        var sanitizeCount = 0
        session.onSanitizeEditorAndPreview = {
            sanitizeCount += 1
        }

        try session.openSingleFile(draftURL)
        XCTAssertEqual(session.documentState, .editingPlaintext)
        session.updateEditorText(editedContent)
        XCTAssertTrue(session.isDirty)

        let createdURL = try await session.encryptActivePlaintextNote(password: password)
        XCTAssertEqual(createdURL, expectedEncryptedURL.standardizedFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: draftURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedEncryptedURL.path))
        XCTAssertEqual(sanitizeCount, 1)
        XCTAssertEqual(session.activeFileURL, expectedEncryptedURL.standardizedFileURL)
        XCTAssertEqual(session.documentState, .editingEncrypted(expectedEncryptedURL.standardizedFileURL))
        XCTAssertEqual(session.text, editedContent)
        XCTAssertFalse(session.isDirty)

        let encryptedDiskData = try Data(contentsOf: expectedEncryptedURL)
        let encryptedDiskText = try XCTUnwrap(String(data: encryptedDiskData, encoding: .utf8))
        XCTAssertTrue(encryptedDiskText.hasPrefix(armorBegin))
        XCTAssertFalse(encryptedDiskText.contains(editedContent))
        let decrypted = try EncryptedNoteCodec.open(armoredData: encryptedDiskData, password: password)
        defer { decrypted.keyBuffer.zeroize() }
        XCTAssertEqual(decrypted.plaintext, editedContent)

        // Collision case: if draft.mdenc already exists, abort and leave draft.md intact.
        let collisionDraftURL = tempRoot.appendingPathComponent("collision.md")
        let collisionTargetURL = tempRoot.appendingPathComponent("collision.mdenc")
        try Data("plain intact".utf8).write(to: collisionDraftURL)
        try Data("existing encrypted payload".utf8).write(to: collisionTargetURL)

        let collisionSession = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        var collisionSanitizeCount = 0
        collisionSession.onSanitizeEditorAndPreview = {
            collisionSanitizeCount += 1
        }
        try collisionSession.openSingleFile(collisionDraftURL)
        collisionSession.updateEditorText("edited plain intact")

        do {
            _ = try await collisionSession.encryptActivePlaintextNote(password: password)
            XCTFail("Expected targetFileAlreadyExists error")
        } catch let error as WorkspaceSessionError {
            XCTAssertEqual(error, .targetFileAlreadyExists("collision.mdenc"))
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: collisionDraftURL.path))
        XCTAssertEqual(try String(contentsOf: collisionDraftURL, encoding: .utf8), "plain intact")
        XCTAssertEqual(try String(contentsOf: collisionTargetURL, encoding: .utf8), "existing encrypted payload")
        XCTAssertEqual(collisionSanitizeCount, 0)
        XCTAssertEqual(collisionSession.activeFileURL, collisionDraftURL.standardizedFileURL)
        XCTAssertEqual(collisionSession.documentState, .editingPlaintext)
        XCTAssertTrue(collisionSession.isDirty)
    }

    func testWrongPasswordKeepsLockedStateAndPreservesDiskCiphertext() async throws {
        let secretURL = tempRoot.appendingPathComponent("vault.mdenc")
        let password = "correct-password"
        let plaintext = "Vault contents remain locked on wrong password."
        let sealed = try EncryptedNoteCodec.seal(plaintext: plaintext, password: password)
        defer { sealed.keyBuffer.zeroize() }
        try sealed.armoredData.write(to: secretURL)

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        try session.openSingleFile(secretURL)
        XCTAssertEqual(session.documentState, .lockedEncrypted(secretURL.standardizedFileURL))

        let wrongResult = await session.unlockActiveNote(password: "wrong")
        XCTAssertFalse(wrongResult)
        XCTAssertEqual(session.documentState, .lockedEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(session.text, "")
        XCTAssertNotNil(session.unlockErrorMessage)
        XCTAssertFalse(session.keyStore.isUnlocked(secretURL))
        XCTAssertEqual(try Data(contentsOf: secretURL), sealed.armoredData)

        let rightResult = await session.unlockActiveNote(password: password)
        XCTAssertTrue(rightResult)
        XCTAssertEqual(session.documentState, .editingEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(session.text, plaintext)
        XCTAssertNil(session.unlockErrorMessage)
        XCTAssertTrue(session.keyStore.isUnlocked(secretURL))
    }

    func testSelectFileInWorkspaceAutoSavesDirtyNotesSanitizesAndRespectsLockOnSwitch() async throws {
        let secretURL = tempRoot.appendingPathComponent("secret.mdenc")
        let readmeURL = tempRoot.appendingPathComponent("readme.md")
        let password = "switch-password"

        try Data("# Readme".utf8).write(to: readmeURL)
        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        var sanitizeCount = 0
        session.onSanitizeEditorAndPreview = {
            sanitizeCount += 1
        }

        // Open folder first while clean initial untitled session -> transitions to .emptyWorkspace and .files tab.
        session.openFolder(tempRoot)
        XCTAssertEqual(session.documentState, .emptyWorkspace)
        XCTAssertEqual(session.text, "")
        XCTAssertTrue(session.isSidebarVisible)
        XCTAssertEqual(session.sidebarTab, .files)

        // Case 1: lockOnFileSwitch = false
        settings.lockOnFileSwitch = false
        try await session.createNewEncryptedNote(at: secretURL, password: password, initialText: "v1")
        session.updateEditorText("v2-autosaved")

        let kindToReadme = try await session.selectFileInWorkspace(readmeURL)
        XCTAssertEqual(kindToReadme, .markdownOrText)
        XCTAssertEqual(sanitizeCount, 1)
        XCTAssertEqual(session.activeFileURL, readmeURL.standardizedFileURL)
        XCTAssertEqual(session.documentState, .editingPlaintext)
        XCTAssertEqual(session.text, "# Readme")
        XCTAssertTrue(session.keyStore.isUnlocked(secretURL))

        let v2Disk = try EncryptedNoteCodec.open(armoredData: Data(contentsOf: secretURL), password: password)
        defer { v2Disk.keyBuffer.zeroize() }
        XCTAssertEqual(v2Disk.plaintext, "v2-autosaved")

        let kindBackUnlocked = try await session.selectFileInWorkspace(secretURL)
        XCTAssertEqual(kindBackUnlocked, .encryptedNote)
        XCTAssertEqual(session.documentState, .editingEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(session.text, "v2-autosaved")

        // Case 2: lockOnFileSwitch = true
        settings.lockOnFileSwitch = true
        session.updateEditorText("v3-autosaved-and-locked")

        _ = try await session.selectFileInWorkspace(readmeURL)
        XCTAssertEqual(sanitizeCount, 2)
        XCTAssertFalse(session.keyStore.isUnlocked(secretURL))

        let v3Disk = try EncryptedNoteCodec.open(armoredData: Data(contentsOf: secretURL), password: password)
        defer { v3Disk.keyBuffer.zeroize() }
        XCTAssertEqual(v3Disk.plaintext, "v3-autosaved-and-locked")

        _ = try await session.selectFileInWorkspace(secretURL)
        XCTAssertEqual(session.documentState, .lockedEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(session.text, "")
        XCTAssertEqual(sanitizeCount, 3)

        // Case 3: Read-only .mdenc save failure must abort switch and preserve dirty state.
        let unlocked = await session.unlockActiveNote(password: password)
        XCTAssertTrue(unlocked)
        session.updateEditorText("v4-unsaved-readonly")
        XCTAssertEqual(chmod(secretURL.path, 0o444), 0)
        defer { _ = chmod(secretURL.path, 0o644) }

        do {
            _ = try await session.selectFileInWorkspace(readmeURL)
            XCTFail("Expected saving read-only encrypted note to fail")
        } catch {
            // Expected write error on read-only file.
        }

        XCTAssertEqual(session.activeFileURL, secretURL.standardizedFileURL)
        XCTAssertEqual(session.documentState, .editingEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(session.text, "v4-unsaved-readonly")
        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(sanitizeCount, 3)
    }

    func testChangePasswordAndRemoveEncryptionPermanently() async throws {
        let secretURL = tempRoot.appendingPathComponent("secret.mdenc")
        let plainURL = tempRoot.appendingPathComponent("secret.md")
        let oldPassword = "old-password"
        let newPassword = "new-password"
        let content = "# Confidential Plan\n\nKeep private."

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        var sanitizeCount = 0
        session.onSanitizeEditorAndPreview = {
            sanitizeCount += 1
        }
        try await session.createNewEncryptedNote(at: secretURL, password: oldPassword, initialText: content)

        // Reject wrong current password.
        do {
            try await session.changePasswordForEncryptedNote(
                at: secretURL,
                currentPassword: "wrong-password",
                newPassword: newPassword
            )
            XCTFail("Expected authenticationFailed for wrong current password")
        } catch let error as EncryptedNoteError {
            XCTAssertEqual(error, .authenticationFailed)
        }

        // Valid change password invalidates old password and unlocks with new password.
        try await session.changePasswordForEncryptedNote(
            at: secretURL,
            currentPassword: oldPassword,
            newPassword: newPassword
        )
        let dataAfterChange = try Data(contentsOf: secretURL)
        XCTAssertThrowsError(try EncryptedNoteCodec.open(armoredData: dataAfterChange, password: oldPassword)) { error in
            XCTAssertEqual(error as? EncryptedNoteError, .authenticationFailed)
        }
        let openedWithNew = try EncryptedNoteCodec.open(armoredData: dataAfterChange, password: newPassword)
        defer { openedWithNew.keyBuffer.zeroize() }
        XCTAssertEqual(openedWithNew.plaintext, content)
        XCTAssertTrue(session.keyStore.isUnlocked(secretURL))

        // Permanently remove encryption.
        let resultingURL = try await session.removeEncryptionPermanently(at: secretURL, password: newPassword)
        XCTAssertEqual(resultingURL, plainURL.standardizedFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secretURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: plainURL.path))
        XCTAssertEqual(try String(contentsOf: plainURL, encoding: .utf8), content)
        XCTAssertFalse(session.keyStore.isUnlocked(secretURL))
        XCTAssertEqual(session.activeFileURL, plainURL.standardizedFileURL)
        XCTAssertEqual(session.documentState, .editingPlaintext)
        XCTAssertEqual(session.text, content)
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(sanitizeCount, 1)
    }

    func testIdleAutoLockAndRenameOrTrashActiveEncryptedNote() async throws {
        let secretURL = tempRoot.appendingPathComponent("note.mdenc")
        let renamedURL = tempRoot.appendingPathComponent("renamed-note.mdenc")
        let password = "idle-lock-password"

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        settings.autoLockInterval = .oneMinute
        var sanitizeCount = 0
        session.onSanitizeEditorAndPreview = {
            sanitizeCount += 1
        }

        try await session.createNewEncryptedNote(at: secretURL, password: password, initialText: "initial")
        session.updateEditorText("dirty-before-idle-lock")

        // Before threshold: remains unlocked.
        session.checkIdleAutoLock(now: Date().addingTimeInterval(10))
        XCTAssertEqual(session.documentState, .editingEncrypted(secretURL.standardizedFileURL))
        XCTAssertTrue(session.keyStore.isUnlocked(secretURL))

        // Past threshold: auto-saves dirty edits, sanitizes, zeroizes keyStore, locks.
        session.checkIdleAutoLock(now: Date().addingTimeInterval(settings.autoLockInterval.seconds + 5))
        XCTAssertEqual(session.documentState, .lockedEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(session.text, "")
        XCTAssertFalse(session.isDirty)
        XCTAssertFalse(session.keyStore.isUnlocked(secretURL))
        XCTAssertEqual(sanitizeCount, 1)

        let savedOnIdle = try EncryptedNoteCodec.open(armoredData: Data(contentsOf: secretURL), password: password)
        defer { savedOnIdle.keyBuffer.zeroize() }
        XCTAssertEqual(savedOnIdle.plaintext, "dirty-before-idle-lock")

        // Unlock again, rename active encrypted note -> migrates activeFileURL and keyStore.
        let unlocked = await session.unlockActiveNote(password: password)
        XCTAssertTrue(unlocked)
        try FileManager.default.moveItem(at: secretURL, to: renamedURL)
        session.handleItemRenamed(from: secretURL, to: renamedURL)

        XCTAssertEqual(session.activeFileURL, renamedURL.standardizedFileURL)
        XCTAssertEqual(session.documentState, .editingEncrypted(renamedURL.standardizedFileURL))
        XCTAssertFalse(session.keyStore.isUnlocked(secretURL))
        XCTAssertTrue(session.keyStore.isUnlocked(renamedURL))

        // Trash active encrypted note -> sanitizes, wipes buffer/keys, transitions to .emptyWorkspace.
        session.handleItemTrashed(at: renamedURL)
        XCTAssertNil(session.activeFileURL)
        XCTAssertEqual(session.documentState, .emptyWorkspace)
        XCTAssertEqual(session.text, "")
        XCTAssertFalse(session.isDirty)
        XCTAssertFalse(session.keyStore.isUnlocked(renamedURL))
        XCTAssertEqual(sanitizeCount, 2)
    }

    func testLockAllNotesImmediatelyDuringInFlightUnlockPreventsUnlockingAndBlocksReentrancy() async throws {
        let secretURL = tempRoot.appendingPathComponent("inflight.mdenc")
        let password = "inflight-password"
        let sealed = try EncryptedNoteCodec.seal(plaintext: "must stay locked", password: password)
        defer { sealed.keyBuffer.zeroize() }
        try sealed.armoredData.write(to: secretURL)

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        try session.openSingleFile(secretURL)
        XCTAssertEqual(session.documentState, .lockedEncrypted(secretURL.standardizedFileURL))

        let unlockTask = Task {
            await session.unlockActiveNote(password: password)
        }

        // Wait until PBKDF2 work is active on the background task.
        var attempts = 0
        while !session.isPerformingCryptoWork && attempts < 200 {
            attempts += 1
            await Task.yield()
        }
        XCTAssertTrue(session.isPerformingCryptoWork, "Expected unlockActiveNote to enter crypto work state")

        // Concurrent re-entrant unlock must be blocked immediately.
        let concurrentResult = await session.unlockActiveNote(password: password)
        XCTAssertFalse(concurrentResult)
        XCTAssertEqual(
            session.unlockErrorMessage,
            WorkspaceSessionError.cryptoOperationInProgress.localizedDescription
        )

        // Lock while the first PBKDF2 operation is still in flight.
        session.lockAllNotesImmediately()
        let firstResult = await unlockTask.value

        XCTAssertFalse(firstResult)
        XCTAssertEqual(session.documentState, .lockedEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(session.text, "")
        XCTAssertFalse(session.keyStore.isUnlocked(secretURL))
        XCTAssertFalse(session.isPerformingCryptoWork)

        // Also verify lockAllNotesImmediately preserves auto-save failure details while still locking.
        let unlocked = await session.unlockActiveNote(password: password)
        XCTAssertTrue(unlocked)
        session.updateEditorText("unsaved-readonly-edit")
        XCTAssertEqual(chmod(secretURL.path, 0o444), 0)
        defer { _ = chmod(secretURL.path, 0o644) }

        session.lockAllNotesImmediately()
        XCTAssertEqual(session.documentState, .lockedEncrypted(secretURL.standardizedFileURL))
        XCTAssertEqual(session.text, "")
        XCTAssertFalse(session.isDirty)
        XCTAssertFalse(session.keyStore.isUnlocked(secretURL))
        XCTAssertTrue(session.unlockErrorMessage?.contains("Auto-save before lock failed:") == true)
    }

    func testExternalDeletionAlertRecoveryAndReloadFromDisk() async throws {
        let noteURL = tempRoot.appendingPathComponent("note.md")
        try Data("initial-disk".utf8).write(to: noteURL)

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        session.openFolder(tempRoot)
        try session.openSingleFile(noteURL)
        session.updateEditorText("dirty-in-memory")

        // Delete active dirty file externally and refresh tree -> keeps text in memory and sets alert.
        try FileManager.default.removeItem(at: noteURL)
        session.folderTree.refresh()
        XCTAssertEqual(session.externalDeletionAlertFileName, "note.md")
        XCTAssertEqual(session.text, "dirty-in-memory")
        XCTAssertTrue(session.isDirty)

        // Saving recreates the file and clears the alert.
        try session.saveActiveDocument()
        XCTAssertTrue(FileManager.default.fileExists(atPath: noteURL.path))
        XCTAssertEqual(try String(contentsOf: noteURL, encoding: .utf8), "dirty-in-memory")
        XCTAssertNil(session.externalDeletionAlertFileName)
        XCTAssertFalse(session.isDirty)

        // Reloading from disk discards local dirty edits and reads latest disk contents.
        try Data("updated-externally".utf8).write(to: noteURL)
        session.updateEditorText("local-change-to-discard")
        try session.reloadActiveDocumentFromDisk()
        XCTAssertEqual(session.text, "updated-externally")
        XCTAssertFalse(session.isDirty)

        // Reloading an unlocked encrypted note also pulls latest disk plaintext.
        let secretURL = tempRoot.appendingPathComponent("reload.mdenc")
        let password = "reload-password"
        try await session.createNewEncryptedNote(at: secretURL, password: password, initialText: "secret-v1")
        let unlockedSession = try XCTUnwrap(session.keyStore.session(for: secretURL))
        let updatedArmored = try EncryptedNoteCodec.seal(
            plaintext: "secret-v2-on-disk",
            keyBuffer: unlockedSession.keyBuffer,
            salt: unlockedSession.salt,
            iterations: unlockedSession.iterations
        )
        try updatedArmored.write(to: secretURL)
        session.updateEditorText("secret-local-dirty")
        try session.reloadActiveDocumentFromDisk()
        XCTAssertEqual(session.text, "secret-v2-on-disk")
        XCTAssertFalse(session.isDirty)
    }

    func testOpenFolderPreservesActiveInsideFileAndExpandsToReveal() throws {
        let subURL = tempRoot.appendingPathComponent("sub", isDirectory: true)
        let nestedURL = subURL.appendingPathComponent("nested", isDirectory: true)
        let deepURL = nestedURL.appendingPathComponent("deep.md")
        try FileManager.default.createDirectory(at: nestedURL, withIntermediateDirectories: true)
        try Data("# Deep Note".utf8).write(to: deepURL)

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        try session.openSingleFile(deepURL)
        session.openFolder(tempRoot)

        XCTAssertEqual(session.activeFileURL, deepURL.standardizedFileURL)
        XCTAssertEqual(session.documentState, .editingPlaintext)
        XCTAssertEqual(session.text, "# Deep Note")
        XCTAssertTrue(session.isSidebarVisible)
        XCTAssertEqual(session.sidebarTab, .files)
        XCTAssertTrue(session.folderTree.isExpanded(subURL))
        XCTAssertTrue(session.folderTree.isExpanded(nestedURL))
    }

    func testSelectFileInWorkspaceResolveUnsavedUntitledDecisions() async throws {
        let targetURL = tempRoot.appendingPathComponent("target.md")
        let savedUntitledURL = tempRoot.appendingPathComponent("saved-untitled.md")
        try Data("# Target".utf8).write(to: targetURL)

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        session.startNewUntitledPlainNote()
        session.updateEditorText("untitled-draft")

        // .cancel keeps the dirty untitled document active.
        _ = try await session.selectFileInWorkspace(targetURL) {
            .cancel
        }
        XCTAssertNil(session.activeFileURL)
        XCTAssertEqual(session.text, "untitled-draft")
        XCTAssertTrue(session.isDirty)

        // .discard switches to target without writing the untitled note.
        let discardKind = try await session.selectFileInWorkspace(targetURL) {
            .discard
        }
        XCTAssertEqual(discardKind, .markdownOrText)
        XCTAssertEqual(session.activeFileURL, targetURL.standardizedFileURL)
        XCTAssertEqual(session.text, "# Target")
        XCTAssertFalse(session.isDirty)

        // .save(destinationURL:) writes the untitled note first, then switches to target.
        session.startNewUntitledPlainNote()
        session.updateEditorText("saved-from-prompt")
        let saveKind = try await session.selectFileInWorkspace(targetURL) {
            .save(destinationURL: savedUntitledURL)
        }
        XCTAssertEqual(saveKind, .markdownOrText)
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedUntitledURL.path))
        XCTAssertEqual(try String(contentsOf: savedUntitledURL, encoding: .utf8), "saved-from-prompt")
        XCTAssertEqual(session.activeFileURL, targetURL.standardizedFileURL)
        XCTAssertEqual(session.text, "# Target")
        XCTAssertFalse(session.isDirty)
    }

    func testBackgroundChangePasswordAndRemoveEncryptionAbortOnLockOrStateChange() async throws {
        let bgEncryptedURL = tempRoot.appendingPathComponent("background.mdenc")
        let bgPlainURL = tempRoot.appendingPathComponent("background.md")
        let readmeURL = tempRoot.appendingPathComponent("readme.md")
        let oldPassword = "bg-old-password"
        let newPassword = "bg-new-password"

        try Data("# Readme".utf8).write(to: readmeURL)
        let sealed = try EncryptedNoteCodec.seal(plaintext: "background-secret", password: oldPassword)
        defer { sealed.keyBuffer.zeroize() }
        try sealed.armoredData.write(to: bgEncryptedURL)

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        try session.openSingleFile(readmeURL)
        XCTAssertEqual(session.activeFileURL, readmeURL.standardizedFileURL)

        // 1. Background changePasswordForEncryptedNote aborted by lockAllNotesImmediately().
        let changeTask = Task {
            try await session.changePasswordForEncryptedNote(
                at: bgEncryptedURL,
                currentPassword: oldPassword,
                newPassword: newPassword
            )
        }

        var attempts = 0
        while !session.isPerformingCryptoWork && attempts < 200 {
            attempts += 1
            await Task.yield()
        }
        XCTAssertTrue(session.isPerformingCryptoWork, "Expected changePasswordForEncryptedNote to start PBKDF2")
        session.lockAllNotesImmediately()

        do {
            try await changeTask.value
            XCTFail("Expected staleCryptoOperation when locking during background changePasswordForEncryptedNote")
        } catch let error as WorkspaceSessionError {
            XCTAssertEqual(error, .staleCryptoOperation)
        }

        XCTAssertEqual(try Data(contentsOf: bgEncryptedURL), sealed.armoredData)
        XCTAssertFalse(session.keyStore.isUnlocked(bgEncryptedURL))
        XCTAssertFalse(session.isPerformingCryptoWork)

        // 2. Background removeEncryptionPermanently aborted by stateRevision change (editing active readme).
        let removeTask = Task {
            try await session.removeEncryptionPermanently(at: bgEncryptedURL, password: oldPassword)
        }

        attempts = 0
        while !session.isPerformingCryptoWork && attempts < 200 {
            attempts += 1
            await Task.yield()
        }
        XCTAssertTrue(session.isPerformingCryptoWork, "Expected removeEncryptionPermanently to start PBKDF2")
        session.updateEditorText("# Readme edited during background decrypt")

        do {
            _ = try await removeTask.value
            XCTFail("Expected staleCryptoOperation when workspace state changed during background removeEncryptionPermanently")
        } catch let error as WorkspaceSessionError {
            XCTAssertEqual(error, .staleCryptoOperation)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: bgEncryptedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bgPlainURL.path))
        XCTAssertEqual(try Data(contentsOf: bgEncryptedURL), sealed.armoredData)
        XCTAssertFalse(session.isPerformingCryptoWork)
    }

    func testBackgroundLockAndIdleAutoLockPublishObjectWillChangeAndIncrementKeyStoreRevision() async throws {
        let secretURL = tempRoot.appendingPathComponent("background-lock.mdenc")
        let readmeURL = tempRoot.appendingPathComponent("plain.md")
        let password = "background-lock-password"

        try Data("# Plain".utf8).write(to: readmeURL)

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        settings.lockOnFileSwitch = false
        settings.autoLockInterval = .oneMinute

        var changeCount = 0
        let cancellable = session.objectWillChange.sink { _ in
            changeCount += 1
        }
        defer { cancellable.cancel() }

        // 1. Locking a non-active background unlocked .mdenc must notify observers and bump keyStoreRevision.
        try await session.createNewEncryptedNote(at: secretURL, password: password, initialText: "secret")
        _ = try await session.selectFileInWorkspace(readmeURL)
        XCTAssertEqual(session.documentState, .editingPlaintext)
        XCTAssertTrue(session.keyStore.isUnlocked(secretURL))

        changeCount = 0
        let revisionBeforeLockNote = session.keyStoreRevision
        try session.lockNote(at: secretURL)
        XCTAssertFalse(session.keyStore.isUnlocked(secretURL))
        XCTAssertEqual(session.keyStoreRevision, revisionBeforeLockNote + 1)
        XCTAssertGreaterThan(changeCount, 0)

        // 2. Idle auto-lock while editing a plain .md note must also notify observers and bump keyStoreRevision.
        _ = try await session.selectFileInWorkspace(secretURL)
        let unlockedAgain = await session.unlockActiveNote(password: password)
        XCTAssertTrue(unlockedAgain)
        _ = try await session.selectFileInWorkspace(readmeURL)
        XCTAssertEqual(session.documentState, .editingPlaintext)
        XCTAssertTrue(session.keyStore.isUnlocked(secretURL))

        changeCount = 0
        let revisionBeforeIdleLock = session.keyStoreRevision
        session.checkIdleAutoLock(now: Date().addingTimeInterval(settings.autoLockInterval.seconds + 5))
        XCTAssertFalse(session.keyStore.isUnlocked(secretURL))
        XCTAssertEqual(session.keyStoreRevision, revisionBeforeIdleLock + 1)
        XCTAssertGreaterThan(changeCount, 0)
    }

    func testCreateNewEncryptedNoteSavesDirtyDiskNoteAndResolvesDirtyUntitled() async throws {
        let plainURL = tempRoot.appendingPathComponent("draft.md")
        let firstSecretURL = tempRoot.appendingPathComponent("first.mdenc")
        let secondSecretURL = tempRoot.appendingPathComponent("second.mdenc")
        let savedUntitledURL = tempRoot.appendingPathComponent("saved-untitled.md")
        try MarkdownDocument.saveText("original-draft", to: plainURL)

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        try session.openSingleFile(plainURL)
        session.updateEditorText("updated-draft-before-create-encrypted")
        XCTAssertTrue(session.isDirty)

        // 1. Dirty disk-backed active note must be saved before creating and switching to the new .mdenc.
        try await session.createNewEncryptedNote(at: firstSecretURL, password: "pw-1", initialText: "secret-1")
        XCTAssertEqual(try MarkdownDocument.loadText(from: plainURL), "updated-draft-before-create-encrypted")
        XCTAssertEqual(session.activeFileURL, firstSecretURL.standardizedFileURL)
        XCTAssertEqual(session.text, "secret-1")
        XCTAssertFalse(session.isDirty)

        // 2. Dirty untitled with nil resolver throws .missingSaveDestination without creating the file.
        session.startNewUntitledPlainNote()
        session.updateEditorText("untitled-unsaved")
        do {
            try await session.createNewEncryptedNote(at: secondSecretURL, password: "pw-2")
            XCTFail("Expected missingSaveDestination")
        } catch let error as WorkspaceSessionError {
            XCTAssertEqual(error, .missingSaveDestination)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondSecretURL.path))
        XCTAssertEqual(session.text, "untitled-unsaved")
        XCTAssertTrue(session.isDirty)

        // 3. .cancel aborts cleanly without error and preserves the dirty untitled buffer.
        try await session.createNewEncryptedNote(at: secondSecretURL, password: "pw-2") {
            .cancel
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondSecretURL.path))
        XCTAssertNil(session.activeFileURL)
        XCTAssertEqual(session.text, "untitled-unsaved")
        XCTAssertTrue(session.isDirty)

        // 4. .save(dest) writes the untitled note before creating the new encrypted note.
        try await session.createNewEncryptedNote(at: secondSecretURL, password: "pw-2", initialText: "secret-2") {
            .save(destinationURL: savedUntitledURL)
        }
        XCTAssertEqual(try MarkdownDocument.loadText(from: savedUntitledURL), "untitled-unsaved")
        XCTAssertEqual(session.activeFileURL, secondSecretURL.standardizedFileURL)
        XCTAssertEqual(session.text, "secret-2")
        XCTAssertFalse(session.isDirty)
    }

    func testCaseOnlyRenameOfUnlockedEncryptedNoteAndParentFolderPreservesAndZeroizesKey() async throws {
        let notesDir = tempRoot.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        let secretURL = notesDir.appendingPathComponent("secret.mdenc")

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        session.openFolder(tempRoot)
        try await session.createNewEncryptedNote(at: secretURL, password: "case-rename-password", initialText: "v1")
        XCTAssertTrue(session.keyStore.isUnlocked(secretURL))

        // 1. Case-only rename of the unlocked .mdenc file itself.
        let renamedFileURL = try session.folderTree.renameItem(at: secretURL, to: "Secret.mdenc")
        session.handleItemRenamed(from: secretURL, to: renamedFileURL)
        XCTAssertEqual(renamedFileURL.lastPathComponent, "Secret.mdenc")
        XCTAssertEqual(session.activeFileURL, renamedFileURL.standardizedFileURL)
        XCTAssertEqual(session.documentState, .editingEncrypted(renamedFileURL.standardizedFileURL))
        XCTAssertTrue(session.keyStore.isUnlocked(renamedFileURL))

        session.updateEditorText("v2-after-file-case-rename")
        try session.saveActiveDocument()
        XCTAssertFalse(session.isDirty)

        // 2. Case-only rename of the parent folder containing the unlocked .mdenc file.
        let renamedFolderURL = try session.folderTree.renameItem(at: notesDir, to: "Notes")
        session.handleItemRenamed(from: notesDir, to: renamedFolderURL)
        let expectedURLInRenamedFolder = renamedFolderURL.appendingPathComponent("Secret.mdenc").standardizedFileURL
        XCTAssertEqual(session.activeFileURL, expectedURLInRenamedFolder)
        XCTAssertEqual(session.documentState, .editingEncrypted(expectedURLInRenamedFolder))
        XCTAssertTrue(session.keyStore.isUnlocked(expectedURLInRenamedFolder))

        session.updateEditorText("v3-after-folder-case-rename")
        try session.saveActiveDocument()
        XCTAssertFalse(session.isDirty)

        let capturedKey = try XCTUnwrap(session.keyStore.session(for: expectedURLInRenamedFolder)?.keyBuffer)
        XCTAssertFalse(capturedKey.isZeroized)

        try session.lockActiveNote()
        XCTAssertTrue(capturedKey.isZeroized)
        XCTAssertFalse(session.keyStore.isUnlocked(expectedURLInRenamedFolder))
        XCTAssertEqual(session.documentState, .lockedEncrypted(expectedURLInRenamedFolder))

        let opened = try EncryptedNoteCodec.open(
            armoredData: try MarkdownDocument.loadData(from: expectedURLInRenamedFolder),
            password: "case-rename-password"
        )
        defer { opened.keyBuffer.zeroize() }
        XCTAssertEqual(opened.plaintext, "v3-after-folder-case-rename")
    }

    func testCloseFolderFromEmptyWorkspaceTransitionsToCleanUntitledNote() {
        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        XCTAssertTrue(session.isCleanInitialUntitledSession)

        session.openFolder(tempRoot)
        XCTAssertEqual(session.documentState, .emptyWorkspace)
        XCTAssertNil(session.activeFileURL)

        session.closeFolder()
        XCTAssertNil(session.rootFolderURL)
        XCTAssertEqual(session.documentState, .editingPlaintext)
        XCTAssertNil(session.activeFileURL)
        XCTAssertEqual(session.text, "")
        XCTAssertFalse(session.isDirty)
    }

    func testSelectFileInWorkspaceAbortsIfStateChangesDuringUnsavedUntitledPrompt() async throws {
        let targetURL = tempRoot.appendingPathComponent("target.md")
        try MarkdownDocument.saveText("# Target", to: targetURL)
        let savedUntitledURL = tempRoot.appendingPathComponent("should-not-exist.md")

        let session = WorkspaceSession(settings: settings, idleTimerScheduler: false)
        session.startNewUntitledPlainNote()
        session.updateEditorText("draft-before-concurrent-change")

        do {
            _ = try await session.selectFileInWorkspace(targetURL) {
                session.updateEditorText("edited-concurrently")
                return .save(destinationURL: savedUntitledURL)
            }
            XCTFail("Expected staleCryptoOperation when state changed during resolveUnsavedUntitled")
        } catch let error as WorkspaceSessionError {
            XCTAssertEqual(error, .staleCryptoOperation)
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: savedUntitledURL.path))
        XCTAssertNil(session.activeFileURL)
        XCTAssertEqual(session.text, "edited-concurrently")
    }
}
