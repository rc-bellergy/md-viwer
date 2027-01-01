import XCTest
import UniformTypeIdentifiers
@testable import MDHub

final class EncryptedNoteCodecTests: XCTestCase {
    private let armorBegin = "-----BEGIN MDHUB ENCRYPTED NOTE-----"
    private let armorEnd = "-----END MDHUB ENCRYPTED NOTE-----"

    func testEncryptedUTTypeConformsToDataAndNotPlainText() {
        let encryptedType = UTType.encryptedMarkdownNote
        XCTAssertEqual(encryptedType.identifier, "io.github.rc-bellergy.mdhub.encrypted-markdown")
        XCTAssertTrue(encryptedType.conforms(to: .data))
        XCTAssertFalse(encryptedType.conforms(to: .plainText))

        for ext in ["md", "markdown", "mdown", "mkd", "txt"] {
            let url = URL(fileURLWithPath: "/tmp/note.\(ext)")
            XCTAssertEqual(UTType.workspaceFileKind(for: url), .markdownOrText, "Expected .markdownOrText for .\(ext)")
        }
        XCTAssertEqual(UTType.workspaceFileKind(for: URL(fileURLWithPath: "/tmp/secret.mdenc")), .encryptedNote)
        XCTAssertEqual(UTType.workspaceFileKind(for: URL(fileURLWithPath: "/tmp/report.DOCX")), .importableDocx)
        XCTAssertEqual(UTType.workspaceFileKind(for: URL(fileURLWithPath: "/tmp/sheet.xlsx")), .importableXlsx)
        XCTAssertEqual(UTType.workspaceFileKind(for: URL(fileURLWithPath: "/tmp/doc.pdf")), .other)
        XCTAssertEqual(UTType.workspaceFileKind(for: URL(fileURLWithPath: "/tmp/image.png")), .other)
    }

    func testSealAndOpenRoundTripWithUnicodeAndEmptyPlaintext() throws {
        let password = "correct horse battery staple 🔐"
        let unicodePlaintext = "# 機密筆記 🔒\n\nSecret: $E=mc^2$"

        let sealed = try EncryptedNoteCodec.seal(plaintext: unicodePlaintext, password: password)
        defer { sealed.keyBuffer.zeroize() }

        let armoredString = try XCTUnwrap(String(data: sealed.armoredData, encoding: .utf8))
        XCTAssertTrue(armoredString.hasPrefix(armorBegin))
        XCTAssertTrue(armoredString.hasSuffix(armorEnd))
        XCTAssertEqual(sealed.salt.count, 32)

        let opened = try EncryptedNoteCodec.open(armoredData: sealed.armoredData, password: password)
        defer { opened.keyBuffer.zeroize() }
        XCTAssertEqual(opened.plaintext, unicodePlaintext)
        XCTAssertEqual(opened.salt, sealed.salt)
        XCTAssertEqual(opened.iterations, EncryptedNoteCodec.defaultIterations)

        let emptySealed = try EncryptedNoteCodec.seal(plaintext: "", password: password)
        defer { emptySealed.keyBuffer.zeroize() }
        let emptyOpened = try EncryptedNoteCodec.open(armoredData: emptySealed.armoredData, password: password)
        defer { emptyOpened.keyBuffer.zeroize() }
        XCTAssertEqual(emptyOpened.plaintext, "")
    }

    func testRejectsEmptyPasswordButAllowsWhitespacePassphrase() throws {
        XCTAssertThrowsError(try EncryptedNoteCodec.seal(plaintext: "secret", password: "")) { error in
            XCTAssertEqual(error as? EncryptedNoteError, .emptyPassword)
        }

        let whitespaceSealed = try EncryptedNoteCodec.seal(plaintext: "whitespace ok", password: "   ")
        defer { whitespaceSealed.keyBuffer.zeroize() }

        XCTAssertThrowsError(try EncryptedNoteCodec.open(armoredData: whitespaceSealed.armoredData, password: "")) { error in
            XCTAssertEqual(error as? EncryptedNoteError, .emptyPassword)
        }

        let opened = try EncryptedNoteCodec.open(armoredData: whitespaceSealed.armoredData, password: "   ")
        defer { opened.keyBuffer.zeroize() }
        XCTAssertEqual(opened.plaintext, "whitespace ok")
    }

    func testWrongPasswordAndAnySingleBitTamperDeterministicallyFail() throws {
        let password = "strong-password-123"
        let plaintext = "Top secret payload for tamper testing."
        let sealed = try EncryptedNoteCodec.seal(plaintext: plaintext, password: password)
        defer { sealed.keyBuffer.zeroize() }

        XCTAssertThrowsError(try EncryptedNoteCodec.open(armoredData: sealed.armoredData, password: "wrong-password-123")) { error in
            XCTAssertEqual(error as? EncryptedNoteError, .authenticationFailed)
        }

        let originalPayload = try extractPayload(from: sealed.armoredData)
        XCTAssertGreaterThan(originalPayload.count, 76)

        // Flip 1 bit in ciphertext
        var ciphertextTampered = originalPayload
        ciphertextTampered[60] ^= 0x01
        let ciphertextArmored = wrapArmor(ciphertextTampered)
        XCTAssertThrowsError(try EncryptedNoteCodec.open(armoredData: ciphertextArmored, password: password)) { error in
            XCTAssertEqual(error as? EncryptedNoteError, .authenticationFailed)
        }

        // Flip 1 bit in 16-byte GCM tag
        var tagTampered = originalPayload
        tagTampered[tagTampered.count - 1] ^= 0x01
        let tagArmored = wrapArmor(tagTampered)
        XCTAssertThrowsError(try EncryptedNoteCodec.open(armoredData: tagArmored, password: password)) { error in
            XCTAssertEqual(error as? EncryptedNoteError, .authenticationFailed)
        }

        // Flip 1 bit in 48-byte AAD header salt
        var saltTampered = originalPayload
        saltTampered[16] ^= 0x01
        let saltArmored = wrapArmor(saltTampered)
        XCTAssertThrowsError(try EncryptedNoteCodec.open(armoredData: saltArmored, password: password)) { error in
            XCTAssertEqual(error as? EncryptedNoteError, .authenticationFailed)
        }

        // Flip 1 bit in 48-byte AAD header flags
        var flagsTampered = originalPayload
        flagsTampered[11] ^= 0x01
        let flagsArmored = wrapArmor(flagsTampered)
        XCTAssertThrowsError(try EncryptedNoteCodec.open(armoredData: flagsArmored, password: password)) { error in
            let codecError = error as? EncryptedNoteError
            XCTAssertTrue(codecError == .authenticationFailed || codecError == .unsupportedParameters)
        }
    }

    func testOutOfBoundsIterationsRejectedBeforePBKDF2() throws {
        let password = "password"
        let sealed = try EncryptedNoteCodec.seal(plaintext: "check bounds", password: password)
        defer { sealed.keyBuffer.zeroize() }
        let basePayload = try extractPayload(from: sealed.armoredData)

        for badIterations: UInt32 in [10_000, 50_000_000] {
            var payload = basePayload
            writeBigEndianUInt32(badIterations, into: &payload, offset: 12)
            let armored = wrapArmor(payload)

            let start = Date()
            XCTAssertThrowsError(try EncryptedNoteCodec.open(armoredData: armored, password: password)) { error in
                XCTAssertEqual(error as? EncryptedNoteError, .unsupportedParameters)
            }
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertLessThan(elapsed, 0.05, "Iteration bounds check took \(elapsed)s for \(badIterations)")
        }

        var versionPayload = basePayload
        versionPayload[8] = 2
        let versionArmored = wrapArmor(versionPayload)
        XCTAssertThrowsError(try EncryptedNoteCodec.open(armoredData: versionArmored, password: password)) { error in
            XCTAssertEqual(error as? EncryptedNoteError, .unsupportedVersion(2))
        }
    }

    func testToleratesLeadingUTF8BOMAndCRLFLineEndings() throws {
        let password = "bom-crlf-password"
        let plaintext = "# BOM + CRLF\nLine 2\nLine 3"
        let sealed = try EncryptedNoteCodec.seal(plaintext: plaintext, password: password)
        defer { sealed.keyBuffer.zeroize() }

        let armoredUTF8 = try XCTUnwrap(String(data: sealed.armoredData, encoding: .utf8))
        let crlfString = armoredUTF8.replacingOccurrences(of: "\n", with: "\r\n")
        var withBOM = Data([0xEF, 0xBB, 0xBF])
        withBOM.append(Data(crlfString.utf8))

        let opened = try EncryptedNoteCodec.open(armoredData: withBOM, password: password)
        defer { opened.keyBuffer.zeroize() }
        XCTAssertEqual(opened.plaintext, plaintext)
    }

    @MainActor
    func testResealingWithSessionKeyRotatesNonceAndSecureKeyBufferZeroizesMemory() throws {
        let password = "session-key-password"
        let sealed1 = try EncryptedNoteCodec.seal(plaintext: "version 1", password: password)
        let sealed2Data = try EncryptedNoteCodec.seal(
            plaintext: "version 1",
            keyBuffer: sealed1.keyBuffer,
            salt: sealed1.salt,
            iterations: EncryptedNoteCodec.defaultIterations
        )

        XCTAssertNotEqual(sealed1.armoredData, sealed2Data)

        let reopened1 = try EncryptedNoteCodec.open(armoredData: sealed1.armoredData, keyBuffer: sealed1.keyBuffer)
        let reopened2 = try EncryptedNoteCodec.open(armoredData: sealed2Data, keyBuffer: sealed1.keyBuffer)
        XCTAssertEqual(reopened1.plaintext, "version 1")
        XCTAssertEqual(reopened2.plaintext, "version 1")

        // Capture backing pointer while keyBuffer remains alive to verify memset_s zeroization.
        var capturedPtr: UnsafeRawPointer?
        try sealed1.keyBuffer.withRawBytes { raw in
            XCTAssertEqual(raw.count, 32)
            capturedPtr = raw.baseAddress
        }
        let nonNilPtr = try XCTUnwrap(capturedPtr)

        let store = UnlockedKeyStore()
        let oldURL = URL(fileURLWithPath: "/tmp/mdhub-test-old-\(UUID().uuidString).mdenc")
        let newURL = URL(fileURLWithPath: "/tmp/mdhub-test-new-\(UUID().uuidString).mdenc")
        store.store(keyBuffer: sealed1.keyBuffer, salt: sealed1.salt, iterations: EncryptedNoteCodec.defaultIterations, for: oldURL)
        XCTAssertTrue(store.isUnlocked(oldURL))

        store.migrate(from: oldURL, to: newURL)
        XCTAssertFalse(store.isUnlocked(oldURL))
        XCTAssertTrue(store.isUnlocked(newURL))

        // Overwriting newURL via migrate must zeroize the displaced buffer.
        let otherSalt = Data(repeating: 0xAA, count: 32)
        let otherKeyBytes = [UInt8](repeating: 0x5A, count: 32)
        let otherKey = otherKeyBytes.withUnsafeBytes { SecureKeyBuffer(bytes: $0) }
        store.store(keyBuffer: otherKey, salt: otherSalt, iterations: EncryptedNoteCodec.defaultIterations, for: oldURL)
        store.migrate(from: oldURL, to: newURL)
        XCTAssertTrue(sealed1.keyBuffer.isZeroized)
        withExtendedLifetime(sealed1.keyBuffer) {
            let zeroCheck = UnsafeRawBufferPointer(start: nonNilPtr, count: 32)
            XCTAssertTrue(zeroCheck.allSatisfy { $0 == 0 })
        }

        XCTAssertThrowsError(
            try EncryptedNoteCodec.seal(
                plaintext: "should fail",
                keyBuffer: sealed1.keyBuffer,
                salt: sealed1.salt,
                iterations: EncryptedNoteCodec.defaultIterations
            )
        ) { error in
            XCTAssertEqual(error as? EncryptedNoteError, .keyZeroized)
        }

        store.lockAll()
        XCTAssertFalse(store.isUnlocked(newURL))
        XCTAssertTrue(otherKey.isZeroized)
    }

    // MARK: - Helpers

    private func extractPayload(from armoredData: Data) throws -> [UInt8] {
        let string = try XCTUnwrap(String(data: armoredData, encoding: .utf8))
        let lines = string.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, armorBegin)
        XCTAssertEqual(lines.last, armorEnd)
        let base64 = lines.dropFirst().dropLast().joined()
        let data = try XCTUnwrap(Data(base64Encoded: base64))
        return Array(data)
    }

    private func wrapArmor(_ payload: [UInt8]) -> Data {
        let base64 = Data(payload).base64EncodedString()
        var lines: [String] = []
        var index = base64.startIndex
        while index < base64.endIndex {
            let next = base64.index(index, offsetBy: 76, limitedBy: base64.endIndex) ?? base64.endIndex
            lines.append(String(base64[index..<next]))
            index = next
        }
        let text = ([armorBegin] + lines + [armorEnd]).joined(separator: "\n")
        return Data(text.utf8)
    }

    private func writeBigEndianUInt32(_ value: UInt32, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8((value >> 24) & 0xFF)
        bytes[offset + 1] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 3] = UInt8(value & 0xFF)
    }
}
