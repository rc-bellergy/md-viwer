import XCTest
import UniformTypeIdentifiers
@testable import OneMarkdownClone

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
}
