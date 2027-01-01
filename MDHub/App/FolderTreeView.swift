import AppKit
import SwiftUI
import UniformTypeIdentifiers

private func canonicalPath(for url: URL) -> String {
    url.resolvingSymlinksInPath().standardizedFileURL.path
}

private func canonicalURL(for url: URL) -> URL {
    URL(fileURLWithPath: canonicalPath(for: url), isDirectory: false)
}

private func isSameCanonicalPath(_ lhs: URL, _ rhs: URL) -> Bool {
    canonicalPath(for: lhs) == canonicalPath(for: rhs)
}

private func relativeCanonicalPathComponents(of target: URL, inside ancestor: URL) -> [String]? {
    let targetComponents = canonicalURL(for: target).pathComponents
    let ancestorComponents = canonicalURL(for: ancestor).pathComponents
    guard targetComponents.count >= ancestorComponents.count else {
        return nil
    }
    guard Array(targetComponents.prefix(ancestorComponents.count)) == ancestorComponents else {
        return nil
    }
    return Array(targetComponents.dropFirst(ancestorComponents.count))
}

enum FolderTreePromptState: Identifiable {
    case newNote(directoryURL: URL)
    case newFolder(directoryURL: URL)
    case rename(node: FolderTreeNode)

    var id: String {
        switch self {
        case .newNote(let directoryURL):
            return "newNote:\(canonicalPath(for: directoryURL))"
        case .newFolder(let directoryURL):
            return "newFolder:\(canonicalPath(for: directoryURL))"
        case .rename(let node):
            return "rename:\(canonicalPath(for: node.url))"
        }
    }
}

struct FolderTreeView: View {
    @ObservedObject var session: WorkspaceSession
    let onSelectFile: (URL) -> Void
    let onRequestEncryptionSheet: (EncryptionSheetRequest) -> Void
    var onResolveUnsavedUntitled: (() async -> UnsavedDecision)? = nil

    @State private var selectedOtherURL: URL?
    @State private var hoveredURL: URL?
    @State private var promptState: FolderTreePromptState?
    @State private var pendingTrashNode: FolderTreeNode?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if session.folderTree.rootNodes.isEmpty {
                emptyFolderView
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(session.folderTree.rootNodes) { node in
                            FolderTreeBranchView(
                                node: node,
                                depth: 0,
                                session: session,
                                selectedOtherURL: selectedOtherURL,
                                hoveredURL: hoveredURL,
                                onHoverChange: { url, isHovering in
                                    if isHovering {
                                        hoveredURL = url
                                    } else if hoveredURL == url {
                                        hoveredURL = nil
                                    }
                                },
                                onTapNode: handleTap,
                                onDoubleTapOther: handleDoubleTapOther,
                                contextMenuBuilder: { targetNode in
                                    AnyView(contextMenuItems(for: targetNode))
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
                .contextMenu {
                    rootContextMenuItems
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: session.activeFileURL) { _, newURL in
            guard let newURL else { return }
            if let selected = selectedOtherURL, !isSameCanonicalPath(selected, newURL) {
                selectedOtherURL = nil
            }
        }
        .sheet(item: $promptState) { state in
            FolderTreePromptSheet(
                state: state,
                session: session,
                onSelectFile: { url in
                    selectedOtherURL = nil
                    onSelectFile(url)
                },
                onRenamed: { oldCanonicalURL, newURL in
                    if let selected = selectedOtherURL,
                       let relative = relativeCanonicalPathComponents(of: selected, inside: oldCanonicalURL) {
                        let newCanonicalBase = canonicalURL(for: newURL)
                        selectedOtherURL = canonicalURL(for: relative.reduce(newCanonicalBase) { partial, component in
                            partial.appendingPathComponent(component)
                        })
                    }
                },
                onDismiss: {
                    promptState = nil
                }
            )
        }
        .confirmationDialog(
            pendingTrashDialogTitle,
            isPresented: Binding(
                get: { pendingTrashNode != nil },
                set: { if !$0 { pendingTrashNode = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) {
                guard let node = pendingTrashNode else { return }
                performMoveToTrash(node)
            }
            Button("Cancel", role: .cancel) {
                pendingTrashNode = nil
            }
        } message: {
            Text(pendingTrashDialogMessage)
        }
        .alert(
            "Folder Action Failed",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var emptyFolderView: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "folder")
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text("Folder is Empty")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Text("Create a note or folder using the + menu above.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .contextMenu {
            rootContextMenuItems
        }
    }

    private var pendingTrashDialogTitle: String {
        guard let node = pendingTrashNode else { return "Move to Trash?" }
        return "Move “\(node.name)” to Trash?"
    }

    private var pendingTrashDialogMessage: String {
        guard let node = pendingTrashNode else { return "" }
        if node.isDirectory {
            return "This folder and its contents will be moved to the Trash."
        }
        return "This item will be moved to the Trash."
    }

    private func handleTap(_ node: FolderTreeNode) {
        session.userDidInteract()
        if node.isDirectory {
            session.folderTree.toggleExpansion(for: node.url)
            return
        }

        switch node.fileKind {
        case .markdownOrText, .encryptedNote, .importableDocx, .importableXlsx:
            selectedOtherURL = nil
            onSelectFile(node.url)
        case .other:
            selectedOtherURL = canonicalURL(for: node.url)
        }
    }

    private func handleDoubleTapOther(_ node: FolderTreeNode) {
        session.userDidInteract()
        selectedOtherURL = canonicalURL(for: node.url)
        NSWorkspace.shared.open(node.url)
    }

    @ViewBuilder
    private var rootContextMenuItems: some View {
        if let rootURL = session.rootFolderURL {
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
            Button("Reveal in Finder") {
                session.userDidInteract()
                NSWorkspace.shared.activateFileViewerSelecting([rootURL])
            }
        }
    }

    @ViewBuilder
    private func contextMenuItems(for node: FolderTreeNode) -> some View {
        if node.isDirectory {
            Button("New Note…") {
                session.userDidInteract()
                promptState = .newNote(directoryURL: node.url)
            }
            Button("New Encrypted Note…") {
                session.userDidInteract()
                onRequestEncryptionSheet(.newEncryptedNote(directoryURL: node.url))
            }
            Button("New Folder…") {
                session.userDidInteract()
                promptState = .newFolder(directoryURL: node.url)
            }
            Divider()
            Button("Rename…") {
                session.userDidInteract()
                promptState = .rename(node: node)
            }
            Button("Move to Trash", role: .destructive) {
                session.userDidInteract()
                pendingTrashNode = node
            }
            Button("Reveal in Finder") {
                session.userDidInteract()
                NSWorkspace.shared.activateFileViewerSelecting([node.url])
            }
        } else {
            switch node.fileKind {
            case .markdownOrText:
                Button("Encrypt Note…") {
                    requestEncrypt(for: node)
                }
                Divider()
                commonFileContextMenuItems(for: node)

            case .encryptedNote:
                if session.keyStore.isUnlocked(node.url) {
                    Button("Lock Note") {
                        performLockNote(at: node.url)
                    }
                }
                Button("Change Password…") {
                    session.userDidInteract()
                    onRequestEncryptionSheet(.changePassword(url: node.url))
                }
                Button("Remove Encryption…") {
                    session.userDidInteract()
                    onRequestEncryptionSheet(.removeEncryption(url: node.url))
                }
                Divider()
                commonFileContextMenuItems(for: node)

            case .importableDocx, .importableXlsx:
                Button("Import as Markdown…") {
                    session.userDidInteract()
                    selectedOtherURL = nil
                    onSelectFile(node.url)
                }
                Button("Open in Default Application") {
                    session.userDidInteract()
                    NSWorkspace.shared.open(node.url)
                }
                Divider()
                commonFileContextMenuItems(for: node)

            case .other:
                Button("Open in Default Application") {
                    session.userDidInteract()
                    NSWorkspace.shared.open(node.url)
                }
                Divider()
                commonFileContextMenuItems(for: node)
            }
        }
    }

    @ViewBuilder
    private func commonFileContextMenuItems(for node: FolderTreeNode) -> some View {
        Button("Rename…") {
            session.userDidInteract()
            promptState = .rename(node: node)
        }
        Button("Move to Trash", role: .destructive) {
            session.userDidInteract()
            pendingTrashNode = node
        }
        Button("Reveal in Finder") {
            session.userDidInteract()
            NSWorkspace.shared.activateFileViewerSelecting([node.url])
        }
    }

    private func requestEncrypt(for node: FolderTreeNode) {
        session.userDidInteract()
        selectedOtherURL = nil
        if let activeURL = session.activeFileURL,
           isSameCanonicalPath(activeURL, node.url),
           session.documentState == .editingPlaintext {
            onRequestEncryptionSheet(.encryptCurrentNote)
            return
        }

        Task { @MainActor in
            do {
                _ = try await session.selectFileInWorkspace(
                    node.url,
                    resolveUnsavedUntitled: onResolveUnsavedUntitled
                )
                if let activeURL = session.activeFileURL,
                   isSameCanonicalPath(activeURL, node.url),
                   session.documentState == .editingPlaintext {
                    onRequestEncryptionSheet(.encryptCurrentNote)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func performLockNote(at url: URL) {
        session.userDidInteract()
        do {
            try session.lockNote(at: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func performMoveToTrash(_ node: FolderTreeNode) {
        let trashedURL = node.url
        let trashedCanonical = canonicalURL(for: trashedURL)
        pendingTrashNode = nil
        session.userDidInteract()

        do {
            try session.folderTree.moveItemToTrash(at: trashedURL)
            session.handleItemTrashed(at: trashedURL)
            if let selected = selectedOtherURL,
               relativeCanonicalPathComponents(of: selected, inside: trashedCanonical) != nil {
                selectedOtherURL = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct FolderTreeBranchView: View {
    let node: FolderTreeNode
    let depth: Int
    @ObservedObject var session: WorkspaceSession
    let selectedOtherURL: URL?
    let hoveredURL: URL?
    let onHoverChange: (URL, Bool) -> Void
    let onTapNode: (FolderTreeNode) -> Void
    let onDoubleTapOther: (FolderTreeNode) -> Void
    let contextMenuBuilder: (FolderTreeNode) -> AnyView

    private var isActive: Bool {
        session.activeFileURL.map { isSameCanonicalPath($0, node.url) } ?? false
    }

    private var isSelectedOther: Bool {
        !node.isDirectory && node.fileKind == .other && (selectedOtherURL.map { isSameCanonicalPath($0, node.url) } ?? false)
    }

    private var isHighlighted: Bool {
        isActive || isSelectedOther
    }

    private var isHovered: Bool {
        hoveredURL == node.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            rowView
            if node.isDirectory, node.isExpanded, let children = node.children, !children.isEmpty {
                ForEach(children) { child in
                    FolderTreeBranchView(
                        node: child,
                        depth: depth + 1,
                        session: session,
                        selectedOtherURL: selectedOtherURL,
                        hoveredURL: hoveredURL,
                        onHoverChange: onHoverChange,
                        onTapNode: onTapNode,
                        onDoubleTapOther: onDoubleTapOther,
                        contextMenuBuilder: contextMenuBuilder
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var rowView: some View {
        let baseRow = rowContent
            .contentShape(Rectangle())
            .onHover { hovering in
                onHoverChange(node.id, hovering)
            }
            .contextMenu {
                contextMenuBuilder(node)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(node.name)
            .accessibilityAddTraits(.isButton)

        if !node.isDirectory && node.fileKind == .other {
            baseRow
                .onTapGesture {
                    onTapNode(node)
                }
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        onDoubleTapOther(node)
                    }
                )
        } else {
            baseRow
                .onTapGesture {
                    onTapNode(node)
                }
        }
    }

    private var rowContent: some View {
        HStack(spacing: 5) {
            Group {
                if node.isDirectory {
                    Image(systemName: node.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else {
                    Color.clear
                }
            }
            .frame(width: 12, height: 12)

            Image(systemName: iconName)
                .font(.system(size: 12.5))
                .foregroundStyle(iconColor)
                .frame(width: 16, alignment: .center)

            Text(node.name)
                .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(6 + depth * 12))
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(backgroundColor)
        )
    }

    private var iconName: String {
        if node.isDirectory {
            return node.isExpanded ? "folder.fill" : "folder"
        }
        switch node.fileKind {
        case .markdownOrText:
            return "doc.text"
        case .encryptedNote:
            return session.keyStore.isUnlocked(node.url) ? "lock.open.fill" : "lock.fill"
        case .importableDocx:
            return "doc.richtext"
        case .importableXlsx:
            return "tablecells"
        case .other:
            return Self.isImageFile(node.url) ? "photo" : "doc"
        }
    }

    private var iconColor: Color {
        if node.isDirectory {
            return .secondary
        }
        switch node.fileKind {
        case .encryptedNote:
            if session.keyStore.isUnlocked(node.url) {
                return .orange
            }
            return isHighlighted ? .accentColor : .secondary
        case .markdownOrText, .importableDocx, .importableXlsx:
            return isHighlighted ? .accentColor : .secondary
        case .other:
            return isHighlighted ? .accentColor : Color.secondary.opacity(0.65)
        }
    }

    private var textColor: Color {
        if isActive {
            return .accentColor
        }
        if !node.isDirectory && node.fileKind == .other {
            return isSelectedOther ? .primary : .secondary
        }
        return .primary
    }

    private var backgroundColor: Color {
        if isHighlighted {
            return Color.accentColor.opacity(0.14)
        }
        if isHovered {
            return Color.primary.opacity(0.06)
        }
        return .clear
    }

    private static func isImageFile(_ url: URL) -> Bool {
        let ext = url.pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else {
            return false
        }
        return type.conforms(to: .image)
    }
}

struct FolderTreePromptSheet: View {
    let state: FolderTreePromptState
    @ObservedObject var session: WorkspaceSession
    let onSelectFile: (URL) -> Void
    var onRenamed: ((URL, URL) -> Void)? = nil
    let onDismiss: () -> Void

    @State private var inputText: String
    @State private var errorMessage: String?
    @FocusState private var isFieldFocused: Bool

    init(
        state: FolderTreePromptState,
        session: WorkspaceSession,
        onSelectFile: @escaping (URL) -> Void,
        onRenamed: ((URL, URL) -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.state = state
        self.session = session
        self.onSelectFile = onSelectFile
        self.onRenamed = onRenamed
        self.onDismiss = onDismiss

        switch state {
        case .newNote:
            self._inputText = State(initialValue: "Untitled.md")
        case .newFolder:
            self._inputText = State(initialValue: "")
        case .rename(let node):
            self._inputText = State(initialValue: node.name)
        }
    }

    private var title: String {
        switch state {
        case .newNote:
            return "New Note"
        case .newFolder:
            return "New Folder"
        case .rename:
            return "Rename"
        }
    }

    private var message: String {
        switch state {
        case .newNote(let directoryURL):
            return "Create a new Markdown or text note in “\(directoryURL.lastPathComponent)”."
        case .newFolder(let directoryURL):
            return "Create a new subfolder in “\(directoryURL.lastPathComponent)”."
        case .rename(let node):
            return "Enter a new name for “\(node.name)”."
        }
    }

    private var placeholder: String {
        switch state {
        case .newNote:
            return "Note name (e.g. Notes.md)"
        case .newFolder:
            return "Folder name"
        case .rename:
            return "New name"
        }
    }

    private var primaryButtonTitle: String {
        switch state {
        case .newNote, .newFolder:
            return "Create"
        case .rename:
            return "Rename"
        }
    }

    private var trimmedInput: String {
        inputText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)

            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)

            TextField(placeholder, text: $inputText)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit {
                    submit()
                }

            if let errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.red.opacity(0.08))
                )
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(primaryButtonTitle) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedInput.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            isFieldFocused = true
        }
    }

    private func submit() {
        guard !trimmedInput.isEmpty else { return }
        session.userDidInteract()
        errorMessage = nil

        do {
            switch state {
            case .newNote(let directoryURL):
                let newURL = try session.folderTree.createPlainNote(named: inputText, in: directoryURL)
                session.folderTree.expandToReveal(fileURL: newURL)
                onDismiss()
                onSelectFile(newURL)

            case .newFolder(let directoryURL):
                _ = try session.folderTree.createSubfolder(named: inputText, in: directoryURL)
                if session.rootFolderURL.map({ !isSameCanonicalPath(directoryURL, $0) }) ?? false,
                   !session.folderTree.isExpanded(directoryURL) {
                    session.folderTree.toggleExpansion(for: directoryURL)
                }
                onDismiss()

            case .rename(let node):
                let oldURL = node.url
                let oldCanonicalURL = canonicalURL(for: oldURL)
                let newURL = try session.folderTree.renameItem(at: oldURL, to: inputText)
                session.handleItemRenamed(from: oldURL, to: newURL)
                onRenamed?(oldCanonicalURL, newURL)
                onDismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
