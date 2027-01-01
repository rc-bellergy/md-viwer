import XCTest
@testable import MDHub

final class WorkspaceImportIntegrationTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceImportIntegrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    func testEncryptedExportGuardEnforcesLockedAndUnlockedRules() {
        let encryptedURL = tempDirectory.appendingPathComponent("secret.mdenc")

        XCTAssertFalse(EncryptedExportGuard.canExport(state: .emptyWorkspace))
        XCTAssertFalse(EncryptedExportGuard.requiresPlaintextWarning(state: .emptyWorkspace))

        XCTAssertFalse(EncryptedExportGuard.canExport(state: .lockedEncrypted(encryptedURL)))
        XCTAssertFalse(EncryptedExportGuard.requiresPlaintextWarning(state: .lockedEncrypted(encryptedURL)))

        XCTAssertTrue(EncryptedExportGuard.canExport(state: .editingEncrypted(encryptedURL)))
        XCTAssertTrue(EncryptedExportGuard.requiresPlaintextWarning(state: .editingEncrypted(encryptedURL)))

        XCTAssertTrue(EncryptedExportGuard.canExport(state: .editingPlaintext))
        XCTAssertFalse(EncryptedExportGuard.requiresPlaintextWarning(state: .editingPlaintext))
    }

    @MainActor
    func testDirectURLParsingForExcelAndDocxWithoutOpenPanel() async throws {
        let xlsxURL = tempDirectory.appendingPathComponent("sample.xlsx")
        try makeMinimalXlsxData().write(to: xlsxURL)

        let docxURL = tempDirectory.appendingPathComponent("sample.docx")
        try makeMinimalDocxData().write(to: docxURL)

        let workbook = await ExcelImporter.parseWorkbook(at: xlsxURL, window: nil)
        XCTAssertNotNil(workbook)
        XCTAssertEqual(workbook?.fileName, "sample.xlsx")
        XCTAssertEqual(workbook?.sheets.first?.name, "Summary")
        XCTAssertEqual(workbook?.sheets.first?.rows.first, ["Metric"])

        let document = await DocxImporter.parseDocument(at: docxURL, window: nil)
        XCTAssertNotNil(document)
        XCTAssertEqual(document?.fileName, "sample.docx")
        XCTAssertGreaterThan(document?.summary.paragraphCount ?? 0, 0)
    }

    @MainActor
    func testInlineInsertionAuthorizesWorkspaceRootForExtractedImages() async throws {
        let workspaceRoot = tempDirectory.appendingPathComponent("Workspace", isDirectory: true)
        let notesDir = workspaceRoot.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        let currentDocURL = notesDir.appendingPathComponent("note.md")

        let suiteName = "WorkspaceImportIntegrationTests-\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(userDefaults: userDefaults)

        let mediaData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=")!
        let docxData = try makeDocxWithImageData(imageData: mediaData)
        let docx = try DocxParser.parse(data: docxData, fileName: "WithImage.docx")

        var options = DocxConversionOptions.defaultOptions(for: docx)
        options.imageMode = .extractToAssetsFolder
        options.assetsFolderName = "WithImage_assets"

        let markdown = await DocxImporter.prepareMarkdownForInlineInsertion(
            document: docx,
            options: options,
            currentDocumentURL: currentDocURL,
            window: nil,
            settings: settings,
            workspaceRootURL: workspaceRoot
        )

        XCTAssertNotNil(markdown)
        XCTAssertTrue(markdown?.contains("WithImage_assets/") == true)
        let extractedDir = notesDir.appendingPathComponent("WithImage_assets", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: extractedDir.path))
    }

    // MARK: - Minimal OOXML Fixture Helpers

    private func makeMinimalXlsxData() throws -> Data {
        var archive = ZipArchive()

        let workbookXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets><sheet name="Summary" sheetId="1" r:id="rId1"/></sheets>
        </workbook>
        """
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
        </Relationships>
        """
        let sheetXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">
              <c r="A1" t="inlineStr"><is><t>Metric</t></is></c>
            </row>
          </sheetData>
        </worksheet>
        """

        archive.setData(Data(workbookXML.utf8), for: "xl/workbook.xml")
        archive.setData(Data(relsXML.utf8), for: "xl/_rels/workbook.xml.rels")
        archive.setData(Data(sheetXML.utf8), for: "xl/worksheets/sheet1.xml")
        return try archive.encode()
    }

    private func makeMinimalDocxData() throws -> Data {
        var archive = ZipArchive()

        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:p><w:r><w:t>Hello Workspace</w:t></w:r></w:p>
          </w:body>
        </w:document>
        """

        archive.setData(Data(documentXML.utf8), for: "word/document.xml")
        return try archive.encode()
    }

    private func makeDocxWithImageData(imageData: Data) throws -> Data {
        var archive = ZipArchive()

        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document
          xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
          xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
          xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
          xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
          <w:body>
            <w:p>
              <w:r>
                <w:drawing>
                  <wp:inline>
                    <wp:docPr id="1" name="Diagram 1" descr="Sample"/>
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
          </w:body>
        </w:document>
        """
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdImg1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/diagram.png"/>
        </Relationships>
        """

        archive.setData(Data(documentXML.utf8), for: "word/document.xml")
        archive.setData(Data(relsXML.utf8), for: "word/_rels/document.xml.rels")
        archive.setData(imageData, for: "word/media/diagram.png")
        return try archive.encode()
    }
}
