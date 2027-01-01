# Security Policy

## Supported Versions

Security fixes are provided for the latest release of **MDHub** on macOS 14.0 (Sonoma) and newer.

| Version | Supported |
| --- | --- |
| `1.x` (latest) | Yes |
| Older versions | No |

---

## Reporting a Vulnerability

MDHub includes client-side note encryption (`.mdenc`), offline preview rendering (`WKWebView` with strict CSP and local image sandboxing), and Office document import/export. If you discover a security or cryptographic vulnerability:

1. **Please do NOT open a public GitHub Issue.**
2. Report it privately via **[GitHub Private Vulnerability Reporting](https://github.com/rc-bellergy/mdhub/security/advisories/new)**.
3. Include as much detail as possible:
   - Affected MDHub version and macOS version
   - Clear reproduction steps or a minimal proof-of-concept file
   - Potential impact (e.g. plaintext leakage, XSS/CSP bypass, path traversal, cryptographic flaw)

### What to Expect

- **Acknowledgment:** Within 5 business days of your report.
- **Triage & Fix:** We will work with you to validate the issue, develop a fix, and coordinate responsible disclosure once a patched release is available.

---

## Security Architecture

For technical details on the `.mdenc` (`MDHUBENC` v1) format, PBKDF2/AES-256-GCM parameters, zero-plaintext-residue controls, and auto-lock behavior, see [docs/security.md](docs/security.md).
