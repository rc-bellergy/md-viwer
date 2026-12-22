# MDHub

A native macOS (14.0+) document-based Markdown editor and offline live previewer inspired by **One Markdown**, built with SwiftUI (`DocumentGroup`), AppKit (`NSTextView`), and WebKit (`WKWebView`).

## Background

**MDHub** was created for day-to-day Markdown writing and reading with a clean, modular Xcode codebase that is easy to customize and extend—without external Swift Package dependencies or network-dependent rendering.

## Features

### Native macOS Document Workflow
- **SwiftUI `DocumentGroup`** supporting `.md`, `.markdown`, `.mdown`, `.mkd`, and plain-text files with standard macOS autosave, versions, multi-window support, and a `1800 × 1200` default window size.
- **View Modes (`HSplitView`):** Switch directly between **Split View**, **Editor Only**, and **Preview Only** from the toolbar eye menu while preserving editor undo history, cursor position, and scroll state.
- **Collapsible Table of Contents Sidebar:** Navigate headings quickly from a toggleable left sidebar (`Ctrl+Cmd+S` or the toolbar sidebar button).
- **Window Tabbing Preference:** Configure **Respect macOS System Setting**, **Always Prefer Tabs**, or **Always Prefer Windows**.
- **Document Info & Reload:** Live word, character, line counts, and file path in the Document Info popover, plus **Reload from Disk** (`Cmd+R`).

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
- **Themes & Independent Typography / Appearance:** Includes **One Teal**, **GitHub Clean**, and **Dark Slate**, plus custom `.css` themes in `~/Library/Application Support/MDHub/Themes/`. Editor appearance (**Light**, **Dark**, or **Match Preview Theme**) and Editor/Preview/PDF font sizes are configured independently.
- **Image Context Menu:** Right-click rendered images in the preview to open or copy them.

### Sandbox-Safe Local Images, Import & Export
- **Authorized Image Folders:** Security-scoped folder bookmarks managed in **Preferences → General** or via the 1-click **Authorize Folder…** banner when local images cannot be read under macOS App Sandbox.
- **Word (`.docx`) Import:** Parse `.docx` documents natively (headings, style inheritance, inline formatting, links, nested lists, GFM tables, blockquotes, code blocks, footnotes/endnotes, headers/footers, OMML math to LaTeX, and embedded images with `_assets` extraction, Base64, or skip modes) with live preview from the toolbar **Import** menu or **File → Import Word (.docx)…** (`Cmd+Option+I`).
- **Excel (`.xlsx`) Import:** Parse `.xlsx` workbooks natively and convert sheets into **Point-Form** or **Table** Markdown—inserted into the current document or opened as a new file—from the toolbar **Import** menu or **File → Import Excel (.xlsx)…** (`Cmd+Shift+I`).
- **Paginated A4 PDF Export:** Exports multi-page vector PDFs via `WKWebView.printOperation(with:)` and `@media print` rules (forcing light background/dark text and avoiding mid-row table splits) from the toolbar or **File → Export as PDF…** (`Cmd+Shift+E`).
- **Word (`.docx`) Export with Master Template Support:** Generates native OOXML `.docx` files without external dependencies, with optional custom Master `.docx` templates managed in **Preferences**, from the toolbar or **File → Export as Word (.docx)…** (`Cmd+Option+E`).

---

## Project Structure

```text
MDHub.xcodeproj
MDHub/
├── App/          # App entry, ContentView, SidebarTOCView, focused menu commands, window tabbing
├── Document/     # MarkdownDocument (FileDocument), TOCHeadingExtractor, UTType.markdownText
├── Editor/       # HighlightingTextView, syntax highlighter, KeyBindingManager, InlineImageController
├── Preview/      # WKWebView wrapper, PreviewController, JS bridge, LocalImageSchemeHandler (omd-local://)
├── Import/       # Native .docx & .xlsx parsers, DocxImporter/Sheet/Converter, ExcelImporter/Sheet/Converter
├── Export/       # Paginated A4 PDFExporter, native OOXML DocxExporter, DocxTemplateInspector, ZipArchive
├── Settings/     # AppSettings, PreferencesView, LaTeXSettingsSheet, ThemeManager, DocxTemplateManager
└── Resources/    # Assets.xcassets, preview-shell.html, bundled JS (marked, highlight.js, MathJax), built-in CSS themes
MDHubTests/
```

---

## Build & Test

### Run Unit & Integration Tests
```bash
xcodebuild test \
  -project MDHub.xcodeproj \
  -scheme MDHub \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData
```

### Build Release & Install to `/Applications`
```bash
xcodebuild build \
  -project MDHub.xcodeproj \
  -scheme MDHub \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData

ditto DerivedData/Build/Products/Release/MDHub.app /Applications/MDHub.app
```

---

## Design & Planning Docs

- Design Specification: [docs/superpowers/specs/2026-12-06-one-markdown-clone-design.md](docs/superpowers/specs/2026-12-06-one-markdown-clone-design.md)
- Implementation Plan: [docs/superpowers/plans/2026-12-06-one-markdown-clone.md](docs/superpowers/plans/2026-12-06-one-markdown-clone.md)
