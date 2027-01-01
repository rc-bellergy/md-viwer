import AppKit
import XCTest
@testable import MDHub

final class DocxExporterTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DocxExporterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    // MARK: - ZipArchive

    func testZipArchiveRoundTripStoredAndDeflatedEntries() throws {
        var archive = ZipArchive()
        let xmlData = Data("<root><item>Hello 世界</item></root>".utf8)
        let smallData = Data("abc".utf8)
        let repeatedData = Data(String(repeating: "MDHub-", count: 100).utf8)

        archive.setData(xmlData, for: "word/document.xml", compress: true)
        archive.setData(smallData, for: "word/small.txt", compress: false)
        archive.setData(repeatedData, for: "word/repeated.txt", compress: true)

        let zipURL = tempDirectory.appendingPathComponent("test.docx")
        try archive.write(to: zipURL)

        let decoded = try ZipArchive(contentsOf: zipURL)
        XCTAssertEqual(decoded.data(for: "word/document.xml"), xmlData)
        XCTAssertEqual(decoded.data(for: "word/small.txt"), smallData)
        XCTAssertEqual(decoded.data(for: "word/repeated.txt"), repeatedData)
    }

    // MARK: - MarkdownASTParser

    func testMarkdownASTParserParsesHeadingsListsCodeAndTenderTable() throws {
        let md = """
        # Tender Compliance Index

        The following index is structured by **Tender Item** / *Particular Specification* reference:

        | Tender Reference | Corresponding FSD Section | Compliance Status |
        | :--- | :---: | ---: |
        | PS 10.3.1a | Section 1.1 / 1.2 / 2 / 7.3 | Compliant |
        | PS 10.3.1b | Section 1.2 / 4.1 / 4.2 | Compliant |

        - [x] Verified `marked.min.js`
        - [ ] Exported to [Word](https://example.com)

        ```swift
        let status = "Compliant"
        ```
        """

        let blocks = try MarkdownASTParser.parse(md, breaks: true)
        XCTAssertEqual(blocks.count, 5)

        guard case .heading(let depth, _) = blocks[0] else {
            return XCTFail("Expected heading at index 0")
        }
        XCTAssertEqual(depth, 1)

        guard case .table(let headers, let alignments, let rows) = blocks[2] else {
            return XCTFail("Expected table at index 2")
        }
        XCTAssertEqual(headers.count, 3)
        XCTAssertEqual(alignments, [.left, .center, .right])
        XCTAssertEqual(rows.count, 2)

        guard case .list(let ordered, _, let items) = blocks[3] else {
            return XCTFail("Expected list at index 3")
        }
        XCTAssertFalse(ordered)
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items[0].task)
        XCTAssertTrue(items[0].checked)
        XCTAssertTrue(items[1].task)
        XCTAssertFalse(items[1].checked)
    }

    // MARK: - Built-in Default Export

    func testExportMarkdownWithoutTemplateProducesValidDocx() throws {
        let md = """
        # Project Overview

        Paragraph with **bold**, *italic*, ~~strike~~, and `inline code`.

        | Col A | Col B |
        | --- | --- |
        | 1 | 2 |

        1. First item
        2. Second item
        """

        let outURL = tempDirectory.appendingPathComponent("default-export.docx")
        try DocxExporter.exportMarkdown(
            md,
            documentURL: nil,
            authorizedFolders: [],
            templateURL: nil,
            breaks: true,
            savingTo: outURL
        )

        let archive = try ZipArchive(contentsOf: outURL)
        XCTAssertNotNil(archive.data(for: "[Content_Types].xml"))
        XCTAssertNotNil(archive.data(for: "_rels/.rels"))
        XCTAssertNotNil(archive.data(for: "word/document.xml"))
        XCTAssertNotNil(archive.data(for: "word/styles.xml"))
        XCTAssertNotNil(archive.data(for: "word/numbering.xml"))

        let docData = try XCTUnwrap(archive.data(for: "word/document.xml"))
        let docXML = try XMLDocument(data: docData, options: [.nodePreserveAll])
        let docString = docXML.xmlString
        XCTAssertTrue(docString.contains("Project Overview"))
        XCTAssertTrue(docString.contains("w:tblHeader"))
    }

    // MARK: - Master Template Preservation (Header, Footer, Styles, Table Format)

    func testExportWithMasterTemplatePreservesHeadersFootersStylesAndTableFormat() throws {
        let templateURL = tempDirectory.appendingPathComponent("master-template.dotx")
        try makeSyntheticMasterTemplate(hasPlaceholder: false).write(to: templateURL)

        let md = """
        # Compliance Matrix

        The following index is structured by Tender Item / Particular Specification reference:

        | Tender Reference | Corresponding FSD Section | Compliance Status |
        | --- | --- | --- |
        | PS 10.3.1a | Section 1.1 / 1.2 / 2 / 7.3 | Compliant |
        | PS 10.3.1b | Section 1.2 / 4.1 / 4.2 | Compliant |
        """

        let outURL = tempDirectory.appendingPathComponent("exported-with-template.docx")
        try DocxExporter.exportMarkdown(
            md,
            documentURL: nil,
            authorizedFolders: [],
            templateURL: templateURL,
            breaks: true,
            savingTo: outURL
        )

        let exported = try ZipArchive(contentsOf: outURL)

        // 1. Header, Footer, Styles, Theme preserved verbatim
        let headerXML = try String(data: XCTUnwrap(exported.data(for: "word/header1.xml")), encoding: .utf8)
        let footerXML = try String(data: XCTUnwrap(exported.data(for: "word/footer1.xml")), encoding: .utf8)
        let stylesXML = try String(data: XCTUnwrap(exported.data(for: "word/styles.xml")), encoding: .utf8)
        let themeXML = try String(data: XCTUnwrap(exported.data(for: "word/theme/theme1.xml")), encoding: .utf8)
        XCTAssertTrue(headerXML?.contains("CONFIDENTIAL MASTER HEADER") == true)
        XCTAssertTrue(footerXML?.contains("Page Footer Template") == true)
        XCTAssertTrue(stylesXML?.contains("CustomHeading1") == true)
        XCTAssertTrue(themeXML?.contains("CorporateTheme") == true)

        // 2. .dotx main content type normalized to .docx
        let contentTypes = try String(data: XCTUnwrap(exported.data(for: "[Content_Types].xml")), encoding: .utf8) ?? ""
        XCTAssertTrue(contentTypes.contains("wordprocessingml.document.main+xml"))
        XCTAssertFalse(contentTypes.contains("wordprocessingml.template.main+xml"))

        // 3. word/document.xml uses template styles, preserves sectPr header/footer refs, removes sample body, and inherits table format
        let docData = try XCTUnwrap(exported.data(for: "word/document.xml"))
        let docXML = try XMLDocument(data: docData, options: [.nodePreserveAll])
        let docString = docXML.xmlString

        XCTAssertFalse(docString.contains("SAMPLE TEMPLATE BODY TO REPLACE"))
        XCTAssertTrue(docString.contains("w:pStyle w:val=\"CustomHeading1\""))
        XCTAssertTrue(docString.contains("w:headerReference"))
        XCTAssertTrue(docString.contains("w:footerReference"))
        XCTAssertTrue(docString.contains("w:tblStyle w:val=\"CorporateTable\""))
        XCTAssertTrue(docString.contains("w:tblHeader"))
        XCTAssertTrue(docString.contains("w:fill=\"0F766E\""))
        XCTAssertTrue(docString.contains("w:color w:val=\"FFFFFF\""))
        XCTAssertTrue(docString.contains("PS 10.3.1a"))
    }

    func testExportWithContentPlaceholderPreservesCoverPage() throws {
        let templateURL = tempDirectory.appendingPathComponent("placeholder-template.docx")
        try makeSyntheticMasterTemplate(hasPlaceholder: true).write(to: templateURL)

        let outURL = tempDirectory.appendingPathComponent("exported-placeholder.docx")
        try DocxExporter.exportMarkdown(
            "# Inserted Section\n\nBody paragraph.",
            documentURL: nil,
            authorizedFolders: [],
            templateURL: templateURL,
            breaks: true,
            savingTo: outURL
        )

        let exported = try ZipArchive(contentsOf: outURL)
        let docData = try XCTUnwrap(exported.data(for: "word/document.xml"))
        let docString = String(data: docData, encoding: .utf8) ?? ""

        XCTAssertTrue(docString.contains("COVER PAGE TITLE"))
        XCTAssertFalse(docString.contains("{{CONTENT}}"))
        XCTAssertTrue(docString.contains("Inserted Section"))
    }

    // MARK: - Table Layout, Column Widths, Cell Image Scaling & Font Weight Fidelity

    func testConsecutiveTablesInsertSpacerParagraphToPreventWordMerging() throws {
        let md = """
        | Field | Detail |
        | --- | --- |
        | Actor | Super User |

        | Step | Main Flow & Expected Results | Screenprint |
        | --- | --- | --- |
        | 1 | Open Alert Audit Trail from side menu. | Screenshot |
        """

        let outURL = tempDirectory.appendingPathComponent("consecutive-tables.docx")
        try DocxExporter.exportMarkdown(
            md,
            documentURL: nil,
            authorizedFolders: [],
            templateURL: nil,
            breaks: true,
            savingTo: outURL
        )

        let archive = try ZipArchive(contentsOf: outURL)
        let docData = try XCTUnwrap(archive.data(for: "word/document.xml"))
        let docXML = try XMLDocument(data: docData, options: [.nodePreserveAll])
        let body = try XCTUnwrap(DocxTemplateInspector.directChild(named: "body", in: XCTUnwrap(docXML.rootElement())))
        let childTags = (body.children ?? []).compactMap { ($0 as? XMLElement).map { $0.localName ?? $0.name ?? "" } }

        // Ensure no two <w:tbl> elements are immediately adjacent
        for i in 0..<(max(0, childTags.count - 1)) {
            XCTAssertFalse(
                childTags[i] == "tbl" && childTags[i + 1] == "tbl",
                "Adjacent <w:tbl> elements must be separated by a <w:p> so Word does not merge them"
            )
        }
        XCTAssertEqual(childTags.filter { $0 == "tbl" }.count, 2)
    }

    func testSmartColumnWidthsAndCellImageScalingStayInsideCellBounds() throws {
        // Create a wide 1200x400 test PNG image
        let imageURL = tempDirectory.appendingPathComponent("wide-screenshot.png")
        try makeTestPNG(width: 1200, height: 400).write(to: imageURL)

        let md = """
        | Step | Main Flow & Expected Results | Screenprint |
        | --- | --- | --- |
        | 1 | **Main Flow**<br>Exercise the filter console: type in **Search**, choose a **Severity**, a **Status**, a **Root cause** and a **From date / To date**, then select **Reset**. | ![filter](wide-screenshot.png) |
        """

        let templateURL = tempDirectory.appendingPathComponent("clpe-like-template.docx")
        try makeSyntheticMasterTemplate(hasPlaceholder: false).write(to: templateURL)

        let docURL = tempDirectory.appendingPathComponent("guide.md")
        let outURL = tempDirectory.appendingPathComponent("table-layout.docx")
        try DocxExporter.exportMarkdown(
            md,
            documentURL: docURL,
            authorizedFolders: [tempDirectory],
            templateURL: templateURL,
            breaks: true,
            savingTo: outURL
        )

        let archive = try ZipArchive(contentsOf: outURL)
        let docData = try XCTUnwrap(archive.data(for: "word/document.xml"))
        let docXML = try XMLDocument(data: docData, options: [.nodePreserveAll])
        let docString = docXML.xmlString

        // Fixed table layout and snapToGrid disabled inside table cells
        XCTAssertTrue(docString.contains("w:tblLayout w:type=\"fixed\""))
        XCTAssertTrue(docString.contains("w:snapToGrid w:val=\"0\""))

        // Verify smart column widths: Step column is narrow, description and image columns are much wider
        let root = try XCTUnwrap(docXML.rootElement())
        let tbl = try XCTUnwrap(DocxTemplateInspector.elements(named: "tbl", in: root).first)
        let tblGrid = try XCTUnwrap(DocxTemplateInspector.directChild(named: "tblGrid", in: tbl))
        let gridCols = DocxTemplateInspector.directChildren(named: "gridCol", in: tblGrid)
        let widths = gridCols.compactMap { DocxTemplateInspector.attributeValue(named: "w", on: $0).flatMap(Int.init) }
        XCTAssertEqual(widths.count, 3)
        XCTAssertEqual(widths.reduce(0, +), 9026)
        XCTAssertLessThan(widths[0], widths[1])
        XCTAssertLessThan(widths[0], widths[2])
        XCTAssertLessThan(widths[0], 1500)

        // Verify embedded screenshot width (cx in EMU) strictly fits within column 3 width (widths[2] * 635 EMU)
        let extents = DocxTemplateInspector.elements(named: "extent", in: tbl)
        XCTAssertEqual(extents.count, 1)
        let cx = try XCTUnwrap(DocxTemplateInspector.attributeValue(named: "cx", on: extents[0]).flatMap(Int64.init))
        let maxColEMU = Int64(widths[2]) * 635
        XCTAssertLessThan(cx, maxColEMU, "Image inside table cell must scale down to fit within its column width")

        // Verify body row non-bold text is NOT polluted by column 0 bold formatting in template
        let rows = DocxTemplateInspector.directChildren(named: "tr", in: tbl)
        XCTAssertEqual(rows.count, 2)
        let bodyCells = DocxTemplateInspector.directChildren(named: "tc", in: rows[1])
        let proseRuns = DocxTemplateInspector.elements(named: "r", in: bodyCells[1])
        let plainRuns = proseRuns.filter { ($0.stringValue ?? "").contains("Exercise the filter console") }
        XCTAssertFalse(plainRuns.isEmpty)
        for run in plainRuns {
            let rPr = DocxTemplateInspector.directChild(named: "rPr", in: run)
            let hasBold = rPr.map { !DocxTemplateInspector.directChildren(named: "b", in: $0).isEmpty } ?? false
            XCTAssertFalse(hasBold, "Non-bold Markdown text inside table body cell must not inherit bold from template column 0")
        }
        let boldRuns = proseRuns.filter { ($0.stringValue ?? "").contains("Main Flow") }
        XCTAssertFalse(boldRuns.isEmpty)
        for run in boldRuns {
            let rPr = DocxTemplateInspector.directChild(named: "rPr", in: run)
            let hasBold = rPr.map { !DocxTemplateInspector.directChildren(named: "b", in: $0).isEmpty } ?? false
            XCTAssertTrue(hasBold, "Markdown **bold** text inside table body cell must remain bold")
        }
    }

    private func makeTestPNG(width: Int, height: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    // MARK: - DocxTemplateManager

    func testTemplateManagerImportInspectAndDelete() throws {
        let managerDir = tempDirectory.appendingPathComponent("Templates", isDirectory: true)
        let manager = DocxTemplateManager(templatesDirectory: managerDir)

        let sourceURL = tempDirectory.appendingPathComponent("CorpMaster.docx")
        try makeSyntheticMasterTemplate(hasPlaceholder: false).write(to: sourceURL)

        let descriptor = try manager.importTemplate(from: sourceURL)
        XCTAssertEqual(descriptor.displayName, "CorpMaster")
        XCTAssertTrue(descriptor.summary.hasHeader)
        XCTAssertTrue(descriptor.summary.hasFooter)
        XCTAssertTrue(descriptor.summary.hasStyles)
        XCTAssertTrue(descriptor.summary.hasTableFormat)
        XCTAssertEqual(manager.availableTemplates.count, 1)

        // Invalid file should be rejected
        let badURL = tempDirectory.appendingPathComponent("invalid.docx")
        try Data("not a zip".utf8).write(to: badURL)
        XCTAssertThrowsError(try manager.importTemplate(from: badURL))

        try manager.deleteTemplate(id: descriptor.id)
        XCTAssertTrue(manager.availableTemplates.isEmpty)
    }

    @MainActor
    func testDocxExportResolvesWorkspaceRootImageViaEffectiveAuthorizedFolders() throws {
        let suiteName = "DocxExporterWorkspaceRootTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(userDefaults: defaults)
        XCTAssertTrue(settings.authorizedFolders.isEmpty)

        let workspaceRoot = tempDirectory.appendingPathComponent("Workspace", isDirectory: true)
        let notesSubdir = workspaceRoot.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notesSubdir, withIntermediateDirectories: true)

        let rootImageURL = workspaceRoot.appendingPathComponent("diagram.png")
        try makeTestPNG(width: 120, height: 80).write(to: rootImageURL)
        let docURL = notesSubdir.appendingPathComponent("spec.md")
        let outURL = tempDirectory.appendingPathComponent("workspace-image.docx")
        let markdown = "![Diagram](\(rootImageURL.path))"

        try DocxExporter.exportMarkdown(
            markdown,
            documentURL: docURL,
            authorizedFolders: settings.effectiveAuthorizedFolders(including: workspaceRoot),
            templateURL: nil,
            breaks: true,
            savingTo: outURL
        )

        let archive = try ZipArchive(contentsOf: outURL)
        let mediaEntries = archive.orderedNames.filter { $0.hasPrefix("word/media/") }
        XCTAssertEqual(mediaEntries.count, 1)
    }

    // MARK: - Security Hardening Regressions (L1, L5)

    func testExportWithMaliciousTemplateStripsMacrosActiveXOLEAndAttachedTemplate() throws {
        var archive = makeSyntheticMasterTemplate(hasPlaceholder: false)

        // Inject VBA macros, ActiveX controls, OLE embeddings, customUI, attachedTemplate, and macro-enabled content type
        archive.setData(Data("FAKE-VBA-MACRO-PAYLOAD".utf8), for: "word/vbaProject.bin", compress: false)
        archive.setData(Data("<wne:vbaSuppData/>".utf8), for: "word/vbaData.xml")
        archive.setData(Data("<ax:ocx/>".utf8), for: "word/activeX/activeX1.xml")
        archive.setData(Data([0xDE, 0xAD, 0xBE, 0xEF]), for: "word/activeX/activeX1.bin", compress: false)
        archive.setData(Data("FAKE-OLE-EMBED".utf8), for: "word/embeddings/oleObject1.bin", compress: false)
        archive.setData(Data("<customUI/>".utf8), for: "customUI/customUI.xml")

        let settingsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <w:attachedTemplate r:id="rIdTpl"/>
          <w:defaultTabStop w:val="720"/>
        </w:settings>
        """
        archive.setData(Data(settingsXML.utf8), for: "word/settings.xml")

        let settingsRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdTpl" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/attachedTemplate" Target="https://evil.example/payload.dotm" TargetMode="External"/>
        </Relationships>
        """
        archive.setData(Data(settingsRels.utf8), for: "word/_rels/settings.xml.rels")

        let maliciousDocRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>
          <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>
          <Relationship Id="rId4" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="theme/theme1.xml"/>
          <Relationship Id="rId5" Type="http://schemas.microsoft.com/office/2006/relationships/vbaProject" Target="vbaProject.bin"/>
          <Relationship Id="rId6" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/control" Target="activeX/activeX1.xml"/>
          <Relationship Id="rId7" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/oleObject" Target="embeddings/oleObject1.bin"/>
          <Relationship Id="rId8" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="https://tracker.example/pixel.png" TargetMode="External"/>
          <Relationship Id="rId9" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="file:///Applications/Calculator.app" TargetMode="External"/>
          <Relationship Id="rId10" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com/safe" TargetMode="External"/>
        </Relationships>
        """
        archive.setData(Data(maliciousDocRels.utf8), for: "word/_rels/document.xml.rels")

        let maliciousContentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Default Extension="bin" ContentType="application/vnd.ms-office.vbaProject"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.ms-word.document.macroEnabled.main+xml"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
          <Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>
          <Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>
          <Override PartName="/word/vbaData.xml" ContentType="application/vnd.ms-word.vbaData+xml"/>
          <Override PartName="/word/activeX/activeX1.xml" ContentType="application/vnd.ms-office.activeX+xml"/>
        </Types>
        """
        archive.setData(Data(maliciousContentTypes.utf8), for: "[Content_Types].xml")

        let maliciousTemplateURL = tempDirectory.appendingPathComponent("macro-template.docx")
        try archive.write(to: maliciousTemplateURL)

        // 1. DocxTemplateManager rejects macro-enabled templates on upload
        let managerDir = tempDirectory.appendingPathComponent("SafeTemplates", isDirectory: true)
        let manager = DocxTemplateManager(templatesDirectory: managerDir)
        XCTAssertThrowsError(try manager.importTemplate(from: maliciousTemplateURL)) { error in
            guard case DocxTemplateManagerError.macroEnabledTemplateNotAllowed = error else {
                return XCTFail("Expected macroEnabledTemplateNotAllowed, got \(error)")
            }
        }

        // 2. Even if exported directly via DocxExporter, all dangerous parts and references are stripped
        let outURL = tempDirectory.appendingPathComponent("sanitized-output.docx")
        try DocxExporter.exportMarkdown(
            "# Clean Export\n\nBody text.",
            documentURL: nil,
            authorizedFolders: [],
            templateURL: maliciousTemplateURL,
            breaks: true,
            savingTo: outURL
        )

        let exported = try ZipArchive(contentsOf: outURL)
        XCTAssertNil(exported.data(for: "word/vbaProject.bin"))
        XCTAssertNil(exported.data(for: "word/vbaData.xml"))
        XCTAssertNil(exported.data(for: "word/activeX/activeX1.xml"))
        XCTAssertNil(exported.data(for: "word/activeX/activeX1.bin"))
        XCTAssertNil(exported.data(for: "word/embeddings/oleObject1.bin"))
        XCTAssertNil(exported.data(for: "customUI/customUI.xml"))

        // Safe template elements remain intact
        XCTAssertNotNil(exported.data(for: "word/header1.xml"))
        XCTAssertNotNil(exported.data(for: "word/footer1.xml"))
        XCTAssertNotNil(exported.data(for: "word/styles.xml"))

        let exportedSettings = try String(data: XCTUnwrap(exported.data(for: "word/settings.xml")), encoding: .utf8) ?? ""
        XCTAssertFalse(exportedSettings.contains("attachedTemplate"))
        XCTAssertTrue(exportedSettings.contains("defaultTabStop"))

        let exportedSettingsRels = try String(data: XCTUnwrap(exported.data(for: "word/_rels/settings.xml.rels")), encoding: .utf8) ?? ""
        XCTAssertFalse(exportedSettingsRels.contains("attachedTemplate"))
        XCTAssertFalse(exportedSettingsRels.contains("evil.example"))

        let exportedDocRels = try String(data: XCTUnwrap(exported.data(for: "word/_rels/document.xml.rels")), encoding: .utf8) ?? ""
        XCTAssertFalse(exportedDocRels.contains("vbaProject"))
        XCTAssertFalse(exportedDocRels.contains("activeX"))
        XCTAssertFalse(exportedDocRels.contains("embeddings"))
        XCTAssertFalse(exportedDocRels.contains("tracker.example"))
        XCTAssertFalse(exportedDocRels.contains("Calculator.app"))
        XCTAssertTrue(exportedDocRels.contains("https://example.com/safe"))

        let exportedCT = try String(data: XCTUnwrap(exported.data(for: "[Content_Types].xml")), encoding: .utf8) ?? ""
        XCTAssertTrue(exportedCT.contains("wordprocessingml.document.main+xml"))
        XCTAssertFalse(exportedCT.contains("macroEnabled"))
        XCTAssertFalse(exportedCT.contains("vbaProject"))
        XCTAssertFalse(exportedCT.contains("vbaData"))
        XCTAssertFalse(exportedCT.contains("activeX"))
    }

    @MainActor
    func testMarkdownASTParserEnforcesSizeLimitAndAsyncDocxExportBuildsOffMainThread() async throws {
        XCTAssertThrowsError(try MarkdownASTParser.parse("0123456789ABCDEF!", breaks: true, maxBytes: 16)) { error in
            guard case MarkdownASTParserError.inputTooLarge = error else {
                return XCTFail("Expected MarkdownASTParserError.inputTooLarge, got \(error)")
            }
        }

        let data = try await DocxExporter.buildDocxDataOffMainThread(
            "# Async Export\n\nGenerated off MainActor.",
            documentURL: nil,
            authorizedFolders: [],
            templateURL: nil,
            breaks: true
        )
        let archive = try ZipArchive(data: data)
        let docXML = try String(data: XCTUnwrap(archive.data(for: "word/document.xml")), encoding: .utf8) ?? ""
        XCTAssertTrue(docXML.contains("Async Export"))
    }

    // MARK: - Synthetic Master Template Helper

    private func makeSyntheticMasterTemplate(hasPlaceholder: Bool) -> ZipArchive {
        var archive = ZipArchive()

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.template.main+xml"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
          <Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>
          <Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>
          <Override PartName="/word/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>
        </Types>
        """
        archive.setData(Data(contentTypes.utf8), for: "[Content_Types].xml")

        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """
        archive.setData(Data(rootRels.utf8), for: "_rels/.rels")

        let docRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>
          <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>
          <Relationship Id="rId4" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="theme/theme1.xml"/>
        </Relationships>
        """
        archive.setData(Data(docRels.utf8), for: "word/_rels/document.xml.rels")

        let headerXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:p><w:r><w:t>CONFIDENTIAL MASTER HEADER</w:t></w:r></w:p>
        </w:hdr>
        """
        archive.setData(Data(headerXML.utf8), for: "word/header1.xml")

        let footerXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:p><w:r><w:t>Page Footer Template</w:t></w:r></w:p>
        </w:ftr>
        """
        archive.setData(Data(footerXML.utf8), for: "word/footer1.xml")

        let themeXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="CorporateTheme">
          <a:themeElements/>
        </a:theme>
        """
        archive.setData(Data(themeXML.utf8), for: "word/theme/theme1.xml")

        let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:default="1" w:styleId="BodyTextCustom">
            <w:name w:val="Normal"/>
          </w:style>
          <w:style w:type="paragraph" w:styleId="CustomHeading1">
            <w:name w:val="heading 1"/>
          </w:style>
          <w:style w:type="table" w:styleId="CorporateTable">
            <w:name w:val="Corporate Table"/>
          </w:style>
        </w:styles>
        """
        archive.setData(Data(stylesXML.utf8), for: "word/styles.xml")

        let placeholderBlock = hasPlaceholder
            ? """
              <w:p><w:r><w:t>COVER PAGE TITLE</w:t></w:r></w:p>
              <w:p><w:r><w:t>{{CONTENT}}</w:t></w:r></w:p>
              """
            : """
              <w:p><w:r><w:t>SAMPLE TEMPLATE BODY TO REPLACE</w:t></w:r></w:p>
              """

        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <w:body>
            \(placeholderBlock)
            <w:tbl>
              <w:tblPr>
                <w:tblStyle w:val="CorporateTable"/>
                <w:tblW w:w="9026" w:type="dxa"/>
              </w:tblPr>
              <w:tblGrid>
                <w:gridCol w:w="4513"/>
                <w:gridCol w:w="4513"/>
              </w:tblGrid>
              <w:tr>
                <w:trPr><w:tblHeader/></w:trPr>
                <w:tc>
                  <w:tcPr><w:shd w:val="clear" w:color="auto" w:fill="0F766E"/></w:tcPr>
                  <w:p><w:r><w:rPr><w:b/><w:color w:val="FFFFFF"/></w:rPr><w:t>Header</w:t></w:r></w:p>
                </w:tc>
                <w:tc>
                  <w:tcPr><w:shd w:val="clear" w:color="auto" w:fill="0F766E"/></w:tcPr>
                  <w:p><w:r><w:rPr><w:b/><w:color w:val="FFFFFF"/></w:rPr><w:t>Value</w:t></w:r></w:p>
                </w:tc>
              </w:tr>
              <w:tr>
                <w:tc>
                  <w:tcPr><w:shd w:val="clear" w:color="auto" w:fill="FFFFFF"/></w:tcPr>
                  <w:p><w:r><w:rPr><w:b/><w:bCs/><w:color w:val="000000"/></w:rPr><w:t>Row 1</w:t></w:r></w:p>
                </w:tc>
                <w:tc>
                  <w:tcPr><w:shd w:val="clear" w:color="auto" w:fill="FFFFFF"/></w:tcPr>
                  <w:p><w:r><w:rPr><w:color w:val="000000"/></w:rPr><w:t>Data 1</w:t></w:r></w:p>
                </w:tc>
              </w:tr>
            </w:tbl>
            <w:sectPr>
              <w:headerReference w:type="default" r:id="rId2"/>
              <w:footerReference w:type="default" r:id="rId3"/>
              <w:pgSz w:w="11906" w:h="16838"/>
              <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/>
            </w:sectPr>
          </w:body>
        </w:document>
        """
        archive.setData(Data(documentXML.utf8), for: "word/document.xml")

        return archive
    }
}
