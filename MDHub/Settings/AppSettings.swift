import AppKit
import Combine
import Foundation
import SwiftUI

enum KeyBindingPreset: String, CaseIterable, Identifiable {
    case mweb = "MWeb"
    case standard = "Standard macOS"

    var id: String { rawValue }
}

enum EditorImageMode: String, CaseIterable, Identifiable {
    case showInEditor = "Show Image in Editor"
    case hideImages = "Hide Images"

    var id: String { rawValue }
}

enum WindowTabbingPreference: String, CaseIterable, Identifiable {
    case respectSystem = "Respect macOS System Setting"
    case alwaysTabs = "Always Prefer Tabs"
    case alwaysWindows = "Always Prefer Windows"

    var id: String { rawValue }
}

enum EditorAppearanceChoice: String, CaseIterable, Identifiable {
    case light = "Light"
    case dark = "Dark"
    case matchPreviewTheme = "Match Preview Theme"

    var id: String { rawValue }
}

enum AutoLockInterval: Int, CaseIterable, Identifiable {
    case oneMinute = 1
    case fiveMinutes = 5
    case tenMinutes = 10
    case thirtyMinutes = 30

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .oneMinute:
            return "After 1 Minute"
        case .fiveMinutes:
            return "After 5 Minutes"
        case .tenMinutes:
            return "After 10 Minutes"
        case .thirtyMinutes:
            return "After 30 Minutes"
        }
    }

    var seconds: TimeInterval {
        TimeInterval(rawValue * 60)
    }
}

struct LaTeXConfig: Codable, Equatable {
    var inlineDollar: Bool
    var inlineParen: Bool
    var displayDoubleDollar: Bool
    var displayBracket: Bool
    var customMacros: String

    static let `default` = LaTeXConfig(
        inlineDollar: true,
        inlineParen: true,
        displayDoubleDollar: true,
        displayBracket: true,
        customMacros: ""
    )

    init(
        inlineDollar: Bool = true,
        inlineParen: Bool = true,
        displayDoubleDollar: Bool = true,
        displayBracket: Bool = true,
        customMacros: String = ""
    ) {
        self.inlineDollar = inlineDollar
        self.inlineParen = inlineParen
        self.displayDoubleDollar = displayDoubleDollar
        self.displayBracket = displayBracket
        self.customMacros = customMacros
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Keys {
        static let fontName = "fontName"
        static let fontSize = "fontSize"
        static let previewFontSize = "previewFontSize"
        static let lineSpacing = "lineSpacing"
        static let textInsets = "textInsets"
        static let lineWidth = "lineWidth"
        static let keyBindingPreset = "keyBindingPreset"
        static let editorImageMode = "editorImageMode"
        static let windowTabbingPreference = "windowTabbingPreference"
        static let highlightCurrentLine = "highlightCurrentLine"
        static let enableLaTeX = "enableLaTeX"
        static let singleNewlineBreaks = "singleNewlineBreaks"
        static let enableTOC = "enableTOC"
        static let allowRemoteImages = "allowRemoteImages"
        static let autocorrectOrderedList = "autocorrectOrderedList"
        static let perCharacterUndo = "perCharacterUndo"
        static let selectedThemeID = "selectedThemeID"
        static let editorAppearance = "editorAppearance"
        static let latexConfig = "latexConfig"
        static let authorizedImageFolderBookmarks = "authorizedImageFolderBookmarks"
        static let recentWorkspaceFolderBookmarks = "recentWorkspaceFolderBookmarks"
        static let selectedDocxTemplateID = "selectedDocxTemplateID"
        static let autoLockInterval = "autoLockInterval"
        static let lockOnFileSwitch = "lockOnFileSwitch"
    }

    private static let maxRecentWorkspaceFolders = 10

    private let userDefaults: UserDefaults
    private var bookmarkDataList: [Data] = []
    private var activeSecurityScopedURLs: [URL] = []
    private var recentWorkspaceBookmarkDataList: [Data] = []
    private var activeWorkspaceSecurityScopedURLs: [URL] = []

    @AppStorage var fontName: String
    @AppStorage var fontSize: Double
    @AppStorage var previewFontSize: Double
    @AppStorage var lineSpacing: Double
    @AppStorage var textInsets: Double
    @AppStorage var lineWidth: Double
    @AppStorage var keyBindingPreset: KeyBindingPreset
    @AppStorage var editorImageMode: EditorImageMode
    @AppStorage var windowTabbingPreference: WindowTabbingPreference
    @AppStorage var highlightCurrentLine: Bool
    @AppStorage var enableLaTeX: Bool
    @AppStorage var singleNewlineBreaks: Bool
    @AppStorage var enableTOC: Bool
    @AppStorage var allowRemoteImages: Bool
    @AppStorage var autocorrectOrderedList: Bool
    @AppStorage var perCharacterUndo: Bool
    @AppStorage var selectedThemeID: String
    @AppStorage var editorAppearance: EditorAppearanceChoice
    @AppStorage var selectedDocxTemplateID: String
    @AppStorage var autoLockInterval: AutoLockInterval
    @AppStorage var lockOnFileSwitch: Bool

    @Published var latexConfig: LaTeXConfig {
        didSet {
            saveLaTeXConfig()
        }
    }

    @Published private(set) var authorizedFolders: [URL] = []
    @Published private(set) var recentWorkspaceFolders: [URL] = []
    @Published private(set) var authorizationRevision: Int = 0

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        _fontName = AppStorage(wrappedValue: "Menlo", Keys.fontName, store: userDefaults)
        _fontSize = AppStorage(wrappedValue: 16, Keys.fontSize, store: userDefaults)
        _previewFontSize = AppStorage(wrappedValue: 16, Keys.previewFontSize, store: userDefaults)
        _lineSpacing = AppStorage(wrappedValue: 2, Keys.lineSpacing, store: userDefaults)
        _textInsets = AppStorage(wrappedValue: 20, Keys.textInsets, store: userDefaults)
        _lineWidth = AppStorage(wrappedValue: 760, Keys.lineWidth, store: userDefaults)
        _keyBindingPreset = AppStorage(wrappedValue: .mweb, Keys.keyBindingPreset, store: userDefaults)
        _editorImageMode = AppStorage(wrappedValue: .showInEditor, Keys.editorImageMode, store: userDefaults)
        _windowTabbingPreference = AppStorage(wrappedValue: .respectSystem, Keys.windowTabbingPreference, store: userDefaults)
        _highlightCurrentLine = AppStorage(wrappedValue: true, Keys.highlightCurrentLine, store: userDefaults)
        _enableLaTeX = AppStorage(wrappedValue: true, Keys.enableLaTeX, store: userDefaults)
        _singleNewlineBreaks = AppStorage(wrappedValue: true, Keys.singleNewlineBreaks, store: userDefaults)
        _enableTOC = AppStorage(wrappedValue: true, Keys.enableTOC, store: userDefaults)
        _allowRemoteImages = AppStorage(wrappedValue: false, Keys.allowRemoteImages, store: userDefaults)
        _autocorrectOrderedList = AppStorage(wrappedValue: true, Keys.autocorrectOrderedList, store: userDefaults)
        _perCharacterUndo = AppStorage(wrappedValue: true, Keys.perCharacterUndo, store: userDefaults)
        _selectedThemeID = AppStorage(wrappedValue: "one-teal", Keys.selectedThemeID, store: userDefaults)
        _editorAppearance = AppStorage(wrappedValue: .matchPreviewTheme, Keys.editorAppearance, store: userDefaults)
        _selectedDocxTemplateID = AppStorage(wrappedValue: "", Keys.selectedDocxTemplateID, store: userDefaults)
        _autoLockInterval = AppStorage(wrappedValue: .tenMinutes, Keys.autoLockInterval, store: userDefaults)
        _lockOnFileSwitch = AppStorage(wrappedValue: false, Keys.lockOnFileSwitch, store: userDefaults)

        if let data = userDefaults.data(forKey: Keys.latexConfig),
           let decoded = try? JSONDecoder().decode(LaTeXConfig.self, from: data) {
            self.latexConfig = decoded
        } else {
            self.latexConfig = .default
        }

        loadAuthorizedFolders()
        loadRecentWorkspaceFolders()
    }

    deinit {
        for url in activeSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        for url in activeWorkspaceSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
    }

    private static let broadSystemPaths: Set<String> = [
        "/",
        "/Users",
        "/Volumes",
        "/System",
        "/Applications",
        "/Library",
        "/private",
        "/var",
        "/tmp"
    ]

    /// Returns true if `url` points to a very broad directory (e.g. `/`, user home directory,
    /// or top-level system directories) where granting image read access expands exposure unnecessarily.
    static func isBroadScopeFolder(
        _ url: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let canonicalPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        let homePath = homeDirectory.standardizedFileURL.resolvingSymlinksInPath().path

        if Self.broadSystemPaths.contains(canonicalPath) || canonicalPath == homePath {
            return true
        }
        // Also flag any ancestor of the user's home directory
        if canonicalPath != "/" && homePath.hasPrefix(canonicalPath + "/") {
            return true
        }
        return false
    }

    static func broadScopeWarningMessage(
        for urls: [URL],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let broad = urls.filter { isBroadScopeFolder($0, homeDirectory: homeDirectory) }
        guard !broad.isEmpty else { return nil }
        let paths = broad.map { $0.standardizedFileURL.path }.joined(separator: "\n")
        return "You selected a broad folder:\n\(paths)\n\nAuthorizing a root, system, or home directory allows Markdown previews and exports to read image files anywhere inside it. Prefer authorizing only a specific project or assets folder."
    }

    func addFolder(initialDirectory: URL? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = initialDirectory
        panel.prompt = "Authorize"
        panel.message = "Select a folder containing images referenced by your Markdown documents. Avoid authorizing your entire Home or root folder."

        guard panel.runModal() == .OK else { return }

        let selectedURLs = panel.urls
        if let warning = Self.broadScopeWarningMessage(for: selectedURLs) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Broad Folder Scope Selected"
            alert.informativeText = warning
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Authorize Anyway")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }

        addAuthorizedFolders(selectedURLs)
    }

    func addAuthorizedFolders(_ urls: [URL]) {
        var didChange = false
        for url in urls {
            let standardized = url.standardizedFileURL
            if authorizedFolders.contains(where: { $0.standardizedFileURL == standardized }) {
                continue
            }
            guard let bookmark = makeBookmarkData(for: standardized) else {
                continue
            }
            if standardized.startAccessingSecurityScopedResource() {
                activeSecurityScopedURLs.append(standardized)
            }
            authorizedFolders.append(standardized)
            bookmarkDataList.append(bookmark)
            didChange = true
        }
        if didChange {
            authorizationRevision += 1
            persistBookmarks()
        }
    }

    func removeFolder(at offsets: IndexSet) {
        var didChange = false
        for index in offsets.sorted(by: >) {
            guard authorizedFolders.indices.contains(index) else { continue }
            let removedURL = authorizedFolders[index]
            stopSecurityScopedAccess(for: removedURL, in: &activeSecurityScopedURLs)
            authorizedFolders.remove(at: index)
            if bookmarkDataList.indices.contains(index) {
                bookmarkDataList.remove(at: index)
            }
            didChange = true
        }
        if didChange {
            authorizationRevision += 1
            persistBookmarks()
        }
    }

    func recordRecentWorkspaceFolder(_ url: URL) {
        let standardized = url.standardizedFileURL
        if let existingIndex = recentWorkspaceFolders.firstIndex(where: { $0.standardizedFileURL.path == standardized.path }) {
            guard existingIndex != 0 else { return }
            let existingURL = recentWorkspaceFolders.remove(at: existingIndex)
            recentWorkspaceFolders.insert(existingURL, at: 0)
            if recentWorkspaceBookmarkDataList.indices.contains(existingIndex) {
                let existingBookmark = recentWorkspaceBookmarkDataList.remove(at: existingIndex)
                recentWorkspaceBookmarkDataList.insert(existingBookmark, at: 0)
            } else if let refreshedBookmark = makeBookmarkData(for: standardized) {
                recentWorkspaceBookmarkDataList.insert(refreshedBookmark, at: 0)
            }
            authorizationRevision += 1
            persistRecentWorkspaceBookmarks()
            return
        }

        guard let bookmark = makeBookmarkData(for: standardized) else {
            return
        }
        if standardized.startAccessingSecurityScopedResource() {
            activeWorkspaceSecurityScopedURLs.append(standardized)
        }
        recentWorkspaceFolders.insert(standardized, at: 0)
        recentWorkspaceBookmarkDataList.insert(bookmark, at: 0)

        while recentWorkspaceFolders.count > Self.maxRecentWorkspaceFolders {
            let evicted = recentWorkspaceFolders.removeLast()
            if recentWorkspaceBookmarkDataList.count > Self.maxRecentWorkspaceFolders {
                recentWorkspaceBookmarkDataList.removeLast()
            }
            stopSecurityScopedAccess(for: evicted, in: &activeWorkspaceSecurityScopedURLs)
        }

        authorizationRevision += 1
        persistRecentWorkspaceBookmarks()
    }

    func clearRecentWorkspaceFolders() {
        let hadItems = !recentWorkspaceFolders.isEmpty || !recentWorkspaceBookmarkDataList.isEmpty
        for url in activeWorkspaceSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeWorkspaceSecurityScopedURLs.removeAll()
        recentWorkspaceFolders.removeAll()
        recentWorkspaceBookmarkDataList.removeAll()
        persistRecentWorkspaceBookmarks()
        if hadItems {
            authorizationRevision += 1
        }
    }

    func effectiveAuthorizedFolders(including workspaceRoot: URL?) -> [URL] {
        guard let workspaceRoot else {
            return authorizedFolders
        }
        let standardizedRoot = workspaceRoot.standardizedFileURL
        let rootPath = standardizedRoot.path
        return [standardizedRoot] + authorizedFolders.filter { $0.standardizedFileURL.path != rootPath }
    }

    private func saveLaTeXConfig() {
        guard let encoded = try? JSONEncoder().encode(latexConfig) else { return }
        userDefaults.set(encoded, forKey: Keys.latexConfig)
    }

    private func loadAuthorizedFolders() {
        let result = loadSecurityScopedBookmarks(forKey: Keys.authorizedImageFolderBookmarks, maxCount: nil)
        authorizedFolders = result.urls
        bookmarkDataList = result.bookmarks
        activeSecurityScopedURLs = result.activeURLs
        if result.needsRefresh {
            persistBookmarks()
        }
    }

    private func loadRecentWorkspaceFolders() {
        let result = loadSecurityScopedBookmarks(
            forKey: Keys.recentWorkspaceFolderBookmarks,
            maxCount: Self.maxRecentWorkspaceFolders
        )
        recentWorkspaceFolders = result.urls
        recentWorkspaceBookmarkDataList = result.bookmarks
        activeWorkspaceSecurityScopedURLs = result.activeURLs
        if result.needsRefresh {
            persistRecentWorkspaceBookmarks()
        }
    }

    private func loadSecurityScopedBookmarks(
        forKey key: String,
        maxCount: Int?
    ) -> (urls: [URL], bookmarks: [Data], activeURLs: [URL], needsRefresh: Bool) {
        let storedBookmarks = userDefaults.array(forKey: key) as? [Data] ?? []
        var resolvedURLs: [URL] = []
        var validBookmarks: [Data] = []
        var activeURLs: [URL] = []
        var needsRefresh = false

        for bookmark in storedBookmarks {
            if let maxCount, resolvedURLs.count >= maxCount {
                needsRefresh = true
                break
            }

            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                needsRefresh = true
                continue
            }

            let standardized = url.standardizedFileURL
            if resolvedURLs.contains(where: { $0.path == standardized.path }) {
                needsRefresh = true
                continue
            }

            if standardized.startAccessingSecurityScopedResource() {
                activeURLs.append(standardized)
            }

            if isStale, let refreshed = makeBookmarkData(for: standardized) {
                validBookmarks.append(refreshed)
                needsRefresh = true
            } else {
                validBookmarks.append(bookmark)
            }
            resolvedURLs.append(standardized)
        }

        return (resolvedURLs, validBookmarks, activeURLs, needsRefresh)
    }

    private func stopSecurityScopedAccess(for url: URL, in activeURLs: inout [URL]) {
        let standardizedPath = url.standardizedFileURL.path
        if let activeIndex = activeURLs.firstIndex(where: { $0.standardizedFileURL.path == standardizedPath }) {
            activeURLs[activeIndex].stopAccessingSecurityScopedResource()
            activeURLs.remove(at: activeIndex)
        }
    }

    private func makeBookmarkData(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private func persistBookmarks() {
        userDefaults.set(bookmarkDataList, forKey: Keys.authorizedImageFolderBookmarks)
    }

    private func persistRecentWorkspaceBookmarks() {
        userDefaults.set(recentWorkspaceBookmarkDataList, forKey: Keys.recentWorkspaceFolderBookmarks)
    }
}
