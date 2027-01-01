import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceEmptyStateView: View {
    var folderName: String? = nil
    let onNewNote: () -> Void
    let onNewEncryptedNote: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tertiary)

            VStack(spacing: 6) {
                Text("Select a note from the sidebar")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)

                if let folderName, !folderName.isEmpty {
                    Text("Open a file from “\(folderName)” or create a new note.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text("Choose a file on the left or create a new note to start writing.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            HStack(spacing: 10) {
                Button("New Note") {
                    onNewNote()
                }
                .buttonStyle(.borderedProminent)

                Button {
                    onNewEncryptedNote()
                } label: {
                    Label("New Encrypted Note…", systemImage: "lock")
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct EncryptedNoteLockView: View {
    @ObservedObject var session: WorkspaceSession
    let fileURL: URL

    @State private var password = ""
    @FocusState private var isPasswordFocused: Bool

    var body: some View {
        VStack {
            Spacer()

            VStack(spacing: 18) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.tint)

                VStack(spacing: 6) {
                    Text(fileURL.lastPathComponent)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)

                    Text("Enter the password to decrypt and open this note in memory.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 10) {
                    SecureField("Password", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .focused($isPasswordFocused)
                        .disabled(session.isPerformingCryptoWork)
                        .onSubmit {
                            submitUnlock()
                        }

                    if let errorMessage = session.unlockErrorMessage, !errorMessage.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .font(.caption)
                                .padding(.top, 1)
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.red.opacity(0.09))
                        )
                    }

                    HStack(spacing: 10) {
                        if session.isPerformingCryptoWork {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Button("Unlock") {
                            submitUnlock()
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(password.isEmpty || session.isPerformingCryptoWork)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(28)
            .frame(maxWidth: 380)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.06), radius: 14, y: 4)
            .padding(24)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            isPasswordFocused = true
        }
        .onChange(of: fileURL) { _, _ in
            password = ""
            isPasswordFocused = true
        }
        .onDisappear {
            password = ""
        }
    }

    private func submitUnlock() {
        guard !password.isEmpty, !session.isPerformingCryptoWork else { return }
        session.userDidInteract()
        let submittedPassword = password
        password = ""
        Task { @MainActor in
            _ = await session.unlockActiveNote(password: submittedPassword)
        }
    }
}

enum EncryptionSheetRequest: Identifiable, Equatable {
    case newEncryptedNote(directoryURL: URL?)
    case encryptCurrentNote
    case changePassword(url: URL)
    case removeEncryption(url: URL)

    var id: String {
        switch self {
        case .newEncryptedNote(let directoryURL):
            return "newEncryptedNote:\(directoryURL?.standardizedFileURL.path ?? "savePanel")"
        case .encryptCurrentNote:
            return "encryptCurrentNote"
        case .changePassword(let url):
            return "changePassword:\(url.standardizedFileURL.path)"
        case .removeEncryption(let url):
            return "removeEncryption:\(url.standardizedFileURL.path)"
        }
    }
}

struct EncryptionModalSheetView: View {
    @ObservedObject var session: WorkspaceSession
    let request: EncryptionSheetRequest
    var resolveUnsavedUntitled: (() async -> UnsavedDecision)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var fileName = "Untitled.mdenc"
    @State private var currentPassword = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var errorMessage: String?
    @FocusState private var initialFocus: FocusTarget?

    private enum FocusTarget: Hashable {
        case fileName
        case currentPassword
        case password
    }

    private var title: String {
        switch request {
        case .newEncryptedNote:
            return "New Encrypted Note"
        case .encryptCurrentNote:
            return "Encrypt Note"
        case .changePassword:
            return "Change Password"
        case .removeEncryption:
            return "Remove Encryption"
        }
    }

    private var subtitle: String {
        switch request {
        case .newEncryptedNote(let directoryURL):
            if let directoryURL {
                return "Create an encrypted .mdenc note in “\(directoryURL.lastPathComponent)”."
            }
            return "Create a new encrypted .mdenc note. Plaintext is never written to disk."
        case .encryptCurrentNote:
            return session.activeFileURL?.lastPathComponent ?? "Current Note"
        case .changePassword(let url):
            return url.lastPathComponent
        case .removeEncryption(let url):
            return url.lastPathComponent
        }
    }

    private var iconName: String {
        switch request {
        case .newEncryptedNote:
            return "lock.doc"
        case .encryptCurrentNote:
            return "lock.fill"
        case .changePassword:
            return "key.fill"
        case .removeEncryption:
            return "lock.open.fill"
        }
    }

    private var primaryButtonTitle: String {
        switch request {
        case .newEncryptedNote(let directoryURL):
            return directoryURL == nil ? "Choose Location & Create…" : "Create Encrypted Note"
        case .encryptCurrentNote:
            return "Encrypt Note"
        case .changePassword:
            return "Change Password"
        case .removeEncryption:
            return "Remove Encryption"
        }
    }

    private var passwordsMismatch: Bool {
        switch request {
        case .newEncryptedNote, .encryptCurrentNote, .changePassword:
            return !confirmPassword.isEmpty && password != confirmPassword
        case .removeEncryption:
            return false
        }
    }

    private var isFormValid: Bool {
        switch request {
        case .newEncryptedNote(let directoryURL):
            if directoryURL != nil && !isValidFileName(fileName) {
                return false
            }
            return !password.isEmpty && password == confirmPassword
        case .encryptCurrentNote:
            return !password.isEmpty && password == confirmPassword
        case .changePassword:
            return !currentPassword.isEmpty && !password.isEmpty && password == confirmPassword
        case .removeEncryption:
            return !password.isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.title2)
                    .foregroundStyle(isDestructiveRequest ? Color.red : Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }

            if let warningText {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text(warningText)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.orange.opacity(0.35), lineWidth: 1)
                )
            }

            formFields

            if passwordsMismatch {
                Text("Passwords do not match.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let errorMessage, !errorMessage.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                        .padding(.top, 1)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.red.opacity(0.09))
                )
            }

            HStack {
                if session.isPerformingCryptoWork {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("Cancel") {
                    clearPasswords()
                    closeSheet()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(session.isPerformingCryptoWork)

                Button(primaryButtonTitle, role: isDestructiveRequest ? .destructive : nil) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .tint(isDestructiveRequest ? .red : .accentColor)
                .keyboardShortcut(.defaultAction)
                .disabled(!isFormValid || session.isPerformingCryptoWork)
            }
        }
        .padding(20)
        .frame(width: 440)
        .interactiveDismissDisabled(session.isPerformingCryptoWork)
        .onAppear {
            switch request {
            case .newEncryptedNote(let directoryURL):
                initialFocus = directoryURL == nil ? .password : .fileName
            case .encryptCurrentNote, .removeEncryption:
                initialFocus = .password
            case .changePassword:
                initialFocus = .currentPassword
            }
        }
        .onDisappear {
            clearPasswords()
        }
    }

    private var isDestructiveRequest: Bool {
        if case .removeEncryption = request {
            return true
        }
        return false
    }

    private var warningText: String? {
        switch request {
        case .newEncryptedNote:
            return nil
        case .encryptCurrentNote:
            let baseName = session.activeFileURL?.deletingPathExtension().lastPathComponent ?? "note"
            return "This file will be encrypted as \(baseName).mdenc and the original plaintext file will be permanently deleted (not moved to Trash). If the original file was synced to Git, iCloud, or Time Machine, historical plaintext copies may still remain in external backups."
        case .changePassword:
            return nil
        case .removeEncryption(let url):
            let baseName = url.deletingPathExtension().lastPathComponent
            return "Removing encryption will write plaintext to \(baseName).md on disk and permanently delete \(url.lastPathComponent)."
        }
    }

    @ViewBuilder
    private var formFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch request {
            case .newEncryptedNote(let directoryURL):
                if directoryURL != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("File Name")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("Untitled.mdenc", text: $fileName)
                            .textFieldStyle(.roundedBorder)
                            .focused($initialFocus, equals: .fileName)
                            .disabled(session.isPerformingCryptoWork)
                            .onSubmit { submit() }
                    }
                } else {
                    Text("You will choose where to save the .mdenc file after confirming your password.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                passwordField(title: "Password", text: $password, focus: .password)
                passwordField(title: "Confirm Password", text: $confirmPassword, focus: nil)

            case .encryptCurrentNote:
                passwordField(title: "Password", text: $password, focus: .password)
                passwordField(title: "Confirm Password", text: $confirmPassword, focus: nil)

            case .changePassword:
                passwordField(title: "Current Password", text: $currentPassword, focus: .currentPassword)
                Divider()
                    .padding(.vertical, 2)
                passwordField(title: "New Password", text: $password, focus: .password)
                passwordField(title: "Confirm New Password", text: $confirmPassword, focus: nil)

            case .removeEncryption:
                passwordField(title: "Password", text: $password, focus: .password)
            }
        }
    }

    private func passwordField(title: String, text: Binding<String>, focus: FocusTarget?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Group {
                if let focus {
                    SecureField(title, text: text)
                        .focused($initialFocus, equals: focus)
                } else {
                    SecureField(title, text: text)
                }
            }
            .textFieldStyle(.roundedBorder)
            .disabled(session.isPerformingCryptoWork)
            .onSubmit {
                submit()
            }
        }
    }

    private func isValidFileName(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && trimmed != "."
            && trimmed != ".."
            && !trimmed.contains("/")
            && !trimmed.contains("\0")
    }

    private func clearPasswords() {
        currentPassword = ""
        password = ""
        confirmPassword = ""
    }

    private func closeSheet() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private func submit() {
        guard isFormValid, !session.isPerformingCryptoWork else { return }
        session.userDidInteract()
        errorMessage = nil

        switch request {
        case .newEncryptedNote(let directoryURL):
            let targetURL: URL
            if let directoryURL {
                let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
                targetURL = directoryURL.appendingPathComponent(trimmed)
            } else {
                let panel = NSSavePanel()
                panel.title = "New Encrypted Note"
                panel.allowedContentTypes = [.encryptedMarkdownNote]
                panel.allowsOtherFileTypes = false
                panel.canCreateDirectories = true
                panel.nameFieldStringValue = "Untitled.mdenc"
                panel.directoryURL = session.activeFileURL?.deletingLastPathComponent()
                guard panel.runModal() == .OK, let selectedURL = panel.url else {
                    clearPasswords()
                    return
                }
                targetURL = selectedURL
            }

            let submittedPassword = password
            clearPasswords()
            Task { @MainActor in
                do {
                    try await session.createNewEncryptedNote(
                        at: targetURL,
                        password: submittedPassword,
                        resolveUnsavedUntitled: resolveUnsavedUntitled
                    )
                    closeSheet()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }

        case .encryptCurrentNote:
            let submittedPassword = password
            clearPasswords()
            Task { @MainActor in
                do {
                    _ = try await session.encryptActivePlaintextNote(password: submittedPassword)
                    closeSheet()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }

        case .changePassword(let url):
            let submittedCurrentPassword = currentPassword
            let submittedNewPassword = password
            clearPasswords()
            Task { @MainActor in
                do {
                    try await session.changePasswordForEncryptedNote(
                        at: url,
                        currentPassword: submittedCurrentPassword,
                        newPassword: submittedNewPassword
                    )
                    closeSheet()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }

        case .removeEncryption(let url):
            let submittedPassword = password
            clearPasswords()
            Task { @MainActor in
                do {
                    _ = try await session.removeEncryptionPermanently(at: url, password: submittedPassword)
                    closeSheet()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
