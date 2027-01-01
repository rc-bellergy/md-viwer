import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import Security

enum EncryptedNoteError: LocalizedError, Equatable {
    case emptyPassword
    case invalidEnvelope
    case unsupportedVersion(UInt8)
    case unsupportedParameters
    case authenticationFailed
    case corruptPlaintextUTF8
    case cryptoFailure
    case keyZeroized

    var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return "Password cannot be empty."
        case .invalidEnvelope:
            return "The encrypted note file is invalid or corrupted."
        case .unsupportedVersion(let version):
            return "Unsupported encrypted note format version (\(version)). Please update MDHub."
        case .unsupportedParameters:
            return "The encrypted note uses unsupported cryptographic parameters."
        case .authenticationFailed:
            return "Incorrect password or the encrypted note has been modified."
        case .corruptPlaintextUTF8:
            return "The decrypted note content is not valid UTF-8 text."
        case .cryptoFailure:
            return "A cryptographic operation failed."
        case .keyZeroized:
            return "The encryption key has been locked and cleared from memory."
        }
    }
}

struct EncryptedNoteUnlockOutput {
    let plaintext: String
    let keyBuffer: SecureKeyBuffer
    let salt: Data
    let iterations: UInt32
}

enum EncryptedNoteCodec {
    static let defaultIterations: UInt32 = 600_000
    static let maxAllowedIterations: UInt32 = 10_000_000

    private static let magicBytes: [UInt8] = Array("MDHUBENC".utf8)
    private static let formatVersion: UInt8 = 0x01
    private static let kdfAlgorithmPBKDF2SHA256: UInt8 = 0x01
    private static let cipherAlgorithmAES256GCM: UInt8 = 0x01
    private static let flagsV1: UInt8 = 0x00

    private static let headerLength = 48
    private static let saltOffset = 16
    private static let saltLength = 32
    private static let nonceOffset = 48
    private static let nonceLength = 12
    private static let ciphertextOffset = 60
    private static let tagLength = 16
    private static let minimumPayloadLength = headerLength + nonceLength + tagLength

    private static let armorBegin = "-----BEGIN MDHUB ENCRYPTED NOTE-----"
    private static let armorEnd = "-----END MDHUB ENCRYPTED NOTE-----"
    private static let base64LineWidth = 76
    private static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]

    private struct ParsedEnvelope {
        let header: Data
        let salt: Data
        let iterations: UInt32
        let nonce: Data
        let ciphertext: Data
        let tag: Data
    }

    static func deriveKey(
        password: String,
        salt: Data,
        iterations: UInt32 = defaultIterations
    ) throws -> SecureKeyBuffer {
        guard !password.isEmpty else {
            throw EncryptedNoteError.emptyPassword
        }
        guard salt.count == saltLength, isValidIterations(iterations) else {
            throw EncryptedNoteError.unsupportedParameters
        }

        let passwordByteCount = password.utf8.count
        let passwordPointer = UnsafeMutableRawPointer.allocate(byteCount: passwordByteCount, alignment: 1)
        defer {
            _ = memset_s(passwordPointer, passwordByteCount, 0, passwordByteCount)
            passwordPointer.deallocate()
        }

        var writeIndex = 0
        for byte in password.utf8 {
            passwordPointer.storeBytes(of: byte, toByteOffset: writeIndex, as: UInt8.self)
            writeIndex += 1
        }

        let derivedPointer = UnsafeMutableRawPointer.allocate(byteCount: SecureKeyBuffer.byteCount, alignment: 1)
        defer {
            _ = memset_s(derivedPointer, SecureKeyBuffer.byteCount, 0, SecureKeyBuffer.byteCount)
            derivedPointer.deallocate()
        }

        let status = salt.withUnsafeBytes { saltRaw -> CCRNGStatus in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                passwordPointer.assumingMemoryBound(to: Int8.self),
                passwordByteCount,
                saltRaw.bindMemory(to: UInt8.self).baseAddress,
                salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                iterations,
                derivedPointer.assumingMemoryBound(to: UInt8.self),
                SecureKeyBuffer.byteCount
            )
        }

        guard status == kCCSuccess else {
            throw EncryptedNoteError.cryptoFailure
        }

        return SecureKeyBuffer(bytes: UnsafeRawBufferPointer(start: derivedPointer, count: SecureKeyBuffer.byteCount))
    }

    static func seal(
        plaintext: String,
        password: String,
        iterations: UInt32 = defaultIterations
    ) throws -> (armoredData: Data, keyBuffer: SecureKeyBuffer, salt: Data) {
        guard !password.isEmpty else {
            throw EncryptedNoteError.emptyPassword
        }
        guard isValidIterations(iterations) else {
            throw EncryptedNoteError.unsupportedParameters
        }

        let salt = try randomBytes(count: saltLength)
        let keyBuffer = try deriveKey(password: password, salt: salt, iterations: iterations)
        do {
            let armoredData = try seal(
                plaintext: plaintext,
                keyBuffer: keyBuffer,
                salt: salt,
                iterations: iterations
            )
            return (armoredData: armoredData, keyBuffer: keyBuffer, salt: salt)
        } catch {
            keyBuffer.zeroize()
            throw error
        }
    }

    static func seal(
        plaintext: String,
        keyBuffer: SecureKeyBuffer,
        salt: Data,
        iterations: UInt32 = defaultIterations
    ) throws -> Data {
        guard salt.count == saltLength, isValidIterations(iterations) else {
            throw EncryptedNoteError.unsupportedParameters
        }

        let header = buildHeader(salt: salt, iterations: iterations)
        let nonceBytes = try randomBytes(count: nonceLength)
        let nonce: AES.GCM.Nonce
        do {
            nonce = try AES.GCM.Nonce(data: nonceBytes)
        } catch {
            throw EncryptedNoteError.cryptoFailure
        }

        var plaintextData = Data(plaintext.utf8)
        defer {
            zeroize(&plaintextData)
        }

        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try keyBuffer.withSymmetricKey { symmetricKey in
                try AES.GCM.seal(plaintextData, using: symmetricKey, nonce: nonce, authenticating: header)
            }
        } catch let codecError as EncryptedNoteError {
            throw codecError
        } catch {
            throw EncryptedNoteError.cryptoFailure
        }

        var payload = Data()
        payload.reserveCapacity(headerLength + nonceLength + sealedBox.ciphertext.count + tagLength)
        payload.append(header)
        payload.append(nonceBytes)
        payload.append(sealedBox.ciphertext)
        payload.append(sealedBox.tag)
        return wrapArmor(payload: payload)
    }

    static func open(armoredData: Data, password: String) throws -> EncryptedNoteUnlockOutput {
        guard !password.isEmpty else {
            throw EncryptedNoteError.emptyPassword
        }

        let envelope = try parseEnvelope(armoredData: armoredData)
        let keyBuffer = try deriveKey(password: password, salt: envelope.salt, iterations: envelope.iterations)
        do {
            let plaintext = try decrypt(envelope: envelope, keyBuffer: keyBuffer)
            return EncryptedNoteUnlockOutput(
                plaintext: plaintext,
                keyBuffer: keyBuffer,
                salt: envelope.salt,
                iterations: envelope.iterations
            )
        } catch {
            keyBuffer.zeroize()
            throw error
        }
    }

    static func open(
        armoredData: Data,
        keyBuffer: SecureKeyBuffer
    ) throws -> (plaintext: String, salt: Data, iterations: UInt32) {
        let envelope = try parseEnvelope(armoredData: armoredData)
        let plaintext = try decrypt(envelope: envelope, keyBuffer: keyBuffer)
        return (plaintext: plaintext, salt: envelope.salt, iterations: envelope.iterations)
    }

    // MARK: - Private Helpers

    private static func isValidIterations(_ iterations: UInt32) -> Bool {
        iterations >= defaultIterations && iterations <= maxAllowedIterations
    }

    private static func randomBytes(count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { rawBuffer -> Int32 in
            guard let base = rawBuffer.baseAddress else {
                return errSecAllocate
            }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else {
            throw EncryptedNoteError.cryptoFailure
        }
        return data
    }

    private static func buildHeader(salt: Data, iterations: UInt32) -> Data {
        var header = Data()
        header.reserveCapacity(headerLength)
        header.append(contentsOf: magicBytes)
        header.append(formatVersion)
        header.append(kdfAlgorithmPBKDF2SHA256)
        header.append(cipherAlgorithmAES256GCM)
        header.append(flagsV1)
        header.append(UInt8((iterations >> 24) & 0xFF))
        header.append(UInt8((iterations >> 16) & 0xFF))
        header.append(UInt8((iterations >> 8) & 0xFF))
        header.append(UInt8(iterations & 0xFF))
        header.append(salt)
        return header
    }

    private static func wrapArmor(payload: Data) -> Data {
        let base64 = payload.base64EncodedString()
        var lines: [String] = [armorBegin]
        var index = base64.startIndex
        while index < base64.endIndex {
            let nextIndex = base64.index(index, offsetBy: base64LineWidth, limitedBy: base64.endIndex) ?? base64.endIndex
            lines.append(String(base64[index..<nextIndex]))
            index = nextIndex
        }
        lines.append(armorEnd)
        return Data(lines.joined(separator: "\n").utf8)
    }

    private static func parseEnvelope(armoredData: Data) throws -> ParsedEnvelope {
        let strippedData: Data
        if armoredData.count >= utf8BOM.count, Array(armoredData.prefix(utf8BOM.count)) == utf8BOM {
            strippedData = Data(armoredData.dropFirst(utf8BOM.count))
        } else {
            strippedData = armoredData
        }

        guard let rawText = String(data: strippedData, encoding: .utf8) else {
            throw EncryptedNoteError.invalidEnvelope
        }

        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 3,
              lines.first == armorBegin[...],
              lines.last == armorEnd[...] else {
            throw EncryptedNoteError.invalidEnvelope
        }

        let base64Body = lines[1..<(lines.count - 1)]
            .joined()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")

        guard !base64Body.isEmpty, let payload = Data(base64Encoded: base64Body) else {
            throw EncryptedNoteError.invalidEnvelope
        }

        let bytes = Array(payload)
        guard bytes.count >= minimumPayloadLength else {
            throw EncryptedNoteError.invalidEnvelope
        }
        guard Array(bytes[0..<8]) == magicBytes else {
            throw EncryptedNoteError.invalidEnvelope
        }

        let version = bytes[8]
        guard version == formatVersion else {
            throw EncryptedNoteError.unsupportedVersion(version)
        }

        let kdfAlgorithm = bytes[9]
        let cipherAlgorithm = bytes[10]
        let flags = bytes[11]
        guard kdfAlgorithm == kdfAlgorithmPBKDF2SHA256,
              cipherAlgorithm == cipherAlgorithmAES256GCM,
              flags == flagsV1 else {
            throw EncryptedNoteError.unsupportedParameters
        }

        let iterations = (UInt32(bytes[12]) << 24)
            | (UInt32(bytes[13]) << 16)
            | (UInt32(bytes[14]) << 8)
            | UInt32(bytes[15])
        guard isValidIterations(iterations) else {
            throw EncryptedNoteError.unsupportedParameters
        }

        let tagStart = bytes.count - tagLength
        return ParsedEnvelope(
            header: Data(bytes[0..<headerLength]),
            salt: Data(bytes[saltOffset..<nonceOffset]),
            iterations: iterations,
            nonce: Data(bytes[nonceOffset..<ciphertextOffset]),
            ciphertext: Data(bytes[ciphertextOffset..<tagStart]),
            tag: Data(bytes[tagStart..<bytes.count])
        )
    }

    private static func decrypt(envelope: ParsedEnvelope, keyBuffer: SecureKeyBuffer) throws -> String {
        let nonce: AES.GCM.Nonce
        let sealedBox: AES.GCM.SealedBox
        do {
            nonce = try AES.GCM.Nonce(data: envelope.nonce)
            sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: envelope.ciphertext, tag: envelope.tag)
        } catch {
            throw EncryptedNoteError.invalidEnvelope
        }

        var plaintextData: Data
        do {
            plaintextData = try keyBuffer.withSymmetricKey { symmetricKey in
                try AES.GCM.open(sealedBox, using: symmetricKey, authenticating: envelope.header)
            }
        } catch let codecError as EncryptedNoteError {
            throw codecError
        } catch {
            throw EncryptedNoteError.authenticationFailed
        }
        defer {
            zeroize(&plaintextData)
        }

        guard let plaintext = String(data: plaintextData, encoding: .utf8) else {
            throw EncryptedNoteError.corruptPlaintextUTF8
        }
        return plaintext
    }

    private static func zeroize(_ data: inout Data) {
        let count = data.count
        guard count > 0 else { return }
        data.withUnsafeMutableBytes { rawBuffer in
            if let base = rawBuffer.baseAddress {
                _ = memset_s(base, rawBuffer.count, 0, rawBuffer.count)
            }
        }
    }
}
