# Table of Contents Sidebar Design

## Intent & Why
Add a collapsible left Sidebar to MDHub, inspired by macOS Preview.app, so users can see the document's Table of Contents (headings outline) at a glance and jump directly to any section across all view modes (`Split`, `Editor Only`, `Preview Only`).

## Scope
- **Included:**
  - Collapsible left Sidebar in `ContentView` with a native macOS sidebar look (material background, header "Table of Contents", hierarchical indentation for H1–H6, empty state when no headings exist).
  - Swift-based Markdown heading extractor (`HeadingItem`: `id`, `level`, `title`, `line`) that skips fenced code blocks (`` ``` `` / `~~~`) and indented code, parses ATX headings (`#`–`######`) and optional Setext headings (`===` / `---`), and strips inline Markdown formatting for clean display.
  - Click-to-jump from any TOC item:
    - Scrolls `MarkdownEditorView` to that heading's source line (`EditorActionBridge.scrollToLine`) when editor is visible.
    - Scrolls `MarkdownPreviewView` to that line (`previewController.syncScroll(line: line, progress: 0)`) when preview is visible.
  - Active heading highlight based on the current visible editor line (`lastVisibleEditorLine`).
  - Toolbar toggle button (`sidebar.left`) and View menu command (`Toggle Sidebar`, shortcut `⌥⌘S` or `⌃⌘S` — using `⌃⌘S` to avoid conflicts with `Save`).
- **Non-Goals (Explicitly Excluded):**
  - Page thumbnails / paginated preview thumbnails (explicitly excluded by user).
  - Removing or altering the existing inline HTML TOC (`settings.enableTOC`) inside the rendered preview.

## Approaches Considered
1. **Native SwiftUI Sidebar + Swift Heading Parser (Chosen):**
   - Works identically in `Split`, `Editor Only`, and `Preview Only` modes (even when `WKWebView` is paused in `Editor Only`).
   - Provides exact source line numbers for scrolling both the `NSTextView` editor and `WKWebView` preview.
   - Matches macOS Preview.app's native sidebar appearance and resize/collapse behavior.
2. **HTML/JS Sidebar inside `WKWebView` (Rejected):**
   - Cannot update when `MarkdownPreviewView` is paused in `Editor Only` mode.
   - Cannot scroll `MarkdownEditorView` without extra JS-to-Swift bridging, and does not feel like a native macOS window sidebar.

## Architecture & Changes
- **New `TOCHeadingExtractor` (`MDHub/Document/TOCHeadingExtractor.swift`):** Pure Swift parser returning `[TOCHeading]` (`id`, `level`, `title`, `line`).
- **New `SidebarTOCView` (`MDHub/App/SidebarTOCView.swift`):** SwiftUI list displaying headings with level-based indentation, active heading highlight, and click handler.
- **Update `EditorActionBridge` & `HighlightingTextView` / `MarkdownEditorView`:** Add `scrollToLine(Int)` to scroll the `NSTextView` / `NSScrollView` to a 1-based line number.
- **Update `ContentView` & `FocusedDocumentCommands`:** Add `@State private var isSidebarVisible: Bool = false` (or `@AppStorage` / `@SceneStorage` per window — `@State` with `isSidebarVisible` keeps per-window state clean), wrap the main `HSplitView` with the collapsible sidebar, add toolbar button and menu command.
