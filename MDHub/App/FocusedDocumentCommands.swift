import AppKit
import SwiftUI

struct ExportPDFActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ExportDocxActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ImportExcelActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ImportDocxActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct FindActionKey: FocusedValueKey {
    typealias Value = (NSTextFinder.Action) -> Void
}

struct ReloadDocumentActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ToggleSidebarActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var exportPDFAction: (() -> Void)? {
        get { self[ExportPDFActionKey.self] }
        set { self[ExportPDFActionKey.self] = newValue }
    }

    var exportDocxAction: (() -> Void)? {
        get { self[ExportDocxActionKey.self] }
        set { self[ExportDocxActionKey.self] = newValue }
    }

    var importExcelAction: (() -> Void)? {
        get { self[ImportExcelActionKey.self] }
        set { self[ImportExcelActionKey.self] = newValue }
    }

    var importDocxAction: (() -> Void)? {
        get { self[ImportDocxActionKey.self] }
        set { self[ImportDocxActionKey.self] = newValue }
    }

    var findAction: ((NSTextFinder.Action) -> Void)? {
        get { self[FindActionKey.self] }
        set { self[FindActionKey.self] = newValue }
    }

    var reloadDocumentAction: (() -> Void)? {
        get { self[ReloadDocumentActionKey.self] }
        set { self[ReloadDocumentActionKey.self] = newValue }
    }

    var toggleSidebarAction: (() -> Void)? {
        get { self[ToggleSidebarActionKey.self] }
        set { self[ToggleSidebarActionKey.self] = newValue }
    }
}

struct FocusedDocumentCommands: Commands {
    @ObservedObject private var windowManager = WorkspaceWindowManager.shared
    @ObservedObject private var settings = AppSettings.shared

    private var activeController: WorkspaceWindowController? {
        windowManager.activeController
    }

    private var activeSession: WorkspaceSession? {
        activeController?.session
    }

    private var isEditingEncrypted: Bool {
        if case .editingEncrypted = activeSession?.documentState {
            return true
        }
        return false
    }

    private var isEditingActiveDocument: Bool {
        activeSession?.documentState == .editingPlaintext || isEditingEncrypted
    }

    private var encryptedNoteURL: URL? {
        switch activeSession?.documentState {
        case .editingEncrypted(let url), .lockedEncrypted(let url):
            return url
        case .emptyWorkspace, .editingPlaintext, .none:
            return nil
        }
    }

    private var canSave: Bool {
        isEditingActiveDocument
    }

    private var canReload: Bool {
        activeSession?.activeFileURL != nil && isEditingActiveDocument
    }

    private var canExport: Bool {
        activeSession.map { EncryptedExportGuard.canExport(state: $0.documentState) } ?? false
    }

    private var canEncryptNote: Bool {
        guard let session = activeSession else { return false }
        return session.documentState == .editingPlaintext
            && session.activeFileURL != nil
            && !session.isPerformingCryptoWork
    }

    private var canLockNote: Bool {
        isEditingEncrypted && activeSession?.isPerformingCryptoWork == false
    }

    private var canManageEncryptedNote: Bool {
        encryptedNoteURL != nil && activeSession?.isPerformingCryptoWork == false
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Note") {
                _ = windowManager.createNewPlainNoteWindow()
            }
            .keyboardShortcut("n", modifiers: [.command])

            Button("New Encrypted Note…") {
                windowManager.ensureInitialWindowIfNeeded().requestNewEncryptedNote()
            }
            .keyboardShortcut("n", modifiers: [.command, .option])

            Divider()

            Button("Open…") {
                windowManager.ensureInitialWindowIfNeeded().presentOpenFilePanel()
            }
            .keyboardShortcut("o", modifiers: [.command])

            Button("Open Folder…") {
                windowManager.ensureInitialWindowIfNeeded().presentOpenFolderPanel()
            }
            .keyboardShortcut("o", modifiers: [.command, .option])

            Menu("Open Recent Folder") {
                if settings.recentWorkspaceFolders.isEmpty {
                    Button("No Recent Folders") {}
                        .disabled(true)
                } else {
                    ForEach(settings.recentWorkspaceFolders, id: \.path) { folderURL in
                        Button(folderURL.lastPathComponent) {
                            _ = windowManager.openFolder(folderURL)
                        }
                    }
                    Divider()
                    Button("Clear Menu") {
                        settings.clearRecentWorkspaceFolders()
                    }
                }
            }
        }

        CommandGroup(replacing: .saveItem) {
            Button("Close") {
                NSApp.keyWindow?.performClose(nil)
            }
            .keyboardShortcut("w", modifiers: [.command])
            .disabled(activeController == nil && NSApp.keyWindow == nil)

            Divider()

            Button("Save") {
                _ = activeController?.performSave()
            }
            .keyboardShortcut("s", modifiers: [.command])
            .disabled(!canSave)

            Button("Save As…") {
                _ = activeController?.performSaveAs()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(!canSave)

            Button("Reload from Disk") {
                activeController?.requestReload()
            }
            .keyboardShortcut("r", modifiers: [.command])
            .disabled(!canReload)

            Divider()

            Button("Encrypt Note…") {
                activeController?.requestEncryptCurrentNote()
            }
            .disabled(!canEncryptNote)

            Button("Lock Note") {
                activeController?.requestLockActiveNote()
            }
            .keyboardShortcut("l", modifiers: [.control, .command])
            .disabled(!canLockNote)

            Button("Change Password…") {
                if let url = encryptedNoteURL {
                    activeController?.requestChangePassword(for: url)
                }
            }
            .disabled(!canManageEncryptedNote)

            Button("Remove Encryption…") {
                if let url = encryptedNoteURL {
                    activeController?.requestRemoveEncryption(for: url)
                }
            }
            .disabled(!canManageEncryptedNote)
        }

        CommandGroup(after: .importExport) {
            Button("Import Word (.docx)…") {
                activeController?.requestImportDocx()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(!isEditingActiveDocument)

            Button("Import Excel (.xlsx)…") {
                activeController?.requestImportExcel()
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(!isEditingActiveDocument)

            Divider()

            Button("Export as PDF…") {
                activeController?.requestExportPDF()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!canExport)

            Button("Export as Word (.docx)…") {
                activeController?.requestExportDocx()
            }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(!canExport)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find…") {
                activeController?.requestFind(.showFindInterface)
            }
            .keyboardShortcut("f", modifiers: [.command])
            .disabled(!isEditingActiveDocument)

            Button("Find and Replace…") {
                activeController?.requestFind(.showReplaceInterface)
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(!isEditingActiveDocument)

            Button("Find Next") {
                activeController?.requestFind(.nextMatch)
            }
            .keyboardShortcut("g", modifiers: [.command])
            .disabled(!isEditingActiveDocument)

            Button("Find Previous") {
                activeController?.requestFind(.previousMatch)
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(!isEditingActiveDocument)

            Button("Use Selection for Find") {
                activeController?.requestFind(.setSearchString)
            }
            .keyboardShortcut("e", modifiers: [.command])
            .disabled(!isEditingActiveDocument)
        }

        CommandGroup(after: .toolbar) {
            Button("Toggle Sidebar") {
                activeController?.requestToggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(activeController == nil)
        }
    }
}
