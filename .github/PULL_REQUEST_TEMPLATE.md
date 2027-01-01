## Summary

<!-- Briefly describe what this PR changes and why. -->

## Related Issues

<!-- e.g. Fixes #123 -->

## Checklist

- [ ] `xcodebuild test -project MDHub.xcodeproj -scheme MDHub -destination 'platform=macOS'` passes locally
- [ ] Added or updated unit/integration tests in `MDHubTests/` where applicable
- [ ] Updated documentation (`README.md`, `docs/`, `CHANGELOG.md`) if user-facing behavior changed
- [ ] Verified no regressions in `.mdenc` zero-plaintext-residue handling, WebView CSP, or local image sandboxing
