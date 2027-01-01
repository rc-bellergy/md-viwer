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

        defaultsSuiteName = "com.mdhub.tests.workspace-session.\(UUID().uuidString)"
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
}
