import XCTest
import UniformTypeIdentifiers
@testable import MDHub

final class MarkdownDocumentTests: XCTestCase {
    func testMarkdownUTTypeConformsToPlainText() {
        XCTAssertTrue(UTType.markdownText.conforms(to: .plainText))
        XCTAssertEqual(UTType.markdownText.identifier, "net.daringfireball.markdown")
    }

    func testReadableContentTypesIncludesMarkdownAndPlainText() {
        XCTAssertTrue(MarkdownDocument.readableContentTypes.contains(.markdownText))
        XCTAssertTrue(MarkdownDocument.readableContentTypes.contains(.plainText))
    }

    func testWriteAndReadRoundTripPreservesUTF8Markdown() throws {
        let sample = "# Title\n\nBody with **bold** and math $E = mc^2$ and emoji 🚀."
        let doc = MarkdownDocument(text: sample)
        let data = Data(doc.text.utf8)
        XCTAssertEqual(String(data: data, encoding: .utf8), sample)
    }

    func testDecodeRejectsInvalidUTF8Data() {
        let invalidUTF8 = Data([0xFF, 0xFE, 0x80, 0x81])
        XCTAssertThrowsError(try MarkdownDocument.decode(data: invalidUTF8)) { error in
            let cocoaError = error as? CocoaError
            XCTAssertEqual(cocoaError?.code, .fileReadCorruptFile)
        }
    }

    func testLoadTextReadsUpdatedMarkdownFileFromDisk() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MDHubTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("sample.md")
        try "# Initial\n\nFirst version.".write(to: fileURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(try MarkdownDocument.loadText(from: fileURL), "# Initial\n\nFirst version.")

        try "# Updated\n\nSecond version with **bold**.".write(to: fileURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(try MarkdownDocument.loadText(from: fileURL), "# Updated\n\nSecond version with **bold**.")
    }

    func testLoadTextThrowsForMissingFile() {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-\(UUID().uuidString).md")
        XCTAssertThrowsError(try MarkdownDocument.loadText(from: missingURL))
    }

    func testDecodeAndLoadRejectOversizedFiles() throws {
        let payload = Data(repeating: 0x41, count: 128)
        XCTAssertThrowsError(try MarkdownDocument.decode(data: payload, maxBytes: 64)) { error in
            XCTAssertEqual(error as? MarkdownDocumentError, .fileTooLarge(actualBytes: 128, maxBytes: 64))
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MDHubSizeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let largeFile = tempDir.appendingPathComponent("big.md")
        try payload.write(to: largeFile)
        XCTAssertThrowsError(try MarkdownDocument.loadData(from: largeFile, maxBytes: 64)) { error in
            XCTAssertEqual(error as? MarkdownDocumentError, .fileTooLarge(actualBytes: 128, maxBytes: 64))
        }
        XCTAssertEqual(try MarkdownDocument.loadData(from: largeFile, maxBytes: 128), payload)
    }
}
