# OneMarkdownClone Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build `OneMarkdownClone`, a native macOS 14.0+ document-based Markdown editor and offline HTML/LaTeX live previewer with One Markdown–style Preferences, inline editor images, one-way scroll sync, and paginated A4 PDF export.

**Architecture:** Single modular Xcode app target (`OneMarkdownClone`) using SwiftUI `DocumentGroup` for window/file lifecycle, a custom `NSTextView` (`HighlightingTextView`) with non-destructive inline image drawing and `MWeb` key bindings, and a per-window `WKWebView` running an offline bundled JS bridge (`marked`, `highlight.js`, `MathJax`) with an `omd-local://` `WKURLSchemeHandler` and `NSPrintOperation` PDF export.

**Tech Stack:** Swift 5.9+, SwiftUI, AppKit (`NSTextView`, `NSLayoutManager`, `NSPrintOperation`), WebKit (`WKWebView`, `WKURLSchemeHandler`), `UniformTypeIdentifiers`, bundled static JS (`marked.min.js`, `highlight.min.js`, `MathJax` `tex-svg.js`), `XCTest`.

**Spec:** [2026-12-06-one-markdown-clone-design.md](file:///Users/bellergy/Documents/Projects/my-markdown/docs/superpowers/specs/2026-12-06-one-markdown-clone-design.md)

## Global Constraints

- macOS 14.0+ deployment target, Xcode 27.2, SwiftUI + AppKit + WebKit.
- App Sandbox enabled (`com.apple.security.app-sandbox = true`, `com.apple.security.files.user-selected.read-write = true`, `com.apple.security.files.bookmarks.app-scope = true`); zero `Outgoing Connections` entitlement required.
- Zero external Swift Package dependencies; all JS/CSS rendering assets bundled under `OneMarkdownClone/Resources/`.
- Delivered as a standard `.xcodeproj` (`OneMarkdownClone.xcodeproj`) without requiring `xcodegen`.
- Multi-window isolated preview state (no shared temp `preview.html` file, no `allowFileAccessFromFileURLs` KVC).
- Offline-first: preview, syntax highlighting, and LaTeX must render without network access.
- `document.text` and `textStorage.string` must remain pure UTF-8 Markdown (never inject `\u{FFFC}` characters for inline editor images).

## Review Focus

- **Non-UTF-8 / corrupt input files:** Opening a binary or invalid UTF-8 file must throw `CocoaError(.fileReadCorruptFile)` cleanly instead of crashing (pinned in Task 1).
- **IME composition (`hasMarkedText()`) during live highlighting and per-character undo:** Typing CJK or dead-key input must not lose marked text or trigger premature undo breaks (pinned in Task 3).
- **Path traversal & unauthorized local image folders:** Markdown referencing `../../etc/passwd` or an unauthorized folder must never read outside document/authorized roots or crash Editor/Preview (pinned in Tasks 4 & 5).
- **JS bridge escaping with special characters:** Markdown containing backticks, `$`, backslashes, and `</script>` must serialize safely via `JSONEncoder` without breaking `evaluateJavaScript` (pinned in Task 5).
- **Dark theme PDF export & print pagination:** Exporting to PDF while `Dark Slate` preview theme is active must still emit light-background, dark-text paginated A4 output (pinned in Task 6).

---

### Task 1: Xcode Project Scaffolding, Entitlements & Markdown Document Model

**Files:**
- Create: `OneMarkdownClone.xcodeproj/project.pbxproj`
- Create: `OneMarkdownClone/OneMarkdownClone.entitlements`
- Create: `OneMarkdownClone/Info.plist`
- Create: `OneMarkdownClone/Document/UTType+Markdown.swift`
- Create: `OneMarkdownClone/Document/MarkdownDocument.swift`
- Create: `OneMarkdownClone/App/OneMarkdownCloneApp.swift`
- Create: `OneMarkdownClone/App/ContentView.swift`
- Test: `OneMarkdownCloneTests/MarkdownDocumentTests.swift`

**Interfaces:**
- Consumes: none
- Produces:
  - `UTType.markdownText: UTType` (`net.daringfireball.markdown`, conforming to `.plainText`)
  - `struct MarkdownDocument: FileDocument` with `var text: String`, `static var readableContentTypes: [UTType]`, `init(text: String)`, `init(configuration: ReadConfiguration) throws`, `func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper`
  - Running `OneMarkdownClone` app target and `OneMarkdownCloneTests` unit-test bundle

- [ ] **Step 1: Initialize git repo and write `MarkdownDocumentTests` (failing test first)**

Run `git init` in `/Users/bellergy/Documents/Projects/my-markdown` if not already initialized, then create `OneMarkdownCloneTests/MarkdownDocumentTests.swift`:

```swift
import XCTest
import UniformTypeIdentifiers
@testable import OneMarkdownClone

final class MarkdownDocumentTests: XCTestCase {
    func testMarkdownUTTypeConformsToPlainText() {
        XCTAssertTrue(UTType.markdownText.conforms(to: .plainText))
        XCTAssertEqual(UTType.markdownText.identifier, "net.daringfireball.markdown")
    }

    func testReadableContentTypesIncludesMarkdownAndPlainText() {
        XCTAssertTrue(MarkdownDocument.readableContentTypes.contains(.markdownText))
        XCTAssertTrue(MarkdownDocument.readableContentTypes.contains(.plainText))
    }

    func testWriteAndReadRoundTripPreservesUTF8Markdown() throws {
        let sample = "# Title\n\nBody with **bold** and math $E = mc^2$ and emoji 🚀."
        let doc = MarkdownDocument(text: sample)
        let data = Data(doc.text.utf8)
        XCTAssertEqual(String(data: data, encoding: .utf8), sample)
    }

    func testDecodeRejectsInvalidUTF8Data() {
        let invalidUTF8 = Data([0xFF, 0xFE, 0x80, 0x81])
        XCTAssertThrowsError(try MarkdownDocument.decode(data: invalidUTF8)) { error in
            let cocoaError = error as? CocoaError
            XCTAssertEqual(cocoaError?.code, .fileReadCorruptFile)
        }
    }
}
```

- [ ] **Step 2: Create entitlements, `Info.plist`, `UTType+Markdown.swift`, `MarkdownDocument.swift`, minimal app/content shell, and `OneMarkdownClone.xcodeproj`**

- Create `OneMarkdownClone/OneMarkdownClone.entitlements`: enable `com.apple.security.app-sandbox`, `com.apple.security.files.user-selected.read-write`, and `com.apple.security.files.bookmarks.app-scope` (`true` for each).
- Create `OneMarkdownClone/Info.plist`: declare `CFBundleDocumentTypes` (`Markdown Document`, `LSItemContentTypes`: `["net.daringfireball.markdown", "public.plain-text"]`, `CFBundleTypeRole`: `Editor`, `LSHandlerRank`: `Alternate`) and `UTImportedTypeDeclarations` for `net.daringfireball.markdown` (`md`, `markdown`, `mdown`, `mkd`, conforming to `public.plain-text`).
- Create `OneMarkdownClone/Document/UTType+Markdown.swift` defining `extension UTType { static var markdownText: UTType }`.
- Create `OneMarkdownClone/Document/MarkdownDocument.swift` implementing `FileDocument` plus `static func decode(data: Data) throws -> String` (throwing `CocoaError(.fileReadCorruptFile)` on invalid UTF-8) called by `init(configuration:)`, and `static let defaultTemplate: String` containing the sample heading, table, and math example.
- Create minimal compiling `OneMarkdownClone/App/ContentView.swift` (`@Binding var document: MarkdownDocument`, `let fileURL: URL?`) and `OneMarkdownClone/App/OneMarkdownCloneApp.swift` (`DocumentGroup(newDocument: MarkdownDocument())`).
- Generate `OneMarkdownClone.xcodeproj/project.pbxproj` (via a deterministic Python script run once and deleted, or direct `project.pbxproj` creation) with macOS 14.0 deployment target, `OneMarkdownClone` app target, `OneMarkdownCloneTests` hosted test target (`TEST_HOST` / `BUNDLE_LOADER`), and `Resources` folder references ready for later tasks.

- [ ] **Step 3: Run `MarkdownDocumentTests` to verify build & pass**

Run:
```bash
xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS' -only-testing:OneMarkdownCloneTests/MarkdownDocumentTests
```
Expected: `** TEST SUCCEEDED **` with 4 tests passing.

- [ ] **Step 4: Commit**

```bash
git add OneMarkdownClone.xcodeproj OneMarkdownClone OneMarkdownCloneTests
git commit -m "feat: scaffold OneMarkdownClone Xcode project and MarkdownDocument"
```

---

### Task 2: Persistent Settings, Theme Manager & Preferences Window

**Files:**
- Create: `OneMarkdownClone/Settings/AppSettings.swift`
- Create: `OneMarkdownClone/Settings/ThemeManager.swift`
- Create: `OneMarkdownClone/Settings/LaTeXSettingsSheet.swift`
- Create: `OneMarkdownClone/Settings/PreferencesView.swift`
- Create: `OneMarkdownClone/Resources/Themes/one-teal.css`
- Create: `OneMarkdownClone/Resources/Themes/github-clean.css`
- Create: `OneMarkdownClone/Resources/Themes/dark-slate.css`
- Modify: `OneMarkdownClone.xcodeproj/project.pbxproj` (register new Swift files & theme CSS resources)
- Modify: `OneMarkdownClone/App/OneMarkdownCloneApp.swift` (add `Settings { PreferencesView() }` scene)
- Test: `OneMarkdownCloneTests/AppSettingsAndThemeTests.swift`

**Interfaces:**
- Consumes: none
- Produces:
  - `enum KeyBindingPreset: String, CaseIterable, Identifiable` (`mweb = "MWeb"`, `standard = "Standard macOS"`)
  - `enum EditorImageMode: String, CaseIterable, Identifiable` (`showInEditor = "Show Image in Editor"`, `hideImages = "Hide Images"`)
  - `enum WindowTabbingPreference: String, CaseIterable, Identifiable` (`respectSystem = "Respect macOS System Setting"`, `alwaysTabs = "Always Prefer Tabs"`, `alwaysWindows = "Always Prefer Windows"`)
  - `enum EditorAppearanceChoice: String, CaseIterable, Identifiable` (`light = "Light"`, `dark = "Dark"`, `matchPreviewTheme = "Match Preview Theme"`)
  - `enum ThemePolarity: String` (`light`, `dark`)
  - `struct PreviewThemeDescriptor: Identifiable, Hashable` (`id: String`, `displayName: String`, `css: String`, `polarity: ThemePolarity`, `isBuiltIn: Bool`)
  - `struct LaTeXConfig: Codable, Equatable` (`inlineDollar: Bool`, `inlineParen: Bool`, `displayDoubleDollar: Bool`, `displayBracket: Bool`, `customMacros: String`)
  - `final class AppSettings: ObservableObject` (`static let shared`, `@AppStorage` properties for all General/Themes settings, `var latexConfig: LaTeXConfig`, `var authorizedFolders: [URL]`, `func addFolder()`, `func removeFolder(at offsets: IndexSet)`)
  - `final class ThemeManager: ObservableObject` (`static let shared`, `func allThemes(customDirectory: URL?) -> [PreviewThemeDescriptor]`, `func theme(withID id: String, customDirectory: URL?) -> PreviewThemeDescriptor`, `func effectiveEditorAppearance(choice: EditorAppearanceChoice, themeID: String, customDirectory: URL?) -> ThemePolarity`, `var customThemesDirectory: URL`)

- [ ] **Step 1: Write failing tests in `OneMarkdownCloneTests/AppSettingsAndThemeTests.swift`**

```swift
import XCTest
@testable import OneMarkdownClone

final class AppSettingsAndThemeTests: XCTestCase {
    func testDefaultSettingsMatchReferenceSpec() {
        let suiteName = "AppSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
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
        XCTAssertTrue(settings.autocorrectOrderedList)
        XCTAssertTrue(settings.perCharacterUndo)
        XCTAssertEqual(settings.selectedThemeID, "one-teal")
        XCTAssertEqual(settings.editorAppearance, .matchPreviewTheme)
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
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS' -only-testing:OneMarkdownCloneTests/AppSettingsAndThemeTests`
Expected: FAIL (missing `AppSettings`, `ThemeManager`, enums).

- [ ] **Step 3: Implement themes CSS, `ThemeManager`, `AppSettings`, `LaTeXSettingsSheet`, and `PreferencesView`**

- Create `Resources/Themes/one-teal.css`, `github-clean.css`, and `dark-slate.css` defining CSS variables (`--bg`, `--fg`, `--heading`, `--border`, `--th-bg`, `--code-bg`, `--link`, `--blockquote-border`) plus `highlight.js` token colors (`.hljs-*`) appropriate to each theme. Mark `dark-slate.css` with `/* @appearance: dark */`.
- Implement `ThemeManager` loading built-in `.css` files from `Bundle.main` (falling back to embedded CSS strings if tested outside bundle) and scanning `customDirectory ?? customThemesDirectory` (`~/Library/Application Support/OneMarkdownClone/Themes/`) for `*.css` files, parsing `/* @appearance: dark */` header metadata.
- Implement `AppSettings` supporting `init(userDefaults: UserDefaults = .standard)` for isolated testability and `static let shared = AppSettings()`. Persist `latexConfig` as JSON in `UserDefaults`, and security-scoped folder bookmarks (`authorizedImageFolderBookmarks`) with `addFolder()` / `removeFolder(at:)`.
- Implement `LaTeXSettingsSheet` (sheet presented from `"LaTeX more setting..."` button with toggles for `$...$`, `\(...\)`, `$$...$$`, `\[...\]`, and a `TextEditor` for custom MathJax macros JSON/pairs).
- Implement `PreferencesView` with **General** tab (matching all controls and defaults in the reference screenshot) and **Themes** tab (`Preview Theme` picker including custom CSS themes, `"Open Themes Folder"` + `"Refresh Themes"` buttons, and `Editor Appearance` picker: `Light`, `Dark`, `Match Preview Theme`).
- Wire `Settings { PreferencesView() }` in `OneMarkdownCloneApp.swift` and register files in `project.pbxproj`.

- [ ] **Step 4: Run `AppSettingsAndThemeTests` to verify it passes**

Run: `xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS' -only-testing:OneMarkdownCloneTests/AppSettingsAndThemeTests`
Expected: `** TEST SUCCEEDED **` with 3 tests passing.

- [ ] **Step 5: Commit**

```bash
git add OneMarkdownClone.xcodeproj OneMarkdownClone OneMarkdownCloneTests
git commit -m "feat: add AppSettings, ThemeManager, CSS themes, and PreferencesView"
```

---

### Task 3: AppKit Editor Core (Syntax Highlighting, Key Bindings, Active Line, Ordered Lists & Undo)

**Files:**
- Create: `OneMarkdownClone/Editor/MarkdownSyntaxHighlighter.swift`
- Create: `OneMarkdownClone/Editor/KeyBindingManager.swift`
- Create: `OneMarkdownClone/Editor/HighlightingTextView.swift`
- Create: `OneMarkdownClone/Editor/MarkdownEditorView.swift`
- Modify: `OneMarkdownClone.xcodeproj/project.pbxproj`
- Test: `OneMarkdownCloneTests/EditorBehaviorTests.swift`

**Interfaces:**
- Consumes: `AppSettings`, `KeyBindingPreset`, `ThemePolarity`, `ThemeManager`
- Produces:
  - `struct EditorPalette` (`background: NSColor`, `text: NSColor`, `heading: NSColor`, `accent: NSColor`, `muted: NSColor`, `codeBackground: NSColor`, `activeLine: NSColor`, `static func palette(for polarity: ThemePolarity) -> EditorPalette`)
  - `final class MarkdownSyntaxHighlighter` (`func apply(to textStorage: NSTextStorage, font: NSFont, lineSpacing: CGFloat, palette: EditorPalette)`)
  - `enum KeyBindingManager` (`static func handleKeyEvent(_ event: NSEvent, preset: KeyBindingPreset, in textView: NSTextView) -> Bool`, `static func handleOrderedListReturn(in textView: NSTextView) -> Bool`)
  - `final class HighlightingTextView: NSTextView` (`var highlightCurrentLine: Bool`, `var editorPalette: EditorPalette`, `var keyBindingPreset: KeyBindingPreset`, `var autocorrectOrderedList: Bool`, `var perCharacterUndo: Bool`, `var onVisibleLineChange: ((Int, Double) -> Void)?`, `func applyEditorAppearance(_ polarity: ThemePolarity)`)
  - `struct MarkdownEditorView: NSViewRepresentable` (`@Binding var text: String`, `let documentURL: URL?`, `@ObservedObject var settings: AppSettings`, `var onVisibleLineChange: ((Int, Double) -> Void)?`)

- [ ] **Step 1: Write failing tests in `OneMarkdownCloneTests/EditorBehaviorTests.swift`**

```swift
import XCTest
import AppKit
@testable import OneMarkdownClone

final class EditorBehaviorTests: XCTestCase {
    private func makeTextView(text: String) -> HighlightingTextView {
        let storage = NSTextStorage(string: text)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        let tv = HighlightingTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        return tv
    }

    func testSyntaxHighlighterAppliesHeadingAndBoldAttributesWithoutMutatingText() {
        let original = "# Heading\n\nSome **bold** and `code` text."
        let tv = makeTextView(text: original)
        let highlighter = MarkdownSyntaxHighlighter()
        let palette = EditorPalette.palette(for: .light)
        highlighter.apply(to: tv.textStorage!, font: .monospacedSystemFont(ofSize: 16, weight: .regular), lineSpacing: 2, palette: palette)

        XCTAssertEqual(tv.string, original)
        let headingColor = tv.textStorage!.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor
        XCTAssertEqual(headingColor, palette.heading)
    }

    func testOrderedListReturnIncrementsAndClearsEmptyItem() {
        let tv = makeTextView(text: "1. First item")
        tv.setSelectedRange(NSRange(location: tv.string.count, length: 0))
        XCTAssertTrue(KeyBindingManager.handleOrderedListReturn(in: tv))
        XCTAssertEqual(tv.string, "1. First item\n2. ")

        tv.setSelectedRange(NSRange(location: tv.string.count, length: 0))
        XCTAssertTrue(KeyBindingManager.handleOrderedListReturn(in: tv))
        XCTAssertEqual(tv.string, "1. First item\n")
    }

    func testMWebBoldShortcutWrapsSelectionWhileStandardPresetDoesNotIntercept() {
        let tv = makeTextView(text: "hello world")
        tv.setSelectedRange(NSRange(location: 6, length: 5))

        let boldEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "b",
            charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11
        )!

        XCTAssertFalse(KeyBindingManager.handleKeyEvent(boldEvent, preset: .standard, in: tv))
        XCTAssertEqual(tv.string, "hello world")

        XCTAssertTrue(KeyBindingManager.handleKeyEvent(boldEvent, preset: .mweb, in: tv))
        XCTAssertEqual(tv.string, "hello **world**")
    }

    func testPerCharacterUndoCreatesDistinctUndoSteps() {
        let tv = makeTextView(text: "")
        tv.allowsUndo = true
        tv.perCharacterUndo = true

        tv.insertText("a", replacementRange: NSRange(location: 0, length: 0))
        tv.didProcessTextChangeForTest()
        tv.insertText("b", replacementRange: NSRange(location: 1, length: 0))
        tv.didProcessTextChangeForTest()

        XCTAssertEqual(tv.string, "ab")
        tv.undoManager?.undo()
        XCTAssertEqual(tv.string, "a")
        tv.undoManager?.undo()
        XCTAssertEqual(tv.string, "")
    }

    func testHighlighterSkipsWhenIMEHasMarkedText() {
        let tv = makeTextView(text: "nihao")
        tv.setMarkedText("你好", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 5))
        XCTAssertTrue(tv.hasMarkedText())
        XCTAssertFalse(tv.shouldApplyLiveSyntaxHighlighting())
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS' -only-testing:OneMarkdownCloneTests/EditorBehaviorTests`
Expected: FAIL (missing `Editor/` types).

- [ ] **Step 3: Implement `MarkdownSyntaxHighlighter`, `KeyBindingManager`, `HighlightingTextView`, and `MarkdownEditorView`**

- `MarkdownSyntaxHighlighter.swift`: define `EditorPalette` (`.light` and `.dark` static palettes) and `apply(to:font:lineSpacing:palette:)` styling `#` headings, `**bold**`, `*italic*`/`_italic_`, `` `inline code` ``, fenced ```` ``` ```` blocks, `> blockquotes`, `[links](url)`, and list markers (`- `, `* `, `1. `). Wrap edits in `textStorage.beginEditing()` / `endEditing()` using attribute-only updates (never firing undo registration).
- `KeyBindingManager.swift`:
  - `handleKeyEvent`: for `.mweb`, support `Cmd+B` (`**`), `Cmd+I` (`*`), `Cmd+Shift+K` (`` ` ``), `Cmd+K` (`[text](url)`), `Cmd+1..6` (`# `..`###### ` prefix toggle), `Cmd+Shift+L` (`- `), `Cmd+Shift+O` (`1. `), and `Tab`/`Shift+Tab` indentation on list lines. Use `NSTextView.shouldChangeText(in:replacementString:)` + `replaceCharacters(in:with:)` + `didChangeText()` so edits stay undoable.
  - `handleOrderedListReturn`: regex `^(\s*)(\d+)\.\s+`; increments number on non-empty lines, clears prefix on empty list items.
- `HighlightingTextView.swift`:
  - Subclass `NSTextView`; override `performKeyEquivalent(with:)` to route to `KeyBindingManager.handleKeyEvent` when first responder; override `drawBackground(in:)` for full-width active-line highlight (`editorPalette.activeLine`).
  - Implement `applyEditorAppearance(_ polarity: ThemePolarity)` setting `self.appearance = NSAppearance(named: polarity == .dark ? .darkAqua : .aqua)`, `backgroundColor`, `insertionPointColor`, and `editorPalette`.
  - Provide `shouldApplyLiveSyntaxHighlighting() -> Bool` (`!hasMarkedText()`), `didProcessTextChangeForTest()` / `breakUndoCoalescing()` helper when `perCharacterUndo` is true, and `topVisibleSourceLineAndProgress() -> (Int, Double)`.
- `MarkdownEditorView.swift`:
  - Construct `NSScrollView` + explicit `NSTextStorage` / `NSLayoutManager` / `NSTextContainer` / `HighlightingTextView` with `usesFindBar = true`, `isIncrementalSearchingEnabled = true`, `allowsUndo = true`, `isAutomaticQuoteSubstitutionEnabled = false`, `isAutomaticDashSubstitutionEnabled = false`.
  - Observe `NSView.boundsDidChangeNotification` on `scrollView.contentView` (with `postsBoundsChangedNotifications = true`) to invoke `onVisibleLineChange`.
- Register all new files in `project.pbxproj`.

- [ ] **Step 4: Run `EditorBehaviorTests` to verify it passes**

Run: `xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS' -only-testing:OneMarkdownCloneTests/EditorBehaviorTests`
Expected: `** TEST SUCCEEDED **` with 5 tests passing.

- [ ] **Step 5: Commit**

```bash
git add OneMarkdownClone.xcodeproj OneMarkdownClone OneMarkdownCloneTests
git commit -m "feat: add AppKit HighlightingTextView, syntax highlighting, MWeb key bindings, and undo"
```

---

### Task 4: Inline Editor Image Controller (`Show Image in Editor`)

**Files:**
- Create: `OneMarkdownClone/Editor/InlineImageController.swift`
- Modify: `OneMarkdownClone/Editor/HighlightingTextView.swift`
- Modify: `OneMarkdownClone/Editor/MarkdownEditorView.swift`
- Modify: `OneMarkdownClone.xcodeproj/project.pbxproj`
- Test: `OneMarkdownCloneTests/InlineImageControllerTests.swift`

**Interfaces:**
- Consumes: `AppSettings`, `EditorImageMode`, `HighlightingTextView`
- Produces:
  - `struct EditorImageMatch: Equatable` (`lineRange: NSRange`, `rawPath: String`, `resolvedURL: URL?`)
  - `final class InlineImageController: NSObject, NSLayoutManagerDelegate` (`func update(text: String, documentDirectory: URL?, authorizedFolders: [URL], mode: EditorImageMode)`, `func matches() -> [EditorImageMatch]`, `func extraHeight(forLineRange range: NSRange, containerWidth: CGFloat) -> CGFloat`, `func drawImages(in textView: HighlightingTextView, layoutManager: NSLayoutManager, textContainer: NSTextContainer, dirtyRect: NSRect)`)

- [ ] **Step 1: Write failing tests in `OneMarkdownCloneTests/InlineImageControllerTests.swift`**

```swift
import XCTest
import AppKit
@testable import OneMarkdownClone

final class InlineImageControllerTests: XCTestCase {
    private func createTinyPNG(at url: URL) throws {
        let image = NSImage(size: NSSize(width: 40, height: 20))
        image.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 40, height: 20).fill()
        image.unlockFocus()
        let tiff = image.tiffRepresentation!
        let rep = NSBitmapImageRep(data: tiff)!
        let png = rep.representation(using: .png, properties: [:])!
        try png.write(to: url)
    }

    func testResolvesAuthorizedImageWithoutMutatingTextStorageAndBlocksTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("docs")
        let secretDir = root.appendingPathComponent("secret")
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secretDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try createTinyPNG(at: docDir.appendingPathComponent("diagram.png"))
        try createTinyPNG(at: secretDir.appendingPathComponent("private.png"))

        let md = "![ok](diagram.png)\n![bad](../secret/private.png)\n![remote](https://example.com/a.png)"
        let controller = InlineImageController()
        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [docDir], mode: .showInEditor)

        let matches = controller.matches()
        XCTAssertEqual(matches.count, 2) // local images only; remote URL skipped
        XCTAssertNotNil(matches[0].resolvedURL)
        XCTAssertNil(matches[1].resolvedURL) // traversal blocked

        let line0Range = (md as NSString).lineRange(for: NSRange(location: 0, length: 0))
        XCTAssertGreaterThan(controller.extraHeight(forLineRange: line0Range, containerWidth: 500), 0)

        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [docDir], mode: .hideImages)
        XCTAssertEqual(controller.extraHeight(forLineRange: line0Range, containerWidth: 500), 0)
    }

    func testTextStorageRemainsPureMarkdownWhenInlineImageDisplayed() throws {
        let docDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: docDir) }
        try createTinyPNG(at: docDir.appendingPathComponent("pic.png"))

        let md = "Hello\n![alt](pic.png)\nWorld"
        let storage = NSTextStorage(string: md)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)

        let controller = InlineImageController()
        layoutManager.delegate = controller
        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [docDir], mode: .showInEditor)

        XCTAssertEqual(storage.string, md)
        XCTAssertFalse(storage.string.contains("\u{FFFC}"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS' -only-testing:OneMarkdownCloneTests/InlineImageControllerTests`
Expected: FAIL (`InlineImageController` undefined).

- [ ] **Step 3: Implement `InlineImageController` and wire into `HighlightingTextView` & `MarkdownEditorView`**

- Implement `InlineImageController`:
  - Regex scans `!\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)` per line; skips `http://`, `https://`, `data:`.
  - Resolves relative paths against `documentDirectory` and `authorizedFolders`, and validates `resolved.standardizedFileURL.resolvingSymlinksInPath().path` begins with an allowed root's canonical path + `"/"` (or equals it).
  - Caches loaded `NSImage` by canonical URL + modification date (`NSCache`).
  - Implements `NSLayoutManagerDelegate` (`layoutManager(_:shouldSetLineFragmentRect:lineFragmentUsedRect:baselineOffset:in:forGlyphRange:)`) adding extra bottom vertical padding (`scaledImageHeight + 12`) to the last line fragment of a matched image line when `mode == .showInEditor` and an image loaded.
  - Implements `drawImages(...)` called from `HighlightingTextView.draw(_:)` (or `drawBackground(in:)`) to draw rounded-corner `NSImage` thumbnails centered/inset inside the reserved space below the Markdown line.
- Update `MarkdownEditorView` to attach `InlineImageController` as `layoutManager.delegate`, refresh it on text/URL/`authorizedFolders`/`editorImageMode` changes, and invalidate layout cleanly (`layoutManager.invalidateLayout(forCharacterRange:actualCharacterRange:)`).

- [ ] **Step 4: Run `InlineImageControllerTests` to verify it passes**

Run: `xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS' -only-testing:OneMarkdownCloneTests/InlineImageControllerTests`
Expected: `** TEST SUCCEEDED **` with 2 tests passing.

- [ ] **Step 5: Commit**

```bash
git add OneMarkdownClone.xcodeproj OneMarkdownClone OneMarkdownCloneTests
git commit -m "feat: add non-destructive InlineImageController for editor image previews"
```

---

### Task 5: Offline Bundled Preview Shell, Local Image Scheme Handler & Incremental JS Bridge

**Files:**
- Create: `OneMarkdownClone/Resources/preview-shell.html`
- Create: `OneMarkdownClone/Resources/JS/marked.min.js`
- Create: `OneMarkdownClone/Resources/JS/highlight.min.js`
- Create: `OneMarkdownClone/Resources/JS/tex-svg.js`
- Create: `OneMarkdownClone/Preview/LocalImageSchemeHandler.swift`
- Create: `OneMarkdownClone/Preview/PreviewBridge.swift`
- Create: `OneMarkdownClone/Preview/PreviewController.swift`
- Create: `OneMarkdownClone/Preview/MarkdownPreviewView.swift`
- Modify: `OneMarkdownClone.xcodeproj/project.pbxproj` (bundle `preview-shell.html` and `JS/` in Copy Bundle Resources)
- Test: `OneMarkdownCloneTests/PreviewBridgeAndSchemeTests.swift`

**Interfaces:**
- Consumes: `AppSettings`, `ThemeManager`, `LaTeXConfig`
- Produces:
  - `final class LocalImageSchemeHandler: NSObject, WKURLSchemeHandler` (`static let scheme = "omd-local"`, `init(documentDirectoryProvider: @escaping () -> URL?, authorizedFoldersProvider: @escaping () -> [URL])`, `func resolveURL(for requestURL: URL) -> URL?`)
  - `struct RenderPayload: Encodable` (`markdown: String`, `breaks: Bool`, `enableTOC: Bool`, `enableLaTeX: Bool`, `latexConfig: LaTeXConfig`)
  - `struct ThemeStylePayload: Encodable` (`themeCSS: String`, `codeFontName: String`, `fontSize: Double`, `lineSpacing: Double`, `textInsets: Double`, `lineWidth: Double`)
  - `enum PreviewBridge` (`static func encodeRenderScript(_ payload: RenderPayload) throws -> String`, `static func encodeThemeScript(_ payload: ThemeStylePayload) throws -> String`, `static func scrollSyncScript(line: Int, progress: Double) -> String`)
  - `final class PreviewController: ObservableObject` (`weak var webView: WKWebView?`, `func scheduleRender(markdown: String, settings: AppSettings)`, `func applyThemeAndLayout(settings: AppSettings)`, `func syncScroll(line: Int, progress: Double)`, `func flushRender() async`)
  - `struct MarkdownPreviewView: NSViewRepresentable` (`let markdown: String`, `let documentURL: URL?`, `let isPaused: Bool`, `@ObservedObject var settings: AppSettings`, `@ObservedObject var controller: PreviewController`)

- [ ] **Step 1: Bundle offline `marked.min.js`, `highlight.min.js`, and `tex-svg.js` into `OneMarkdownClone/Resources/JS/`**

Fetch pinned offline copies using `npm` in a temporary directory (e.g., `marked@12`, `@highlightjs/cdn-assets@11` `highlight.min.js`, `mathjax@3` `es5/tex-svg.js`), copy only those three minified files into `OneMarkdownClone/Resources/JS/`, and remove the temporary `npm` directory. Verify all three files exist and are non-empty.

- [ ] **Step 2: Write failing tests in `OneMarkdownCloneTests/PreviewBridgeAndSchemeTests.swift`**

```swift
import XCTest
@testable import OneMarkdownClone

final class PreviewBridgeAndSchemeTests: XCTestCase {
    func testLocalImageSchemeHandlerResolvesAllowedAndBlocksTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("notes")
        let outsideDir = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let okFile = docDir.appendingPathComponent("chart.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: okFile)
        let secretFile = outsideDir.appendingPathComponent("secret.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: secretFile)

        let handler = LocalImageSchemeHandler(
            documentDirectoryProvider: { docDir },
            authorizedFoldersProvider: { [docDir] }
        )

        let allowedURL = URL(string: "omd-local://doc/chart.png")!
        XCTAssertEqual(handler.resolveURL(for: allowedURL)?.standardizedFileURL, okFile.standardizedFileURL)

        let traversalURL = URL(string: "omd-local://doc/../outside/secret.png")!
        XCTAssertNil(handler.resolveURL(for: traversalURL))

        let absTraversalURL = URL(string: "omd-local://abs" + secretFile.path)!
        XCTAssertNil(handler.resolveURL(for: absTraversalURL))
    }

    func testPreviewBridgeEncodesSpecialCharactersSafelyAsJSON() throws {
        let tricky = "Backtick `code`, math $x^2$, backslash \\, and </script><script>alert(1)</script>"
        let payload = RenderPayload(
            markdown: tricky,
            breaks: true,
            enableTOC: true,
            enableLaTeX: true,
            latexConfig: LaTeXConfig.default
        )
        let script = try PreviewBridge.encodeRenderScript(payload)

        XCTAssertTrue(script.hasPrefix("window.renderMarkdown("))
        XCTAssertFalse(script.contains("</script>")) // escaped or safe JSON
        XCTAssertTrue(script.contains("Backtick"))
    }
}
```

- [ ] **Step 3: Run test to verify it fails**

Run: `xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS' -only-testing:OneMarkdownCloneTests/PreviewBridgeAndSchemeTests`
Expected: FAIL (`LocalImageSchemeHandler` and `PreviewBridge` undefined).

- [ ] **Step 4: Implement `preview-shell.html`, `LocalImageSchemeHandler`, `PreviewBridge`, `PreviewController`, and `MarkdownPreviewView`**

- `preview-shell.html`:
  - Loads `./JS/marked.min.js`, `./JS/highlight.min.js`, and `./JS/tex-svg.js` via relative paths (loaded via `webView.loadFileURL(shellURL, allowingReadAccessTo: jsRootURL)`).
  - Includes `<style id="theme-css">`, `<style id="layout-css">`, and `@media print` rules (forcing `#ffffff` background, `#000000` foreground, `max-width: 100%`, `page-break-inside: avoid` on `table, pre, blockquote, img`, `page-break-after: avoid` on `h1, h2, h3`).
  - Defines `window.renderMarkdown(payload)`:
    - Escapes/protects LaTeX blocks before `marked.parse` (or extracts `$...$` / `$$...$$` / `\(...\)` / `\[...\]` placeholders before `marked` so underscores/asterisks inside math aren't mangled by Markdown parsing, then restores them prior to `MathJax.typesetPromise`).
    - Configures `marked` renderer to inject `data-source-line="<line>"` on top-level block elements and rewrite relative/local image URLs to `omd-local://doc/...` / `omd-local://abs/...`.
    - Builds `#toc` box above `#content` when `enableTOC` is true.
    - Runs `hljs.highlightElement` on `pre code` blocks and `MathJax.typesetPromise([content])` when `enableLaTeX` is true, returning a Promise that resolves once typesetting completes.
    - Preserves `window.scrollY` across updates.
  - Defines `window.updateThemeAndLayout(stylePayload)` updating `#theme-css` and `#layout-css` (`--code-font`, `font-size`, `line-height: 1.45 + lineSpacing * 0.06`, `padding: textInsets + 16`, `.container { max-width: lineWidth }`).
  - Defines `window.syncScrollToLine(line, progress)` locating surrounding `[data-source-line]` elements and smoothly/accurately interpolating `window.scrollTo(0, targetY)` clamped to `[0, maxScrollY]`.
- `LocalImageSchemeHandler.swift`: validates canonical paths against `documentDirectoryProvider()` and `authorizedFoldersProvider()`, serves image bytes with MIME type (`png`, `jpg`, `jpeg`, `gif`, `webp`, `svg`), or serves a clean inline SVG placeholder if missing/unauthorized.
- `PreviewBridge.swift`: uses `JSONEncoder` (escaping `/` as `\/` or Unicode escaping `<` so `</script>` never appears) to generate JS calls.
- `PreviewController.swift` & `MarkdownPreviewView.swift`: per-window `WKWebView` with `LocalImageSchemeHandler` registered on `omd-local`; tracks `isShellLoaded` and flushes queued render once `webView(_:didFinish:)` fires; debounces edits (~100ms) and exposes `flushRender() async` awaiting pending render + `callAsyncJavaScript` MathJax promise.
- Register new files and bundle resources in `project.pbxproj`.

- [ ] **Step 5: Run `PreviewBridgeAndSchemeTests` to verify it passes**

Run: `xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS' -only-testing:OneMarkdownCloneTests/PreviewBridgeAndSchemeTests`
Expected: `** TEST SUCCEEDED **` with 2 tests passing.

- [ ] **Step 6: Commit**

```bash
git add OneMarkdownClone.xcodeproj OneMarkdownClone OneMarkdownCloneTests
git commit -m "feat: add offline WKWebView preview shell, LocalImageSchemeHandler, and JS bridge"
```

---

### Task 6: Workspace Integration, Scroll Sync, Window Tabbing & Paginated PDF Export

**Files:**
- Create: `OneMarkdownClone/Export/PDFExporter.swift`
- Create: `OneMarkdownClone/App/FocusedDocumentCommands.swift`
- Create: `OneMarkdownClone/App/WindowTabbingConfigurator.swift`
- Modify: `OneMarkdownClone/App/ContentView.swift`
- Modify: `OneMarkdownClone/App/OneMarkdownCloneApp.swift`
- Modify: `OneMarkdownClone.xcodeproj/project.pbxproj`
- Test: `OneMarkdownCloneTests/PDFExporterAndWorkspaceTests.swift`

**Interfaces:**
- Consumes: `AppSettings`, `MarkdownDocument`, `MarkdownEditorView`, `MarkdownPreviewView`, `PreviewController`, `WindowTabbingPreference`
- Produces:
  - `struct DocumentStats` (`words: Int`, `characters: Int`, `lines: Int`, `static func compute(from text: String) -> DocumentStats`)
  - `enum PDFExporter` (`static func makePrintInfo(savingTo targetURL: URL) -> NSPrintInfo`, `@MainActor static func exportToPDF(controller: PreviewController, suggestedName: String)`)
  - `enum WindowTabbingConfigurator` (`static func tabbingMode(for preference: WindowTabbingPreference) -> NSWindow.TabbingMode`, `static func apply(preference: WindowTabbingPreference, to window: NSWindow)`)
  - Complete `ContentView` and `OneMarkdownCloneApp` with menu command `File -> Export as PDF…` (`Cmd+Shift+E`)

- [ ] **Step 1: Write failing tests in `OneMarkdownCloneTests/PDFExporterAndWorkspaceTests.swift`**

```swift
import XCTest
import AppKit
@testable import OneMarkdownClone

final class PDFExporterAndWorkspaceTests: XCTestCase {
    func testDocumentStatsComputesWordsCharactersAndLines() {
        let stats = DocumentStats.compute(from: "Hello world\nSecond line here")
        XCTAssertEqual(stats.words, 5)
        XCTAssertEqual(stats.characters, 28)
        XCTAssertEqual(stats.lines, 2)
        XCTAssertEqual(DocumentStats.compute(from: "").lines, 1)
    }

    func testMakePrintInfoConfiguresPaginatedA4SaveOperation() {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("out.pdf")
        let info = PDFExporter.makePrintInfo(savingTo: target)

        XCTAssertEqual(info.paperSize.width, 595.28, accuracy: 0.01)
        XCTAssertEqual(info.paperSize.height, 841.89, accuracy: 0.01)
        XCTAssertEqual(info.topMargin, 36)
        XCTAssertEqual(info.bottomMargin, 36)
        XCTAssertEqual(info.leftMargin, 36)
        XCTAssertEqual(info.rightMargin, 36)
        XCTAssertEqual(info.jobDisposition, .save)
        XCTAssertEqual(info.dictionary()[.jobSavingURL] as? URL, target)
    }

    func testWindowTabbingMappingCoversAllPreferences() {
        XCTAssertEqual(WindowTabbingConfigurator.tabbingMode(for: .respectSystem), .automatic)
        XCTAssertEqual(WindowTabbingConfigurator.tabbingMode(for: .alwaysTabs), .preferred)
        XCTAssertEqual(WindowTabbingConfigurator.tabbingMode(for: .alwaysWindows), .disallowed)
    }

    func testPreviewShellEnforcesLightBackgroundInPrintMediaQuery() throws {
        let bundle = Bundle(for: AppSettings.self)
        let shellURL = try XCTUnwrap(bundle.url(forResource: "preview-shell", withExtension: "html"))
        let html = try String(contentsOf: shellURL, encoding: .utf8)
        XCTAssertTrue(html.contains("@media print"))
        XCTAssertTrue(html.contains("background: #ffffff !important"))
        XCTAssertTrue(html.contains("page-break-inside: avoid"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS' -only-testing:OneMarkdownCloneTests/PDFExporterAndWorkspaceTests`
Expected: FAIL (`DocumentStats`, `PDFExporter`, `WindowTabbingConfigurator` undefined).

- [ ] **Step 3: Implement `PDFExporter`, `FocusedDocumentCommands`, `WindowTabbingConfigurator`, and wire `ContentView` + `OneMarkdownCloneApp`**

- `PDFExporter.swift`: implement `makePrintInfo(savingTo:)` (A4 `595.28 x 841.89`, 36pt margins, `.save` disposition) and `@MainActor exportToPDF(controller:suggestedName:)` showing `NSSavePanel`, calling `await controller.flushRender()`, then running `webView.printOperation(with: printInfo)`.
- `WindowTabbingConfigurator.swift`: map `WindowTabbingPreference` to `NSWindow.TabbingMode` and apply via an `NSViewRepresentable` window-accessor attached inside `ContentView` whenever `settings.windowTabbingPreference` changes.
- `FocusedDocumentCommands.swift`: define `@FocusedValue(\.exportPDFAction)` (`() -> Void`) and `CommandGroup(after: .importExport)` with `Button("Export as PDF…") { exportAction?() }.keyboardShortcut("e", modifiers: [.command, .shift])`.
- `ContentView.swift`:
  - Define `enum ViewMode: String, CaseIterable` (`split`, `editorOnly`, `previewOnly`) and `struct DocumentStats`.
  - Build `HSplitView` hosting `MarkdownEditorView` (passing `onVisibleLineChange` to `previewController.syncScroll`) and `MarkdownPreviewView(isPaused: viewMode == .editorOnly, ...)`.
  - Build the 4 primary toolbar controls: View Mode menu (`eye`), Render Settings menu (`textformat`: Preview Theme picker, Table of Contents toggle, Enable LaTeX toggle), Document Info popover (`info.circle`), and Share/Export menu (`square.and.arrow.up`: `Export as PDF…`).
- Register all new files in `project.pbxproj`.

- [ ] **Step 4: Run full test suite & verify Release/Debug build**

Run:
```bash
xcodebuild test -project OneMarkdownClone.xcodeproj -scheme OneMarkdownClone -destination 'platform=macOS'
```
Expected: `** TEST SUCCEEDED **` with all test classes (`MarkdownDocumentTests`, `AppSettingsAndThemeTests`, `EditorBehaviorTests`, `InlineImageControllerTests`, `PreviewBridgeAndSchemeTests`, `PDFExporterAndWorkspaceTests`) passing.

- [ ] **Step 5: Commit**

```bash
git add OneMarkdownClone.xcodeproj OneMarkdownClone OneMarkdownCloneTests
git commit -m "feat: integrate split workspace, scroll sync, tabbing preference, and paginated PDF export"
```
