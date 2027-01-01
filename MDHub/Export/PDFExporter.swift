import AppKit
import Foundation
import UniformTypeIdentifiers
import WebKit

enum PDFExporter {
    static let a4PaperSize = NSSize(width: 595.28, height: 841.89)
    static let defaultMargin: CGFloat = 36

    static func makePrintInfo(savingTo targetURL: URL) -> NSPrintInfo {
        let printInfo = NSPrintInfo(dictionary: [:])
        printInfo.paperSize = a4PaperSize
        printInfo.topMargin = defaultMargin
        printInfo.bottomMargin = defaultMargin
        printInfo.leftMargin = defaultMargin
        printInfo.rightMargin = defaultMargin
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.isHorizontallyCentered = false
        printInfo.isVerticallyCentered = false
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = targetURL
        return printInfo
    }

    @MainActor
    static func exportToPDF(
        controller: PreviewController,
        suggestedName: String,
        canProceedBeforeWrite: (@MainActor () -> Bool)? = nil
    ) async {
        guard let webView = controller.webView else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = "Export as PDF"
        panel.prompt = "Export"

        let trimmed = suggestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = trimmed.isEmpty ? "Untitled" : trimmed
        panel.nameFieldStringValue = baseName.lowercased().hasSuffix(".pdf")
            ? baseName
            : "\(baseName).pdf"

        let response: NSApplication.ModalResponse
        if let window = webView.window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }

        guard response == .OK, let targetURL = panel.url else { return }
        if let canProceedBeforeWrite, !canProceedBeforeWrite() {
            return
        }

        await controller.flushRender()
        if let canProceedBeforeWrite, !canProceedBeforeWrite() {
            return
        }

        let pdfFontSize = max(1, AppSettings.shared.previewFontSize - 2)
        _ = try? await webView.evaluateJavaScript("document.body.style.fontSize = '\(pdfFontSize)px';")
        let success = await exportWebView(webView, savingTo: targetURL, showsProgressPanel: true)
        _ = try? await webView.evaluateJavaScript("document.body.style.fontSize = '';")

        if !success {
            await presentExportFailureAlert(on: webView.window, targetURL: targetURL)
        }
    }

    @MainActor
    static func exportWebView(
        _ webView: WKWebView,
        savingTo targetURL: URL,
        showsProgressPanel: Bool = true
    ) async -> Bool {
        let originalFrame = webView.frame
        let needsPrintableSize = originalFrame.width < 1 || originalFrame.height < 1
        if needsPrintableSize {
            webView.frame = NSRect(
                x: originalFrame.origin.x,
                y: originalFrame.origin.y,
                width: max(originalFrame.width, a4PaperSize.width),
                height: max(originalFrame.height, a4PaperSize.height)
            )
            webView.layoutSubtreeIfNeeded()
        }
        defer {
            if needsPrintableSize {
                webView.frame = originalFrame
                webView.layoutSubtreeIfNeeded()
            }
        }

        let printInfo = makePrintInfo(savingTo: targetURL)
        let operation = webView.printOperation(with: printInfo)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = showsProgressPanel
        return await runPrintOperation(operation, on: webView.window)
    }

    static func makeExportFailureAlert(targetURL: URL) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "PDF Export Failed"
        alert.informativeText = "Could not export PDF to \"\(targetURL.lastPathComponent)\"."
        alert.addButton(withTitle: "OK")
        return alert
    }

    @MainActor
    static func presentExportFailureAlert(on window: NSWindow?, targetURL: URL) async {
        let alert = makeExportFailureAlert(targetURL: targetURL)
        if let window {
            await alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    @MainActor
    static func runPrintOperation(_ operation: NSPrintOperation, on window: NSWindow?) async -> Bool {
        if let window {
            return await withCheckedContinuation { continuation in
                let delegate = PrintOperationDelegate { success in
                    continuation.resume(returning: success)
                }
                operation.runModal(
                    for: window,
                    delegate: delegate,
                    didRun: #selector(PrintOperationDelegate.printOperationDidRun(_:success:contextInfo:)),
                    contextInfo: Unmanaged.passRetained(delegate).toOpaque()
                )
            }
        }
        return operation.run()
    }
}

private final class PrintOperationDelegate: NSObject {
    private let completion: (Bool) -> Void

    init(completion: @escaping (Bool) -> Void) {
        self.completion = completion
    }

    @objc func printOperationDidRun(
        _ printOperation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        if let contextInfo {
            Unmanaged<PrintOperationDelegate>.fromOpaque(contextInfo).release()
        }
        completion(success)
    }
}
