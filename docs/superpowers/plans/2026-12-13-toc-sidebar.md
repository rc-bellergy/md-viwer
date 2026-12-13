# Table of Contents Sidebar Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a collapsible macOS Preview.app-style left Table of Contents sidebar to MDHub that works across Split, Editor Only, and Preview Only modes and scrolls both editor and preview on click.

**Architecture:** Extract Markdown headings with 1-based source line numbers in pure Swift (`TOCHeadingExtractor`), render them in a native SwiftUI sidebar (`SidebarTOCView`) inside `ContentView`, and wire click-to-jump to both `HighlightingTextView.scrollToLine(_:)` (via `EditorActionBridge`) and `PreviewController.syncScroll(line:progress:)`. Register new Swift files in `MDHub.xcodeproj/project.pbxproj`.

**Tech Stack:** Swift, SwiftUI, AppKit (`NSTextView`, `NSScrollView`), XCTest, Xcode (`xcodebuild`).

**Spec:** [docs/superpowers/specs/2026-12-13-toc-sidebar-design.md](file:///Users/bellergy/Documents/Projects/mdhub/docs/superpowers/specs/2026-12-13-toc-sidebar-design.md)

## Global Constraints
- macOS SwiftUI / AppKit app (`MDHub`, `MDHubTests`), `DocumentGroup`-based multi-window support.
- Must work identically in `Split`, `Editor Only`, and `Preview Only` modes.
- No page thumbnails / paginated preview thumbnails.
- Existing inline HTML TOC (`settings.enableTOC`) remains unchanged.
- Every new `.swift` file must be added to `MDHub.xcodeproj/project.pbxproj`.
- After final Release build succeeds, run `ditto DerivedData/Build/Products/Release/MDHub.app /Applications/MDHub.app`.

## Review Focus
- **Fenced code blocks with `#` comments:** `# not a heading` inside `` ``` `` or `~~~` must be ignored by `TOCHeadingExtractor`.
- **Closing ATX hashes & inline formatting:** `## Title **bold** `code` ##` should display clean `Title bold code` without trailing `##` or raw backticks/asterisks.
- **Empty or headingless document:** Sidebar shows a clean empty state ("No Headings") without crashing or laying out zero-height rows.
- **Editor Only mode jump:** Clicking a TOC item in `.editorOnly` scrolls `MarkdownEditorView` to the target line without unpausing `WKWebView`; clicking in `.previewOnly` scrolls `PreviewController` without uncollapsing editor.
- **Windows / CRLF line endings & out-of-bounds line:** `scrollToLine` handles `\r\n` and clamps out-of-bounds line numbers safely without crashing.

---

### Task 1: `TOCHeadingExtractor` + Unit Tests

**Files:**
- Create: `MDHub/Document/TOCHeadingExtractor.swift`
- Create: `MDHubTests/TOCHeadingExtractorTests.swift`
- Modify: `MDHub.xcodeproj/project.pbxproj`

**Interfaces:**
- Produces:
  - `struct TOCHeading: Identifiable, Equatable { let id: String; let level: Int; let title: String; let line: Int }`
  - `enum TOCHeadingExtractor { static func extractHeadings(from markdown: String) -> [TOCHeading]; static func activeHeadingID(in headings: [TOCHeading], visibleLine: Int) -> String? }`

- [ ] **Step 1: Register `TOCHeadingExtractor.swift` and `TOCHeadingExtractorTests.swift` in `MDHub.xcodeproj/project.pbxproj` and write failing tests**

Create `MDHubTests/TOCHeadingExtractorTests.swift` with XCTest cases covering:
- `testExtractsATXHeadingsWithLineNumbers` (`# H1`, `## H2`, `###### H6`, up to 3 leading spaces, ignores 4+ spaces indented code, strips trailing `#` sequence).
- `testIgnoresHeadingsInsideFencedCodeBlocks` (both `` ``` `` and `~~~`, including nested/longer fences).
- `testStripsInlineMarkdownFormattingFromHeadingTitle` (`**bold**`, `*italic*`, `` `code` ``, `[link](https://example.com)`).
- `testHandlesCRLFAndEmptyDocument` (`\r\n` line numbers stay accurate; empty string returns `[]`).
- `testActiveHeadingIDSelectsLastHeadingAtOrBeforeVisibleLine` (before first heading returns `nil`, between headings returns earlier heading, exact match returns that heading).

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/TOCHeadingExtractorTests`
Expected: FAIL (type `TOCHeadingExtractor` not found).

- [ ] **Step 3: Implement `TOCHeadingExtractor` in `MDHub/Document/TOCHeadingExtractor.swift`**

Implement `TOCHeading` (`id` using `"\(line)-\(level)-\(occurrence)"` so duplicate titles have unique stable IDs) and `TOCHeadingExtractor.extractHeadings(from:)` + `activeHeadingID(in:visibleLine:)`. Also support Setext headings (`===` -> level 1, `---` -> level 2 when preceded by a non-empty, non-heading line outside code fences).

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/TOCHeadingExtractorTests`
Expected: PASS (all 5 tests pass).

---

### Task 2: Editor `scrollToLine` Support

**Files:**
- Modify: `MDHub/Editor/HighlightingTextView.swift`
- Modify: `MDHub/Editor/MarkdownEditorView.swift`
- Modify: `MDHubTests/EditorBehaviorTests.swift`

**Interfaces:**
- Consumes: `EditorActionBridge`
- Produces:
  - `HighlightingTextView.scrollToLine(_ line: Int)`
  - `EditorActionBridge.scrollToLine: ((Int) -> Void)?`

- [ ] **Step 1: Write failing test in `MDHubTests/EditorBehaviorTests.swift`**

Add `testScrollToLineMovesSelectionAndScrollsWithoutCrashing` creating a `HighlightingTextView` inside an `NSScrollView` with multi-line text, calling `scrollToLine(25)` and `scrollToLine(999)` (clamped), and asserting `selectedRange` / visible rect moves down without crashing on empty or out-of-range lines.

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/EditorBehaviorTests/testScrollToLineMovesSelectionAndScrollsWithoutCrashing`
Expected: FAIL (`HighlightingTextView` has no member `scrollToLine`).

- [ ] **Step 3: Implement `scrollToLine(_ line: Int)` in `HighlightingTextView` and wire `EditorActionBridge.scrollToLine` in `MarkdownEditorView`**

In `HighlightingTextView.swift`:
- Compute UTF-16 range of 1-based `line` (clamped to `1...lineCount`).
- Ensure layout (`layoutManager.ensureLayout(for: textContainer)`), compute `boundingRect(forGlyphRange:in:)`, and scroll `enclosingScrollView?.contentView` (or `scrollRangeToVisible`) so the heading line appears near the top of the viewport (`max(0, lineRect.minY - textContainerInset.height)`).
In `MarkdownEditorView.swift`:
- Add `var scrollToLine: ((Int) -> Void)?` to `EditorActionBridge`.
- Wire `actionBridge?.scrollToLine = { [weak textView] line in textView?.scrollToLine(line) }` in `makeConfiguredScrollView` and `updateConfiguredScrollView`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData -only-testing:MDHubTests/EditorBehaviorTests`
Expected: PASS.

---

### Task 3: `SidebarTOCView` Component

**Files:**
- Create: `MDHub/App/SidebarTOCView.swift`
- Modify: `MDHub.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `TOCHeading`
- Produces: `struct SidebarTOCView: View { let headings: [TOCHeading]; let activeHeadingID: String?; let onSelectHeading: (TOCHeading) -> Void }`

- [ ] **Step 1: Register `SidebarTOCView.swift` in `MDHub.xcodeproj/project.pbxproj` and implement `SidebarTOCView`**

Design matching macOS Preview.app sidebar:
- Header bar: `"Table of Contents"` (`.font(.subheadline.weight(.semibold))`, `.foregroundStyle(.secondary)`) with subtle bottom `Divider()`.
- Body:
  - When `headings.isEmpty`: centered `ContentUnavailableView` or clean VStack with `list.bullet.indent` icon and `"No Headings"` / `"Add # headings to build a table of contents."`.
  - When non-empty: `ScrollViewReader` + `ScrollView` / `List` of buttons for each `TOCHeading`:
    - Indentation based on relative level (`CGFloat(max(0, heading.level - minLevel)) * 12`), font weight `.semibold` for `level == 1`, `.regular` for deeper levels.
    - Active heading highlighted with `.accentColor.opacity(0.14)` rounded background and primary text color; hover feedback with subtle background.
    - Clicking calls `onSelectHeading(heading)`.
- Background: `.ultraThinMaterial` / `.background(.bar)` for native macOS sidebar feel.

---

### Task 4: `ContentView` & `FocusedDocumentCommands` Integration + Verification

**Files:**
- Modify: `MDHub/App/FocusedDocumentCommands.swift`
- Modify: `MDHub/App/ContentView.swift`

**Interfaces:**
- Consumes: `TOCHeadingExtractor`, `SidebarTOCView`, `EditorActionBridge.scrollToLine`, `PreviewController.syncScroll(line:progress:)`

- [ ] **Step 1: Add `toggleSidebarAction` to `FocusedDocumentCommands.swift`**

- Add `ToggleSidebarActionKey: FocusedValueKey` and `FocusedValues.toggleSidebarAction`.
- Add `CommandGroup(before: .sidebar)` (or `CommandGroup(after: .toolbar)`): `Button(isSidebarVisible ? "Hide Sidebar" : "Show Sidebar")` or `Button("Toggle Sidebar")` with `.keyboardShortcut("s", modifiers: [.control, .command])` and `.disabled(toggleSidebarAction == nil)`.

- [ ] **Step 2: Integrate `SidebarTOCView` into `ContentView.swift`**

- Add `@State private var isSidebarVisible = false` (or `@AppStorage("isSidebarVisible")`? Keep `@State private var isSidebarVisible = false` per window, matching `viewMode` in `ContentView`).
- Compute `tocHeadings = TOCHeadingExtractor.extractHeadings(from: document.text)` and `activeHeadingID = TOCHeadingExtractor.activeHeadingID(in: tocHeadings, visibleLine: lastVisibleEditorLine.0)`.
- Wrap the main `HSplitView` (or add `SidebarTOCView` as the leading pane inside an outer `HSplitView` when `isSidebarVisible` is true, with `.frame(minWidth: 180, idealWidth: 230, maxWidth: 340)`).
- Add `.focusedValue(\.toggleSidebarAction, { isSidebarVisible.toggle() })`.
- Add leading toolbar `Button` with `Label("Toggle Sidebar", systemImage: "sidebar.left")` and `.help("Show or hide Table of Contents sidebar (⌃⌘S)")`.
- On heading selection:
  - If `viewMode != .previewOnly`: `editorBridge.scrollToLine?(heading.line)`
  - If `viewMode != .editorOnly`: `previewController.syncScroll(line: heading.line, progress: 0)`

- [ ] **Step 3: Run full test suite and Release build + `ditto`**

Run:
1. `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -derivedDataPath DerivedData`
2. `xcodebuild -project MDHub.xcodeproj -scheme MDHub -configuration Release -derivedDataPath DerivedData build`
3. `ditto DerivedData/Build/Products/Release/MDHub.app /Applications/MDHub.app`
Expected: All tests pass, Release build succeeds, and `/Applications/MDHub.app` is updated.
