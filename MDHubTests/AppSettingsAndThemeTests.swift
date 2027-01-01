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

    func testSecurityPreferencesDefaultsAndPersistence() {
        let suiteName = "AppSettingsSecurity-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        XCTAssertEqual(settings.autoLockInterval, .tenMinutes)
        XCTAssertFalse(settings.lockOnFileSwitch)
        XCTAssertEqual(AutoLockInterval.oneMinute.seconds, 60)
        XCTAssertEqual(AutoLockInterval.fiveMinutes.seconds, 300)
        XCTAssertEqual(AutoLockInterval.tenMinutes.seconds, 600)
        XCTAssertEqual(AutoLockInterval.thirtyMinutes.seconds, 1800)
        XCTAssertEqual(AutoLockInterval.oneMinute.title, "After 1 Minute")
        XCTAssertEqual(AutoLockInterval.fiveMinutes.title, "After 5 Minutes")
        XCTAssertEqual(AutoLockInterval.tenMinutes.title, "After 10 Minutes")
        XCTAssertEqual(AutoLockInterval.thirtyMinutes.title, "After 30 Minutes")

        settings.autoLockInterval = .oneMinute
        settings.lockOnFileSwitch = true

        let reloaded = AppSettings(userDefaults: defaults)
        XCTAssertEqual(reloaded.autoLockInterval, .oneMinute)
        XCTAssertTrue(reloaded.lockOnFileSwitch)
    }

    func testRecentWorkspaceFoldersMRUOrderingDeduplicationCapAndPersistence() throws {
        let suiteName = "AppSettingsRecentWorkspaces-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        var folders: [URL] = []
        for index in 0..<12 {
            let folder = tempRoot.appendingPathComponent("workspace-\(index)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            folders.append(folder.standardizedFileURL)
        }

        let settings = AppSettings(userDefaults: defaults)
        XCTAssertTrue(settings.recentWorkspaceFolders.isEmpty)

        for folder in folders {
            settings.recordRecentWorkspaceFolder(folder)
        }

        let expectedAfterTwelve = Array(folders.suffix(10).reversed())
        XCTAssertEqual(settings.recentWorkspaceFolders.count, 10)
        XCTAssertEqual(settings.recentWorkspaceFolders.map(\.standardizedFileURL), expectedAfterTwelve)

        // Re-recording an older folder moves it to index 0 without duplication
        let promoted = folders[5]
        settings.recordRecentWorkspaceFolder(promoted)
        XCTAssertEqual(settings.recentWorkspaceFolders.count, 10)
        XCTAssertEqual(settings.recentWorkspaceFolders.first?.standardizedFileURL, promoted)
        XCTAssertEqual(Set(settings.recentWorkspaceFolders.map(\.standardizedFileURL)).count, 10)

        let expectedAfterPromote = [promoted] + expectedAfterTwelve.filter { $0 != promoted }
        XCTAssertEqual(settings.recentWorkspaceFolders.map(\.standardizedFileURL), expectedAfterPromote)

        let reloaded = AppSettings(userDefaults: defaults)
        XCTAssertEqual(reloaded.recentWorkspaceFolders.map(\.standardizedFileURL), expectedAfterPromote)

        let revisionBeforeClear = reloaded.authorizationRevision
        reloaded.clearRecentWorkspaceFolders()
        XCTAssertTrue(reloaded.recentWorkspaceFolders.isEmpty)
        XCTAssertGreaterThan(reloaded.authorizationRevision, revisionBeforeClear)

        let reloadedAfterClear = AppSettings(userDefaults: defaults)
        XCTAssertTrue(reloadedAfterClear.recentWorkspaceFolders.isEmpty)
    }

    func testEffectiveAuthorizedFoldersCombinesWorkspaceRootWithoutMutatingStoredList() throws {
        let suiteName = "AppSettingsEffectiveFolders-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let workspaceRootRaw = tempRoot.appendingPathComponent("workspace")
        let authFolder1Raw = tempRoot.appendingPathComponent("auth-1")
        let authFolder2Raw = tempRoot.appendingPathComponent("auth-2")
        for dir in [workspaceRootRaw, authFolder1Raw, authFolder2Raw] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let workspaceRoot = workspaceRootRaw.standardizedFileURL
        let authFolder1 = authFolder1Raw.standardizedFileURL
        let authFolder2 = authFolder2Raw.standardizedFileURL

        let settings = AppSettings(userDefaults: defaults)
        settings.addAuthorizedFolders([authFolder1, authFolder2])

        XCTAssertEqual(
            settings.effectiveAuthorizedFolders(including: nil).map(\.standardizedFileURL),
            [authFolder1, authFolder2]
        )

        XCTAssertEqual(
            settings.effectiveAuthorizedFolders(including: workspaceRoot).map(\.standardizedFileURL),
            [workspaceRoot, authFolder1, authFolder2]
        )

        // Deduplicates when workspaceRoot is already in authorizedFolders
        XCTAssertEqual(
            settings.effectiveAuthorizedFolders(including: authFolder2).map(\.standardizedFileURL),
            [authFolder2, authFolder1]
        )

        // Stored authorizedFolders remains unchanged
        XCTAssertEqual(settings.authorizedFolders.map(\.standardizedFileURL), [authFolder1, authFolder2])
    }

    func testBroadScopeFolderDetectionFlagsRootHomeAndSystemPaths() {
        let fakeHome = URL(fileURLWithPath: "/Users/alice")

        XCTAssertTrue(AppSettings.isBroadScopeFolder(URL(fileURLWithPath: "/"), homeDirectory: fakeHome))
        XCTAssertTrue(AppSettings.isBroadScopeFolder(fakeHome, homeDirectory: fakeHome))
        XCTAssertTrue(AppSettings.isBroadScopeFolder(URL(fileURLWithPath: "/Users"), homeDirectory: fakeHome))
        XCTAssertTrue(AppSettings.isBroadScopeFolder(URL(fileURLWithPath: "/Volumes"), homeDirectory: fakeHome))
        XCTAssertTrue(AppSettings.isBroadScopeFolder(URL(fileURLWithPath: "/System"), homeDirectory: fakeHome))
        XCTAssertTrue(AppSettings.isBroadScopeFolder(URL(fileURLWithPath: "/Applications"), homeDirectory: fakeHome))
        XCTAssertTrue(AppSettings.isBroadScopeFolder(URL(fileURLWithPath: "/Library"), homeDirectory: fakeHome))

        let specificProject = URL(fileURLWithPath: "/Users/alice/Projects/notes/assets")
        XCTAssertFalse(AppSettings.isBroadScopeFolder(specificProject, homeDirectory: fakeHome))

        XCTAssertNil(AppSettings.broadScopeWarningMessage(for: [specificProject], homeDirectory: fakeHome))
        let warning = AppSettings.broadScopeWarningMessage(for: [specificProject, fakeHome], homeDirectory: fakeHome)
        XCTAssertNotNil(warning)
        XCTAssertTrue(warning?.contains("/Users/alice") == true)
    }
}
