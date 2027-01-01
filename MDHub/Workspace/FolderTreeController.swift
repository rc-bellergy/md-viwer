import Foundation
import UniformTypeIdentifiers
import Combine

enum FolderTreeError: LocalizedError, Equatable {
    case invalidName
    case itemAlreadyExists(String)
    case outsideWorkspace

    var errorDescription: String? {
        switch self {
        case .invalidName:
            return "The name cannot be empty, '.' or '..', or contain '/' or null characters."
        case .itemAlreadyExists(let name):
            return "An item named '\(name)' already exists."
        case .outsideWorkspace:
            return "The target location is outside the open workspace folder."
        }
    }
}

struct FolderTreeNode: Identifiable, Equatable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let fileKind: WorkspaceFileKind
    var isExpanded: Bool
    var children: [FolderTreeNode]?

    var id: URL { url.standardizedFileURL }
}

@MainActor
final class FolderTreeController: ObservableObject {
    @Published private(set) var rootURL: URL?
    @Published private(set) var rootNodes: [FolderTreeNode] = []
    @Published private(set) var expandedDirectories: Set<URL> = []

    var onRefreshCompleted: (() -> Void)?

    private let fileManager: FileManager
    private var watchedSources: [URL: DispatchSourceFileSystemObject] = [:]
    private var debounceTask: Task<Void, Never>?

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    deinit {
        debounceTask?.cancel()
        for source in watchedSources.values {
            source.cancel()
        }
    }

    func setRootFolder(_ url: URL?) {
        debounceTask?.cancel()
        debounceTask = nil
        cancelAllWatchers()
        expandedDirectories.removeAll()
        rootURL = url?.standardizedFileURL
        refresh()
    }

    func isExpanded(_ directoryURL: URL) -> Bool {
        expandedDirectories.contains(directoryKey(for: directoryURL))
    }

    func toggleExpansion(for directoryURL: URL) {
        guard let rootURL else { return }
        let key = directoryKey(for: directoryURL)
        guard isEntryStrictlyInside(key, workspaceRoot: rootURL) else { return }

        if expandedDirectories.contains(key) {
            expandedDirectories.remove(key)
        } else {
            expandedDirectories.insert(key)
        }
        refresh()
    }

    func expandToReveal(fileURL: URL) {
        guard let rootURL else { return }
        let normalizedRoot = directoryKey(for: rootURL)
        let normalizedFile = directoryKey(for: fileURL)

        let relativeComponents: [String]?
        if let directRelative = Self.relativePathComponents(of: normalizedFile, inside: normalizedRoot), !directRelative.isEmpty {
            relativeComponents = directRelative
        } else {
            let canonicalRoot = canonicalKey(for: rootURL)
            let canonicalFile = canonicalKey(for: fileURL)
            if let canonicalRelative = Self.relativePathComponents(of: canonicalFile, inside: canonicalRoot), !canonicalRelative.isEmpty {
                relativeComponents = canonicalRelative
            } else {
                relativeComponents = nil
            }
        }

        guard let components = relativeComponents, components.count > 1 else {
            return
        }

        var cursor = normalizedRoot
        var didChange = false
        for component in components.dropLast() {
            cursor = directoryKey(for: cursor.appendingPathComponent(component))
            if expandedDirectories.insert(cursor).inserted {
                didChange = true
            }
        }

        if didChange {
            refresh()
        }
    }

    func refresh() {
        guard let rootURL else {
            rootNodes = []
            syncWatchers(for: [])
            onRefreshCompleted?()
            return
        }

        // Remove expanded entries whose folders no longer exist on disk.
        let validExpanded = expandedDirectories.filter { directoryURL in
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        if validExpanded != expandedDirectories {
            expandedDirectories = validExpanded
        }

        let canonicalRoot = canonicalKey(for: rootURL)
        var visibleCanonicalDirectories: Set<URL> = [canonicalRoot]
        rootNodes = buildNodes(
            in: rootURL,
            activeAncestors: [canonicalRoot],
            visibleCanonicalDirectories: &visibleCanonicalDirectories
        )
        syncWatchers(for: visibleCanonicalDirectories)
        onRefreshCompleted?()
    }

    func createPlainNote(named rawName: String, in directoryURL: URL, initialText: String = "") throws -> URL {
        guard let rootURL, isEqualOrInside(directoryURL, workspaceRoot: rootURL) else {
            throw FolderTreeError.outsideWorkspace
        }

        let validated = try validateItemName(rawName)
        let candidateURL = URL(fileURLWithPath: validated)
        let finalName = UTType.workspaceFileKind(for: candidateURL) == .markdownOrText ? validated : "\(validated).md"
        let destinationURL = directoryKey(for: directoryURL.appendingPathComponent(finalName))

        guard isStrictlyInside(destinationURL, workspaceRoot: rootURL) else {
            throw FolderTreeError.outsideWorkspace
        }
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw FolderTreeError.itemAlreadyExists(finalName)
        }

        try MarkdownDocument.saveText(initialText, to: destinationURL)
        refresh()
        return destinationURL
    }

    func createSubfolder(named rawName: String, in directoryURL: URL) throws -> URL {
        guard let rootURL, isEqualOrInside(directoryURL, workspaceRoot: rootURL) else {
            throw FolderTreeError.outsideWorkspace
        }

        let validated = try validateItemName(rawName)
        let destinationURL = directoryKey(for: directoryURL.appendingPathComponent(validated))

        guard isStrictlyInside(destinationURL, workspaceRoot: rootURL) else {
            throw FolderTreeError.outsideWorkspace
        }
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw FolderTreeError.itemAlreadyExists(validated)
        }

        try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: false)
        refresh()
        return destinationURL
    }

    func renameItem(at sourceURL: URL, to newName: String) throws -> URL {
        guard let rootURL, isEntryStrictlyInside(sourceURL, workspaceRoot: rootURL) else {
            throw FolderTreeError.outsideWorkspace
        }

        let validated = try validateItemName(newName)
        let normalizedSource = directoryKey(for: sourceURL)
        let destinationURL = directoryKey(for: normalizedSource.deletingLastPathComponent().appendingPathComponent(validated))

        guard isEntryStrictlyInside(destinationURL, workspaceRoot: rootURL) else {
            throw FolderTreeError.outsideWorkspace
        }

        if normalizedSource == destinationURL {
            return normalizedSource
        }

        if fileManager.fileExists(atPath: destinationURL.path) && !isSameFile(normalizedSource, destinationURL) {
            throw FolderTreeError.itemAlreadyExists(validated)
        }

        try fileManager.moveItem(at: normalizedSource, to: destinationURL)

        var migratedExpanded = Set<URL>()
        for expandedURL in expandedDirectories {
            if expandedURL == normalizedSource {
                migratedExpanded.insert(destinationURL)
            } else if let relative = Self.relativePathComponents(of: expandedURL, inside: normalizedSource), !relative.isEmpty {
                let relocated = relative.reduce(destinationURL) { partial, component in
                    partial.appendingPathComponent(component)
                }
                migratedExpanded.insert(directoryKey(for: relocated))
            } else {
                migratedExpanded.insert(expandedURL)
            }
        }
        expandedDirectories = migratedExpanded

        refresh()
        return destinationURL
    }

    func moveItemToTrash(at targetURL: URL) throws {
        guard let rootURL, isEntryStrictlyInside(targetURL, workspaceRoot: rootURL) else {
            throw FolderTreeError.outsideWorkspace
        }

        let normalizedTarget = directoryKey(for: targetURL)
        try fileManager.trashItem(at: normalizedTarget, resultingItemURL: nil)

        expandedDirectories = expandedDirectories.filter { expandedURL in
            if expandedURL == normalizedTarget {
                return false
            }
            if let relative = Self.relativePathComponents(of: expandedURL, inside: normalizedTarget), !relative.isEmpty {
                return false
            }
            return true
        }

        refresh()
    }

    // MARK: - Private Helpers

    private func buildNodes(
        in directoryURL: URL,
        activeAncestors: Set<URL>,
        visibleCanonicalDirectories: inout Set<URL>
    ) -> [FolderTreeNode] {
        let resourceKeys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .isHiddenKey
        ]

        guard let entries = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var nodes: [FolderTreeNode] = []
        nodes.reserveCapacity(entries.count)

        for entryURL in entries {
            let name = entryURL.lastPathComponent
            guard !name.hasPrefix(".") else { continue }

            let values = try? entryURL.resourceValues(forKeys: resourceKeys)
            if values?.isHidden == true { continue }

            let canonicalEntry = canonicalKey(for: entryURL)
            let isExpandableDirectory: Bool
            if values?.isSymbolicLink == true {
                let resolvedValues = try? canonicalEntry.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                let isPackage = (values?.isPackage == true)
                    || (resolvedValues?.isPackage == true)
                    || Self.hasPackageExtension(entryURL)
                    || Self.hasPackageExtension(canonicalEntry)
                isExpandableDirectory = (resolvedValues?.isDirectory == true) && !isPackage
            } else {
                let isPackage = (values?.isPackage == true) || Self.hasPackageExtension(entryURL)
                isExpandableDirectory = (values?.isDirectory == true) && !isPackage
            }

            let normalizedEntry = entryURL.standardizedFileURL
            let expansionKey = directoryKey(for: normalizedEntry)
            let fileKind: WorkspaceFileKind = isExpandableDirectory ? .other : UTType.workspaceFileKind(for: normalizedEntry)

            if isExpandableDirectory && expandedDirectories.contains(expansionKey) {
                if activeAncestors.contains(canonicalEntry) {
                    nodes.append(
                        FolderTreeNode(
                            url: normalizedEntry,
                            name: name,
                            isDirectory: true,
                            fileKind: fileKind,
                            isExpanded: true,
                            children: []
                        )
                    )
                } else {
                    visibleCanonicalDirectories.insert(canonicalEntry)
                    let childNodes = buildNodes(
                        in: normalizedEntry,
                        activeAncestors: activeAncestors.union([canonicalEntry]),
                        visibleCanonicalDirectories: &visibleCanonicalDirectories
                    )
                    nodes.append(
                        FolderTreeNode(
                            url: normalizedEntry,
                            name: name,
                            isDirectory: true,
                            fileKind: fileKind,
                            isExpanded: true,
                            children: childNodes
                        )
                    )
                }
            } else {
                nodes.append(
                    FolderTreeNode(
                        url: normalizedEntry,
                        name: name,
                        isDirectory: isExpandableDirectory,
                        fileKind: fileKind,
                        isExpanded: false,
                        children: nil
                    )
                )
            }
        }

        nodes.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            if comparison != .orderedSame {
                return comparison == .orderedAscending
            }
            return lhs.name < rhs.name
        }

        return nodes
    }

    private func syncWatchers(for desiredCanonicalDirectories: Set<URL>) {
        let staleKeys = watchedSources.keys.filter { !desiredCanonicalDirectories.contains($0) }
        for key in staleKeys {
            watchedSources[key]?.cancel()
            watchedSources.removeValue(forKey: key)
        }

        for canonicalDir in desiredCanonicalDirectories where watchedSources[canonicalDir] == nil {
            let fd = open(canonicalDir.path, O_EVTONLY)
            guard fd >= 0 else { continue }

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .attrib],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.scheduleDebouncedRefresh()
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            watchedSources[canonicalDir] = source
        }
    }

    private func cancelAllWatchers() {
        for source in watchedSources.values {
            source.cancel()
        }
        watchedSources.removeAll()
    }

    private func scheduleDebouncedRefresh() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 150_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func validateItemName(_ rawName: String) throws -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\0") else {
            throw FolderTreeError.invalidName
        }
        return trimmed
    }

    private func directoryKey(for url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: false)
    }

    private func canonicalKey(for url: URL) -> URL {
        URL(fileURLWithPath: url.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: false)
    }

    private func isEqualOrInside(_ candidateURL: URL, workspaceRoot: URL) -> Bool {
        let canonicalCandidate = canonicalKey(for: candidateURL)
        let canonicalRoot = canonicalKey(for: workspaceRoot)
        return Self.relativePathComponents(of: canonicalCandidate, inside: canonicalRoot) != nil
    }

    private func isStrictlyInside(_ candidateURL: URL, workspaceRoot: URL) -> Bool {
        let canonicalCandidate = canonicalKey(for: candidateURL)
        let canonicalRoot = canonicalKey(for: workspaceRoot)
        guard let relative = Self.relativePathComponents(of: canonicalCandidate, inside: canonicalRoot) else {
            return false
        }
        return !relative.isEmpty
    }

    private func isEntryStrictlyInside(_ entryURL: URL, workspaceRoot: URL) -> Bool {
        let normalizedEntry = directoryKey(for: entryURL)
        let normalizedRoot = directoryKey(for: workspaceRoot)
        guard normalizedEntry != normalizedRoot else {
            return false
        }
        return isEqualOrInside(normalizedEntry.deletingLastPathComponent(), workspaceRoot: workspaceRoot)
    }

    private func isSameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsID = try? lhs.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject,
              let rhsID = try? rhs.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject else {
            return false
        }
        return lhsID.isEqual(rhsID)
    }

    private static func relativePathComponents(of target: URL, inside ancestor: URL) -> [String]? {
        let targetComponents = target.standardizedFileURL.pathComponents
        let ancestorComponents = ancestor.standardizedFileURL.pathComponents
        guard targetComponents.count >= ancestorComponents.count else {
            return nil
        }
        guard Array(targetComponents.prefix(ancestorComponents.count)) == ancestorComponents else {
            return nil
        }
        return Array(targetComponents.dropFirst(ancestorComponents.count))
    }

    private static func hasPackageExtension(_ url: URL) -> Bool {
        let ext = url.pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else {
            return false
        }
        return type.conforms(to: .package) || type.conforms(to: .bundle)
    }
}
