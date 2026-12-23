import XCTest
@testable import MDHub

final class AppSettingsAndThemeTests: XCTestCase {
    func testDefaultSettingsMatchReferenceSpec() {
        let suiteName = "AppSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)

        XCTAssertEqual(settings.fontName, "Menlo")
        XCTAssertEqual(settings.fontSize, 16)
        XCTAssertEqual(settings.lineSpacing, 2)
        XCTAssertEqual(settings.textInsets, 20)
        XCTAssertEqual(settings.lineWidth, 760)
        XCTAssertEqual(settings.keyBindingPreset, .mweb)
        XCTAssertEqual(settings.editorImageMode, .showInEditor)
        XCTAssertEqual(settings.windowTabbingPreference, .respectSystem)
        XCTAssertTrue(settings.highlightCurrentLine)
        XCTAssertTrue(settings.enableLaTeX)
        XCTAssertTrue(settings.singleNewlineBreaks)
        XCTAssertTrue(settings.enableTOC)
        XCTAssertFalse(settings.allowRemoteImages)
        XCTAssertTrue(settings.autocorrectOrderedList)
        XCTAssertTrue(settings.perCharacterUndo)
        XCTAssertEqual(settings.selectedThemeID, "one-teal")
        XCTAssertEqual(settings.editorAppearance, .matchPreviewTheme)
        XCTAssertEqual(settings.latexConfig, .default)
        XCTAssertTrue(settings.authorizedFolders.isEmpty)
    }

    func testThemeManagerLoadsBuiltInAndCustomCSSWithPolarityMetadata() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customDark = tempDir.appendingPathComponent("midnight.css")
        try "/* @appearance: dark */\nbody { background: #111; }".write(to: customDark, atomically: true, encoding: .utf8)

        let customLight = tempDir.appendingPathComponent("paper.css")
        try "body { background: #fafafa; }".write(to: customLight, atomically: true, encoding: .utf8)

        let manager = ThemeManager()
        let themes = manager.allThemes(customDirectory: tempDir)

        XCTAssertTrue(themes.contains { $0.id == "one-teal" && $0.polarity == .light })
        XCTAssertTrue(themes.contains { $0.id == "github-clean" && $0.polarity == .light })
        XCTAssertTrue(themes.contains { $0.id == "dark-slate" && $0.polarity == .dark })
        XCTAssertTrue(themes.contains { $0.id == "custom:midnight" && $0.polarity == .dark })
        XCTAssertTrue(themes.contains { $0.id == "custom:paper" && $0.polarity == .light })
    }

    func testEffectiveEditorAppearanceIgnoresSystemSettingAndRespectsUserChoice() {
        let manager = ThemeManager()
        XCTAssertEqual(manager.effectiveEditorAppearance(choice: .light, themeID: "dark-slate"), .light)
        XCTAssertEqual(manager.effectiveEditorAppearance(choice: .dark, themeID: "one-teal"), .dark)
        XCTAssertEqual(manager.effectiveEditorAppearance(choice: .matchPreviewTheme, themeID: "dark-slate"), .dark)
        XCTAssertEqual(manager.effectiveEditorAppearance(choice: .matchPreviewTheme, themeID: "one-teal"), .light)
    }

    func testThemeManagerResolvesFromCachedAvailableThemesWithoutRescanning() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = ThemeManager(customThemesDirectory: tempDir)
        XCTAssertFalse(manager.availableThemes.contains { $0.id == "custom:late" })

        let lateCSS = tempDir.appendingPathComponent("late.css")
        try "/* @appearance: dark */\nbody { background: #000; }".write(to: lateCSS, atomically: true, encoding: .utf8)

        // When customDirectory == nil, theme(withID:) must use cached availableThemes without rescanning disk
        XCTAssertEqual(manager.theme(withID: "custom:late").id, "one-teal")
        XCTAssertEqual(manager.effectiveEditorAppearance(choice: .matchPreviewTheme, themeID: "custom:late"), .light)

        // Explicit customDirectory still scans that directory
        XCTAssertEqual(manager.theme(withID: "custom:late", customDirectory: tempDir).id, "custom:late")
        XCTAssertEqual(manager.effectiveEditorAppearance(choice: .matchPreviewTheme, themeID: "custom:late", customDirectory: tempDir), .dark)

        // Refreshing populates availableThemes and allows nil-directory lookup
        manager.refreshThemes()
        XCTAssertEqual(manager.theme(withID: "custom:late").id, "custom:late")
        XCTAssertEqual(manager.effectiveEditorAppearance(choice: .matchPreviewTheme, themeID: "custom:late"), .dark)

        // Removing the file does not evict cached entry until refreshThemes()
        try FileManager.default.removeItem(at: lateCSS)
        XCTAssertEqual(manager.theme(withID: "custom:late").id, "custom:late")
    }

    func testCustomUserDefaultsIsolationAndLaTeXConfigPersistence() {
        let suiteName = "AppSettingsIsolation-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let sentinelFont = "TestUniqueFont-\(UUID().uuidString)"
        let settings = AppSettings(userDefaults: defaults)
        settings.fontName = sentinelFont
        settings.latexConfig = LaTeXConfig(
            inlineDollar: false,
            inlineParen: true,
            displayDoubleDollar: true,
            displayBracket: false,
            customMacros: "{\"RR\": \"\\\\mathbb{R}\"}"
        )

        XCTAssertNotEqual(UserDefaults.standard.string(forKey: "fontName"), sentinelFont)

        let reloaded = AppSettings(userDefaults: defaults)
        XCTAssertEqual(reloaded.fontName, sentinelFont)
        XCTAssertEqual(reloaded.latexConfig.inlineDollar, false)
        XCTAssertEqual(reloaded.latexConfig.displayBracket, false)
        XCTAssertEqual(reloaded.latexConfig.customMacros, "{\"RR\": \"\\\\mathbb{R}\"}")
    }

    func testAddAndRemoveAuthorizedFolderPersistsBookmarkInSandbox() throws {
        let suiteName = "AppSettingsBookmark-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let settings = AppSettings(userDefaults: defaults)
        XCTAssertEqual(settings.authorizationRevision, 0)
        settings.addAuthorizedFolders([folder])
        XCTAssertEqual(settings.authorizedFolders.count, 1, "Failed to bookmark folder at \(folder.path)")
        XCTAssertEqual(settings.authorizationRevision, 1)

        let reloaded = AppSettings(userDefaults: defaults)
        XCTAssertEqual(reloaded.authorizedFolders.map(\.standardizedFileURL), [folder.standardizedFileURL])

        reloaded.removeFolder(at: IndexSet(integer: 0))
        XCTAssertTrue(reloaded.authorizedFolders.isEmpty)
        XCTAssertEqual(reloaded.authorizationRevision, 1)
    }
}
