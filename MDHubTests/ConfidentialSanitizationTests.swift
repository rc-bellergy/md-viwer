import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import MDHub

final class ConfidentialSanitizationTests: XCTestCase {
    func testHighlightingTextViewResetConfidentialStateClearsTextAndUndoRedoStacks() {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)

        let textView = HighlightingTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        textView.allowsUndo = true
        textView.perCharacterUndo = true

        textView.insertText("secret", replacementRange: NSRange(location: 0, length: 0))
        textView.didProcessTextChangeForTest()
        textView.insertText("!", replacementRange: NSRange(location: 6, length: 0))
        textView.didProcessTextChangeForTest()
        textView.undoManager?.undo()

        XCTAssertEqual(textView.string, "secret")
        XCTAssertEqual(textView.undoManager?.canUndo, true)
        XCTAssertEqual(textView.undoManager?.canRedo, true)

        textView.resetConfidentialState()

        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertEqual(textView.undoManager?.canUndo, false)
        XCTAssertEqual(textView.undoManager?.canRedo, false)
    }

    @MainActor
    func testPreviewControllerClearConfidentialContentCancelsPendingDebounceAndEmptiesDOM() async throws {
        let suiteName = "ConfidentialSanitizationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        settings.enableTOC = true

        let controller = PreviewController()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        controller.attach(webView: webView)
        controller.loadShellIfNeeded()

        let loadedExpectation = XCTestExpectation(description: "Preview shell loads")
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
        XCTAssertTrue(controller.isShellLoaded)

        controller.scheduleRender(markdown: "# Public", settings: settings)
        await controller.flushRender()

        let initialHTML = try await webView.evaluateJavaScript(
            "document.getElementById('content').innerHTML + document.getElementById('toc').innerHTML"
        ) as? String ?? ""
        XCTAssertTrue(initialHTML.contains("Public"))

        controller.scheduleRender(markdown: "# Classified Secret 42", settings: settings)
        await controller.clearConfidentialContent()

        try await Task.sleep(nanoseconds: 250_000_000)

        let clearedHTML = try await webView.evaluateJavaScript(
            "document.getElementById('content').innerHTML + document.getElementById('toc').innerHTML"
        ) as? String ?? ""
        XCTAssertEqual(clearedHTML, "")
    }

    func testCoordinatedAtomicDataAndTextReadWriteRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MDHubSanitizationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dataURL = tempDir.appendingPathComponent("blob.bin")
        let initialData = Data([0x00, 0x01, 0x7F, 0x80, 0xFF])
        try MarkdownDocument.saveData(initialData, to: dataURL)
        XCTAssertEqual(try MarkdownDocument.loadData(from: dataURL), initialData)

        let updatedData = Data([0xDE, 0xAD, 0xBE, 0xEF])
        try MarkdownDocument.saveData(updatedData, to: dataURL)
        XCTAssertEqual(try MarkdownDocument.loadData(from: dataURL), updatedData)

        let textURL = tempDir.appendingPathComponent("note.md")
        let initialText = "# Note\n\nEncrypted-ready **UTF-8** content 🚀"
        try MarkdownDocument.saveText(initialText, to: textURL)
        XCTAssertEqual(try MarkdownDocument.loadText(from: textURL), initialText)

        let updatedText = "# Updated\n\nReplaced atomically."
        try MarkdownDocument.saveText(updatedText, to: textURL)
        XCTAssertEqual(try MarkdownDocument.loadText(from: textURL), updatedText)
    }

    @MainActor
    func testResetConfidentialStateDuringIMEMarkedTextDoesNotPropagateToBinding() {
        let suiteName = "ConfidentialIMEResetTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        var text = ""
        let binding = Binding(get: { text }, set: { text = $0 })
        let bridge = EditorActionBridge()

        let editorView = MarkdownEditorView(
            text: binding,
            documentURL: nil,
            isCollapsed: false,
            settings: settings,
            actionBridge: bridge
        )
        let coordinator = editorView.makeCoordinator()
        let scrollView = editorView.makeConfiguredScrollView(coordinator: coordinator)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = scrollView
        let textView = scrollView.documentView as! HighlightingTextView
        window.makeFirstResponder(textView)

        textView.insertText("Top Secret ", replacementRange: NSRange(location: 0, length: 0))
        textView.didProcessTextChangeForTest()
        XCTAssertEqual(text, "Top Secret ")
        XCTAssertEqual(textView.undoManager?.canUndo, true)

        let endLocation = (textView.string as NSString).length
        textView.setMarkedText(
            "機密",
            selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: endLocation, length: 0)
        )
        XCTAssertTrue(textView.hasMarkedText())

        // Caller clears the binding first, then triggers confidential teardown
        text = ""
        bridge.resetConfidentialState?()

        XCTAssertEqual(text, "")
        XCTAssertEqual(textView.string, "")
        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertEqual(textView.undoManager?.canUndo, false)
        XCTAssertEqual(textView.undoManager?.canRedo, false)
    }

    @MainActor
    func testPreviewControllerSanitizationRevisionIncrementsOnImmediateClear() {
        let controller = PreviewController()
        let initialRevision = controller.sanitizationRevision
        controller.clearConfidentialContentImmediately()
        XCTAssertEqual(controller.sanitizationRevision, initialRevision + 1)
    }
}
