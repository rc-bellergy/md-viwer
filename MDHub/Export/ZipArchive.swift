import Compression
import Foundation

enum ZipArchiveError: LocalizedError {
    case invalidArchive
    case unsupportedCompressionMethod(UInt16)
    case decompressionFailed(String)
    case compressionFailed(String)
    case crcMismatch(String)
    case entryNotFound(String)
    case resourceLimitExceeded(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "The file is not a valid ZIP/OOXML archive."
        case .unsupportedCompressionMethod(let method):
            return "Unsupported ZIP compression method: \(method)."
        case .decompressionFailed(let name):
            return "Failed to decompress entry \"\(name)\"."
        case .compressionFailed(let name):
            return "Failed to compress entry \"\(name)\"."
        case .crcMismatch(let name):
            return "CRC-32 checksum mismatch for entry \"\(name)\"."
        case .entryNotFound(let name):
            return "Required archive entry \"\(name)\" was not found."
        case .resourceLimitExceeded(let detail):
            return "Archive exceeds safety limits: \(detail)"
        }
    }
}

/// Pure-Swift, App-Sandbox-safe ZIP archive reader and writer tailored for OOXML (.docx / .dotx).
/// Uses Apple's Compression framework (`COMPRESSION_ZLIB` raw deflate/inflate) and IEEE 802.3 CRC-32.
struct ZipArchive {
    struct Limits: Equatable {
        var maxArchiveSize: Int
        var maxEntries: Int
        var maxSingleEntryUncompressedSize: Int
        var maxTotalUncompressedSize: Int

        static let `default` = Limits(
            maxArchiveSize: 128 * 1024 * 1024,
            maxEntries: 4_096,
            maxSingleEntryUncompressedSize: 64 * 1024 * 1024,
            maxTotalUncompressedSize: 256 * 1024 * 1024
        )
    }

    struct Entry {
        let name: String
        var data: Data
        var compress: Bool
    }

    private(set) var entries: [String: Entry]
    private(set) var orderedNames: [String]

    init(entries: [Entry] = []) {
        var map: [String: Entry] = [:]
        var names: [String] = []
        for entry in entries {
            if map[entry.name] == nil {
                names.append(entry.name)
            }
            map[entry.name] = entry
        }
        self.entries = map
        self.orderedNames = names
    }

    init(data: Data, limits: Limits = .default) throws {
        let parsed = try Self.parseArchive(data: data, limits: limits)
        self.init(entries: parsed)
    }

    init(contentsOf url: URL, limits: Limits = .default) throws {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize,
           fileSize > limits.maxArchiveSize {
            throw ZipArchiveError.resourceLimitExceeded(
                "Archive file size (\(fileSize) bytes) exceeds limit (\(limits.maxArchiveSize) bytes)."
            )
        }
        let data = try Data(contentsOf: url)
        try self.init(data: data, limits: limits)
    }

    func data(for name: String) -> Data? {
        entries[name]?.data
    }

    func contains(_ name: String) -> Bool {
        entries[name] != nil
    }

    mutating func setData(_ data: Data, for name: String, compress: Bool = true) {
        if entries[name] == nil {
            orderedNames.append(name)
        }
        entries[name] = Entry(name: name, data: data, compress: compress)
    }

    mutating func removeEntry(named name: String) {
        entries.removeValue(forKey: name)
        orderedNames.removeAll { $0 == name }
    }

    func encode() throws -> Data {
        var output = Data()
        var centralDirectory = Data()
        var entryCount: UInt16 = 0

        for name in orderedNames {
            guard let entry = entries[name] else { continue }
            let nameData = Data(name.utf8)
            let uncompressedData = entry.data
            let crc = Self.crc32(uncompressedData)

            var method: UInt16 = 0
            var payload = uncompressedData

            if entry.compress && !uncompressedData.isEmpty {
                let deflated = try Self.deflateRaw(uncompressedData, entryName: name)
                if deflated.count < uncompressedData.count {
                    method = 8
                    payload = deflated
                }
            }

            let localHeaderOffset = UInt32(output.count)
            let flags: UInt16 = 0x0800 // UTF-8 filename

            // Local file header (30 bytes + filename)
            output.appendUInt32LE(0x04034B50)
            output.appendUInt16LE(20) // version needed: 2.0
            output.appendUInt16LE(flags)
            output.appendUInt16LE(method)
            output.appendUInt16LE(0) // mod time
            output.appendUInt16LE(0x5421) // mod date
            output.appendUInt32LE(crc)
            output.appendUInt32LE(UInt32(payload.count))
            output.appendUInt32LE(UInt32(uncompressedData.count))
            output.appendUInt16LE(UInt16(nameData.count))
            output.appendUInt16LE(0) // extra field length
            output.append(nameData)
            output.append(payload)

            // Central directory file header (46 bytes + filename)
            centralDirectory.appendUInt32LE(0x02014B50)
            centralDirectory.appendUInt16LE(0x031E) // version made by: Unix, 3.0
            centralDirectory.appendUInt16LE(20) // version needed: 2.0
            centralDirectory.appendUInt16LE(flags)
            centralDirectory.appendUInt16LE(method)
            centralDirectory.appendUInt16LE(0) // mod time
            centralDirectory.appendUInt16LE(0x5421) // mod date
            centralDirectory.appendUInt32LE(crc)
            centralDirectory.appendUInt32LE(UInt32(payload.count))
            centralDirectory.appendUInt32LE(UInt32(uncompressedData.count))
            centralDirectory.appendUInt16LE(UInt16(nameData.count))
            centralDirectory.appendUInt16LE(0) // extra length
            centralDirectory.appendUInt16LE(0) // comment length
            centralDirectory.appendUInt16LE(0) // disk number start
            centralDirectory.appendUInt16LE(0) // internal attrs
            centralDirectory.appendUInt32LE(0) // external attrs
            centralDirectory.appendUInt32LE(localHeaderOffset)
            centralDirectory.append(nameData)

            entryCount &+= 1
        }

        let centralDirectoryOffset = UInt32(output.count)
        let centralDirectorySize = UInt32(centralDirectory.count)
        output.append(centralDirectory)

        // End of central directory record (22 bytes)
        output.appendUInt32LE(0x06054B50)
        output.appendUInt16LE(0) // disk number
        output.appendUInt16LE(0) // CD start disk
        output.appendUInt16LE(entryCount)
        output.appendUInt16LE(entryCount)
        output.appendUInt32LE(centralDirectorySize)
        output.appendUInt32LE(centralDirectoryOffset)
        output.appendUInt16LE(0) // comment length

        return output
    }

    func write(to url: URL) throws {
        let data = try encode()
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Parsing

    private static func parseArchive(data: Data, limits: Limits) throws -> [Entry] {
        guard data.count <= limits.maxArchiveSize else {
            throw ZipArchiveError.resourceLimitExceeded(
                "Archive size (\(data.count) bytes) exceeds limit (\(limits.maxArchiveSize) bytes)."
            )
        }
        guard data.count >= 22 else {
            throw ZipArchiveError.invalidArchive
        }

        // Locate End of Central Directory (0x06054b50) searching backwards from end (max comment = 65535)
        let minOffset = max(0, data.count - 22 - 65535)
        var eocdOffset: Int?
        var cursor = data.count - 22
        while cursor >= minOffset {
            if data.readUInt32LE(at: cursor) == 0x06054B50 {
                let commentLength = Int(data.readUInt16LE(at: cursor + 20))
                if cursor + 22 + commentLength == data.count {
                    eocdOffset = cursor
                    break
                }
            }
            cursor -= 1
        }

        guard let eocd = eocdOffset else {
            throw ZipArchiveError.invalidArchive
        }

        let totalEntries = Int(data.readUInt16LE(at: eocd + 10))
        guard totalEntries <= limits.maxEntries else {
            throw ZipArchiveError.resourceLimitExceeded(
                "Entry count (\(totalEntries)) exceeds limit (\(limits.maxEntries))."
            )
        }

        let cdSize = Int(data.readUInt32LE(at: eocd + 12))
        let cdOffset = Int(data.readUInt32LE(at: eocd + 16))

        guard cdOffset >= 0, cdSize >= 0, cdOffset <= eocd - cdSize else {
            throw ZipArchiveError.invalidArchive
        }

        var result: [Entry] = []
        result.reserveCapacity(min(totalEntries, 256))
        var totalUncompressedBytes = 0

        var pos = cdOffset
        let cdEnd = cdOffset + cdSize
        for _ in 0..<totalEntries {
            guard pos <= cdEnd - 46,
                  data.readUInt32LE(at: pos) == 0x02014B50 else {
                throw ZipArchiveError.invalidArchive
            }

            let method = data.readUInt16LE(at: pos + 10)
            let expectedCRC = data.readUInt32LE(at: pos + 16)
            let compressedSize = Int(data.readUInt32LE(at: pos + 20))
            let uncompressedSize = Int(data.readUInt32LE(at: pos + 24))
            let nameLength = Int(data.readUInt16LE(at: pos + 28))
            let extraLength = Int(data.readUInt16LE(at: pos + 30))
            let commentLength = Int(data.readUInt16LE(at: pos + 32))
            let localHeaderOffset = Int(data.readUInt32LE(at: pos + 42))

            let nameStart = pos + 46
            let nameEnd = nameStart + nameLength
            guard nameEnd + extraLength + commentLength <= cdEnd else {
                throw ZipArchiveError.invalidArchive
            }

            let nameData = data.subdata(in: nameStart..<nameEnd)
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""

            pos = nameEnd + extraLength + commentLength

            // Skip directory entries
            if name.hasSuffix("/") {
                continue
            }

            guard uncompressedSize >= 0,
                  uncompressedSize <= limits.maxSingleEntryUncompressedSize else {
                throw ZipArchiveError.resourceLimitExceeded(
                    "Entry \"\(name)\" uncompressed size (\(uncompressedSize) bytes) exceeds limit (\(limits.maxSingleEntryUncompressedSize) bytes)."
                )
            }

            let remainingTotalBudget = limits.maxTotalUncompressedSize - totalUncompressedBytes
            guard uncompressedSize <= remainingTotalBudget else {
                throw ZipArchiveError.resourceLimitExceeded(
                    "Total uncompressed archive size exceeds limit (\(limits.maxTotalUncompressedSize) bytes)."
                )
            }

            guard localHeaderOffset >= 0,
                  localHeaderOffset <= data.count - 30,
                  data.readUInt32LE(at: localHeaderOffset) == 0x04034B50 else {
                throw ZipArchiveError.invalidArchive
            }

            let localNameLen = Int(data.readUInt16LE(at: localHeaderOffset + 26))
            let localExtraLen = Int(data.readUInt16LE(at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            guard compressedSize >= 0,
                  payloadStart >= 0,
                  payloadStart <= data.count - compressedSize else {
                throw ZipArchiveError.invalidArchive
            }
            let payloadEnd = payloadStart + compressedSize

            let compressedData = data.subdata(in: payloadStart..<payloadEnd)
            let uncompressedData: Data
            switch method {
            case 0:
                guard compressedSize == uncompressedSize else {
                    throw ZipArchiveError.decompressionFailed(name)
                }
                uncompressedData = compressedData
            case 8:
                let maxEntryBudget = min(limits.maxSingleEntryUncompressedSize, remainingTotalBudget)
                uncompressedData = try inflateRaw(
                    compressedData,
                    expectedSize: uncompressedSize,
                    maxOutputSize: maxEntryBudget,
                    entryName: name
                )
            default:
                throw ZipArchiveError.unsupportedCompressionMethod(method)
            }

            if uncompressedData.count != uncompressedSize {
                throw ZipArchiveError.decompressionFailed(name)
            }

            if crc32(uncompressedData) != expectedCRC {
                throw ZipArchiveError.crcMismatch(name)
            }

            totalUncompressedBytes += uncompressedData.count
            result.append(Entry(name: name, data: uncompressedData, compress: method == 8))
        }

        return result
    }

    // MARK: - Compression (Raw Deflate / Inflate via COMPRESSION_ZLIB)

    private static func deflateRaw(_ data: Data, entryName: String) throws -> Data {
        if data.isEmpty {
            return Data()
        }

        return try data.withUnsafeBytes { rawInput -> Data in
            guard let srcPtr = rawInput.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return Data()
            }

            let dstCapacity = max(64, data.count + (data.count / 10) + 128)
            var dstBuffer = [UInt8](repeating: 0, count: dstCapacity)
            let written = compression_encode_buffer(
                &dstBuffer,
                dstCapacity,
                srcPtr,
                data.count,
                nil,
                COMPRESSION_ZLIB
            )

            guard written > 0 else {
                throw ZipArchiveError.compressionFailed(entryName)
            }

            return Data(bytes: dstBuffer, count: written)
        }
    }

    private static func inflateRaw(
        _ data: Data,
        expectedSize: Int,
        maxOutputSize: Int,
        entryName: String
    ) throws -> Data {
        guard expectedSize >= 0, expectedSize <= maxOutputSize else {
            throw ZipArchiveError.resourceLimitExceeded(
                "Entry \"\(entryName)\" exceeds maximum uncompressed size."
            )
        }
        if data.isEmpty {
            if expectedSize == 0 {
                return Data()
            }
            throw ZipArchiveError.decompressionFailed(entryName)
        }

        return try data.withUnsafeBytes { rawInput -> Data in
            guard let srcPtr = rawInput.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                throw ZipArchiveError.decompressionFailed(entryName)
            }

            let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            defer { streamPtr.deallocate() }

            var status = compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            guard status != COMPRESSION_STATUS_ERROR else {
                throw ZipArchiveError.decompressionFailed(entryName)
            }
            defer { compression_stream_destroy(streamPtr) }

            streamPtr.pointee.src_ptr = srcPtr
            streamPtr.pointee.src_size = data.count

            let chunkSize = min(64 * 1024, max(expectedSize, 1) + 1)
            var chunk = [UInt8](repeating: 0, count: chunkSize)
            var output = Data()
            let initialReserve = min(expectedSize, min(64 * 1024, max(data.count * 4, 256)))
            if initialReserve > 0 {
                output.reserveCapacity(initialReserve)
            }

            while true {
                let produced: Int = chunk.withUnsafeMutableBufferPointer { dstBuf in
                    guard let dstBase = dstBuf.baseAddress else { return -1 }
                    streamPtr.pointee.dst_ptr = dstBase
                    streamPtr.pointee.dst_size = chunkSize
                    status = compression_stream_process(
                        streamPtr,
                        Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                    )
                    return chunkSize - streamPtr.pointee.dst_size
                }

                if produced < 0 || status == COMPRESSION_STATUS_ERROR {
                    throw ZipArchiveError.decompressionFailed(entryName)
                }

                if produced > 0 {
                    if output.count + produced > maxOutputSize {
                        throw ZipArchiveError.resourceLimitExceeded(
                            "Entry \"\(entryName)\" decompressed past safety limit."
                        )
                    }
                    if output.count + produced > expectedSize {
                        throw ZipArchiveError.decompressionFailed(entryName)
                    }
                    output.append(chunk, count: produced)
                }

                if status == COMPRESSION_STATUS_END {
                    break
                }

                if produced == 0 && streamPtr.pointee.src_size == 0 {
                    throw ZipArchiveError.decompressionFailed(entryName)
                }
            }

            guard output.count == expectedSize else {
                throw ZipArchiveError.decompressionFailed(entryName)
            }

            return output
        }
    }

    // MARK: - IEEE 802.3 CRC-32

    private static let crcTable: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var c = UInt32(index)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB88320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }

    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
