import CryptoKit
import Darwin
import Foundation

final class SecureKeyBuffer: @unchecked Sendable {
    static let byteCount = 32

    private let pointer: UnsafeMutableRawPointer
    private let lock = NSLock()
    private var isZeroizedStorage = false

    init(bytes: UnsafeRawBufferPointer) {
        precondition(bytes.count == Self.byteCount, "SecureKeyBuffer requires exactly \(Self.byteCount) bytes")
        pointer = UnsafeMutableRawPointer.allocate(byteCount: Self.byteCount, alignment: 1)
        if let source = bytes.baseAddress {
            pointer.copyMemory(from: source, byteCount: Self.byteCount)
        } else {
            _ = memset_s(pointer, Self.byteCount, 0, Self.byteCount)
        }
    }

    deinit {
        _ = memset_s(pointer, Self.byteCount, 0, Self.byteCount)
        pointer.deallocate()
    }

    var isZeroized: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isZeroizedStorage
    }

    func withSymmetricKey<R>(_ body: (SymmetricKey) throws -> R) throws -> R {
        lock.lock()
        defer { lock.unlock() }
        guard !isZeroizedStorage else {
            throw EncryptedNoteError.keyZeroized
        }
        let buffer = UnsafeRawBufferPointer(start: pointer, count: Self.byteCount)
        let key = SymmetricKey(data: buffer)
        return try body(key)
    }

    func withRawBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) throws -> R {
        lock.lock()
        defer { lock.unlock() }
        guard !isZeroizedStorage else {
            throw EncryptedNoteError.keyZeroized
        }
        let buffer = UnsafeRawBufferPointer(start: pointer, count: Self.byteCount)
        return try body(buffer)
    }

    func zeroize() {
        lock.lock()
        defer { lock.unlock() }
        _ = memset_s(pointer, Self.byteCount, 0, Self.byteCount)
        isZeroizedStorage = true
    }
}

struct UnlockedNoteSession {
    let keyBuffer: SecureKeyBuffer
    var salt: Data
    var iterations: UInt32
}

@MainActor
final class UnlockedKeyStore {
    private var sessions: [URL: UnlockedNoteSession] = [:]

    func store(keyBuffer: SecureKeyBuffer, salt: Data, iterations: UInt32, for url: URL) {
        let key = normalizedKey(for: url)
        if let existing = sessions[key], existing.keyBuffer !== keyBuffer {
            existing.keyBuffer.zeroize()
        }
        sessions[key] = UnlockedNoteSession(keyBuffer: keyBuffer, salt: salt, iterations: iterations)
    }

    func session(for url: URL) -> UnlockedNoteSession? {
        let key = normalizedKey(for: url)
        guard let session = sessions[key] else {
            return nil
        }
        if session.keyBuffer.isZeroized {
            sessions.removeValue(forKey: key)
            return nil
        }
        return session
    }

    func isUnlocked(_ url: URL) -> Bool {
        session(for: url) != nil
    }

    func migrate(from oldURL: URL, to newURL: URL) {
        let oldStandard = oldURL.standardizedFileURL
        let oldKey = normalizedKey(for: oldURL)
        let newKey = normalizedKey(for: newURL)

        let sourceKey: URL?
        if oldKey != newKey, sessions[oldKey] != nil {
            sourceKey = oldKey
        } else if oldKey != newKey, sessions[oldStandard] != nil {
            sourceKey = oldStandard
        } else if oldKey == newKey, sessions[newKey] == nil {
            // On case-insensitive APFS, resolvingSymlinksInPath() returns the new case for both
            // URLs after rename(2), while sessions still holds the pre-rename case key.
            if sessions[oldStandard] != nil {
                sourceKey = oldStandard
            } else {
                sourceKey = sessions.keys.first {
                    $0.path.caseInsensitiveCompare(oldStandard.path) == .orderedSame
                        || $0.path.caseInsensitiveCompare(newKey.path) == .orderedSame
                }
            }
        } else {
            sourceKey = nil
        }

        guard let resolvedSourceKey = sourceKey,
              resolvedSourceKey != newKey,
              let session = sessions.removeValue(forKey: resolvedSourceKey) else {
            return
        }
        if let existing = sessions[newKey], existing.keyBuffer !== session.keyBuffer {
            existing.keyBuffer.zeroize()
        }
        sessions[newKey] = session
    }

    func lock(url: URL) {
        let key = normalizedKey(for: url)
        if let session = sessions.removeValue(forKey: key) {
            session.keyBuffer.zeroize()
        }
    }

    func lockAll() {
        for session in sessions.values {
            session.keyBuffer.zeroize()
        }
        sessions.removeAll()
    }

    private func normalizedKey(for url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }
}
