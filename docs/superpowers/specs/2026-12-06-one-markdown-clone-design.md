# OneMarkdownClone Design Specification

**Date:** 2026-12-06  
**Target Platform:** macOS 14.0+ (SwiftUI + AppKit + WebKit, Xcode 27.2)  
**Workspace:** `/Users/bellergy/Documents/Projects/my-markdown`

---

## 1. Intent & Why

Build a daily-driver, native macOS document-based Markdown editor and live previewer (`OneMarkdownClone`) inspired by **One Markdown**. The primary motivation is owning a clean, modular Swift/AppKit/WebKit codebase that behaves reliably offline and can be customized and extended directly by the owner over time (themes, key bindings, editor features, rendering extensions).

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **Native macOS Document Workflow:** SwiftUI `DocumentGroup` supporting `.md`, `.markdown`, `.mdown`, and plain-text files, configurable window/tabbing behavior, and standard macOS document lifecycle (autosave, versions, rename, duplicate).
- **High-Performance AppKit Editor (`NSTextView`):**
  - Live Markdown syntax coloring (headings, bold, italic, code, blockquotes, links, lists) without breaking IME composition or cursor stability.
  - Configurable font name, font size, line spacing, text insets, active-line background highlight, and user-selectable Editor appearance (independent of macOS system appearance).
  - `MWeb`-style keyboard shortcuts (`Key Bindings` preset selector), ordered-list auto-continuation on Return, optional inline image previews in the editor (`Editor Images`), native Find bar (`Cmd+F`), and configurable per-character undo/redo (`Undo and Redo records every typing character`).
- **Offline, Flicker-Free Live Preview (`WKWebView`):**
  - Single persistent HTML shell loaded once per window with bundled offline `marked.min.js`, `highlight.min.js`, and `MathJax` v3.
  - Debounced incremental DOM updates via `evaluateJavaScript` so typing never reloads the page.
  - One-way **Editor → Preview scroll synchronization** so scrolling the Editor tracks and scrolls the Preview to the matching section.
  - Configurable max line width, single-newline `<br>` behavior, inline Table of Contents (TOC), MathJax delimiters/settings (`LaTeX more setting...`), and local image rendering from security-scoped authorized folders.
  - Built-in themes (`One Teal`, `GitHub Clean`, `Dark Slate`) plus external user-editable `.css` themes in Application Support.
- **Paginated PDF Export:** Crisp multi-page A4 vector PDF export via `WKWebView.printOperation(with:)` with `@media print` rules, available from both the toolbar and `File -> Export as PDF…` (`Cmd+Shift+E`).
- **Preferences Window (`Cmd+,`):** General and Themes tabs matching the One Markdown layout and controls.

### Non-Goals (v1)
- iOS/iPadOS support.
- Cloud sync, library/database note management, or collaborative editing (pure file-based `DocumentGroup`).
- WYSIWYG rich-text editing (file backing store remains plain UTF-8 Markdown).
- Full Vim/Emacs modal editing (v1 provides `MWeb` and `Standard macOS` key-binding presets, structured for future presets).
- Preview → Editor reverse scroll sync (v1 tracks Editor → Preview scrolling).
- Export formats beyond PDF in v1 (HTML export is left easy to add later).

### Anti-Goals
- **No CDN/network dependency for core rendering:** Preview, syntax highlighting, and LaTeX must work completely offline.
- **No full-page `WKWebView` reloads per keystroke:** Causes typing flicker, MathJax lag, and lost scroll position.
- **No shared global temp `preview.html`:** Multiple open document windows must never collide.
- **No monolithic mixed-responsibility files:** Editor, renderer, themes, key bindings, and export must stay cleanly separated so the owner can modify any piece independently.

---

## 3. Constraints

- **Platform & Sandbox:** macOS 14.0+, App Sandbox enabled (`User Selected File: Read/Write` + app-scoped security bookmarks). No `Outgoing Connections` entitlement required when JS assets are bundled locally.
- **Zero External Swift Package Dependencies:** Built purely with system frameworks (`SwiftUI`, `AppKit`, `WebKit`, `UniformTypeIdentifiers`) and static bundled JS/CSS assets under `Resources/`.
- **Build Tooling:** Delivered as a standard `.xcodeproj` (no `xcodegen` installation required).
- **Sandbox Local Images Constraint:** Opening a `.md` file via `DocumentGroup` grants read/write access to that file, not automatically to sibling images in its folder unless that folder (or a parent folder) is authorized via `NSOpenPanel` / security-scoped bookmarks. The preview and inline editor image loader must gracefully handle unauthorized paths without crashing and guide the user to Preferences if needed.

---

## 4. Approaches Considered

1. **Approach 1 — Modular Xcode App + Bundled Offline Preview Bridge *(Chosen)***
   - Single `.xcodeproj` with clean feature folders (`App`, `Document`, `Editor`, `Preview`, `Export`, `Settings`, `Resources`), bundled offline JS/CSS, incremental `evaluateJavaScript` DOM updates, source-line scroll sync, custom `WKURLSchemeHandler` for local images, and externalizable CSS themes.
   - *Trade-offs:* Slightly more upfront plumbing (JS bridge, `WKURLSchemeHandler`, inline editor image rendering, scroll-anchor mapping), in exchange for zero flicker, offline reliability, multi-window isolation, and clean extensibility.
2. **Approach 2 — Minimal 5-File Starter + CDN Reloads**
   - Flat file layout closer to the initial snippet, patching compile/AppKit bugs while keeping CDN scripts and full HTML reloads.
   - *Trade-offs:* Fastest to stand up, but flickers on typing, fails offline, and quickly tangles when adding `MWeb` bindings, inline images, scroll sync, and custom themes.
3. **Approach 3 — Local Swift Package (`MarkdownCore`) + Thin App Shell**
   - Splits editor/preview logic into a separate Swift Package imported by the app target.
   - *Trade-offs:* Better if targeting multiple platforms/extensions later, but adds SPM resource-bundle overhead when hacking on a single macOS app.

**Why Approach 1:** Matches the owner's goal of a fast, offline daily driver inside one clean Xcode project that is straightforward to customize.

---

## 5. System Architecture & Module Breakdown

```
OneMarkdownClone/
├── OneMarkdownClone.xcodeproj
├── OneMarkdownClone/
│   ├── OneMarkdownClone.entitlements
│   ├── Info.plist
│   ├── App/
│   │   ├── OneMarkdownCloneApp.swift
│   │   ├── ContentView.swift
│   │   ├── FocusedDocumentCommands.swift
│   │   └── WindowTabbingConfigurator.swift
│   ├── Document/
│   │   ├── MarkdownDocument.swift
│   │   └── UTType+Markdown.swift
│   ├── Editor/
│   │   ├── MarkdownEditorView.swift
│   │   ├── HighlightingTextView.swift
│   │   ├── MarkdownSyntaxHighlighter.swift
│   │   ├── KeyBindingManager.swift
│   │   └── InlineImageController.swift
│   ├── Preview/
│   │   ├── MarkdownPreviewView.swift
│   │   ├── PreviewController.swift
│   │   ├── PreviewBridge.swift
│   │   └── LocalImageSchemeHandler.swift
│   ├── Export/
│   │   └── PDFExporter.swift
│   ├── Settings/
│   │   ├── AppSettings.swift
│   │   ├── PreferencesView.swift
│   │   ├── LaTeXSettingsSheet.swift
│   │   └── ThemeManager.swift
│   └── Resources/
│       ├── preview-shell.html
│       ├── JS/
│       │   ├── marked.min.js
│       │   ├── highlight.min.js
│       │   └── mathjax/ (tex-chtml.js or tex-svg.js + required fonts)
│       └── Themes/
│           ├── one-teal.css
│           ├── github-clean.css
│           └── dark-slate.css
└── OneMarkdownCloneTests/
```

---

## 6. Detailed Component Design

### 6.1 Document, Window Layout & Toolbar (`Document/` & `App/`)
- `UTType.markdownText`: imported/declared UTType (`net.daringfireball.markdown`, extensions `md`, `markdown`, `mdown`, `mkd`, conforming to `public.plainText`).
- `MarkdownDocument`: `FileDocument` reading/writing UTF-8 Markdown strings.
- `ContentView` Workspace & Toolbar:
  - Uses `HSplitView` with `ViewMode` (`.split` default, `.editorOnly`, `.previewOnly`). When `.editorOnly` is active, preview JS updates are paused until switched back to `.split` or `.previewOnly` (and immediately refreshed on reveal). *(Our call — avoids wasted WebKit work in editor-only mode.)*
  - Primary toolbar items:
    1. **View Mode** menu (`eye` icon): switch between `Split`, `Editor`, `Preview`.
    2. **Render Settings** menu (`textformat` icon): quick-pick `Preview Theme`, toggle `Table of Contents`, toggle `Enable LaTeX`.
    3. **Document Info** popover (`info.circle` icon): displays Word count, Character count, and Line count. *(Our call — added Line count alongside Words and Characters.)*
    4. **Share / Export** menu (`square.and.arrow.up` icon): `Export as PDF…`.
- `OneMarkdownCloneApp`:
  - `DocumentGroup(newDocument: MarkdownDocument())` hosting `ContentView`.
  - `Settings { PreferencesView() }` bound to `Cmd+,`.
  - Menu commands: `File -> Export as PDF…` (`Cmd+Shift+E`) using `@FocusedValue` bound to the active window's `PreviewController` and document filename.
  - Window tabbing preference (`Prefer Tabs or Windows`): `WindowTabbingConfigurator` hooks into each document `NSWindow` and sets `NSWindow.allowsAutomaticWindowTabbing` / `window.tabbingMode` (`automatic`, `preferred`, `disallowed`).

### 6.2 Persistent Settings & Themes (`Settings/`)
All preferences persist via `@AppStorage` in `AppSettings.shared` (except security-scoped bookmarks stored as `[Data]` in `UserDefaults`).

**General Tab (matching screenshot defaults):**
- `fontName`: String (default `"Menlo"`)
- `fontSize`: Double (default `16`, range `11...28`, step `1`)
- `lineSpacing`: Double (default `2`, range `0...16`, step `1`)
- `textInsets`: Double (default `20`, range `8...64`, step `2`)
- `lineWidth`: Double (default `760`, range `520...1200`, step `20`)
- `keyBindingPreset`: enum `KeyBindingPreset` (`"MWeb"` default, `"Standard macOS"`)
- `editorImageMode`: enum `EditorImageMode` (`"Show Image in Editor"` default, `"Hide Images"`)
- `windowTabbingPreference`: enum `WindowTabbingPreference` (`"Respect macOS System Setting"` default, `"Always Prefer Tabs"`, `"Always Prefer Windows"`)
- `highlightCurrentLine`: Bool (default `true`)
- `enableLaTeX`: Bool (default `true`) + **LaTeX more setting…** sheet (`LaTeXSettingsSheet`):
  - Inline delimiters (`$...$` toggle, `\(...\)` toggle)
  - Display delimiters (`$$...$$` toggle, `\[...\]` toggle)
  - Custom MathJax macro definitions (plain text/JSON key-value pairs) *(Our call — keeps the sheet genuinely useful without overcomplicating it)*
- `singleNewlineBreaks`: Bool (default `true`)
- `enableTOC`: Bool (default `true` — matches screenshot checked state; toggleable globally from both Preferences and toolbar) *(Our call — changed default to `true` to match screenshot; easily toggled off)*
- `autocorrectOrderedList`: Bool (default `true`)
- `perCharacterUndo`: Bool (default `true`)
- `authorizedFolders`: `[URL]` backed by `.withSecurityScope` bookmarks, managed with Add / Delete controls.

**Typography & Layout Scope across Editor and Preview:**
- `fontName`: Applies to the AppKit **Editor** (`NSTextView`) and Preview **`code` / `<pre>` blocks** (`--code-font`); Preview body prose keeps each theme's body font stack.
- `fontSize`, `lineSpacing`, `textInsets`: Apply to **both** Editor and Preview (`line-height: 1.45 + lineSpacing * 0.06`, `padding: textInsets + 16`).
- `lineWidth`: Constrains **only** the Preview `.container` `max-width` (Editor wraps to the split pane width minus `textInsets`).

**Themes Tab (`ThemeManager`) & Appearance Selection:**
- **Preview Theme:** Built-in CSS themes bundled in `Resources/Themes/` (`One Teal`, `GitHub Clean`, `Dark Slate`), plus user-added `.css` files scanned from `~/Library/Application Support/OneMarkdownClone/Themes/` with an **"Open Themes Folder"** button. *(Our call — lets the owner customize/add themes without recompiling.)*
- **Editor Appearance (Decoupled from macOS System Appearance):** User explicitly chooses `editorAppearance`:
  - `Light`
  - `Dark`
  - `Match Preview Theme` *(Our call — defaults to `Match Preview Theme`, or user can explicitly lock `Light` or `Dark` regardless of macOS system appearance)*
  - `ThemeManager` inspects built-in polarity and optional `/* @appearance: dark */` header comments in custom `.css` files (defaulting to `light` if omitted). `HighlightingTextView` sets an explicit `NSAppearance` (`.aqua` / `.darkAqua`) and matching light/dark background, caret, selection, active-line, and syntax colors.

### 6.3 AppKit Markdown Editor (`Editor/`)
- **Clean `NSScrollView` + `HighlightingTextView` Wiring:** Explicitly instantiate `NSTextStorage`, `NSLayoutManager`, `NSTextContainer`, and `HighlightingTextView` so scrolling, line wrapping (`widthTracksTextView = true`), and pane resizing behave reliably.
- **Syntax Highlighting (`MarkdownSyntaxHighlighter`):**
  - Runs on `textDidChange` (with `hasMarkedText()` guard for CJK/dead-key IME input) and settings/appearance changes.
  - Styles headings (teal accent + bold), bold (`**...**`), italic (`*...*` / `_..._`), inline code (`` `...` ``), fenced code blocks, blockquotes (`>`), links (`[text](url)`), and list markers while keeping the underlying plain string untouched.
- **Active Line Highlight:** `HighlightingTextView.drawBackground(in:)` draws a subtle accent band across the current caret line when `highlightCurrentLine` is enabled, updating on selection changes.
- **Ordered List Auto-Continuation:** On `insertNewline(_:)`, detects `^\s*(\d+)\.\s+`; inserts `\n<N+1>. ` when the line has content, or clears the empty list item prefix when pressed on an empty item.
- **Key Bindings (`KeyBindingManager`):**
  - When set to `MWeb`, intercepts Markdown formatting shortcuts (`Cmd+B` bold, `Cmd+I` italic, `Cmd+K` link, `Cmd+Shift+K` inline code, `Cmd+1`..`Cmd+6` heading levels, `Cmd+Shift+L` bullet list, `Cmd+Shift+O` ordered list, `Tab`/`Shift+Tab` list indentation). *(Our call — standard MWeb-style Markdown shortcuts in one editable lookup table.)*
  - When set to `Standard macOS`, leaves those shortcuts unbound so default system behavior applies.
- **Inline Editor Images (`InlineImageController` — *Our call on rendering mechanism*):**
  - When `editorImageMode == .showInEditor`, scans `![alt](path)` lines for local file paths resolved against the document's folder or `authorizedFolders`.
  - **Crucial invariant:** Never inserts `\u{FFFC}` attachment characters into `textStorage` (which would corrupt `document.text`, undo/redo, and copy/paste). Instead, reserves vertical space beneath matching image lines via `NSLayoutManagerDelegate` / extra line-fragment spacing and draws cached `NSImage` thumbnails in `HighlightingTextView`. Editing the Markdown line keeps the text source pure.
- **Per-Character Undo:** When `perCharacterUndo` is enabled, calls `undoManager?.beginUndoGrouping()` / `breakUndoCoalescing()` per typed character inside `textDidChange` (guarded against programmatic highlight attribute edits using `textStorage` attribute-only edits that don't register undo actions).
- **Find & Replace:** Enables `textView.usesFindBar = true` and `textView.isIncrementalSearchingEnabled = true`.

### 6.4 Offline WebKit Preview & Scroll Sync (`Preview/`)
- **Persistent Shell (`preview-shell.html`):** Loaded once per `WKWebView` instance. Includes local `<script>` tags for `marked.min.js`, `highlight.min.js`, and `MathJax`, plus `<style id="theme-css">` and `<style id="layout-css">` blocks.
- **Incremental JS Bridge (`PreviewBridge`):**
  - On markdown edits, `Coordinator` debounces (~100ms) and calls `window.renderMarkdown(jsonPayload)` via `evaluateJavaScript`, passing raw markdown, `breaks`, `enableTOC`, `enableLaTeX`, and LaTeX delimiter/macro config.
  - Inline TOC: When `enableTOC` is true, renders `<div id="toc" class="toc-box">` at the top of the preview above `#content` (and includes it in PDF exports).
  - On theme or slider changes (`fontName` for code blocks, `fontSize`, `lineSpacing`, `textInsets`, `lineWidth`), pushes CSS variables / active theme CSS directly via `evaluateJavaScript` with no page reload.
  - Preserves preview scroll position across non-scroll re-renders, and triggers `MathJax.typesetPromise()` on `#content` when LaTeX is enabled.
- **One-Way Editor → Preview Scroll Synchronization:**
  - `marked` attaches `data-source-line="<n>"` attributes to top-level rendered blocks (`h1`–`h6`, `p`, `table`, `pre`, `blockquote`, `ul`, `ol`, `hr`).
  - `HighlightingTextView` observes `NSView.boundsDidChangeNotification` on its `NSScrollView.contentView` (suppressed briefly during programmatic edits if needed).
  - Computes the top visible source line number (plus fractional offset within the line/block, accounting for `InlineImageController` vertical gaps) and calls `window.syncScrollToLine(lineNumber, topRatio)` via `evaluateJavaScript`.
  - JS locates the surrounding `data-source-line` DOM elements, interpolates the exact target `scrollY` (clamped cleanly to `0` at top and `maxScrollY` at bottom of document), and updates `window.scrollTo`.
- **Multi-Window Isolation & Local Images (`LocalImageSchemeHandler`):**
  - Registers a custom scheme (`omd-local://`) on each `WKWebViewConfiguration`.
  - Relative image URLs in rendered HTML are rewritten (via `marked` renderer hook) to `omd-local://doc/<encoded-relative-path>` and absolute local paths to `omd-local://abs/<encoded-path>`.
  - `LocalImageSchemeHandler` resolves candidate files against the document's directory (when accessible) and `AppSettings.shared.authorizedFolders`, verifies the resolved canonical path stays within an authorized root (preventing path traversal), and serves image bytes with MIME types.
  - Eliminates `allowFileAccessFromFileURLs` private KVC usage and shared temp HTML files across windows.

### 6.5 Paginated PDF Export (`Export/`)
- `PDFExporter` presents an `NSSavePanel` (`.pdf`, suggested name from document filename), ensures any pending debounced preview render and MathJax typeset has completed (`await previewController.flushRender()`), then runs `webView.printOperation(with:)` configured for A4 (`595.28 × 841.89` pt, 36pt margins, horizontally centered).
- `@media print` CSS enforces a clean white background, dark readable text (even when `Dark Slate` preview theme is active), full-width container, `page-break-inside: avoid` on tables/code blocks/blockquotes/images, and `page-break-after: avoid` on headings.

---

## 7. What's Left to the Builder

- Exact MathJax v3 bundle subset (`tex-svg.js` vs `tex-chtml.js` + fonts) to balance bundle size and crisp PDF vector output.
- Specific `highlight.js` color CSS mapping for each of the three built-in preview themes.
- Exact `MWeb` keyboard shortcut list if additional shortcuts beyond standard Markdown formatting are desired.
- Editor syntax color tokens for the explicit Light and Dark editor palettes and exact Preferences spacing/alignment polish.
