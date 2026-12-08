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

struct FindActionKey: FocusedValueKey {
    typealias Value = (NSTextFinder.Action) -> Void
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

    var findAction: ((NSTextFinder.Action) -> Void)? {
        get { self[FindActionKey.self] }
        set { self[FindActionKey.self] = newValue }
    }
}

struct FocusedDocumentCommands: Commands {
    @FocusedValue(\.exportPDFAction) private var exportAction
    @FocusedValue(\.exportDocxAction) private var exportDocxAction
    @FocusedValue(\.importExcelAction) private var importExcelAction
    @FocusedValue(\.findAction) private var findAction

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Import Excel (.xlsx)…") {
                importExcelAction?()
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(importExcelAction == nil)

            Divider()

            Button("Export as PDF…") {
                exportAction?()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(exportAction == nil)

            Button("Export as Word (.docx)…") {
                exportDocxAction?()
            }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(exportDocxAction == nil)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find…") {
                findAction?(.showFindInterface)
            }
            .keyboardShortcut("f", modifiers: [.command])
            .disabled(findAction == nil)

            Button("Find and Replace…") {
                findAction?(.showReplaceInterface)
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(findAction == nil)

            Button("Find Next") {
                findAction?(.nextMatch)
            }
            .keyboardShortcut("g", modifiers: [.command])
            .disabled(findAction == nil)

            Button("Find Previous") {
                findAction?(.previousMatch)
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(findAction == nil)

            Button("Use Selection for Find") {
                findAction?(.setSearchString)
            }
            .keyboardShortcut("e", modifiers: [.command])
            .disabled(findAction == nil)
        }
    }
}
