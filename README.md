# MDHub

[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![CI](https://github.com/rc-bellergy/mdhub/actions/workflows/ci.yml/badge.svg)](https://github.com/rc-bellergy/mdhub/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/rc-bellergy/mdhub)](https://github.com/rc-bellergy/mdhub/releases)

A fast, native macOS Markdown editor and offline live previewer. Organize your notes in folders, import and export Word/Excel/PDF files, and keep private Markdown notes safe with built-in `.mdenc` encryption.

![MDHub Folder Workspace with live preview](docs/images/workspace-split-view.png)

---

## How Files Flow

Import Office files into Markdown, keep sensitive notes encrypted inside MDHub, and export plain notes to PDF or Word.

![MDHub file workflow: docx and xlsx import to Markdown notes, optional mdenc encryption, and export to pdf and docx](docs/images/file-workflow.png)

---

## Key Features

### Organize Notes in Folders
- **Folder Workspace (`⌥⌘O`):** Open any notes folder and browse files and subfolders right inside MDHub—just like a lightweight notebook workspace.
- **`Files` & `Outline` Sidebar (`⌃⌘S`):** Switch between your folder tree and the current note's heading outline.
- **Built-In File Management:** Right-click in the sidebar to create notes, encrypted notes, or folders, rename items, move items to Trash, or reveal them in Finder. Changes made outside MDHub appear automatically.
- **Single-File & Multi-Window Support:** Open individual `.md`, `.markdown`, `.mdown`, `.mkd`, or `.txt` files (`⌘O`), or keep multiple windows/tabs open side by side.
- **Mixed Document Folders:** Click `.docx` or `.xlsx` files in your folder to import them into Markdown, and double-click other file types to open them in their default app.

### Keep Private Notes Encrypted (`.mdenc`)
- **Strong, Authenticated Encryption:** Protect sensitive Markdown and plain-text notes with a password using the dedicated `.mdenc` format. Wrong passwords or tampered files are always rejected instead of producing garbled text.
- **Zero Plaintext Left Behind:** Creating a new encrypted note (`⌥⌘N`) writes only encrypted data to disk from the start. Converting an existing note verifies the encrypted copy before removing the original.
- **Instant Lock & Auto-Lock:** Lock the current note anytime with `⌃⌘L`, or let MDHub auto-lock after inactivity (`1 / 5 / 10 / 30` minutes), when switching files, or when your Mac sleeps or locks.
- **Safe Export Protection:** PDF and Word export are paused while viewing encrypted notes so private text isn't accidentally saved unencrypted elsewhere.

![MDHub encrypted note unlock screen](docs/images/encrypted-note-lock.png)

### Distraction-Free Writing & Offline Preview
- **Flexible Layouts:** Switch between **Split View**, **Editor Only**, and **Preview Only** from the toolbar while keeping your cursor position, undo history, and scroll position.
- **Clean, Responsive Editor:** Live Markdown highlighting, optional inline local image previews, ordered-list auto-continuation, Find & Replace (`⌘F`), and optional `MWeb`-style shortcuts.
- **Offline Live Preview:** Updates smoothly as you type with no internet required—includes syntax-highlighted code blocks, tables, clickable Table of Contents, and LaTeX math support.
- **Themes & Typography:** Choose from **One Teal**, **GitHub Clean**, **Dark Slate**, or add your own `.css` themes. Customize editor and preview fonts, spacing, and appearance independently.

### Import & Export
- **Import Word (`.docx`) & Excel (`.xlsx`):** Convert Word documents and Excel spreadsheets into clean Markdown with a live preview before inserting or opening as a new note.
- **Export PDF & Word (`.docx`):** Export paginated A4 PDFs (`⇧⌘E`) or native Word documents (`⌥⌘E`) with optional custom Master `.docx` templates.

### Preferences & Security Controls
Adjust fonts, editor behavior, themes, export templates, and auto-lock settings in **Settings (`⌘,`)**.

![MDHub Preferences and Security settings](docs/images/preferences-security.png)

---

## Installation

### Requirements
- **macOS 14.0 (Sonoma)** or later (Apple Silicon & Intel)

### Download Prebuilt App
1. Download the latest `MDHub-vX.Y.Z-macOS.zip` from [GitHub Releases](https://github.com/rc-bellergy/mdhub/releases).
2. Unzip and drag `MDHub.app` into `/Applications`.
3. *(Optional)* Verify the download checksum using the accompanying `.sha256` file:
   ```bash
   shasum -a 256 -c MDHub-vX.Y.Z-macOS.zip.sha256
   ```
4. If macOS Gatekeeper warns about an unsigned/unnotarized open-source build on first launch, right-click `MDHub.app` → **Open** (or allow it in **System Settings → Privacy & Security**).

### Build from Source
Requires Xcode 15.0+ with zero external Swift Package dependencies:

```bash
git clone https://github.com/rc-bellergy/mdhub.git
cd mdhub
xcodebuild build -project MDHub.xcodeproj -scheme MDHub -configuration Release -destination 'platform=macOS' -derivedDataPath DerivedData
ditto DerivedData/Build/Products/Release/MDHub.app /Applications/MDHub.app
```

---

## Quick Start

1. **Open a single note** with **File → Open…** (`⌘O`), or **create a new note** (`⌘N`).
2. **Open a notes folder** with **File → Open Folder…** (`⌥⌘O`) to browse and edit your whole collection in one window.
3. **Create a private note** with **File → New Encrypted Note…** (`⌥⌘N`), or encrypt an existing note from **File → Encrypt Note…**.
4. **Lock immediately** anytime with `⌃⌘L` (your password is never saved, so keep it somewhere safe!).

---

## Documentation Index

Technical details, security specs, shortcuts, and developer guides live in `docs/`:

- [Keyboard Shortcuts](docs/shortcuts.md) — Complete shortcut list for files, folders, encryption, import/export, and editor formatting
- [Encryption & Security Specification](docs/security.md) — `.mdenc` (`MDHUBENC` v1) format, zero-plaintext-residue design, auto-lock behavior, and comparison with legacy VS Code `Encryptor`
- [Architecture & Developer Guide](docs/architecture.md) — Project layout, architecture overview, and build/test commands
- [Changelog](CHANGELOG.md) — Release history and notable changes

---

## Contributing

Contributions, bug reports, and feature ideas are welcome! Please read:
- [Contributing Guide](CONTRIBUTING.md)
- [Code of Conduct](CODE_OF_CONDUCT.md)
- [Security Policy](SECURITY.md) *(for private vulnerability disclosure)*

---

## License & Disclaimer

MDHub is free software licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see [LICENSE](LICENSE) for full terms. Third-party JavaScript libraries bundled for offline rendering are attributed in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

> **Disclaimer of Warranty & Limitation of Liability:** This software is provided **"AS IS"**, without warranty of any kind, express or implied, in accordance with Sections 15–17 of the GNU GPL v3.0. In no event shall the authors or copyright holders be liable for any claim, damages, data loss, or other liability arising from the use of this software—including bugs, accidental file deletion, or forgotten `.mdenc` passwords. MDHub has not undergone an independent third-party security audit; always maintain regular backups of your important notes.
