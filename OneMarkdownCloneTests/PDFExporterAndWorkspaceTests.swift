import XCTest
import AppKit
import WebKit
@testable import OneMarkdownClone

final class PDFExporterAndWorkspaceTests: XCTestCase {
    func testDocumentStatsComputesWordsCharactersAndLines() {
        let stats = DocumentStats.compute(from: "Hello world\nSecond line here")
        XCTAssertEqual(stats.words, 5)
        XCTAssertEqual(stats.characters, 28)
        XCTAssertEqual(stats.lines, 2)
        XCTAssertEqual(DocumentStats.compute(from: "").lines, 1)
        XCTAssertEqual(DocumentStats.compute(from: "   \n  ").words, 0)
        XCTAssertEqual(DocumentStats.compute(from: "   \n  ").lines, 2)
    }

    func testMakePrintInfoConfiguresPaginatedA4SaveOperation() {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("out.pdf")
        let info = PDFExporter.makePrintInfo(savingTo: target)

        // AppKit snaps A4 (595.28 x 841.89) to canonical iso-a4 integer points (595.0 x 842.0)
        XCTAssertEqual(info.paperSize.width, 595.28, accuracy: 0.5)
        XCTAssertEqual(info.paperSize.height, 841.89, accuracy: 0.5)
        XCTAssertEqual(info.topMargin, 36)
        XCTAssertEqual(info.bottomMargin, 36)
        XCTAssertEqual(info.leftMargin, 36)
        XCTAssertEqual(info.rightMargin, 36)
        XCTAssertEqual(info.jobDisposition, .save)
        XCTAssertEqual(info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] as? URL, target)
    }

    func testWindowTabbingMappingCoversAllPreferences() {
        XCTAssertEqual(WindowTabbingConfigurator.tabbingMode(for: .respectSystem), .automatic)
        XCTAssertEqual(WindowTabbingConfigurator.tabbingMode(for: .alwaysTabs), .preferred)
        XCTAssertEqual(WindowTabbingConfigurator.tabbingMode(for: .alwaysWindows), .disallowed)
    }

    func testPreviewShellEnforcesLightBackgroundInPrintMediaQuery() throws {
        let bundle = Bundle(for: AppSettings.self)
        let shellURL = try XCTUnwrap(bundle.url(forResource: "preview-shell", withExtension: "html"))
        let html = try String(contentsOf: shellURL, encoding: .utf8)
        XCTAssertTrue(html.contains("@media print"))
        XCTAssertTrue(html.contains("background: #ffffff !important"))
        XCTAssertTrue(html.contains("page-break-inside: avoid"))
    }

    @MainActor
    func testWindowTabbingConfiguratorAppliesModeToNSWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        WindowTabbingConfigurator.apply(preference: .alwaysTabs, to: window)
        XCTAssertEqual(window.tabbingMode, .preferred)

        WindowTabbingConfigurator.apply(preference: .alwaysWindows, to: window)
        XCTAssertEqual(window.tabbingMode, .disallowed)

        WindowTabbingConfigurator.apply(preference: .respectSystem, to: window)
        XCTAssertEqual(window.tabbingMode, .automatic)
    }

    @MainActor
    func testWebViewPrintOperationExportsNonEmptyPDFFile() async throws {
        let suiteName = "PDFExportSmokeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        let controller = PreviewController()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = webView
        controller.attach(webView: webView)
        controller.loadShellIfNeeded()

        let loadedExpectation = XCTestExpectation(description: "Preview shell loads for PDF export")
        let pollTask = Task {
            for _ in 0..<100 {
                if controller.isShellLoaded {
                    loadedExpectation.fulfill()
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        await fulfillment(of: [loadedExpectation], timeout: 6.0)
        pollTask.cancel()

        controller.applyThemeAndLayout(settings: settings)
        controller.scheduleRender(markdown: "# Export Title\n\nParagraph for PDF export.", settings: settings)
        await controller.flushRender()

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneMarkdownCloneTest-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let printInfo = PDFExporter.makePrintInfo(savingTo: outputURL)
        let op = webView.printOperation(with: printInfo)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        let didRun = await PDFExporter.runPrintOperation(op, on: window)

        XCTAssertTrue(didRun)
        let data = try Data(contentsOf: outputURL)
        XCTAssertTrue(data.starts(with: Data("%PDF-".utf8)))
    }
}
