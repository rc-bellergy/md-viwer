import SwiftUI

struct WorkspaceSidebarView: View {
    @ObservedObject var session: WorkspaceSession
    let headings: [TOCHeading]
    let activeHeadingID: String?
    let onSelectHeading: (TOCHeading) -> Void
    let onOpenFolder: () -> Void
    let onOpenContainingFolder: () -> Void
    let onSelectFile: (URL) -> Void
    let onRequestEncryptionSheet: (EncryptionSheetRequest) -> Void
    var onResolveUnsavedUntitled: (() async -> UnsavedDecision)? = nil

    @State private var promptState: FolderTreePromptState?

    private var isLockedEncrypted: Bool {
        if case .lockedEncrypted = session.documentState {
            return true
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let rootURL = session.rootFolderURL {
                folderWorkspaceHeader(rootURL: rootURL)
                Divider()

                switch session.sidebarTab {
                case .files:
                    FolderTreeView(
                        session: session,
                        onSelectFile: onSelectFile,
                        onRequestEncryptionSheet: onRequestEncryptionSheet,
                        onResolveUnsavedUntitled: onResolveUnsavedUntitled
                    )
                case .outline:
                    SidebarTOCView(
                        headings: isLockedEncrypted ? [] : headings,
                        activeHeadingID: activeHeadingID,
                        showsHeader: false,
                        isLockedEncrypted: isLockedEncrypted,
                        onSelectHeading: onSelectHeading
                    )
                }
            } else {
                singleFileHeader
                Divider()
                SidebarTOCView(
                    headings: isLockedEncrypted ? [] : headings,
                    activeHeadingID: activeHeadingID,
                    showsHeader: false,
                    isLockedEncrypted: isLockedEncrypted,
                    onSelectHeading: onSelectHeading
                )
            }
        }
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .sheet(item: $promptState) { state in
            FolderTreePromptSheet(
                state: state,
                session: session,
                onSelectFile: onSelectFile,
                onDismiss: {
                    promptState = nil
                }
            )
        }
    }

    private func folderWorkspaceHeader(rootURL: URL) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("", selection: $session.sidebarTab) {
                ForEach(SidebarTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, session.sidebarTab == .files ? 6 : 8)

            if session.sidebarTab == .files {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(rootURL.lastPathComponent)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)

                    Button {
                        session.userDidInteract()
                        session.folderTree.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh Folder")

                    Menu {
                        Button("New Note…") {
                            session.userDidInteract()
                            promptState = .newNote(directoryURL: rootURL)
                        }
                        Button("New Encrypted Note…") {
                            session.userDidInteract()
                            onRequestEncryptionSheet(.newEncryptedNote(directoryURL: rootURL))
                        }
                        Button("New Folder…") {
                            session.userDidInteract()
                            promptState = .newFolder(directoryURL: rootURL)
                        }
                        Divider()
                        Button("Open Another Folder…") {
                            session.userDidInteract()
                            onOpenFolder()
                        }
                        Button("Close Folder") {
                            session.userDidInteract()
                            session.closeFolder()
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption.weight(.semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("New Item or Folder Actions")
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
    }

    private var singleFileHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "list.bullet.indent")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("Table of Contents")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)

            if session.activeFileURL != nil {
                Button {
                    session.userDidInteract()
                    onOpenContainingFolder()
                } label: {
                    Image(systemName: "folder")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Open Containing Folder")
            }

            Button {
                session.userDidInteract()
                onOpenFolder()
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Open Folder…")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}
