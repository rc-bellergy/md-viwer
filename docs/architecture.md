# MDHub Architecture & Developer Guide

This document holds the technical implementation details, project layout, and build/test commands for **MDHub** (macOS 14.0+, zero external Swift Package dependencies).

---

## Architecture Overview

MDHub uses a unified window architecture built with **SwiftUI**, **AppKit** (`NSTextView`), and **WebKit** (`WKWebView`). Instead of SwiftUI's `DocumentGroup` (which binds `fileURL` immutably per window and persists plaintext autosave snapshots), MDHub manages windows through `WorkspaceWindowManager` and `WorkspaceSession`.

Each window supports both **Single-File Mode** and **Folder Workspace Mode** seamlessly:

- **`WorkspaceWindowManager` (`MDHub/App/WorkspaceWindowManager.swift`)**: Owns open `NSWindow` instances, `WorkspaceWindowController` wrappers, multi-window quit coordination (`⌘Q`), and folder/file opening.
- **`WorkspaceSession` (`MDHub/App/WorkspaceSession.swift`)**: Central state machine for a window (`emptyWorkspace`, `editingPlaintext`, `editingEncrypted`, `lockedEncrypted`), handling file switching, save/reload, async PBKDF2/AES-GCM work with lock-generation guards, auto-lock timers, and security-scoped folder access.
- **`FolderTreeController` (`MDHub/Workspace/FolderTreeController.swift`)**: Lazy directory tree loader with live `DispatchSource` filesystem watching, inode replacement detection, APFS case-only rename handling, and context-menu CRUD.
- **`HighlightingTextView` (`MDHub/Editor/`)**: AppKit `NSTextView` subclass providing live syntax highlighting (keeping `document.text` pure UTF-8 Markdown and respecting IME composition), non-destructive inline images via `NSLayoutManagerDelegate`, ordered-list auto-continuation, and `MWeb`-style key bindings (`KeyBindingManager`).
- **`PreviewController` (`MDHub/Preview/`)**: `WKWebView` wrapper serving bundled offline assets (`marked.min.js`, `highlight.min.js`, `MathJax` v3 `tex-svg.js`). Updates `#content` and `#toc` incrementally via `evaluateJavaScript` to avoid flicker, with one-way scroll sync from Editor to Preview. Local images are loaded through `LocalImageSchemeHandler` (`omd-local://`).
- **Import & Export (`MDHub/Import/`, `MDHub/Export/`)**: Native OOXML `.docx` and `.xlsx` parsers/converters and native `.docx` / paginated A4 PDF exporters using `ZipArchive`. Export is blocked for encrypted notes via `EncryptedExportGuard`.

---

## Project Structure

```text
MDHub.xcodeproj
MDHub/
├── App/          # App entry, ContentView, WorkspaceWindowManager, WorkspaceSession,
│                 # WorkspaceSidebarView, FolderTreeView, SidebarTOCView, EncryptedNoteSheets,
│                 # FocusedDocumentCommands, WindowTabbingConfigurator
├── Document/     # MarkdownDocument, EncryptedNoteCodec (MDHUBENC v1), SecureKeyBuffer,
│                 # TOCHeadingExtractor, UTType+Markdown
├── Editor/       # HighlightingTextView, MarkdownSyntaxHighlighter, KeyBindingManager,
│                 # InlineImageController, MarkdownEditorView
├── Preview/      # MarkdownPreviewView, PreviewController, PreviewBridge, LocalImageSchemeHandler
├── Workspace/    # FolderTreeController (lazy tree + live DispatchSource watching)
├── Import/       # DocxParser/Importer/Sheet/Converter, XlsxParser/Importer/Sheet/Converter
├── Export/       # PDFExporter, DocxExporter, DocxOOXMLBuilder, DocxTemplateInspector,
│                 # MarkdownASTParser, ZipArchive, EncryptedExportGuard
├── Settings/     # AppSettings, PreferencesView, LaTeXSettingsSheet, ThemeManager, DocxTemplateManager
└── Resources/    # Assets.xcassets, preview-shell.html, bundled JS (marked, highlight.js, MathJax),
                  # built-in CSS themes
MDHubTests/       # Unit and integration tests (XCTest)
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

## Related Design & Planning Docs

- **Folder Workspace & Encryption**
  - Spec: [2027-01-01-folder-workspace-and-encryption-design.md](superpowers/specs/2027-01-01-folder-workspace-and-encryption-design.md)
  - Plan: [2027-01-01-folder-workspace-and-encryption.md](superpowers/plans/2027-01-01-folder-workspace-and-encryption.md)
- **Table of Contents Sidebar**
  - Spec: [2026-12-13-toc-sidebar-design.md](superpowers/specs/2026-12-13-toc-sidebar-design.md)
  - Plan: [2026-12-13-toc-sidebar.md](superpowers/plans/2026-12-13-toc-sidebar.md)
- **Core Editor & Preview (One Markdown Clone)**
  - Spec: [2026-12-06-one-markdown-clone-design.md](superpowers/specs/2026-12-06-one-markdown-clone-design.md)
  - Plan: [2026-12-06-one-markdown-clone.md](superpowers/plans/2026-12-06-one-markdown-clone.md)
