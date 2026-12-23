import XCTest
@testable import MDHub

final class ExcelImporterTests: XCTestCase {
    // MARK: - Helpers to build realistic in-memory .xlsx archives

    private func makeXlsxData(
        sheets: [(name: String, xml: String)],
        sharedStrings: [String] = [],
        stylesXML: String? = nil,
        use1904: Bool = false
    ) throws -> Data {
        var archive = ZipArchive()

        let workbookPr = use1904 ? #"<workbookPr date1904="1"/>"# : ""
        let sheetTags = sheets.enumerated().map { idx, sheet in
            #"<sheet name="\#(xmlEscape(sheet.name))" sheetId="\#(idx + 1)" r:id="rId\#(idx + 1)"/>"#
        }.joined()

        let workbookXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        \(workbookPr)
        <sheets>\(sheetTags)</sheets>
        </workbook>
        """
        archive.setData(Data(workbookXML.utf8), for: "xl/workbook.xml")

        let relTags = sheets.enumerated().map { idx, _ in
            #"<Relationship Id="rId\#(idx + 1)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet\#(idx + 1).xml"/>"#
        }.joined()
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        \(relTags)
        </Relationships>
        """
        archive.setData(Data(relsXML.utf8), for: "xl/_rels/workbook.xml.rels")

        if !sharedStrings.isEmpty {
            let siTags = sharedStrings.map { text in
                #"<si><t xml:space="preserve">\#(xmlEscape(text))</t></si>"#
            }.joined()
            let sstXML = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="\(sharedStrings.count)" uniqueCount="\(sharedStrings.count)">
            \(siTags)
            </sst>
            """
            archive.setData(Data(sstXML.utf8), for: "xl/sharedStrings.xml")
        }

        if let stylesXML {
            archive.setData(Data(stylesXML.utf8), for: "xl/styles.xml")
        }

        for (idx, sheet) in sheets.enumerated() {
            archive.setData(Data(sheet.xml.utf8), for: "xl/worksheets/sheet\(idx + 1).xml")
        }

        return try archive.encode()
    }

    private func xmlEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - XlsxParser Tests

    func testParsesCellTypesDatesRichTextAndSparseColumns() throws {
        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <cellXfs count="2">
            <xf numFmtId="0"/>
            <xf numFmtId="14"/>
          </cellXfs>
        </styleSheet>
        """

        // 46364 in Excel 1900 date system = 2026-12-08
        let sheetXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">
              <c r="A1" t="s"><v>0</v></c>
              <c r="B1" t="inlineStr"><is><t>Status</t></is></c>
              <c r="D1" t="s"><v>1</v></c>
            </row>
            <row r="2">
              <c r="A2" t="n"><v>42.0</v></c>
              <c r="B2" t="b"><v>1</v></c>
              <c r="C2" t="str"><v>Formula Result</v></c>
              <c r="D2" s="1"><v>46364</v></c>
            </row>
          </sheetData>
        </worksheet>
        """

        let xlsxData = try makeXlsxData(
            sheets: [(name: "Summary", xml: sheetXML)],
            sharedStrings: ["ID", "Date"],
            stylesXML: stylesXML
        )

        let workbook = try XlsxParser.parse(data: xlsxData, fileName: "Types.xlsx")
        XCTAssertEqual(workbook.sheets.count, 1)

        let sheet = workbook.sheets[0]
        XCTAssertEqual(sheet.name, "Summary")
        XCTAssertEqual(sheet.rows.count, 2)
        XCTAssertEqual(sheet.rows[0], ["ID", "Status", "", "Date"])
        XCTAssertEqual(sheet.rows[1], ["42", "TRUE", "Formula Result", "2026-12-08"])
    }

    func testParsesRichTextSharedStringsIgnoringPhoneticRuns() throws {
        var archive = ZipArchive()
        let workbookXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets>
        </workbook>
        """
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Target="/xl/worksheets/sheet1.xml"/>
        </Relationships>
        """
        let sstXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <si><r><t>Hello </t></r><r><t>世界</t></r><rPh sb="0" eb="1"><t>ignored</t></rPh></si>
        </sst>
        """
        let sheetXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData><row r="1"><c r="A1" t="s"><v>0</v></c></row></sheetData>
        </worksheet>
        """
        archive.setData(Data(workbookXML.utf8), for: "xl/workbook.xml")
        archive.setData(Data(relsXML.utf8), for: "xl/_rels/workbook.xml.rels")
        archive.setData(Data(sstXML.utf8), for: "xl/sharedStrings.xml")
        archive.setData(Data(sheetXML.utf8), for: "xl/worksheets/sheet1.xml")

        let workbook = try XlsxParser.parse(data: try archive.encode(), fileName: "RichText.xlsx")
        XCTAssertEqual(workbook.sheets[0].rows[0][0], "Hello 世界")
    }

    func testInvalidArchiveThrowsError() {
        XCTAssertThrowsError(try XlsxParser.parse(data: Data("not a zip".utf8), fileName: "Bad.xlsx"))
    }

    // MARK: - Point-Form Conversion Tests (Sample RtC Structure)

    func testConvertsBannerHeaderAndMultilineBulletCellsToPointForm() throws {
        let multilineComment = """
        AIP BLOCKER

        NF-08/09 cover school WAN loss.

        Actions for CLPe

        • Identify dependencies on developer login.
        • Verify that authorised school users can sign in.
        """

        let strings = [
            "Submission 4300 (UAT Plan) RtC — Misalignment Review",
            "Prepared for Internal Review (8 Dec 2026) | Scope: 12 Items",
            "Item ID",
            "Misalignment Category",
            "DBDC Comment (4300 R0)",
            "Discussion Decision / Notes",
            "4300-22",
            "Direct Conflict — Off-Campus Control Without Central Cloud",
            multilineComment,
            "Pending Discussion"
        ]

        let sheetXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="A1" t="s"><v>0</v></c></row>
            <row r="2"><c r="A2" t="s"><v>1</v></c></row>
            <row r="4">
              <c r="A4" t="s"><v>2</v></c>
              <c r="B4" t="s"><v>3</v></c>
              <c r="C4" t="s"><v>4</v></c>
              <c r="D4" t="s"><v>5</v></c>
            </row>
            <row r="5">
              <c r="A5" t="s"><v>6</v></c>
              <c r="B5" t="s"><v>7</v></c>
              <c r="C5" t="s"><v>8</v></c>
              <c r="D5" t="s"><v>9</v></c>
            </row>
          </sheetData>
          <mergeCells count="2">
            <mergeCell ref="A1:D1"/>
            <mergeCell ref="A2:D2"/>
          </mergeCells>
        </worksheet>
        """

        let xlsxData = try makeXlsxData(
            sheets: [(name: "Review", xml: sheetXML)],
            sharedStrings: strings
        )
        let workbook = try XlsxParser.parse(data: xlsxData, fileName: "RtC_Review.xlsx")
        XCTAssertEqual(workbook.sheets[0].mergedRanges.count, 2)

        let options = ExcelConversionOptions.defaultOptions(for: workbook)
        let markdown = ExcelMarkdownConverter.convert(workbook: workbook, options: options)

        XCTAssertTrue(markdown.contains("# Submission 4300 (UAT Plan) RtC — Misalignment Review"))
        XCTAssertTrue(markdown.contains("> Prepared for Internal Review (8 Dec 2026) | Scope: 12 Items"))
        XCTAssertTrue(markdown.contains("## 4300-22 — Direct Conflict — Off-Campus Control Without Central Cloud"))
        XCTAssertTrue(markdown.contains("- **DBDC Comment (4300 R0):**"))
        XCTAssertTrue(markdown.contains("  AIP BLOCKER"))
        XCTAssertTrue(markdown.contains("  - Identify dependencies on developer login."))
        XCTAssertTrue(markdown.contains("  - Verify that authorised school users can sign in."))
        XCTAssertTrue(markdown.contains("- **Discussion Decision / Notes:** Pending Discussion"))
        // Consumed heading columns should not be duplicated as fields
        XCTAssertFalse(markdown.contains("- **Item ID:**"))
        XCTAssertFalse(markdown.contains("- **Misalignment Category:**"))
    }

    // MARK: - Table Conversion & Multi-sheet Tests

    func testConvertsToMarkdownTableEscapingPipesAndNewlines() throws {
        let sheet = XlsxSheet(
            id: 0,
            name: "Matrix",
            rows: [
                ["Feature", "Details"],
                ["Export", "Supports A | B\nLine 2"]
            ],
            mergedRanges: []
        )
        let workbook = XlsxWorkbook(fileName: "Matrix.xlsx", sheets: [sheet])
        var options = ExcelConversionOptions.defaultOptions(for: workbook)
        options.style = .table

        let markdown = ExcelMarkdownConverter.convert(workbook: workbook, options: options)
        XCTAssertTrue(markdown.contains("| Feature | Details |"))
        XCTAssertTrue(markdown.contains("| --- | --- |"))
        XCTAssertTrue(markdown.contains("| Export | Supports A \\| B<br>Line 2 |"))

        // Verify the generated Markdown table parses cleanly in MarkdownASTParser
        let blocks = try MarkdownASTParser.parse(markdown, breaks: true)
        let hasTable = blocks.contains { block in
            if case .table = block { return true }
            return false
        }
        XCTAssertTrue(hasTable)
    }

    func testMultiSheetSelectionAndCustomOptions() {
        let sheet1 = XlsxSheet(
            id: 0,
            name: "Alpha",
            rows: [
                ["Code", "Owner", "Notes"],
                ["A-1", "Alice", ""]
            ],
            mergedRanges: []
        )
        let sheet2 = XlsxSheet(
            id: 1,
            name: "Beta",
            rows: [
                ["Code", "Owner", "Notes"],
                ["B-1", "Bob", "Ready"]
            ],
            mergedRanges: []
        )
        let workbook = XlsxWorkbook(fileName: "Multi.xlsx", sheets: [sheet1, sheet2])

        var options = ExcelConversionOptions.defaultOptions(for: workbook)
        options.titleColumnMode = .rowNumber
        options.skipEmptyFields = true

        let both = ExcelMarkdownConverter.convert(workbook: workbook, options: options)
        XCTAssertTrue(both.contains("# Alpha"))
        XCTAssertTrue(both.contains("# Beta"))
        XCTAssertTrue(both.contains("## Item 1"))
        XCTAssertTrue(both.contains("- **Code:** A-1"))
        XCTAssertFalse(both.contains("- **Notes:** —"))

        options.selectedSheetIndices = [1]
        let onlyBeta = ExcelMarkdownConverter.convert(workbook: workbook, options: options)
        XCTAssertFalse(onlyBeta.contains("# Alpha"))
        XCTAssertTrue(onlyBeta.contains("# Beta"))
    }

    // MARK: - Security Regressions (M5, M6, M7)

    func testZipArchiveBlocksSpoofedLargeHeaderEntryCountAndStreamingDeflateBombs() throws {
        // 1. Spoofed 384 MiB uncompressed size in Central Directory on a tiny archive (M5 PoC)
        var baseArchive = ZipArchive()
        baseArchive.setData(Data(repeating: 0x41, count: 128), for: "payload.txt", compress: true)
        var spoofedData = try baseArchive.encode()

        // Locate Central Directory signature 0x02014B50 and patch uncompressedSize (+24) to 384 MiB
        var cdOffset: Int?
        for i in 0..<(spoofedData.count - 4) {
            if spoofedData[i] == 0x50,
               spoofedData[i + 1] == 0x4B,
               spoofedData[i + 2] == 0x01,
               spoofedData[i + 3] == 0x02 {
                cdOffset = i
                break
            }
        }
        let cdPos = try XCTUnwrap(cdOffset)
        let hugeSize: UInt32 = 384 * 1024 * 1024
        spoofedData[cdPos + 24] = UInt8(hugeSize & 0xFF)
        spoofedData[cdPos + 25] = UInt8((hugeSize >> 8) & 0xFF)
        spoofedData[cdPos + 26] = UInt8((hugeSize >> 16) & 0xFF)
        spoofedData[cdPos + 27] = UInt8((hugeSize >> 24) & 0xFF)

        XCTAssertThrowsError(try ZipArchive(data: spoofedData)) { error in
            guard case ZipArchiveError.resourceLimitExceeded = error else {
                return XCTFail("Expected ZipArchiveError.resourceLimitExceeded, got \(error)")
            }
        }

        // 2. Custom tight limits: enforce entry count, single-entry limit, and total uncompressed budget
        var multiArchive = ZipArchive()
        let block = Data(repeating: 0x5A, count: 32 * 1024)
        multiArchive.setData(block, for: "a.bin", compress: true)
        multiArchive.setData(block, for: "b.bin", compress: true)
        multiArchive.setData(block, for: "c.bin", compress: true)
        let multiData = try multiArchive.encode()

        let entryCountLimit = ZipArchive.Limits(
            maxArchiveSize: 1024 * 1024,
            maxEntries: 2,
            maxSingleEntryUncompressedSize: 128 * 1024,
            maxTotalUncompressedSize: 256 * 1024
        )
        XCTAssertThrowsError(try ZipArchive(data: multiData, limits: entryCountLimit)) { error in
            guard case ZipArchiveError.resourceLimitExceeded = error else {
                return XCTFail("Expected entry count limit error, got \(error)")
            }
        }

        let totalBudgetLimit = ZipArchive.Limits(
            maxArchiveSize: 1024 * 1024,
            maxEntries: 16,
            maxSingleEntryUncompressedSize: 64 * 1024,
            maxTotalUncompressedSize: 80 * 1024
        )
        XCTAssertThrowsError(try ZipArchive(data: multiData, limits: totalBudgetLimit)) { error in
            guard case ZipArchiveError.resourceLimitExceeded = error else {
                return XCTFail("Expected total uncompressed size limit error, got \(error)")
            }
        }

        // 3. Deflate stream that lies in Central Directory (claims 1 KiB, actually expands to 32 KiB)
        var lyingData = multiData
        var firstCD: Int?
        for i in 0..<(lyingData.count - 4) {
            if lyingData[i] == 0x50,
               lyingData[i + 1] == 0x4B,
               lyingData[i + 2] == 0x01,
               lyingData[i + 3] == 0x02 {
                firstCD = i
                break
            }
        }
        let lyingCDPos = try XCTUnwrap(firstCD)
        let claimedSmall: UInt32 = 1024
        lyingData[lyingCDPos + 24] = UInt8(claimedSmall & 0xFF)
        lyingData[lyingCDPos + 25] = UInt8((claimedSmall >> 8) & 0xFF)
        lyingData[lyingCDPos + 26] = 0
        lyingData[lyingCDPos + 27] = 0
        XCTAssertThrowsError(try ZipArchive(data: lyingData))
    }

    func testXlsxParserRejectsOverflowAndOutOfBoundsCellsAndCompactsSparseLegalGrid() throws {
        // Overflow & out-of-bounds references (M6)
        XCTAssertNil(XlsxParser.parseCellReference("AAAAAAAAAAAAAAA1"))
        XCTAssertNil(XlsxParser.parseCellReference("XFE1"))
        XCTAssertNil(XlsxParser.parseCellReference("A1048577"))
        XCTAssertNil(XlsxParser.parseCellReference("A200000000"))
        XCTAssertNil(XlsxParser.parseCellReference("XFD99999999999"))

        // Max legal Excel coordinate (XFD1048576)
        let maxLegal = XlsxParser.parseCellReference("XFD1048576")
        XCTAssertEqual(maxLegal?.row, 1_048_575)
        XCTAssertEqual(maxLegal?.col, 16_383)

        // Malicious worksheet with A200000000 must fail fast
        let outOfBoundsRowXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="200000000"><c r="A200000000" t="inlineStr"><is><t>boom</t></is></c></row>
          </sheetData>
        </worksheet>
        """
        let badRowData = try makeXlsxData(sheets: [(name: "Evil", xml: outOfBoundsRowXML)])
        XCTAssertThrowsError(try XlsxParser.parse(data: badRowData))

        // Malicious worksheet with integer-overflow column reference must not crash and must fail fast
        let overflowColXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="AAAAAAAAAAAAAAA1" t="inlineStr"><is><t>boom</t></is></c></row>
          </sheetData>
        </worksheet>
        """
        let badColData = try makeXlsxData(sheets: [(name: "Overflow", xml: overflowColXML)])
        XCTAssertThrowsError(try XlsxParser.parse(data: badColData))

        // Sparse legal boundary coordinates (A1 + XFD1048576) must compact without allocating dense 1M x 16K matrix
        let sparseLegalXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">
              <c r="A1" t="inlineStr"><is><t>HeaderA</t></is></c>
              <c r="XFD1" t="inlineStr"><is><t>HeaderFar</t></is></c>
            </row>
            <row r="1048576">
              <c r="A1048576" t="inlineStr"><is><t>ValA</t></is></c>
              <c r="XFD1048576" t="inlineStr"><is><t>ValFar</t></is></c>
            </row>
          </sheetData>
        </worksheet>
        """
        let sparseData = try makeXlsxData(sheets: [(name: "Sparse", xml: sparseLegalXML)])
        let workbook = try XlsxParser.parse(data: sparseData)
        XCTAssertEqual(workbook.sheets[0].rows.count, 2)
        XCTAssertEqual(workbook.sheets[0].rows[0], ["HeaderA", "HeaderFar"])
        XCTAssertEqual(workbook.sheets[0].rows[1], ["ValA", "ValFar"])
    }

    func testExcelMarkdownConverterEscapesRawHTMLInPointFormAndTables() {
        let xssImg = #"<img src=x onerror="alert(1)">"#
        let backslashTag = #"\<script>alert(2)</script>"#
        let sheet = XlsxSheet(
            id: 0,
            name: "Sheet <script>",
            rows: [
                ["Banner <b>bold</b>"],
                ["Title <svg>", "Notes <iframe>"],
                ["Row1 " + xssImg, "Line1 " + xssImg + "\n• Bullet " + backslashTag]
            ],
            mergedRanges: []
        )
        let workbook = XlsxWorkbook(fileName: "Evil.xlsx", sheets: [sheet])

        var pointOptions = ExcelConversionOptions.defaultOptions(for: workbook)
        pointOptions.style = .pointForm
        let pointMD = ExcelMarkdownConverter.convert(workbook: workbook, options: pointOptions)
        XCTAssertFalse(pointMD.contains("<img"))
        XCTAssertFalse(pointMD.contains("<script"))
        XCTAssertFalse(pointMD.contains("<svg"))
        XCTAssertFalse(pointMD.contains("<iframe"))
        XCTAssertTrue(pointMD.contains("&lt;img src=x"))
        XCTAssertTrue(pointMD.contains(#"\\&lt;script&gt;"#))

        var tableOptions = ExcelConversionOptions.defaultOptions(for: workbook)
        tableOptions.style = .table
        let tableMD = ExcelMarkdownConverter.convert(workbook: workbook, options: tableOptions)
        XCTAssertFalse(tableMD.contains("<img"))
        XCTAssertFalse(tableMD.contains("<script"))
        // Intentional <br> for intra-cell newlines must still be emitted
        XCTAssertTrue(tableMD.contains("<br>"))
        XCTAssertTrue(tableMD.contains("&lt;img src=x"))
    }
}
