import Foundation

/// Evaluates whether the active workspace document can be exported and whether
/// exporting produces an unencrypted copy that warrants a user warning.
enum EncryptedExportGuard {
    static func canExport(state: ActiveDocumentState) -> Bool {
        switch state {
        case .emptyWorkspace, .lockedEncrypted:
            return false
        case .editingPlaintext, .editingEncrypted:
            return true
        }
    }

    static func requiresPlaintextWarning(state: ActiveDocumentState) -> Bool {
        switch state {
        case .editingEncrypted:
            return true
        case .emptyWorkspace, .editingPlaintext, .lockedEncrypted:
            return false
        }
    }
}
