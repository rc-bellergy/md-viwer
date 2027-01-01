# Changelog

All notable changes to **MDHub** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed
- Standardized open-source repository conventions (GPL-3.0 license, third-party license attributions, security policy, contributing guide, code of conduct, issue/PR templates, and GitHub Actions CI/Release workflows).
- Updated application bundle identifier and exported `.mdenc` UTType to `io.github.rc-bellergy.mdhub` namespace and unified internal preview scheme/class prefixes to `mdhub-*`.

## [1.0.0] - 2026-01-01

### Added
- Native macOS Markdown editor (`NSTextView`) and offline live preview (`WKWebView`) supporting Split View, Editor Only, and Preview Only layouts.
- Folder Workspace mode with lazy directory tree, live filesystem watching, heading outline sidebar, and multi-window/tab support.
- Authenticated client-side note encryption (`.mdenc` / `MDHUBENC` v1 using PBKDF2-HMAC-SHA256 + AES-256-GCM) with zero-plaintext-residue design, auto-lock triggers, and export guard.
- Native Word (`.docx`) and Excel (`.xlsx`) importers and paginated A4 PDF / Word (`.docx`) exporters with custom Master `.docx` template support.
- Bundled offline rendering for syntax highlighting (`highlight.js`), LaTeX math (`MathJax`), Mermaid diagrams, HTML sanitization (`DOMPurify`), and built-in/custom CSS themes.

[Unreleased]: https://github.com/rc-bellergy/mdhub/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/rc-bellergy/mdhub/releases/tag/v1.0.0
