# MDHub Encryption & Security Specification

MDHub supports authenticated client-side encryption for Markdown and plain-text notes using the dedicated `.mdenc` format (`io.github.rc-bellergy.mdhub.encrypted-markdown`, conforming to `public.data`).

> **Scope:** Encryption applies strictly to Markdown / plain-text notes read and written inside MDHub. External binary documents (`.docx`, `.xlsx`, `.pdf`, standalone images) are intentionally excluded so decrypted plaintext never needs to be written to disk for external applications.

---

## File Format (`MDHUBENC` v1)

An `.mdenc` file wraps a binary payload inside an ASCII-armored Base64 envelope (tolerant of leading UTF-8 BOM and CRLF line endings):

```text
-----BEGIN MDHUB ENCRYPTED NOTE-----
<76-char line-wrapped Base64 of binary payload>
-----END MDHUB ENCRYPTED NOTE-----
```

### Binary Payload Layout

| Offset | Length | Field | Value / Description |
| --- | --- | --- | --- |
| `0` | 8 bytes | Magic | ASCII `"MDHUBENC"` |
| `8` | 1 byte | Version | `0x01` |
| `9` | 1 byte | KDF ID | `0x01` (`PBKDF2-HMAC-SHA256`) |
| `10` | 1 byte | Cipher ID | `0x01` (`AES-256-GCM`) |
| `11` | 1 byte | Flags | `0x00` |
| `12` | 4 bytes | Iterations | Big-endian `UInt32` (`600,000` default; rejects `< 600,000` or `> 10,000,000` before running KDF) |
| `16` | 32 bytes | Salt | CSPRNG random salt per encryption / password change |
| `48` | 12 bytes | Nonce | CSPRNG random GCM nonce rotated on **every save** |
| `60` | Variable | Ciphertext | UTF-8 plaintext encrypted with AES-256-GCM |
| End | 16 bytes | Auth Tag | AES-256-GCM authentication tag |

Bytes `0..<48` (magic, version, algorithms, flags, iterations, and salt) are bound as **Associated Authenticated Data (AAD)** in AES-256-GCM so any tampering with header metadata or ciphertext causes authentication failure.

---

## Zero-Plaintext-Residue Design

- **Direct Encrypted Creation (`⌥⌘N`)**: Writes ciphertext to disk from byte 0—plaintext is never saved to disk.
- **No Autosave / Versions Snapshots**: Windows set `isRestorable = false`, and MDHub avoids `DocumentGroup`/`NSDocument` autosave snapshots in `~/Library/Autosave Information` and `/.DocumentRevisions-V100`.
- **Safe Conversion & Removal**: Converting an existing `.md` note to `.mdenc` verifies that the new `.mdenc` file decrypts cleanly before removing the original via `FileManager.default.removeItem` (bypassing `~/.Trash`).
- **Memory & Key Hygiene**: Derived keys are stored in a non-CoW `UnsafeMutableRawPointer` (`SecureKeyBuffer`) and zeroized via `memset_s` on lock, close, or deallocation. Raw passwords are never saved to Keychain, `UserDefaults`, or `@SceneStorage`.
- **Editor & Preview Sanitization**: Locking or switching away clears `HighlightingTextView` text, discards active CJK/IME marked text (`discardMarkedText()`), clears `UndoManager` stacks, dismisses the Find bar, and wipes the `WKWebView` `#toc` and `#content` DOM.
- **Auto-Lock Triggers**: Idle timeout (`1` / `5` / `10` (default) / `30` minutes), optional immediate lock on file switch, system sleep, screen lock, and app termination.
- **Export Guard**: PDF and Word (`.docx`) export are disabled while editing or viewing an encrypted note (`EncryptedExportGuard`).

---

## Comparison with Legacy `RushFrisby.Encryptor` (`.encryptfile`)

| Property | Legacy `RushFrisby.Encryptor` 0.3.1 | MDHub `.mdenc` (`MDHUBENC` v1) |
| --- | --- | --- |
| Cipher | `aes-256-cbc` (unauthenticated) | `AES-256-GCM` (authenticated + header AAD) |
| KDF | `PBKDF2-SHA256`, **fixed `'salt'`**, `10,000` iterations | `PBKDF2-SHA256`, **32-byte random salt**, `600,000` iterations |
| Empty Password | Accepted (`"" == ""`) | Rejected; confirmation required on set/change |
| Tamper / Wrong Password | Silent corruption possible; no error handling | Always fails cleanly via 16-byte GCM tag |
| Plaintext Residue | Editor buffer replacement; Local History, Undo, Hot Exit remain | Dedicated encrypted file, zeroized keys, cleared Undo/IME/DOM |
| Legacy Compatibility | — | Intentionally unsupported |

---

## Security Notice & Disclaimer

- **No Password Recovery:** Passwords are never stored or transmitted. If you forget your password, encrypted `.mdenc` notes cannot be recovered.
- **Independent Audit Status:** While MDHub uses standard Apple CryptoKit / CommonCrypto primitives (`PBKDF2-HMAC-SHA256`, `AES-256-GCM`) and automated test coverage, this implementation has **not** undergone a formal independent third-party cryptographic audit.
- **No Warranty:** In accordance with Sections 15–17 of the [GNU GPL v3.0](../LICENSE), MDHub is provided **"AS IS"** without warranty of any kind. Always keep independent backups of important documents.
