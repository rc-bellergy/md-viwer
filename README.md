# OneMarkdownClone

A native macOS (14.0+) document-based Markdown editor and offline live previewer inspired by **One Markdown**, built with SwiftUI (`DocumentGroup`), AppKit (`NSTextView`), and WebKit (`WKWebView`).

## Background

**OneMarkdownClone** was created for day-to-day Markdown writing and reading with a clean, modular Xcode codebase that is easy to customize and extend—without external Swift Package dependencies or network-dependent rendering.

## Features

### Native macOS Document Workflow
- **SwiftUI `DocumentGroup`** supporting `.md`, `.markdown`, `.mdown`, `.mkd`, and plain-text files with standard macOS autosave, versions, and multi-window support.
- **View Modes (`HSplitView`):** Switch between **Split View**, **Editor Only**, and **Preview Only** from the toolbar while preserving editor undo history, cursor position, and scroll state.
- **Window Tabbing Preference:** Configure **Respect macOS System Setting**, **Always Prefer Tabs**, or **Always Prefer Windows**.
- **Document Info Popover:** Live word, character, and line counts plus file path.

### High-Performance AppKit Editor (`NSTextView`)
- **Live Syntax Highlighting:** Styles headings, bold, italic, inline code, fenced code blocks, blockquotes, links, and lists while keeping `document.text` pure UTF-8 Markdown and guarding against IME composition (`hasMarkedText()`).
- **Non-Destructive Inline Images (`Show Image in Editor`):** Renders local image thumbnails beneath `![alt](path)` lines via `NSLayoutManagerDelegate` without inserting attachment characters into `NSTextStorage`.
- **Key Bindings (`MWeb` / `Standard macOS`):** Built-in `MWeb`-style shortcuts (`Cmd+B`, `Cmd+I`, `Cmd+K`, `Cmd+Shift+K`, `Cmd+1`–`Cmd+6`, `Cmd+Shift+L`, `Cmd+Shift+O`, `Tab`/`Shift+Tab`) in an easily editable lookup table.
- **Ergonomics:** Active-line background highlight, ordered-list auto-continuation on `Return`, native Find bar (`Cmd+F`), and configurable per-character undo/redo.

### Offline, Flicker-Free Live Preview (`WKWebView`)
- **Bundled Offline Assets:** Uses bundled `marked.min.js`, `highlight.min.js`, and `MathJax` v3 (`tex-svg.js`)—no CDN required.
- **Incremental DOM Updates:** Updates `#content` via `evaluateJavaScript` with debouncing so typing never reloads the page or flickers.
- **One-Way Scroll Sync:** Scrolling the Editor automatically tracks and scrolls the Preview to the matching source line.
- **LaTeX & TOC:** Toggleable inline Table of Contents and MathJax rendering with configurable inline/display delimiters (`$...$`, `\(...\)`, `$$...$$`, `\[...\]`) and custom macros (**LaTeX more setting…**).
- **Themes & Independent Editor Appearance:** Includes **One Teal**, **GitHub Clean**, and **Dark Slate**, plus custom `.css` themes in `~/Library/Application Support/OneMarkdownClone/Themes/`. Editor appearance (**Light**, **Dark**, or **Match Preview Theme**) is controlled independently of macOS system appearance.

### Sandbox-Safe Local Images & Paginated PDF Export
- **Authorized Image Folders:** Security-scoped folder bookmarks managed in **Preferences → General** or via the 1-click **Authorize Folder…** banner when local images cannot be read under macOS App Sandbox.
- **Paginated A4 PDF Export:** Exports multi-page vector PDFs via `WKWebView.printOperation(with:)` and `@media print` rules (forcing light background/dark text and avoiding mid-row table splits) from the toolbar or **File → Export as PDF…** (`Cmd+Shift+E`).

---

## Project Structure

```text
OneMarkdownClone.xcodeproj
OneMarkdownClone/
├── App/          # App entry, ContentView, focused menu commands, window tabbing
├── Document/     # MarkdownDocument (FileDocument) & UTType.markdownText
├── Editor/       # HighlightingTextView, syntax highlighter, KeyBindingManager, InlineImageController
├── Preview/      # WKWebView wrapper, PreviewController, JS bridge, LocalImageSchemeHandler (omd-local://)
├── Export/       # Paginated A4 PDFExporter
├── Settings/     # AppSettings, PreferencesView, LaTeXSettingsSheet, ThemeManager
└── Resources/    # preview-shell.html, bundled JS (marked, highlight.js, MathJax), built-in CSS themes
OneMarkdownCloneTests/
```

---

## Build & Test

### Run Unit & Integration Tests
```bash
xcodebuild test \
  -project OneMarkdownClone.xcodeproj \
  -scheme OneMarkdownClone \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData
```

### Build Release & Install to `/Applications`
```bash
xcodebuild build \
  -project OneMarkdownClone.xcodeproj \
  -scheme OneMarkdownClone \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData

ditto DerivedData/Build/Products/Release/OneMarkdownClone.app /Applications/OneMarkdownClone.app
```

---

## Design & Planning Docs

- Design Specification: [docs/superpowers/specs/2026-12-06-one-markdown-clone-design.md](docs/superpowers/specs/2026-12-06-one-markdown-clone-design.md)
- Implementation Plan: [docs/superpowers/plans/2026-12-06-one-markdown-clone.md](docs/superpowers/plans/2026-12-06-one-markdown-clone.md)
