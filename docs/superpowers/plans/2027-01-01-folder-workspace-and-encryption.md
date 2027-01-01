# Folder Workspace & Encrypted Notes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace MDHub's single-file-only `DocumentGroup` lifecycle with a unified `WorkspaceSession` window architecture supporting folder tree browsing/management and audit-grade, zero-plaintext-residue `.mdenc` note encryption/decryption.

**Architecture:** All windows are managed by `WorkspaceWindowManager` (`NSWindowController` + `NSHostingController<ContentView>`) backed by a `@MainActor WorkspaceSession` that operates in either Single-File mode or Folder Workspace mode (`FolderTreeController` with lazy expansion and `DispatchSourceFileSystemObject` live monitoring). Encrypted notes (`.mdenc`) use an ASCII-armored binary envelope (`MDHUBENC` v1, 48-byte AAD-bound header, `PBKDF2-HMAC-SHA256` at `600,000` iterations with 32-byte random salt, and `CryptoKit` `AES-256-GCM` with fresh 12-byte random nonces per save), keeping derived keys in `memset_s`-zeroizable `SecureKeyBuffer` memory and actively wiping `NSTextView` undo stacks and `WKWebView` preview DOM on lock or file switch.

**Tech Stack:** Swift 5.9+, macOS 14.0+, SwiftUI, AppKit (`NSWindowController`, `NSTextView`, `NSFileCoordinator`), WebKit (`WKWebView`), `CryptoKit` (`AES.GCM`), `CommonCrypto` (`CCKeyDerivationPBKDF`), `Security` (`SecRandomCopyBytes`), XCTest.

**Spec:** [docs/superpowers/specs/2027-01-01-folder-workspace-and-encryption-design.md](file:///Users/bellergy/.gemini/antigravity/worktrees/mdhub/file_browser_encryption/docs/superpowers/specs/2027-01-01-folder-workspace-and-encryption-design.md)

## Global Constraints

- Target platform: macOS 14.0+, App Sandbox enabled (`com.apple.security.app-sandbox`, `user-selected.read-write`, `bookmarks.app-scope`), Hardened Runtime.
- Zero third-party Swift Package or external JS crypto dependencies; use only Apple system frameworks (`SwiftUI`, `AppKit`, `WebKit`, `CryptoKit`, `CommonCrypto`, `Security`, `UniformTypeIdentifiers`) and bundled offline JS/CSS.
- Never write decrypted plaintext of an `.mdenc` note to disk (no temporary files, no `NSDocument` `Autosave Information`, no `/.DocumentRevisions-V100`, no `Saved Application State` via `window.isRestorable = false`, no `UserDefaults` / `@SceneStorage`, no Keychain password storage).
- Never move plaintext originals to `~/.Trash` when converting an existing plaintext note to `.mdenc`; delete directly via `FileManager.default.removeItem(at:)` only after the `.mdenc` file is atomically written and verified decryptable.
- `.mdenc` UTType (`com.mdhub.encrypted-markdown`) must conform to `public.data` (never `public.plain-text`).
- KDF floor: `PBKDF2-HMAC-SHA256` with `600,000` default iterations (reject headers declaring `< 600_000` or `> 10_000_000`), 32-byte CSPRNG salt, 12-byte CSPRNG AES-GCM nonce rotated on every save, 48-byte header bound as AES-GCM Associated Authenticated Data (AAD), non-empty password required.
- Every new `.swift` file in `MDHub/` and `MDHubTests/` must be registered in `MDHub.xcodeproj/project.pbxproj`.
- Preserve existing `PreviewController`, `LocalImageSchemeHandler`, and `DOMPurify` security protections.
- User rule (`AGENTS.md`): After every successful Release build, run `ditto DerivedData/Build/Products/Release/MDHub.app /Applications/MDHub.app`.

## Review Focus

- **Crafted `.mdenc` header with downgraded or DoS `kdfIterations` (`< 600_000` or `> 10_000_000`) or 1-bit tampered AAD header:** `EncryptedNoteCodec.open` must reject out-of-bounds iteration counts with `.unsupportedParameters` *before* running PBKDF2, and reject any 1-bit modification to bytes `0..<48` with `.authenticationFailed` (pinned in Task 1).
- **External UTF-8 BOM (`0xEF 0xBB 0xBF`), `\r\n` CRLF line endings, or 0-byte empty note `""` in `.mdenc`:** `EncryptedNoteCodec` must strip leading BOM/whitespace and normalize Base64 lines so Git/cloud-synced `.mdenc` files and empty notes round-trip cleanly, while empty password `""` throws `.emptyPassword` (pinned in Task 1).
- **Residual plaintext in `NSTextView` Undo stack (`⌘Z`) or `WKWebView` debounced render task after locking/switching:** Calling editor/preview sanitization immediately after typing or scheduling a 100ms preview render must cancel the pending task and leave `textView.string == ""`, `undoManager?.canUndo == false`, and preview `#content` / `#toc` empty even after the debounce window elapses (pinned in Task 3).
- **Hidden dot-directories (`.git`), macOS bundle packages (`.xcodeproj`), and directory symlink cycles in workspace folders:** `FolderTreeController` must hide `.`-prefixed items, treat file packages as non-expandable leaf nodes, and avoid infinite recursion on symlinked directories (pinned in Task 4).
- **Filename collision when encrypting `note.md` (`note.mdenc` already exists) or disk write failure during auto-save on file switch:** `WorkspaceSession` must abort without deleting `note.md` on collision, and abort file switching without losing dirty in-memory edits when saving fails (pinned in Task 5).

---

### Task 1: `.mdenc` UTType, `SecureKeyBuffer`, and `EncryptedNoteCodec`

**Files:**
- Modify: `MDHub/Info.plist`
- Modify: `MDHub/Document/UTType+Markdown.swift`
- Create: `MDHub/Document/SecureKeyBuffer.swift`
- Create: `MDHub/Document/EncryptedNoteCodec.swift`
- Create: `MDHubTests/EncryptedNoteCodecTests.swift`
- Modify: `MDHub.xcodeproj/project.pbxproj`

**Interfaces:**
- Produces:
  - `UTType.encryptedMarkdownNote` (`com.mdhub.encrypted-markdown`, conforming to `.data`)
  - `enum WorkspaceFileKind: Equatable { case markdownOrText, encryptedNote, importableDocx, importableXlsx, other }`
  - `UTType.workspaceFileKind(for url: URL) -> WorkspaceFileKind`
  - `final class SecureKeyBuffer` (`init(bytes: UnsafeRawBufferPointer)`, `var isZeroized: Bool { get }`, `func withSymmetricKey<R>(_ body: (SymmetricKey) throws -> R) throws -> R`, `func withRawBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) throws -> R`, `func zeroize()`)
  - `struct UnlockedNoteSession { let keyBuffer: SecureKeyBuffer; var salt: Data; var iterations: UInt32 }`
  - `@MainActor final class UnlockedKeyStore` (`func store(keyBuffer: SecureKeyBuffer, salt: Data, iterations: UInt32, for url: URL)`, `func session(for url: URL) -> UnlockedNoteSession?`, `func isUnlocked(_ url: URL) -> Bool`, `func migrate(from oldURL: URL, to newURL: URL)`, `func lock(url: URL)`, `func lockAll()`)
  - `enum EncryptedNoteError: LocalizedError, Equatable { case emptyPassword, invalidEnvelope, unsupportedVersion(UInt8), unsupportedParameters, authenticationFailed, corruptPlaintextUTF8, cryptoFailure, keyZeroized }`
  - `struct EncryptedNoteUnlockOutput { let plaintext: String; let keyBuffer: SecureKeyBuffer; let salt: Data; let iterations: UInt32 }`
  - `enum EncryptedNoteCodec`:
    - `static let defaultIterations: UInt32 = 600_000`
    - `static let maxAllowedIterations: UInt32 = 10_000_000`
    - `static func deriveKey(password: String, salt: Data, iterations: UInt32 = defaultIterations) throws -> SecureKeyBuffer`
    - `static func seal(plaintext: String, password: String, iterations: UInt32 = defaultIterations) throws -> (armoredData: Data, keyBuffer: SecureKeyBuffer, salt: Data)`
    - `static func seal(plaintext: String, keyBuffer: SecureKeyBuffer, salt: Data, iterations: UInt32 = defaultIterations) throws -> Data`
    - `static func open(armoredData: Data, password: String) throws -> EncryptedNoteUnlockOutput`
    - `static func open(armoredData: Data, keyBuffer: SecureKeyBuffer) throws -> (plaintext: String, salt: Data, iterations: UInt32)`

- [ ] **Step 1: Register new source/test files in `MDHub.xcodeproj/project.pbxproj` and write failing tests in `MDHubTests/EncryptedNoteCodecTests.swift`**

Add `SecureKeyBuffer.swift`, `EncryptedNoteCodec.swift`, and `EncryptedNoteCodecTests.swift` to `MDHub.xcodeproj/project.pbxproj`. Write `EncryptedNoteCodecTests` asserting:
- `testEncryptedUTTypeConformsToDataAndNotPlainText` (`UTType.encryptedMarkdownNote.conforms(to: .data)` is `true`, `conforms(to: .plainText)` is `false`; `UTType.workspaceFileKind(for:)` classifies `.md`/`.markdown`/`.mdown`/`.mkd`/`.txt` as `.markdownOrText`, `.mdenc` as `.encryptedNote`, `.docx` as `.importableDocx`, `.xlsx` as `.importableXlsx`, `.pdf`/`.png` as `.other`).
- `testSealAndOpenRoundTripWithUnicodeAndEmptyPlaintext` (round-trips `"# 機密筆記 🔒\n\nSecret: $E=mc^2$"` and `""`; output starts with `"-----BEGIN MDHUB ENCRYPTED NOTE-----"` and ends with `"-----END MDHUB ENCRYPTED NOTE-----"`).
- `testRejectsEmptyPasswordButAllowsWhitespacePassphrase` (`password: ""` throws `.emptyPassword`; `"   "` succeeds).
- `testWrongPasswordAndAnySingleBitTamperDeterministicallyFail` (wrong password throws `.authenticationFailed`; flipping 1 bit in ciphertext, 1 bit in 16-byte GCM tag, or 1 bit in 48-byte AAD header salt/flags throws `.authenticationFailed` or `.unsupportedParameters`).
- `testOutOfBoundsIterationsRejectedBeforePBKDF2` (crafted binary header inside valid Base64 armor with `kdfIterations = 10_000` or `50_000_000` throws `.unsupportedParameters` in `< 50ms`; `version = 2` throws `.unsupportedVersion(2)`).
- `testToleratesLeadingUTF8BOMAndCRLFLineEndings` (prepending `[0xEF, 0xBB, 0xBF]` and replacing `\n` with `\r\n` on `armoredData` still decrypts to exact plaintext).
- `testResealingWithSessionKeyRotatesNonceAndSecureKeyBufferZeroizesMemory` (two `seal(plaintext:keyBuffer:salt:)` calls produce different bytes and both decrypt via `open(armoredData:keyBuffer:)`; `keyBuffer.zeroize()` sets all 32 bytes to `0` and further `seal` throws `.keyZeroized`; `UnlockedKeyStore.migrate` and `lockAll` zeroize keys).

- [ ] **Step 2: Run `EncryptedNoteCodecTests` to verify compilation fails**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/EncryptedNoteCodecTests`
Expected: FAIL (missing types `EncryptedNoteCodec`, `SecureKeyBuffer`, `UnlockedKeyStore`, `UTType.encryptedMarkdownNote`).

- [ ] **Step 3: Update `MDHub/Info.plist` and `MDHub/Document/UTType+Markdown.swift`**

In `Info.plist`:
- Add `UTExportedTypeDeclarations` entry for `com.mdhub.encrypted-markdown` (`UTTypeConformsTo = ["public.data"]`, extension `"mdenc"`, description `"MDHub Encrypted Markdown Note"`).
- Add `CFBundleDocumentTypes` dictionary for `MDHub Encrypted Note` (`CFBundleTypeRole = "Editor"`, `LSHandlerRank = "Owner"`, `LSItemContentTypes = ["com.mdhub.encrypted-markdown"]`).
In `UTType+Markdown.swift`:
- Define `UTType.encryptedMarkdownNote = UTType(exportedAs: "com.mdhub.encrypted-markdown", conformingTo: .data)` and `WorkspaceFileKind` + `UTType.workspaceFileKind(for:)`.

- [ ] **Step 4: Implement `SecureKeyBuffer` & `UnlockedKeyStore` in `MDHub/Document/SecureKeyBuffer.swift` and `EncryptedNoteCodec` in `MDHub/Document/EncryptedNoteCodec.swift`**

- `SecureKeyBuffer`: allocate 32-byte raw buffer with `UnsafeMutableRawPointer.allocate(byteCount: 32, alignment: 1)`, copy derived bytes in, zeroize via `memset_s(pointer, 32, 0, 32)` on `zeroize()` and `deinit` before `.deallocate()`.
- `UnlockedKeyStore`: normalize file URLs via `url.standardizedFileURL.resolvingSymlinksInPath()`; `lock(url:)` and `lockAll()` call `keyBuffer.zeroize()` before removing entries.
- `EncryptedNoteCodec`: implement exact byte layout from spec §5.2 (`0..<8` `"MDHUBENC"`, `8` `0x01`, `9` `0x01`, `10` `0x01`, `11` `0x00`, `12..<16` big-endian `UInt32` iterations, `16..<48` 32-byte `SecRandomCopyBytes` salt, `48..<60` 12-byte `SecRandomCopyBytes` GCM nonce, `60..<(N-16)` ciphertext, `(N-16)..<N` 16-byte GCM tag; bind bytes `0..<48` as `authenticating` in `AES.GCM.seal` and `AES.GCM.open`; zero temporary UTF-8 password byte buffer in `deriveKey` `defer` block via `memset_s`).

- [ ] **Step 5: Run `EncryptedNoteCodecTests` to verify all tests pass**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/EncryptedNoteCodecTests`
Expected: PASS (all 7 tests pass).

- [ ] **Step 6: Commit**

```bash
git add MDHub/Info.plist MDHub/Document/UTType+Markdown.swift MDHub/Document/SecureKeyBuffer.swift MDHub/Document/EncryptedNoteCodec.swift MDHubTests/EncryptedNoteCodecTests.swift MDHub.xcodeproj/project.pbxproj
git commit -m "feat(crypto): add MDHUBENC v1 AES-256-GCM codec and zeroizable key store"
```

---

### Task 2: Security & Recent Workspace Preferences (`AppSettings` & `PreferencesView`)

**Files:**
- Modify: `MDHub/Settings/AppSettings.swift`
- Modify: `MDHub/Settings/PreferencesView.swift`
- Modify: `MDHubTests/AppSettingsAndThemeTests.swift`

**Interfaces:**
- Produces:
  - `enum AutoLockInterval: Int, CaseIterable, Identifiable { case oneMinute = 1, fiveMinutes = 5, tenMinutes = 10, thirtyMinutes = 30; var title: String; var seconds: TimeInterval }`
  - `AppSettings.autoLockInterval: AutoLockInterval` (default `.tenMinutes`)
  - `AppSettings.lockOnFileSwitch: Bool` (default `false`)
  - `AppSettings.recentWorkspaceFolders: [URL]` (max `10`, MRU order, security-scoped bookmarks)
  - `AppSettings.recordRecentWorkspaceFolder(_ url: URL)`
  - `AppSettings.clearRecentWorkspaceFolders()`
  - `AppSettings.effectiveAuthorizedFolders(including workspaceRoot: URL?) -> [URL]`

- [ ] **Step 1: Write failing preference tests in `MDHubTests/AppSettingsAndThemeTests.swift`**

Add tests:
- `testSecurityPreferencesDefaultsAndPersistence` (`autoLockInterval == .tenMinutes`, `lockOnFileSwitch == false`, updates persist across fresh `AppSettings(userDefaults:)`).
- `testRecentWorkspaceFoldersMRUOrderingDeduplicationCapAndPersistence` (recording 12 folders caps at 10, re-recording an older folder moves it to index 0 without duplication, persists security-scoped bookmarks across reload, `clearRecentWorkspaceFolders()` empties list).
- `testEffectiveAuthorizedFoldersCombinesWorkspaceRootWithoutMutatingStoredList` (returns `[workspaceRoot] + authorizedFolders` deduplicated while `settings.authorizedFolders` remains unchanged).

- [ ] **Step 2: Run `AppSettingsAndThemeTests` to verify new tests fail**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/AppSettingsAndThemeTests`
Expected: FAIL (missing `AutoLockInterval`, `autoLockInterval`, `lockOnFileSwitch`, `recentWorkspaceFolders`).

- [ ] **Step 3: Implement `AppSettings` additions and `PreferencesView` Security section**

In `AppSettings.swift`:
- Add `AutoLockInterval`, `@AppStorage(wrappedValue: .tenMinutes, "autoLockInterval") var autoLockInterval`, `@AppStorage(wrappedValue: false, "lockOnFileSwitch") var lockOnFileSwitch`, and `recentWorkspaceFolderBookmarks` bookmark persistence (calling `startAccessingSecurityScopedResource()` on resolved URLs and stopping in `clearRecentWorkspaceFolders()` / eviction / `deinit`, incrementing `authorizationRevision` when workspace bookmarks change).
In `PreferencesView.swift` (`GeneralPreferencesTab`):
- Add `GroupBox("Security")` below `"Behavior"` with `"Auto-Lock Encrypted Notes"` `Picker` over `AutoLockInterval.allCases` and `Toggle("Lock immediately when switching to another file", isOn: $settings.lockOnFileSwitch)`.

- [ ] **Step 4: Run `AppSettingsAndThemeTests` to verify all tests pass**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/AppSettingsAndThemeTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add MDHub/Settings/AppSettings.swift MDHub/Settings/PreferencesView.swift MDHubTests/AppSettingsAndThemeTests.swift
git commit -m "feat(settings): add auto-lock security settings and recent workspace bookmarks"
```

---

### Task 3: Editor, Preview & File I/O Confidential Sanitization

**Files:**
- Modify: `MDHub/Document/MarkdownDocument.swift`
- Modify: `MDHub/Editor/InlineImageController.swift`
- Modify: `MDHub/Editor/HighlightingTextView.swift`
- Modify: `MDHub/Editor/MarkdownEditorView.swift`
- Modify: `MDHub/Preview/PreviewController.swift`
- Modify: `MDHub/Preview/MarkdownPreviewView.swift`
- Create: `MDHubTests/ConfidentialSanitizationTests.swift`
- Modify: `MDHub.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `AppSettings.effectiveAuthorizedFolders(including:)`
- Produces:
  - `MarkdownDocument.loadData(from url: URL) throws -> Data`
  - `MarkdownDocument.saveData(_ data: Data, to url: URL) throws`
  - `MarkdownDocument.saveText(_ text: String, to url: URL) throws`
  - `InlineImageController.clear()`
  - `HighlightingTextView.resetConfidentialState()`
  - `EditorActionBridge.resetConfidentialState: (() -> Void)?`
  - `MarkdownEditorView(..., workspaceRootURL: URL? = nil, ...)`
  - `PreviewController.clearConfidentialContentImmediately()`
  - `PreviewController.clearConfidentialContent() async`
  - `MarkdownPreviewView(..., workspaceRootURL: URL? = nil, ...)`

- [ ] **Step 1: Register `ConfidentialSanitizationTests.swift` in `project.pbxproj` and write failing tests**

Create `MDHubTests/ConfidentialSanitizationTests.swift` testing:
- `testHighlightingTextViewResetConfidentialStateClearsTextAndUndoRedoStacks` (inserts text via `insertText("secret", replacementRange: NSRange(location: 0, length: 0))`, verifies `textView.undoManager?.canUndo == true`, calls `resetConfidentialState()`, verifies `textView.string == ""`, `textView.undoManager?.canUndo == false`, `textView.undoManager?.canRedo == false`).
- `testPreviewControllerClearConfidentialContentCancelsPendingDebounceAndEmptiesDOM` (loads preview shell into `WKWebView`, renders `"# Public"`, then calls `scheduleRender(markdown: "# Classified Secret 42", settings: settings)` followed immediately by `await controller.clearConfidentialContent()`, waits `250ms` past debounce, evaluates `document.getElementById('content').innerHTML + document.getElementById('toc').innerHTML` and asserts empty `""`).
- `testCoordinatedAtomicDataAndTextReadWriteRoundTrip` (`MarkdownDocument.saveData` / `loadData` and `saveText` / `loadText` round-trip cleanly).

- [ ] **Step 2: Run `ConfidentialSanitizationTests` to verify compilation fails**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/ConfidentialSanitizationTests`
Expected: FAIL (missing `resetConfidentialState`, `clearConfidentialContent`, `saveData`, `loadData`).

- [ ] **Step 3: Implement coordinated file I/O and editor/preview confidential state reset**

- `MarkdownDocument.swift`: extract `loadData(from:)` using `startAccessingSecurityScopedResource()` + `NSFileCoordinator` reading, and implement `saveData(_:to:)` + `saveText(_:to:)` using `startAccessingSecurityScopedResource()` + `NSFileCoordinator(filePresenter: nil)` `.forReplacing` + `data.write(to: coordinatedURL, options: .atomic)`.
- `InlineImageController.swift`: add `func clear()` removing all cached images and line matches.
- `HighlightingTextView.swift` & `MarkdownEditorView.swift`: add `resetConfidentialState()` (hides find bar if active, suppresses scroll notifications, sets `string = ""`, calls `undoManager?.removeAllActions()` and `fallbackUndoManager.removeAllActions()`, calls `inlineImageController?.clear()`, resets `selectedRange` to `(0, 0)`), wire `actionBridge?.resetConfidentialState`, and add `var workspaceRootURL: URL? = nil` to `MarkdownEditorView` using `settings.effectiveAuthorizedFolders(including: workspaceRootURL)`.
- `PreviewController.swift` & `MarkdownPreviewView.swift`: add `clearConfidentialContentImmediately()` (cancels `debounceTask` & `activeRenderTask`, sets `pendingRenderPayload = nil` & `pendingScrollTarget = nil`, executes `if (window.renderMarkdown) { const t = document.getElementById('toc'); if (t) t.innerHTML = ''; const c = document.getElementById('content'); if (c) c.innerHTML = ''; window.scrollTo(0, 0); }` on `webView`) and `clearConfidentialContent() async` awaiting the JS evaluation; add `var workspaceRootURL: URL? = nil` to `MarkdownPreviewView` feeding `settings.effectiveAuthorizedFolders(including: workspaceRootURL)`.

- [ ] **Step 4: Run `ConfidentialSanitizationTests` and existing Editor/Preview tests**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/ConfidentialSanitizationTests -only-testing:MDHubTests/EditorBehaviorTests -only-testing:MDHubTests/PreviewBridgeAndSchemeTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add MDHub/Document/MarkdownDocument.swift MDHub/Editor/InlineImageController.swift MDHub/Editor/HighlightingTextView.swift MDHub/Editor/MarkdownEditorView.swift MDHub/Preview/PreviewController.swift MDHub/Preview/MarkdownPreviewView.swift MDHubTests/ConfidentialSanitizationTests.swift MDHub.xcodeproj/project.pbxproj
git commit -m "feat(security): add editor undo/preview DOM confidential sanitization and atomic file I/O"
```

---

### Task 4: `FolderTreeController` & Live Directory Monitoring

**Files:**
- Create: `MDHub/Workspace/FolderTreeController.swift`
- Create: `MDHubTests/FolderTreeControllerTests.swift`
- Modify: `MDHub.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `WorkspaceFileKind`, `UTType.workspaceFileKind(for:)`
- Produces:
  - `enum FolderTreeError: LocalizedError, Equatable { case invalidName, itemAlreadyExists(String), outsideWorkspace }`
  - `struct FolderTreeNode: Identifiable, Equatable { let url: URL; let name: String; let isDirectory: Bool; let fileKind: WorkspaceFileKind; var isExpanded: Bool; var children: [FolderTreeNode]?; var id: URL { url.standardizedFileURL } }`
  - `@MainActor final class FolderTreeController: ObservableObject`:
    - `@Published private(set) var rootURL: URL?`
    - `@Published private(set) var rootNodes: [FolderTreeNode]`
    - `@Published private(set) var expandedDirectories: Set<URL>`
    - `func setRootFolder(_ url: URL?)`
    - `func isExpanded(_ directoryURL: URL) -> Bool`
    - `func toggleExpansion(for directoryURL: URL)`
    - `func expandToReveal(fileURL: URL)`
    - `func refresh()`
    - `func createPlainNote(named rawName: String, in directoryURL: URL, initialText: String = "") throws -> URL`
    - `func createSubfolder(named rawName: String, in directoryURL: URL) throws -> URL`
    - `func renameItem(at sourceURL: URL, to newName: String) throws -> URL`
    - `func moveItemToTrash(at targetURL: URL) throws`

- [ ] **Step 1: Register `FolderTreeController.swift` and `FolderTreeControllerTests.swift` in `project.pbxproj` and write failing tests**

Create `MDHubTests/FolderTreeControllerTests.swift` covering:
- `testFiltersHiddenFilesSortsFoldersFirstNaturallyAndTreatsPackagesAsLeaves` (creates `.git/`, `.DS_Store`, `zeta.md`, `Note 10.md`, `Note 2.md`, `docs/`, `Demo.xcodeproj/`, `secret.mdenc`; asserts hidden items excluded, `docs` is expandable directory listed first, `Demo.xcodeproj` has `isDirectory == false`, files ordered `Demo.xcodeproj`, `Note 2.md`, `Note 10.md`, `secret.mdenc`, `zeta.md`).
- `testLazyExpansionAndSymlinkCycleSafety` (creates nested subfolder + symlink pointing back to root; unexpanded subfolder has `children == nil`; `toggleExpansion` loads children without recursing infinitely; `expandToReveal(fileURL:)` expands ancestor chain).
- `testCreateNoteSubfolderRenameCollisionValidationAndTrash` (`createPlainNote(named: "meeting", ...)` appends `.md`, duplicate throws `.itemAlreadyExists`, names containing `/` or `..` or empty throw `.invalidName`, `renameItem` renames on disk and migrates `expandedDirectories` if folder, `moveItemToTrash` removes item from directory).
- `testLiveFileSystemWatcherRefreshesOnExternalWriteAndDelete` (writes a new `.md` externally into watched directory, awaits ~450ms expectation, asserts `rootNodes` contains the new file while keeping expanded subfolder expanded).

- [ ] **Step 2: Run `FolderTreeControllerTests` to verify compilation fails**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/FolderTreeControllerTests`
Expected: FAIL (`FolderTreeController` not defined).

- [ ] **Step 3: Implement `FolderTreeController` in `MDHub/Workspace/FolderTreeController.swift`**

- Read directories with `FileManager.default.contentsOfDirectory(at:includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey], options: [.skipsHiddenFiles])` (also filter `lastPathComponent.hasPrefix(".")`).
- A node is expandable (`isDirectory == true`) only when `resourceValues.isDirectory == true && resourceValues.isPackage != true`; track visited canonical ancestor paths (`resolvingSymlinksInPath()`) along the active branch so symlink loops cannot expand infinitely into themselves.
- Watch `rootURL` and every canonical directory in `expandedDirectories` using `open(path, O_EVTONLY)` + `DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .attrib], queue: .main)` with a `150ms` debounce `Task`; cancel and `close(fd)` whenever a folder is collapsed, `setRootFolder` changes, or `deinit` runs.
- Validate `rawName` (trimmed non-empty, not `"."` or `".."`, contains no `"/"` or `"\0"`).

- [ ] **Step 4: Run `FolderTreeControllerTests` to verify all tests pass**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/FolderTreeControllerTests`
Expected: PASS (all 4 tests pass).

- [ ] **Step 5: Commit**

```bash
git add MDHub/Workspace/FolderTreeController.swift MDHubTests/FolderTreeControllerTests.swift MDHub.xcodeproj/project.pbxproj
git commit -m "feat(workspace): add lazy FolderTreeController with live DispatchSource directory watching"
```

---

### Task 5: `WorkspaceSession` Core State Machine & Zero-Residue Lifecycle

**Files:**
- Create: `MDHub/App/WorkspaceSession.swift`
- Create: `MDHubTests/WorkspaceSessionTests.swift`
- Modify: `MDHub.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `EncryptedNoteCodec`, `SecureKeyBuffer`, `UnlockedKeyStore`, `FolderTreeController`, `MarkdownDocument`, `AppSettings`, `UTType.workspaceFileKind(for:)`
- Produces:
  - `enum SidebarTab: String, CaseIterable, Identifiable { case files = "Files", outline = "Outline"; var id: String { rawValue } }`
  - `enum ActiveDocumentState: Equatable { case emptyWorkspace, editingPlaintext, lockedEncrypted(URL), editingEncrypted(URL) }`
  - `enum UnsavedDecision { case save(destinationURL: URL?), discard, cancel }`
  - `enum WorkspaceSessionError: LocalizedError, Equatable { case missingSaveDestination, targetFileAlreadyExists(String), activeDocumentLocked, notAnEncryptedDocument, notAPlaintextDocument }`
  - `@MainActor final class WorkspaceSession: ObservableObject`:
    - `@Published var text: String`
    - `@Published private(set) var activeFileURL: URL?`
    - `@Published private(set) var documentState: ActiveDocumentState`
    - `@Published private(set) var isDirty: Bool`
    - `@Published var sidebarTab: SidebarTab`
    - `@Published var isSidebarVisible: Bool`
    - `@Published private(set) var unlockErrorMessage: String?`
    - `@Published private(set) var isPerformingCryptoWork: Bool`
    - `@Published var externalDeletionAlertFileName: String?`
    - `let folderTree: FolderTreeController`
    - `let keyStore: UnlockedKeyStore`
    - `let settings: AppSettings`
    - `var onSanitizeEditorAndPreview: (() -> Void)?`
    - `var rootFolderURL: URL? { folderTree.rootURL }`
    - `var isCleanInitialUntitledSession: Bool`
    - `init(initialText: String = MarkdownDocument.defaultTemplate, settings: AppSettings = .shared, idleTimerScheduler: Bool = true)`
    - `func userDidInteract()`
    - `func checkIdleAutoLock(now: Date = Date())`
    - `func updateEditorText(_ newText: String)`
    - `func startNewUntitledPlainNote()`
    - `func openFolder(_ folderURL: URL)`
    - `func closeFolder()`
    - `func openSingleFile(_ fileURL: URL) throws`
    - `func selectFileInWorkspace(_ fileURL: URL, resolveUnsavedUntitled: (() async -> UnsavedDecision)? = nil) async throws -> WorkspaceFileKind`
    - `func saveActiveDocument(destinationURLIfUntitled: URL? = nil) throws`
    - `func saveActiveDocumentAs(to destinationURL: URL) throws`
    - `func reloadActiveDocumentFromDisk() throws`
    - `func unlockActiveNote(password: String) async -> Bool`
    - `func lockActiveNote() throws`
    - `func lockNote(at url: URL) throws`
    - `func lockAllNotesImmediately()`
    - `func createNewEncryptedNote(at targetURL: URL, password: String, initialText: String = "") async throws`
    - `func encryptActivePlaintextNote(password: String) async throws -> URL`
    - `func changePasswordForEncryptedNote(at url: URL, currentPassword: String, newPassword: String) async throws`
    - `func removeEncryptionPermanently(at url: URL, password: String) async throws -> URL`
    - `func handleItemRenamed(from oldURL: URL, to newURL: URL)`
    - `func handleItemTrashed(at trashedURL: URL)`

- [ ] **Step 1: Register `WorkspaceSession.swift` and `WorkspaceSessionTests.swift` in `project.pbxproj` and write failing tests**

Create `MDHubTests/WorkspaceSessionTests.swift` covering:
- `testCreateNewEncryptedNoteWritesOnlyCiphertextFromByteZeroAndSavesRotateNonce` (creates `secret.mdenc`, verifies file on disk starts with armor header and contains zero plaintext substrings, edits via `updateEditorText`, calls `saveActiveDocument()`, calls `saveActiveDocumentAs(to: copyURL)`, and verifies both `secret.mdenc` and `copyURL` open in a fresh `WorkspaceSession` as `.lockedEncrypted` and decrypt cleanly via `unlockActiveNote(password:)`).
- `testEncryptActivePlaintextNoteDeletesOriginalWithoutTrashAndAbortsOnCollision` (opens `draft.md`, edits text, calls `encryptActivePlaintextNote(password:)` -> `draft.md` no longer exists on disk, `draft.mdenc` decrypts to latest edited text, `onSanitizeEditorAndPreview` fired once to wipe pre-encryption undo stack; second test verifies that if `draft.mdenc` already exists, `encryptActivePlaintextNote` throws `.targetFileAlreadyExists("draft.mdenc")` and leaves `draft.md` intact).
- `testWrongPasswordKeepsLockedStateAndPreservesDiskCiphertext` (`unlockActiveNote(password: "wrong")` returns `false`, `documentState == .lockedEncrypted`, `unlockErrorMessage != nil`, subsequent correct password succeeds).
- `testSelectFileInWorkspaceAutoSavesDirtyNotesSanitizesAndRespectsLockOnSwitch` (tests switching `secret.mdenc` -> `readme.md` -> `secret.mdenc` with `lockOnFileSwitch = false` vs `true`, asserting `onSanitizeEditorAndPreview` fires every time leaving `secret.mdenc`, dirty edits are encrypted to disk first, and when `saveActiveDocument` fails due to `chmod 0444` read-only `.mdenc`, `selectFileInWorkspace` throws and keeps `activeFileURL` + `text` + `isDirty` intact).
- `testChangePasswordAndRemoveEncryptionPermanently` (`changePasswordForEncryptedNote` rejects wrong current password, succeeds with valid current password, invalidates old password; `removeEncryptionPermanently` verifies password, writes `secret.md`, deletes `secret.mdenc`, zeroizes key in `keyStore`).
- `testIdleAutoLockAndRenameOrTrashActiveEncryptedNote` (`checkIdleAutoLock(now: futureDate)` auto-saves dirty `.mdenc`, fires `onSanitizeEditorAndPreview`, zeroizes `keyStore`, sets `.lockedEncrypted`; `handleItemRenamed` migrates `activeFileURL` and `keyStore`; `handleItemTrashed` wipes buffer/keys and sets `.emptyWorkspace`).

- [ ] **Step 2: Run `WorkspaceSessionTests` to verify compilation fails**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/WorkspaceSessionTests`
Expected: FAIL (`WorkspaceSession` not defined).

- [ ] **Step 3: Implement `WorkspaceSession` in `MDHub/App/WorkspaceSession.swift`**

Key invariants to enforce in `WorkspaceSession`:
- Maintain active security-scoped access for `rootFolderURL` (stopping previous root scope on `openFolder` / `closeFolder` / `deinit`) and call `settings.recordRecentWorkspaceFolder(folderURL)`.
- When `openFolder` is called while `activeFileURL` resides inside `folderURL`, keep that file open and call `folderTree.expandToReveal(fileURL:)`; if the window was `isCleanInitialUntitledSession`, transition to `.emptyWorkspace` (`text = ""`, `isDirty = false`); always expand sidebar to `.files`.
- Heavy PBKDF2 calls (`EncryptedNoteCodec.seal(plaintext:password:)` and `EncryptedNoteCodec.open(armoredData:password:)`) execute off the main thread via `Task.detached(priority: .userInitiated)` while `isPerformingCryptoWork = true`, returning `SecureKeyBuffer` to `@MainActor`.
- Whenever leaving an `.mdenc` (via `lockActiveNote`, `lockAllNotesImmediately`, `selectFileInWorkspace`, `handleItemTrashed`, or `checkIdleAutoLock`), invoke `onSanitizeEditorAndPreview?()` and reset `text = ""` when locked/empty so zero plaintext remains in Swift strings, `NSTextView`, or `WKWebView`.
- Run a periodic 15-second `Task` timer (when `idleTimerScheduler == true`) calling `checkIdleAutoLock(now: Date())` against `lastInteractionDate.addingTimeInterval(settings.autoLockInterval.seconds)`.
- Wire external deletion detection: if `activeFileURL` disappears on disk during `folderTree` refresh while `isDirty == true`, keep `text` in memory, set `externalDeletionAlertFileName = url.lastPathComponent`, and allow `⌘S` / `Save As` to re-write it.

- [ ] **Step 4: Run `WorkspaceSessionTests` to verify all tests pass**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/WorkspaceSessionTests`
Expected: PASS (all 6 tests pass).

- [ ] **Step 5: Commit**

```bash
git add MDHub/App/WorkspaceSession.swift MDHubTests/WorkspaceSessionTests.swift MDHub.xcodeproj/project.pbxproj
git commit -m "feat(workspace): implement WorkspaceSession state machine, auto-lock, and encrypted note workflows"
```

---

### Task 6: Workspace Import Routing & Encrypted Export Guard

**Files:**
- Modify: `MDHub/Import/DocxImporter.swift`
- Modify: `MDHub/Import/ExcelImporter.swift`
- Create: `MDHub/Export/EncryptedExportGuard.swift`
- Create: `MDHubTests/WorkspaceImportIntegrationTests.swift`
- Modify: `MDHub.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `ActiveDocumentState`, `DocxParser`, `XlsxParser`
- Produces:
  - `DocxImporter.parseDocument(at fileURL: URL, window: NSWindow?) async -> DocxDocument?`
  - `DocxImporter.saveMarkdownAndOpen(document: DocxDocument, options: DocxConversionOptions, window: NSWindow?, settings: AppSettings = .shared, initialDirectory: URL? = nil, openFileHandler: ((URL) -> Void)? = nil) async -> Bool`
  - `ExcelImporter.parseWorkbook(at fileURL: URL, window: NSWindow?) async -> XlsxWorkbook?`
  - `ExcelImporter.saveMarkdownAndOpen(_ markdown: String, suggestedName: String, window: NSWindow?, initialDirectory: URL? = nil, openFileHandler: ((URL) -> Void)? = nil) async -> Bool`
  - `enum EncryptedExportGuard { static func canExport(state: ActiveDocumentState) -> Bool; static func requiresPlaintextWarning(state: ActiveDocumentState) -> Bool }`

- [ ] **Step 1: Register `EncryptedExportGuard.swift` and `WorkspaceImportIntegrationTests.swift` in `project.pbxproj` and write failing tests**

Create `MDHubTests/WorkspaceImportIntegrationTests.swift` testing:
- `testEncryptedExportGuardEnforcesLockedAndUnlockedRules` (`.emptyWorkspace` and `.lockedEncrypted` -> `canExport == false`; `.editingEncrypted` -> `canExport == true && requiresPlaintextWarning == true`; `.editingPlaintext` -> `canExport == true && requiresPlaintextWarning == false`).
- `testDirectURLParsingForExcelAndDocxWithoutOpenPanel` (builds minimal valid `.xlsx` and `.docx` archives in a temp directory using `ZipArchive` / existing test helpers and verifies `ExcelImporter.parseWorkbook(at:window: nil)` and `DocxImporter.parseDocument(at:window: nil)` return non-nil parsed models).

- [ ] **Step 2: Run `WorkspaceImportIntegrationTests` to verify compilation fails**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/WorkspaceImportIntegrationTests`
Expected: FAIL (`EncryptedExportGuard`, `parseWorkbook(at:window:)`, `parseDocument(at:window:)` missing).

- [ ] **Step 3: Implement `EncryptedExportGuard` and direct-URL / callback extensions in `DocxImporter` & `ExcelImporter`**

- Create `MDHub/Export/EncryptedExportGuard.swift`.
- In `DocxImporter.swift`: extract `parseDocument(at:window:)` from `pickAndParseDocument(window:)`; add `initialDirectory: URL? = nil` (setting `panel.directoryURL = initialDirectory` when non-nil) and `openFileHandler: ((URL) -> Void)? = nil` to `saveMarkdownAndOpen(...)`, calling `openFileHandler?(targetURL)` instead of `NSDocumentController.shared.openDocument` when provided, and also taking `workspaceRootURL: URL? = nil` into `isDirectoryAuthorized` in `prepareMarkdownForInlineInsertion`.
- In `ExcelImporter.swift`: extract `parseWorkbook(at:window:)` from `pickAndParseWorkbook(window:)`; add `initialDirectory: URL? = nil` and `openFileHandler: ((URL) -> Void)? = nil` to `saveMarkdownAndOpen(...)`.

- [ ] **Step 4: Run `WorkspaceImportIntegrationTests`, `DocxImporterTests`, and `ExcelImporterTests`**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/WorkspaceImportIntegrationTests -only-testing:MDHubTests/DocxImporterTests -only-testing:MDHubTests/ExcelImporterTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add MDHub/Import/DocxImporter.swift MDHub/Import/ExcelImporter.swift MDHub/Export/EncryptedExportGuard.swift MDHubTests/WorkspaceImportIntegrationTests.swift MDHub.xcodeproj/project.pbxproj
git commit -m "feat(import-export): add direct workspace URL import and encrypted export guard"
```

---

### Task 7: Workspace Sidebar, Folder Tree & Encryption Sheets UI

**Files:**
- Modify: `MDHub/App/SidebarTOCView.swift`
- Create: `MDHub/App/FolderTreeView.swift`
- Create: `MDHub/App/WorkspaceSidebarView.swift`
- Create: `MDHub/App/EncryptedNoteSheets.swift`
- Modify: `MDHub.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `WorkspaceSession`, `FolderTreeController`, `FolderTreeNode`, `WorkspaceFileKind`, `TOCHeading`
- Produces:
  - `SidebarTOCView(headings:activeHeadingID:showsHeader:isLockedEncrypted:onSelectHeading:)`
  - `struct FolderTreeView: View`
  - `struct WorkspaceSidebarView: View`
  - `struct WorkspaceEmptyStateView: View`
  - `struct EncryptedNoteLockView: View`
  - `enum EncryptionSheetRequest: Identifiable` (`.newEncryptedNote(directoryURL: URL?)`, `.encryptCurrentNote`, `.changePassword(url: URL)`, `.removeEncryption(url: URL)`)
  - `struct EncryptionModalSheetView: View`

- [ ] **Step 1: Register new UI files in `MDHub.xcodeproj/project.pbxproj` and update `SidebarTOCView.swift`**

Update `SidebarTOCView` with defaulted parameters `showsHeader: Bool = true` and `isLockedEncrypted: Bool = false`:
- When `showsHeader == false`, omit the top `"Table of Contents"` header bar and `Divider()` so `WorkspaceSidebarView` provides the unified header.
- When `isLockedEncrypted == true`, render a lock icon empty state (`"Note is Locked"`, `"Unlock this note to view its headings."`) instead of headings.

- [ ] **Step 2: Implement `FolderTreeView.swift` and `WorkspaceSidebarView.swift`**

In `FolderTreeView.swift`:
- Render recursive `FolderTreeNode` rows with indentation (`12pt` per depth), disclosure chevron for directories, SF Symbols per spec §5.5.3 (`folder`/`folder.fill`, `doc.text`, `lock.fill` when locked vs `lock.open.fill` in `.orange`/accent when unlocked in `session.keyStore`, `doc.richtext` for `.docx`, `tablecells` for `.xlsx`, `photo`/`doc` for `.other`), and active-file highlight (`session.activeFileURL?.standardizedFileURL == node.url.standardizedFileURL`).
- Single-click on folder toggles `folderTree.toggleExpansion`; single-click on `.markdownOrText`, `.encryptedNote`, `.importableDocx`, `.importableXlsx` triggers `onSelectFile(node.url)`; `.other` selects row on single-click and opens via `NSWorkspace.shared.open(node.url)` on double-click.
- Attach full context menus per spec §5.5.3 (`New Note…`, `New Encrypted Note…`, `New Folder…`, `Encrypt Note…`, `Lock Note`, `Change Password…`, `Remove Encryption…`, `Import as Markdown…`, `Open in Default Application`, `Rename…`, `Move to Trash`, `Reveal in Finder`), driving clean modal prompt sheets for `New Note`, `New Folder`, `Rename`, and a confirmation dialog for `Move to Trash`.
In `WorkspaceSidebarView.swift`:
- When `session.rootFolderURL != nil`: top segmented `Picker("", selection: $session.sidebarTab)` (`Files` / `Outline`), sub-header showing folder name, refresh button, and `+` menu (`New Note…`, `New Encrypted Note…`, `New Folder…`, `Open Another Folder…`, `Close Folder`), switching body between `FolderTreeView` and `SidebarTOCView(showsHeader: false, ...)`.
- When `session.rootFolderURL == nil`: top header `"Table of Contents"` + `"Open Folder…"` icon button (plus `"Open Containing Folder"` when `session.activeFileURL != nil`), rendering `SidebarTOCView(showsHeader: false, ...)`.

- [ ] **Step 3: Implement `EncryptedNoteSheets.swift`**

Implement:
- `WorkspaceEmptyStateView`: centered folder workspace landing view with `"Select a note from the sidebar"` and quick buttons `"New Note"` & `"New Encrypted Note…"`.
- `EncryptedNoteLockView`: centered card displaying `lock.shield` icon, filename, `SecureField("Password", text: $password)` with `.onSubmit` unlock, `"Unlock"` button (disabled when `password.isEmpty || isPerformingCryptoWork`), `ProgressView` when `isPerformingCryptoWork`, and red error banner for `unlockErrorMessage`. Clear `@State private var password = ""` immediately upon submission or `onDisappear`.
- `EncryptionModalSheetView`: handles all 4 `EncryptionSheetRequest` cases with `SecureField` inputs, non-empty + match validation, exact spec warnings (for `.encryptCurrentNote`: direct deletion of original `.md` + external Git/iCloud/Time Machine history warning; for `.removeEncryption`: plaintext `.md` written to disk warning), and clears password `@State` strings in `onDisappear`.

- [ ] **Step 4: Build project and run existing test suite to verify clean compilation**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData`
Expected: PASS (project compiles cleanly and all tests pass).

- [ ] **Step 5: Commit**

```bash
git add MDHub/App/SidebarTOCView.swift MDHub/App/FolderTreeView.swift MDHub/App/WorkspaceSidebarView.swift MDHub/App/EncryptedNoteSheets.swift MDHub.xcodeproj/project.pbxproj
git commit -m "feat(ui): add workspace sidebar, folder tree view, lock screen, and encryption sheets"
```

---

### Task 8: `WorkspaceWindowManager`, `ContentView` Rewiring, Menu Commands & Release Deployment

**Files:**
- Create: `MDHub/App/WorkspaceWindowManager.swift`
- Modify: `MDHub/App/FocusedDocumentCommands.swift`
- Modify: `MDHub/App/ContentView.swift`
- Modify: `MDHub/App/MDHubApp.swift`
- Create: `MDHubTests/WorkspaceWindowManagerTests.swift`
- Modify: `MDHub.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `WorkspaceSession`, `WorkspaceSidebarView`, `EncryptedNoteLockView`, `WorkspaceEmptyStateView`, `EncryptionModalSheetView`, `EncryptedExportGuard`, `WindowTabbingConfigurator`, `AppSettings`
- Produces:
  - `@MainActor final class WorkspaceWindowController: NSWindowController, NSWindowDelegate` (`let session: WorkspaceSession`, `func presentOpenFilePanel()`, `func presentOpenFolderPanel()`, `func performSave() -> Bool`, `func performSaveAs() -> Bool`)
  - `@MainActor final class WorkspaceWindowManager: ObservableObject` (`static let shared`, `@Published private(set) var windowControllers: [WorkspaceWindowController]`, `@Published private(set) var activeController: WorkspaceWindowController?`, `func ensureInitialWindowIfNeeded()`, `func createNewPlainNoteWindow() -> WorkspaceWindowController`, `func openURLs(_ urls: [URL])`, `func openFile(_ url: URL) -> WorkspaceWindowController?`, `func openFolder(_ url: URL) -> WorkspaceWindowController`, `func lockAllWindowsImmediately()`)
  - `final class MDHubAppDelegate: NSObject, NSApplicationDelegate`

- [ ] **Step 1: Register `WorkspaceWindowManager.swift` and `WorkspaceWindowManagerTests.swift` in `project.pbxproj` and write failing window manager tests**

Create `MDHubTests/WorkspaceWindowManagerTests.swift` testing:
- `testOpenFolderAndOpenFileReusesCleanInitialWindowAndDeduplicatesExistingWindows` (starts with 1 untouched untitled window; opening a folder reuses that window rather than leaving 2 windows; reopening the same folder activates the existing controller; opening a `.md` inside that folder selects it in the existing workspace controller; opening an outside `.mdenc` opens a new window in `.lockedEncrypted` state).
- `testManagedWindowsDisableStateRestorationAndSyncRepresentedURLAndEditedFlag` (verifies `controller.window?.isRestorable == false`, `isDocumentEdited` tracks `session.isDirty`, and `WindowTabbingConfigurator` applies `settings.windowTabbingPreference`).
- `testLockAllWindowsImmediatelySavesDirtyCiphertextAndLocksAcrossMultipleWindows` (two windows with unlocked dirty `.mdenc` files both auto-save ciphertext and transition to `.lockedEncrypted` with zeroized `keyStore` when `lockAllWindowsImmediately()` runs).

- [ ] **Step 2: Run `WorkspaceWindowManagerTests` to verify compilation fails**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/WorkspaceWindowManagerTests`
Expected: FAIL (`WorkspaceWindowManager` not defined, `ContentView` still bound to `MarkdownDocument`).

- [ ] **Step 3: Rewire `ContentView.swift`, `WorkspaceWindowManager.swift`, `FocusedDocumentCommands.swift`, and `MDHubApp.swift`**

- `ContentView.swift`:
  - Replace `@Binding var document: MarkdownDocument` + `let fileURL: URL?` with `@ObservedObject var session: WorkspaceSession` (and weak reference / callbacks to its `WorkspaceWindowController` actions).
  - Bind `session.onSanitizeEditorAndPreview` on `.onAppear` to `{ editorBridge.resetConfidentialState?(); previewController.clearConfidentialContentImmediately() }`.
  - Pass `workspaceRootURL: session.rootFolderURL` into `MarkdownEditorView` and `MarkdownPreviewView`; pass `session.settings.effectiveAuthorizedFolders(including: session.rootFolderURL)` into `InlineImageController.hasUnresolvedLocalImages`.
  - Render `WorkspaceSidebarView` in the left pane of `HSplitView` when `session.isSidebarVisible`; render `WorkspaceEmptyStateView`, `EncryptedNoteLockView`, or `MarkdownEditorView` + `MarkdownPreviewView` according to `session.documentState`.
  - Add `.navigation` toolbar `Open Folder` button/menu (`Open Folder…`, `Recent Folders`, `Open Containing Folder`, `Close Folder`) and `.primaryAction` encryption button/menu (`Encrypt Note…` when `.editingPlaintext`; `Lock Now`, `Change Password…`, `Remove Encryption…` when `.editingEncrypted`).
  - Gate PDF/DOCX export through `EncryptedExportGuard`: disabled when `!canExport`, and show `"Export Unencrypted File?"` confirmation dialog when `requiresPlaintextWarning(state: session.documentState)` before running `PDFExporter` / `DocxExporter`.
  - Route `DocxImporter` / `ExcelImporter` workspace clicks and toolbar imports using `initialDirectory: session.activeFileURL?.deletingLastPathComponent() ?? session.rootFolderURL` and `openFileHandler` (if saved inside `session.rootFolderURL`, select directly in `session`; otherwise open via `WorkspaceWindowManager.shared.openFile`).
- `WorkspaceWindowManager.swift`:
  - Create `NSWindow` (`1800 × 1200`, `.titled`, `.closable`, `.miniaturizable`, `.resizable`, `.fullSizeContentView`, `window.toolbarStyle = .unified`, `window.isRestorable = false`) hosting `ContentView(session: session)`.
  - Track `activeController` on `windowDidBecomeKey` / `windowDidBecomeMain` / `windowWillClose` so menu bar commands work reliably across AppKit-hosted SwiftUI windows.
  - Implement `windowShouldClose(_:)` and `applicationShouldTerminate(_:)` per spec §5.4.3 (auto-saving dirty disk-backed notes in Folder Workspace mode and locking keys; prompting `Save / Don't Save / Cancel` in Single-File mode or for dirty untitled buffers).
  - Observe `NSWorkspace.willSleepNotification`, `NSWorkspace.screensDidSleepNotification`, `DistributedNotificationCenter` `"com.apple.screenIsLocked"`, and `NSApplication.willTerminateNotification` -> `lockAllWindowsImmediately()`.
- `FocusedDocumentCommands.swift` & `MDHubApp.swift`:
  - Wire `MDHubApp` with `@NSApplicationDelegateAdaptor(MDHubAppDelegate.self)` and `Settings { PreferencesView() }.commands { FocusedDocumentCommands() }`.
  - Update `FocusedDocumentCommands` to drive `WorkspaceWindowManager.shared.activeController` (supporting `New Note ⌘N`, `New Encrypted Note… ⌥⌘N`, `Open… ⌘O`, `Open Folder… ⌥⌘O`, `Open Recent Folder`, `Save ⌘S`, `Save As… ⇧⌘S`, `Reload from Disk ⌘R`, `Encrypt Note…`, `Lock Note ⌃⌘L`, `Change Password…`, `Remove Encryption…`, Import, Export, Find, and `Toggle Sidebar ⌃⌘S`).

- [ ] **Step 4: Run full XCTest suite and verify all unit & integration tests pass**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData`
Expected: PASS (`TEST SUCCEEDED`, 0 failures across all test suites).

- [ ] **Step 5: Run Release build and deploy to `/Applications/MDHub.app` per `AGENTS.md`**

Run:
```bash
xcodebuild -project MDHub.xcodeproj -scheme MDHub -configuration Release -derivedDataPath DerivedData build && ditto DerivedData/Build/Products/Release/MDHub.app /Applications/MDHub.app
```
Expected: `BUILD SUCCEEDED` and `/Applications/MDHub.app` updated cleanly.

- [ ] **Step 6: Commit**

```bash
git add MDHub/App/WorkspaceWindowManager.swift MDHub/App/FocusedDocumentCommands.swift MDHub/App/ContentView.swift MDHub/App/MDHubApp.swift MDHubTests/WorkspaceWindowManagerTests.swift MDHub.xcodeproj/project.pbxproj
git commit -m "feat(app): replace DocumentGroup with unified WorkspaceWindowManager and complete folder/encryption UI"
```
