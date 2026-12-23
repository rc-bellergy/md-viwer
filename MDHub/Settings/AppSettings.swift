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
        static let selectedDocxTemplateID = "selectedDocxTemplateID"
    }

    private let userDefaults: UserDefaults
    private var bookmarkDataList: [Data] = []
    private var activeSecurityScopedURLs: [URL] = []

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

    @Published var latexConfig: LaTeXConfig {
        didSet {
            saveLaTeXConfig()
        }
    }

    @Published private(set) var authorizedFolders: [URL] = []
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

        if let data = userDefaults.data(forKey: Keys.latexConfig),
           let decoded = try? JSONDecoder().decode(LaTeXConfig.self, from: data) {
            self.latexConfig = decoded
        } else {
            self.latexConfig = .default
        }

        loadAuthorizedFolders()
    }

    deinit {
        for url in activeSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
    }

    func addFolder(initialDirectory: URL? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = initialDirectory
        panel.prompt = "Authorize"
        panel.message = "Select a folder containing images referenced by your Markdown documents."

        guard panel.runModal() == .OK else { return }
        addAuthorizedFolders(panel.urls)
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
            if let activeIndex = activeSecurityScopedURLs.firstIndex(where: { $0.standardizedFileURL == removedURL.standardizedFileURL }) {
                activeSecurityScopedURLs[activeIndex].stopAccessingSecurityScopedResource()
                activeSecurityScopedURLs.remove(at: activeIndex)
            }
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

    private func saveLaTeXConfig() {
        guard let encoded = try? JSONEncoder().encode(latexConfig) else { return }
        userDefaults.set(encoded, forKey: Keys.latexConfig)
    }

    private func loadAuthorizedFolders() {
        let storedBookmarks = userDefaults.array(forKey: Keys.authorizedImageFolderBookmarks) as? [Data] ?? []
        var resolvedURLs: [URL] = []
        var validBookmarks: [Data] = []
        var needsRefresh = false

        for bookmark in storedBookmarks {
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
            if standardized.startAccessingSecurityScopedResource() {
                activeSecurityScopedURLs.append(standardized)
            }

            if isStale, let refreshed = makeBookmarkData(for: standardized) {
                validBookmarks.append(refreshed)
                needsRefresh = true
            } else {
                validBookmarks.append(bookmark)
            }
            resolvedURLs.append(standardized)
        }

        self.authorizedFolders = resolvedURLs
        self.bookmarkDataList = validBookmarks
        if needsRefresh {
            persistBookmarks()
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
}
