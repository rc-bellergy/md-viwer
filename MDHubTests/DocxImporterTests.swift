import XCTest
@testable import MDHub

final class DocxImporterTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DocxImporterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    // MARK: - In-Memory .docx Builder Helpers

    private func makeDocxData(
        bodyXML: String,
        stylesXML: String? = nil,
        numberingXML: String? = nil,
        relsXML: String? = nil,
        footnotesXML: String? = nil,
        endnotesXML: String? = nil,
        extraEntries: [String: Data] = [:]
    ) throws -> Data {
        var archive = ZipArchive()

        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document
          xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
          xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
          xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
          xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"
          xmlns:v="urn:schemas-microsoft-com:vml"
          xmlns:o="urn:schemas-microsoft-com:office:office"
          xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math">
          <w:body>
            \(bodyXML)
          </w:body>
        </w:document>
        """
        archive.setData(Data(documentXML.utf8), for: "word/document.xml")

        if let stylesXML {
            archive.setData(Data(stylesXML.utf8), for: "word/styles.xml")
        }
        if let numberingXML {
            archive.setData(Data(numberingXML.utf8), for: "word/numbering.xml")
        }
        if let relsXML {
            archive.setData(Data(relsXML.utf8), for: "word/_rels/document.xml.rels")
        }
        if let footnotesXML {
            archive.setData(Data(footnotesXML.utf8), for: "word/footnotes.xml")
        }
        if let endnotesXML {
            archive.setData(Data(endnotesXML.utf8), for: "word/endnotes.xml")
        }
        for (path, data) in extraEntries {
            archive.setData(data, for: path)
        }

        return try archive.encode()
    }

    private func samplePNGData() -> Data {
        // Valid 1x1 transparent PNG
        let base64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
        return Data(base64Encoded: base64)!
    }

    // MARK: - 1. Headings & Style Inheritance

    func testParsesHeadingsTitleSubtitleOutlineLvlAndStyleInheritance() throws {
        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="Title">
            <w:name w:val="Title"/>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading1">
            <w:name w:val="heading 1"/>
            <w:pPr><w:outlineLvl w:val="0"/></w:pPr>
            <w:rPr><w:b/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="CustomSubHeading">
            <w:name w:val="My Section"/>
            <w:basedOn w:val="Heading1"/>
            <w:pPr><w:outlineLvl w:val="2"/></w:pPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="LocalizedH2">
            <w:name w:val="標題 2"/>
          </w:style>
        </w:styles>
        """

        let bodyXML = """
        <w:p><w:pPr><w:pStyle w:val="Title"/></w:pPr><w:r><w:t>Document Title</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Chapter One</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="LocalizedH2"/></w:pPr><w:r><w:t>Localized Section</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="CustomSubHeading"/></w:pPr><w:r><w:t>Inherited Outline H3</w:t></w:r></w:p>
        """

        let data = try makeDocxData(bodyXML: bodyXML, stylesXML: stylesXML)
        let doc = try DocxParser.parse(data: data, fileName: "Headings.docx")
        let md = DocxMarkdownConverter.convert(document: doc, options: .defaultOptions(for: doc))

        XCTAssertEqual(doc.summary.headingCount, 4)
        XCTAssertTrue(md.contains("# Document Title"))
        XCTAssertTrue(md.contains("# Chapter One"))
        XCTAssertFalse(md.contains("# **Chapter One**"), "Heading should not wrap entire heading in redundant bold")
        XCTAssertTrue(md.contains("## Localized Section"))
        XCTAssertTrue(md.contains("### Inherited Outline H3"))
    }

    // MARK: - 2. Inline Formatting, Run Coalescing & Overrides

    func testInlineFormattingRunCoalescingWhitespaceTrimmingAndStyleOverride() throws {
        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="BoldPara">
            <w:name w:val="BoldPara"/>
            <w:rPr><w:b/></w:rPr>
          </w:style>
          <w:style w:type="character" w:styleId="CodeChar">
            <w:name w:val="Code Char"/>
            <w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo"/></w:rPr>
          </w:style>
        </w:styles>
        """

        let bodyXML = """
        <w:p>
          <w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">Hel</w:t></w:r>
          <w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">lo </w:t></w:r>
          <w:r><w:rPr><w:i/></w:rPr><w:t xml:space="preserve"> world </w:t></w:r>
          <w:r><w:rPr><w:b/><w:i/></w:rPr><w:t>both</w:t></w:r>
          <w:r><w:t xml:space="preserve"> and </w:t></w:r>
          <w:r><w:rPr><w:strike/></w:rPr><w:t>removed</w:t></w:r>
          <w:r><w:t xml:space="preserve"> plus </w:t></w:r>
          <w:r><w:rPr><w:rStyle w:val="CodeChar"/></w:rPr><w:t>let x = 1</w:t></w:r>
        </w:p>
        <w:p>
          <w:pPr><w:pStyle w:val="BoldPara"/></w:pPr>
          <w:r><w:t xml:space="preserve">Bold </w:t></w:r>
          <w:r><w:rPr><w:b w:val="0"/></w:rPr><w:t>plain</w:t></w:r>
        </w:p>
        """

        let data = try makeDocxData(bodyXML: bodyXML, stylesXML: stylesXML)
        let doc = try DocxParser.parse(data: data, fileName: "Inline.docx")
        let md = DocxMarkdownConverter.convert(document: doc, options: .defaultOptions(for: doc))

        XCTAssertTrue(md.contains("**Hello**"))
        XCTAssertFalse(md.contains("**Hel****lo**"))
        XCTAssertTrue(md.contains("*world*"))
        XCTAssertFalse(md.contains("* world *"))
        XCTAssertTrue(md.contains("***both***"))
        XCTAssertTrue(md.contains("~~removed~~"))
        XCTAssertTrue(md.contains("`let x = 1`"))
        XCTAssertTrue(md.contains("**Bold** plain"))

        // When inline formatting is disabled, plain text should remain intact
        var plainOptions = DocxConversionOptions.defaultOptions(for: doc)
        plainOptions.preserveInlineFormatting = false
        let plainMD = DocxMarkdownConverter.convert(document: doc, options: plainOptions)
        XCTAssertFalse(plainMD.contains("**Hello**"))
        XCTAssertTrue(plainMD.contains("Hello"))
    }

    // MARK: - 3. Hyperlinks (Native & Complex Field Codes)

    func testHyperlinksBothNativeAndComplexFieldCodes() throws {
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com/docs" TargetMode="External"/>
        </Relationships>
        """

        let bodyXML = """
        <w:p>
          <w:r><w:t xml:space="preserve">Visit </w:t></w:r>
          <w:hyperlink r:id="rId1">
            <w:r><w:t>Example Docs</w:t></w:r>
          </w:hyperlink>
          <w:r><w:t xml:space="preserve"> or </w:t></w:r>
          <w:hyperlink w:anchor="section-2">
            <w:r><w:t>Section 2</w:t></w:r>
          </w:hyperlink>
        </w:p>
        <w:p>
          <w:r><w:t xml:space="preserve">Field link: </w:t></w:r>
          <w:r><w:fldChar w:fldCharType="begin"/></w:r>
          <w:r><w:instrText xml:space="preserve"> HYPERLINK "https://apple.com/macos" </w:instrText></w:r>
          <w:r><w:fldChar w:fldCharType="separate"/></w:r>
          <w:r><w:t>macOS</w:t></w:r>
          <w:r><w:fldChar w:fldCharType="end"/></w:r>
        </w:p>
        """

        let data = try makeDocxData(bodyXML: bodyXML, relsXML: relsXML)
        let doc = try DocxParser.parse(data: data, fileName: "Links.docx")
        let md = DocxMarkdownConverter.convert(document: doc, options: .defaultOptions(for: doc))

        XCTAssertTrue(md.contains("[Example Docs](https://example.com/docs)"))
        XCTAssertTrue(md.contains("[Section 2](#section-2)"))
        XCTAssertTrue(md.contains("[macOS](https://apple.com/macos)"))
    }

    // MARK: - 4. Lists (Unordered, Ordered & Nested)

    func testListsUnorderedOrderedNestedAndStyleInheritedNumbering() throws {
        let numberingXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:abstractNum w:abstractNumId="1">
            <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/></w:lvl>
            <w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="bullet"/></w:lvl>
          </w:abstractNum>
          <w:abstractNum w:abstractNumId="2">
            <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/></w:lvl>
            <w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/></w:lvl>
          </w:abstractNum>
          <w:num w:numId="10"><w:abstractNumId w:val="1"/></w:num>
          <w:num w:numId="20"><w:abstractNumId w:val="2"/></w:num>
        </w:numbering>
        """

        let bodyXML = """
        <w:p>
          <w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="10"/></w:numPr></w:pPr>
          <w:r><w:t>Bullet One</w:t></w:r>
        </w:p>
        <w:p>
          <w:pPr><w:numPr><w:ilvl w:val="1"/><w:numId w:val="10"/></w:numPr></w:pPr>
          <w:r><w:t>Nested Bullet</w:t></w:r>
        </w:p>
        <w:p><w:r><w:t>Between lists</w:t></w:r></w:p>
        <w:p>
          <w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="20"/></w:numPr></w:pPr>
          <w:r><w:t>Step One</w:t></w:r>
        </w:p>
        <w:p>
          <w:pPr><w:numPr><w:ilvl w:val="1"/><w:numId w:val="20"/></w:numPr></w:pPr>
          <w:r><w:t>Sub Step</w:t></w:r>
        </w:p>
        <w:p>
          <w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="20"/></w:numPr></w:pPr>
          <w:r><w:t>Step Two</w:t></w:r>
        </w:p>
        """

        let data = try makeDocxData(bodyXML: bodyXML, numberingXML: numberingXML)
        let doc = try DocxParser.parse(data: data, fileName: "Lists.docx")
        let md = DocxMarkdownConverter.convert(document: doc, options: .defaultOptions(for: doc))

        XCTAssertEqual(doc.summary.listItemCount, 5)
        XCTAssertTrue(md.contains("- Bullet One\n    - Nested Bullet"))
        XCTAssertTrue(md.contains("1. Step One\n    1. Sub Step\n2. Step Two"))
    }

    // MARK: - 5. Tables (GFM, Escaping, Multi-paragraph, GridSpan, VMerge)

    func testTablesGFMEscapingMultilineGridSpanAndVMerge() throws {
        let bodyXML = """
        <w:tbl>
          <w:tr>
            <w:trPr><w:tblHeader/></w:trPr>
            <w:tc><w:p><w:r><w:t>Name</w:t></w:r></w:p></w:tc>
            <w:tc><w:tcPr><w:gridSpan w:val="2"/></w:tcPr><w:p><w:r><w:t>Details</w:t></w:r></w:p></w:tc>
          </w:tr>
          <w:tr>
            <w:tc>
              <w:tcPr><w:vMerge w:val="restart"/></w:tcPr>
              <w:p><w:r><w:t>Alpha</w:t></w:r></w:p>
            </w:tc>
            <w:tc>
              <w:p><w:r><w:t>A | B</w:t></w:r></w:p>
              <w:p><w:r><w:t>Second line</w:t></w:r></w:p>
            </w:tc>
            <w:tc><w:p><w:r><w:t>OK</w:t></w:r></w:p></w:tc>
          </w:tr>
          <w:tr>
            <w:tc>
              <w:tcPr><w:vMerge/></w:tcPr>
              <w:p/>
            </w:tc>
            <w:tc><w:p><w:r><w:t>Continued</w:t></w:r></w:p></w:tc>
            <w:tc><w:p><w:r><w:t>Done</w:t></w:r></w:p></w:tc>
          </w:tr>
        </w:tbl>
        """

        let data = try makeDocxData(bodyXML: bodyXML)
        let doc = try DocxParser.parse(data: data, fileName: "Tables.docx")
        let md = DocxMarkdownConverter.convert(document: doc, options: .defaultOptions(for: doc))

        XCTAssertEqual(doc.summary.tableCount, 1)
        XCTAssertTrue(md.contains("| Name | Details |  |"))
        XCTAssertTrue(md.contains("| --- | --- | --- |"))
        XCTAssertTrue(md.contains("| Alpha | A \\| B<br>Second line | OK |"))
        XCTAssertTrue(md.contains("|  | Continued | Done |"))

        var noTables = DocxConversionOptions.defaultOptions(for: doc)
        noTables.includeTables = false
        let withoutTable = DocxMarkdownConverter.convert(document: doc, options: noTables)
        XCTAssertFalse(withoutTable.contains("| Name |"))
    }

    // MARK: - 6. Blockquotes, Code Blocks, HR, SDT & Tracked Changes

    func testBlockquotesCodeBlocksHorizontalRuleSDTAndTrackedChanges() throws {
        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="Quote">
            <w:name w:val="Quote"/>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Code">
            <w:name w:val="Code"/>
            <w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo"/></w:rPr>
          </w:style>
        </w:styles>
        """

        let bodyXML = """
        <w:p>
          <w:pPr><w:pStyle w:val="Quote"/></w:pPr>
          <w:r><w:t>Quoted line one</w:t></w:r>
        </w:p>
        <w:p>
          <w:pPr><w:pStyle w:val="Code"/></w:pPr>
          <w:r><w:t>func greet() {</w:t></w:r>
        </w:p>
        <w:p>
          <w:pPr><w:pStyle w:val="Code"/></w:pPr>
          <w:r><w:t>    print("hi")</w:t></w:r>
        </w:p>
        <w:p>
          <w:pPr><w:pStyle w:val="Code"/></w:pPr>
          <w:r><w:t>}</w:t></w:r>
        </w:p>
        <w:p>
          <w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6"/></w:pBdr></w:pPr>
        </w:p>
        <w:sdt>
          <w:sdtContent>
            <w:p>
              <w:r><w:t xml:space="preserve">Kept </w:t></w:r>
              <w:ins w:id="1"><w:r><w:t>inserted</w:t></w:r></w:ins>
              <w:del w:id="2"><w:r><w:delText>deleted</w:delText></w:r></w:del>
            </w:p>
          </w:sdtContent>
        </w:sdt>
        """

        let data = try makeDocxData(bodyXML: bodyXML, stylesXML: stylesXML)
        let doc = try DocxParser.parse(data: data, fileName: "Blocks.docx")
        let md = DocxMarkdownConverter.convert(document: doc, options: .defaultOptions(for: doc))

        XCTAssertTrue(md.contains("> Quoted line one"))
        XCTAssertTrue(md.contains("```\nfunc greet() {\n    print(\"hi\")\n}\n```"))
        XCTAssertTrue(md.contains("\n---\n"))
        XCTAssertTrue(md.contains("Kept inserted"))
        XCTAssertFalse(md.contains("deleted"))
    }

    // MARK: - 7. Footnotes, Endnotes & Headers/Footers

    func testFootnotesEndnotesAndHeadersFooters() throws {
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdH1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>
          <Relationship Id="rIdF1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>
        </Relationships>
        """

        let headerXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:p><w:r><w:t>Confidential Header</w:t></w:r></w:p>
        </w:hdr>
        """

        let footerXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:p><w:r><w:t>Page Footer Text</w:t></w:r></w:p>
        </w:ftr>
        """

        let footnotesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>
          <w:footnote w:id="1"><w:p><w:r><w:t>First footnote body.</w:t></w:r></w:p></w:footnote>
        </w:footnotes>
        """

        let endnotesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:endnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:endnote w:id="1"><w:p><w:r><w:t>First endnote body.</w:t></w:r></w:p></w:endnote>
        </w:endnotes>
        """

        let bodyXML = """
        <w:p>
          <w:r><w:t>Statement with note</w:t></w:r>
          <w:r><w:footnoteReference w:id="1"/></w:r>
          <w:r><w:t> and endnote</w:t></w:r>
          <w:r><w:endnoteReference w:id="1"/></w:r>
        </w:p>
        <w:sectPr>
          <w:headerReference w:type="default" r:id="rIdH1"/>
          <w:footerReference w:type="default" r:id="rIdF1"/>
        </w:sectPr>
        """

        let data = try makeDocxData(
            bodyXML: bodyXML,
            relsXML: relsXML,
            footnotesXML: footnotesXML,
            endnotesXML: endnotesXML,
            extraEntries: [
                "word/header1.xml": Data(headerXML.utf8),
                "word/footer1.xml": Data(footerXML.utf8)
            ]
        )

        let doc = try DocxParser.parse(data: data, fileName: "Notes.docx")
        XCTAssertEqual(doc.summary.footnoteCount, 1)
        XCTAssertEqual(doc.summary.endnoteCount, 1)
        XCTAssertTrue(doc.summary.hasHeadersOrFooters)

        var options = DocxConversionOptions.defaultOptions(for: doc)
        let defaultMD = DocxMarkdownConverter.convert(document: doc, options: options)
        XCTAssertTrue(defaultMD.contains("[^1]"))
        XCTAssertTrue(defaultMD.contains("[^1]: First footnote body."))
        XCTAssertTrue(defaultMD.contains("[^e1]"))
        XCTAssertTrue(defaultMD.contains("[^e1]: First endnote body."))
        XCTAssertFalse(defaultMD.contains("Confidential Header"))

        options.includeHeadersAndFooters = true
        let withHeaderFooter = DocxMarkdownConverter.convert(document: doc, options: options)
        XCTAssertTrue(withHeaderFooter.contains("Confidential Header"))
        XCTAssertTrue(withHeaderFooter.contains("Page Footer Text"))
    }

    // MARK: - 8. OMML Math Conversion

    func testOMMLMathToLaTeX() throws {
        let bodyXML = """
        <w:p>
          <w:r><w:t xml:space="preserve">Inline formula: </w:t></w:r>
          <m:oMath>
            <m:sSup>
              <m:e><m:r><m:t>x</m:t></m:r></m:e>
              <m:sup><m:r><m:t>2</m:t></m:r></m:sup>
            </m:sSup>
          </m:oMath>
        </w:p>
        <w:p>
          <m:oMathPara>
            <m:oMath>
              <m:f>
                <m:num><m:r><m:t>a+b</m:t></m:r></m:num>
                <m:den><m:rad><m:e><m:r><m:t>c</m:t></m:r></m:e></m:rad></m:den>
              </m:f>
            </m:oMath>
          </m:oMathPara>
        </w:p>
        """

        let data = try makeDocxData(bodyXML: bodyXML)
        let doc = try DocxParser.parse(data: data, fileName: "Math.docx")
        XCTAssertEqual(doc.summary.mathCount, 2)

        let md = DocxMarkdownConverter.convert(document: doc, options: .defaultOptions(for: doc))
        XCTAssertTrue(md.contains("${x}^{2}$") || md.contains("$x^{2}$"))
        XCTAssertTrue(md.contains(#"\frac{a+b}{\sqrt{c}}"#))
        XCTAssertTrue(md.contains("$$"))
    }

    // MARK: - 9. Embedded Images (Extract, Base64, Skip & Disk Write)

    func testEmbeddedImagesExtractBase64SkipAndDiskWrite() throws {
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdImg1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/diagram.png"/>
        </Relationships>
        """

        let bodyXML = """
        <w:p>
          <w:r>
            <w:drawing>
              <wp:inline>
                <wp:docPr id="1" name="Diagram 1" descr="System Architecture"/>
                <a:graphic>
                  <a:graphicData>
                    <pic:pic>
                      <pic:blipFill>
                        <a:blip r:embed="rIdImg1"/>
                      </pic:blipFill>
                    </pic:pic>
                  </a:graphicData>
                </a:graphic>
              </wp:inline>
            </w:drawing>
          </w:r>
        </w:p>
        """

        let png = samplePNGData()
        let data = try makeDocxData(
            bodyXML: bodyXML,
            relsXML: relsXML,
            extraEntries: ["word/media/diagram.png": png]
        )

        let doc = try DocxParser.parse(data: data, fileName: "Design Spec.docx")
        XCTAssertEqual(doc.summary.imageCount, 1)
        XCTAssertEqual(doc.orderedMediaIDs.count, 1)

        // Extract mode
        var options = DocxConversionOptions.defaultOptions(for: doc)
        options.imageMode = .extractToAssetsFolder
        options.assetsFolderName = "Design_Spec_assets"
        let extractMD = DocxMarkdownConverter.convert(document: doc, options: options)
        XCTAssertTrue(extractMD.contains("![System Architecture](Design_Spec_assets/diagram.png)"))

        // Disk extraction check
        let assetsDir = try DocxImporter.writeMediaFiles(
            from: doc,
            into: tempDirectory,
            assetsFolderName: options.assetsFolderName
        )
        let writtenFile = assetsDir.appendingPathComponent("diagram.png")
        XCTAssertEqual(try Data(contentsOf: writtenFile), png)

        // Base64 full & abbreviated preview
        options.imageMode = .embedBase64
        let base64MD = DocxMarkdownConverter.convert(document: doc, options: options, abbreviateBase64ForPreview: false)
        XCTAssertTrue(base64MD.contains("![System Architecture](data:image/png;base64,\(png.base64EncodedString()))"))

        let previewMD = DocxMarkdownConverter.convert(document: doc, options: options, abbreviateBase64ForPreview: true)
        XCTAssertTrue(previewMD.contains("![System Architecture](data:image/png;base64,"))
        XCTAssertFalse(previewMD.contains(png.base64EncodedString()))

        // Skip mode
        options.imageMode = .skip
        let skipMD = DocxMarkdownConverter.convert(document: doc, options: options)
        XCTAssertFalse(skipMD.contains("!["))
    }

    // MARK: - 10. Error Handling

    func testInvalidArchiveAndMissingDocumentXMLThrowErrors() throws {
        XCTAssertThrowsError(try DocxParser.parse(data: Data("not a zip".utf8), fileName: "Corrupt.docx"))

        var emptyZip = ZipArchive()
        emptyZip.setData(Data("<Types/>".utf8), for: "[Content_Types].xml")
        let missingDocData = try emptyZip.encode()
        XCTAssertThrowsError(try DocxParser.parse(data: missingDocData, fileName: "Empty.docx")) { error in
            guard case DocxParserError.missingDocumentXML = error else {
                return XCTFail("Expected DocxParserError.missingDocumentXML, got \(error)")
            }
        }
    }

    // MARK: - 11. Full Round-Trip Integration (Markdown -> DocxExporter -> DocxParser -> Markdown -> MarkdownASTParser)

    func testFullRoundTripWithDocxExporterAndMarkdownASTParser() throws {
        let imageURL = tempDirectory.appendingPathComponent("sample.png")
        try samplePNGData().write(to: imageURL)

        let sourceMarkdown = """
        # Architecture Overview

        This document validates **bold**, *italic*, ~~deprecated~~, and `inline_code` with a [link](https://example.com).

        ## Component Matrix

        | Component | Role | Status |
        | --- | --- | --- |
        | Parser | Reads OOXML | Ready |
        | Converter | Emits GFM | Ready |

        - First bullet
        - Second bullet

        1. First step
        2. Second step

        > Important architectural note.

        ```swift
        let version = 1
        ```

        ![Sample](sample.png)
        """

        let docxURL = tempDirectory.appendingPathComponent("roundtrip.docx")
        try DocxExporter.exportMarkdown(
            sourceMarkdown,
            documentURL: tempDirectory.appendingPathComponent("source.md"),
            authorizedFolders: [tempDirectory],
            templateURL: nil,
            breaks: true,
            savingTo: docxURL
        )

        let imported = try DocxParser.parse(url: docxURL)
        XCTAssertGreaterThanOrEqual(imported.summary.headingCount, 2)
        XCTAssertEqual(imported.summary.tableCount, 1)
        XCTAssertEqual(imported.summary.imageCount, 1)

        let converted = DocxMarkdownConverter.convert(
            document: imported,
            options: .defaultOptions(for: imported)
        )

        XCTAssertTrue(converted.contains("# Architecture Overview"))
        XCTAssertTrue(converted.contains("## Component Matrix"))
        XCTAssertTrue(converted.contains("**bold**"))
        XCTAssertTrue(converted.contains("*italic*"))
        XCTAssertTrue(converted.contains("~~deprecated~~"))
        XCTAssertTrue(converted.contains("`inline_code`"))
        XCTAssertTrue(converted.contains("[link](https://example.com)"))
        XCTAssertTrue(converted.contains("| Component | Role | Status |"))
        XCTAssertTrue(converted.contains("- First bullet"))
        XCTAssertTrue(converted.contains("1. First step"))
        XCTAssertTrue(converted.contains("2. Second step"))
        XCTAssertTrue(converted.contains("> Important architectural note."))
        XCTAssertTrue(converted.contains("let version = 1"))
        XCTAssertTrue(converted.contains("![Sample]("))

        // Verify the round-tripped Markdown parses cleanly back into MDHub's AST
        let astBlocks = try MarkdownASTParser.parse(converted, breaks: true)
        XCTAssertTrue(astBlocks.contains { if case .heading = $0 { return true }; return false })
        XCTAssertTrue(astBlocks.contains { if case .table = $0 { return true }; return false })
        XCTAssertTrue(astBlocks.contains { if case .list = $0 { return true }; return false })
    }

    func testDocxExportResolvesAssetsWhenOnlyAssetsSubfolderIsAuthorized() throws {
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdImg1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/diagram.png"/>
        </Relationships>
        """
        let bodyXML = """
        <w:p>
          <w:r>
            <w:drawing>
              <wp:inline>
                <wp:docPr id="1" name="Diagram 1" descr="System Architecture"/>
                <a:graphic>
                  <a:graphicData>
                    <pic:pic>
                      <pic:blipFill><a:blip r:embed="rIdImg1"/></pic:blipFill>
                    </pic:pic>
                  </a:graphicData>
                </a:graphic>
              </wp:inline>
            </w:drawing>
          </w:r>
        </w:p>
        """

        let data = try makeDocxData(
            bodyXML: bodyXML,
            relsXML: relsXML,
            extraEntries: ["word/media/diagram.png": samplePNGData()]
        )
        let doc = try DocxParser.parse(data: data, fileName: "Scoped.docx")
        var options = DocxConversionOptions.defaultOptions(for: doc)
        options.imageMode = .extractToAssetsFolder
        options.assetsFolderName = "Scoped_assets"

        let assetsDir = try DocxImporter.writeMediaFiles(
            from: doc,
            into: tempDirectory,
            assetsFolderName: options.assetsFolderName
        )
        let markdown = DocxMarkdownConverter.convert(
            document: doc,
            options: options,
            assetsPathPrefix: options.assetsFolderName
        )

        let exportedDocxURL = tempDirectory.appendingPathComponent("reexported.docx")
        try DocxExporter.exportMarkdown(
            markdown,
            documentURL: nil,
            authorizedFolders: [assetsDir],
            templateURL: nil,
            breaks: true,
            savingTo: exportedDocxURL
        )

        let reimported = try DocxParser.parse(url: exportedDocxURL)
        XCTAssertEqual(reimported.summary.imageCount, 1)
    }

    func testDocxMarkdownConverterEscapesRawHTMLAndBlocksDangerousHyperlinks() throws {
        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="Heading1">
            <w:name w:val="heading 1"/>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Code">
            <w:name w:val="Code"/>
            <w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo"/></w:rPr>
          </w:style>
          <w:style w:type="character" w:styleId="CodeChar">
            <w:name w:val="Code Char"/>
            <w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo"/></w:rPr>
          </w:style>
        </w:styles>
        """

        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdJS" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="javascript:alert(1)" TargetMode="External"/>
          <Relationship Id="rIdFile" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="file:///System/Applications/Calculator.app" TargetMode="External"/>
          <Relationship Id="rIdParen" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com/path(1)&lt;x&gt;" TargetMode="External"/>
        </Relationships>
        """

        let bodyXML = """
        <w:p>
          <w:pPr><w:pStyle w:val="Heading1"/></w:pPr>
          <w:r><w:t>Heading &lt;img src=x onerror=alert(1)&gt;</w:t></w:r>
        </w:p>
        <w:p>
          <w:r><w:t xml:space="preserve">Body \\&lt;script&gt;evil()&lt;/script&gt; and </w:t></w:r>
          <w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:t>&lt;b&gt;2&lt;/b&gt;</w:t></w:r>
          <w:r><w:t xml:space="preserve"> plus </w:t></w:r>
          <w:r><w:rPr><w:rStyle w:val="CodeChar"/></w:rPr><w:t>a &lt; b</w:t></w:r>
        </w:p>
        <w:p>
          <w:hyperlink r:id="rIdJS"><w:r><w:t>ClickJS</w:t></w:r></w:hyperlink>
          <w:r><w:t xml:space="preserve"> </w:t></w:r>
          <w:hyperlink r:id="rIdFile"><w:r><w:t>OpenCalc</w:t></w:r></w:hyperlink>
          <w:r><w:t xml:space="preserve"> </w:t></w:r>
          <w:hyperlink r:id="rIdParen"><w:r><w:t>SafeParen</w:t></w:r></w:hyperlink>
        </w:p>
        <w:p>
          <w:pPr><w:pStyle w:val="Code"/></w:pPr>
          <w:r><w:t>if x &lt; y { print("&lt;ok&gt;") }</w:t></w:r>
        </w:p>
        <w:tbl>
          <w:tr>
            <w:tc><w:p><w:r><w:t>Col</w:t></w:r></w:p></w:tc>
          </w:tr>
          <w:tr>
            <w:tc>
              <w:p><w:r><w:t>&lt;iframe src="https://evil.example"&gt;</w:t></w:r></w:p>
              <w:p><w:r><w:t>Line 2</w:t></w:r></w:p>
            </w:tc>
          </w:tr>
        </w:tbl>
        """

        let data = try makeDocxData(bodyXML: bodyXML, stylesXML: stylesXML, relsXML: relsXML)
        let doc = try DocxParser.parse(data: data, fileName: "XSS.docx")
        let md = DocxMarkdownConverter.convert(document: doc, options: .defaultOptions(for: doc))

        // Raw HTML tags in user text are escaped
        XCTAssertFalse(md.contains("<img"))
        XCTAssertFalse(md.contains("<script"))
        XCTAssertFalse(md.contains("<iframe"))
        XCTAssertTrue(md.contains("&lt;img src=x onerror=alert(1)&gt;"))
        XCTAssertTrue(md.contains(#"\\&lt;script&gt;evil()&lt;/script&gt;"#))
        // Intentional <sup> and table <br> remain intact while inner text is escaped
        XCTAssertTrue(md.contains("<sup>&lt;b&gt;2&lt;/b&gt;</sup>"))
        XCTAssertTrue(md.contains("&lt;iframe src=\"https://evil.example\"&gt;<br>Line 2"))
        // Inline code and fenced code blocks keep literal < and > without &lt; corruption
        XCTAssertTrue(md.contains("`a < b`"))
        XCTAssertTrue(md.contains("if x < y { print(\"<ok>\") }"))
        // Dangerous schemes stripped to plain text; safe URLs percent-encode parens & angle brackets
        XCTAssertFalse(md.contains("javascript:"))
        XCTAssertFalse(md.contains("file://"))
        XCTAssertTrue(md.contains("ClickJS"))
        XCTAssertTrue(md.contains("OpenCalc"))
        XCTAssertTrue(md.contains("[SafeParen](https://example.com/path%281%29%3Cx%3E)"))
    }

    func testDocxParserEnforcesMediaExtensionAllowlistAndCountCap() throws {
        // 1. Disallowed extensions (.html, .svg, .command, .bin) are ignored; safe raster (.png) is kept
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdPNG" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/safe.png"/>
          <Relationship Id="rIdHTML" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/evil.html"/>
          <Relationship Id="rIdSVG" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/vector.svg"/>
          <Relationship Id="rIdCMD" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/run.command"/>
          <Relationship Id="rIdNoExt" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/payload"/>
        </Relationships>
        """

        func drawingParagraph(relID: String, idx: Int) -> String {
            """
            <w:p><w:r><w:drawing><wp:inline>
              <wp:docPr id="\(idx)" name="Img\(idx)"/>
              <a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed="\(relID)"/></pic:blipFill></pic:pic></a:graphicData></a:graphic>
            </wp:inline></w:drawing></w:r></w:p>
            """
        }

        let bodyXML = [
            drawingParagraph(relID: "rIdPNG", idx: 1),
            drawingParagraph(relID: "rIdHTML", idx: 2),
            drawingParagraph(relID: "rIdSVG", idx: 3),
            drawingParagraph(relID: "rIdCMD", idx: 4),
            drawingParagraph(relID: "rIdNoExt", idx: 5)
        ].joined(separator: "\n")

        let docxData = try makeDocxData(
            bodyXML: bodyXML,
            relsXML: relsXML,
            extraEntries: [
                "word/media/safe.png": samplePNGData(),
                "word/media/evil.html": Data("<script>alert(1)</script>".utf8),
                "word/media/vector.svg": Data("<svg onload=alert(1)></svg>".utf8),
                "word/media/run.command": Data("#!/bin/sh\necho pwn\n".utf8),
                "word/media/payload": Data("RAW".utf8)
            ]
        )

        let doc = try DocxParser.parse(data: docxData, fileName: "MediaFilter.docx")
        XCTAssertEqual(doc.orderedMediaIDs.count, 1)
        XCTAssertEqual(doc.media.values.first?.suggestedFileName, "safe.png")

        let assetsDir = try DocxImporter.writeMediaFiles(
            from: doc,
            into: tempDirectory,
            assetsFolderName: "MediaFilter_assets"
        )
        let writtenFiles = try FileManager.default.contentsOfDirectory(atPath: assetsDir.path)
        XCTAssertEqual(writtenFiles, ["safe.png"])

        // 2. Media count cap (DocxParser.maxMediaCount)
        let countOverCap = DocxParser.maxMediaCount + 5
        var capRels: [String] = []
        var capBody: [String] = []
        var capEntries: [String: Data] = [:]
        let png = samplePNGData()
        for i in 1...countOverCap {
            let relID = "rId\(i)"
            let name = "img\(i).png"
            capRels.append(#"<Relationship Id="\#(relID)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/\#(name)"/>"#)
            capBody.append(drawingParagraph(relID: relID, idx: i))
            capEntries["word/media/\(name)"] = png
        }
        let capRelsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        \(capRels.joined(separator: "\n"))
        </Relationships>
        """
        let capDocxData = try makeDocxData(
            bodyXML: capBody.joined(separator: "\n"),
            relsXML: capRelsXML,
            extraEntries: capEntries
        )
        let capDoc = try DocxParser.parse(data: capDocxData, fileName: "ManyImages.docx")
        XCTAssertEqual(capDoc.orderedMediaIDs.count, DocxParser.maxMediaCount)
    }
}
