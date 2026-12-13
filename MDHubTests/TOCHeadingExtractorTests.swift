import XCTest
@testable import MDHub

final class TOCHeadingExtractorTests: XCTestCase {
    func testExtractsATXHeadingsWithLineNumbers() {
        let markdown = """
        # Title
        Intro text
           ## Indented Two Spaces
            ### Four Spaces Is Code
        ###### Deep Heading ##
        """

        let headings = TOCHeadingExtractor.extractHeadings(from: markdown)

        XCTAssertEqual(headings.count, 3)
        XCTAssertEqual(headings[0].level, 1)
        XCTAssertEqual(headings[0].title, "Title")
        XCTAssertEqual(headings[0].line, 1)

        XCTAssertEqual(headings[1].level, 2)
        XCTAssertEqual(headings[1].title, "Indented Two Spaces")
        XCTAssertEqual(headings[1].line, 3)

        XCTAssertEqual(headings[2].level, 6)
        XCTAssertEqual(headings[2].title, "Deep Heading")
        XCTAssertEqual(headings[2].line, 5)
    }

    func testIgnoresHeadingsInsideFencedCodeBlocks() {
        let markdown = """
        # Real Heading

        ```markdown
        # Fake Backtick Heading
        ## Another Fake
        ```

        ~~~
        # Fake Tilde Heading
        ~~~

        ## Second Real Heading
        """

        let headings = TOCHeadingExtractor.extractHeadings(from: markdown)

        XCTAssertEqual(headings.map(\.title), ["Real Heading", "Second Real Heading"])
        XCTAssertEqual(headings.map(\.line), [1, 12])
    }

    func testStripsInlineMarkdownFormattingFromHeadingTitle() {
        let markdown = """
        ## **Bold** and *Italic* `code` [Link](https://example.com)
        """

        let headings = TOCHeadingExtractor.extractHeadings(from: markdown)

        XCTAssertEqual(headings.count, 1)
        XCTAssertEqual(headings[0].title, "Bold and Italic code Link")
    }

    func testHandlesCRLFAndEmptyDocument() {
        XCTAssertTrue(TOCHeadingExtractor.extractHeadings(from: "").isEmpty)

        let crlf = "# First\r\nBody\r\n## Second\r\n"
        let headings = TOCHeadingExtractor.extractHeadings(from: crlf)

        XCTAssertEqual(headings.count, 2)
        XCTAssertEqual(headings[0].line, 1)
        XCTAssertEqual(headings[1].line, 3)
    }

    func testActiveHeadingIDSelectsLastHeadingAtOrBeforeVisibleLine() {
        let markdown = """
        Intro
        # One
        Text
        ## Two
        More text
        ### Three
        """
        let headings = TOCHeadingExtractor.extractHeadings(from: markdown)

        XCTAssertNil(TOCHeadingExtractor.activeHeadingID(in: headings, visibleLine: 1))
        XCTAssertEqual(TOCHeadingExtractor.activeHeadingID(in: headings, visibleLine: 2), headings[0].id)
        XCTAssertEqual(TOCHeadingExtractor.activeHeadingID(in: headings, visibleLine: 3), headings[0].id)
        XCTAssertEqual(TOCHeadingExtractor.activeHeadingID(in: headings, visibleLine: 4), headings[1].id)
        XCTAssertEqual(TOCHeadingExtractor.activeHeadingID(in: headings, visibleLine: 6), headings[2].id)
        XCTAssertEqual(TOCHeadingExtractor.activeHeadingID(in: headings, visibleLine: 100), headings[2].id)
    }
}
