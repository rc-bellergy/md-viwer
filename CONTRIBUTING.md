# Contributing to MDHub

Thank you for considering contributing to **MDHub**! Whether you are reporting a bug, suggesting an enhancement, improving documentation, or submitting a pull request, your help is welcome.

---

## Code of Conduct

Please review and follow our [Code of Conduct](CODE_OF_CONDUCT.md) in all interactions within this project.

---

## Reporting Issues & Feature Requests

- **Bugs:** Open an issue using the [Bug Report](https://github.com/rc-bellergy/mdhub/issues/new?template=bug_report.yml) template with your macOS version, MDHub version, and reproduction steps.
- **Feature Requests:** Open an issue using the [Feature Request](https://github.com/rc-bellergy/mdhub/issues/new?template=feature_request.yml) template describing the use case and expected behavior.
- **Security Issues:** Do **not** open a public issue. Follow [SECURITY.md](SECURITY.md) to submit a private vulnerability report.

---

## Development Setup

### Prerequisites
- macOS 14.0 (Sonoma) or later
- Xcode 15.0 or later (with macOS SDK and command-line tools)
- Zero external Swift Package dependencies — everything builds directly from the repository.

### Clone, Build, and Test

```bash
git clone https://github.com/rc-bellergy/mdhub.git
cd mdhub

# Run the full unit and integration test suite
xcodebuild test \
  -project MDHub.xcodeproj \
  -scheme MDHub \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData
```

For architecture notes and Release build instructions, see [docs/architecture.md](docs/architecture.md).

---

## Pull Request Guidelines

1. **Fork and branch** from `main` using a descriptive branch name (e.g. `fix/toc-scroll-sync` or `feat/custom-theme-import`).
2. **Keep changes focused** — one logical bug fix or feature per pull request.
3. **Add or update tests** in `MDHubTests/` for behavioral changes, especially around encryption (`.mdenc`), preview sanitization/CSP, file operations, and import/export.
4. **Verify locally** that the full `xcodebuild test` suite passes with zero new warnings or failures.
5. **Update documentation** (`README.md`, `docs/`, `CHANGELOG.md`) when adding user-facing features or changing keyboard shortcuts.
6. **Security & Privacy:** Never introduce network telemetry, plaintext caching of encrypted notes, or weakened WebView CSP / local image path validation.

---

## Licensing

MDHub is licensed under the **GNU General Public License v3.0 (GPL-3.0)**. By submitting a contribution, you agree that your work will be licensed under the same GPL-3.0 license (see [LICENSE](LICENSE)).
