import AppKit
import WebKit
import XCTest
@testable import OneMarkdownClone

final class PreviewBridgeAndSchemeTests: XCTestCase {
    private final class MockURLSchemeTask: NSObject, WKURLSchemeTask {
        let request: URLRequest
        private(set) var response: URLResponse?
        private(set) var receivedData = Data()
        private(set) var didFinishCalled = false
        private(set) var error: Error?

        init(url: URL) {
            self.request = URLRequest(url: url)
            super.init()
        }

        func didReceive(_ response: URLResponse) {
            self.response = response
        }

        func didReceive(_ data: Data) {
            self.receivedData.append(data)
        }

        func didFinish() {
            didFinishCalled = true
        }

        func didFailWithError(_ error: Error) {
            self.error = error
        }
    }

    private final class MockNavigationAction: WKNavigationAction {
        private let mockNavigationType: WKNavigationType
        private let mockRequest: URLRequest

        init(navigationType: WKNavigationType, url: URL) {
            self.mockNavigationType = navigationType
            self.mockRequest = URLRequest(url: url)
            super.init()
        }

        override var navigationType: WKNavigationType { mockNavigationType }
        override var request: URLRequest { mockRequest }
    }

    func testLocalImageSchemeHandlerResolvesAllowedAndBlocksTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("notes")
        let outsideDir = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let okFile = docDir.appendingPathComponent("chart.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: okFile)
        let secretFile = outsideDir.appendingPathComponent("secret.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: secretFile)

        let handler = LocalImageSchemeHandler(
            documentDirectoryProvider: { docDir },
            authorizedFoldersProvider: { [docDir] }
        )

        let allowedURL = URL(string: "omd-local://doc/chart.png")!
        XCTAssertEqual(handler.resolveURL(for: allowedURL)?.standardizedFileURL, okFile.standardizedFileURL)

        let traversalURL = URL(string: "omd-local://doc/../outside/secret.png")!
        XCTAssertNil(handler.resolveURL(for: traversalURL))

        let absTraversalURL = URL(string: "omd-local://abs" + secretFile.path)!
        XCTAssertNil(handler.resolveURL(for: absTraversalURL))
    }

    func testLocalImageSchemeHandlerBlocksSymlinkAndPrefixBoundaryTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("docs")
        let siblingSecretDir = root.appendingPathComponent("docs-secret")
        let extraAuthDir = root.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingSecretDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: extraAuthDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let secretFile = siblingSecretDir.appendingPathComponent("secret.png")
        let sharedFile = extraAuthDir.appendingPathComponent("diagram.webp")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: secretFile)
        try Data([0x52, 0x49, 0x46, 0x46]).write(to: sharedFile)

        let symlinkURL = docDir.appendingPathComponent("escape.png")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: secretFile)

        let handler = LocalImageSchemeHandler(
            documentDirectoryProvider: { docDir },
            authorizedFoldersProvider: { [extraAuthDir] }
        )

        XCTAssertNil(handler.resolveURL(for: URL(string: "omd-local://doc/escape.png")!))
        XCTAssertNil(handler.resolveURL(for: URL(string: "omd-local://doc/../docs-secret/secret.png")!))
        XCTAssertNil(handler.resolveURL(for: URL(string: "omd-local://abs" + secretFile.path)!))

        let allowedShared = URL(string: "omd-local://abs" + sharedFile.path)!
        XCTAssertEqual(handler.resolveURL(for: allowedShared)?.standardizedFileURL, sharedFile.standardizedFileURL)
    }

    @MainActor
    func testLocalImageSchemeHandlerServesBytesAndSVGPlaceholder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("notes")
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let okFile = docDir.appendingPathComponent("photo.png")
        try pngData.write(to: okFile)

        let handler = LocalImageSchemeHandler(
            documentDirectoryProvider: { docDir },
            authorizedFoldersProvider: { [] }
        )

        let webView = WKWebView(frame: .zero)

        let okTask = MockURLSchemeTask(url: URL(string: "omd-local://doc/photo.png")!)
        handler.webView(webView, start: okTask)
        XCTAssertTrue(okTask.didFinishCalled)
        XCTAssertNil(okTask.error)
        XCTAssertEqual((okTask.response as? HTTPURLResponse)?.mimeType, "image/png")
        XCTAssertEqual(okTask.receivedData, pngData)

        let missingTask = MockURLSchemeTask(url: URL(string: "omd-local://doc/missing.png")!)
        handler.webView(webView, start: missingTask)
        XCTAssertTrue(missingTask.didFinishCalled)
        XCTAssertNil(missingTask.error)
        XCTAssertEqual((missingTask.response as? HTTPURLResponse)?.mimeType, "image/svg+xml")
        let placeholder = String(data: missingTask.receivedData, encoding: .utf8) ?? ""
        XCTAssertTrue(placeholder.contains("<svg"))
    }

    func testPreviewBridgeEncodesSpecialCharactersSafelyAsJSON() throws {
        let tricky = "Backtick `code`, math $x^2$, backslash \\, and </script><script>alert(1)</script>"
        let payload = RenderPayload(
            markdown: tricky,
            breaks: true,
            enableTOC: true,
            enableLaTeX: true,
            latexConfig: LaTeXConfig.default
        )
        let script = try PreviewBridge.encodeRenderScript(payload)

        XCTAssertTrue(script.hasPrefix("window.renderMarkdown("))
        XCTAssertFalse(script.contains("</script>")) // escaped or safe JSON
        XCTAssertTrue(script.contains("Backtick"))
    }

    func testPreviewBridgeThemeAndScrollSyncScripts() throws {
        let themePayload = ThemeStylePayload(
            themeCSS: ":root { --bg: #fff; } /* </script> */",
            codeFontName: "Menlo",
            fontSize: 16,
            lineSpacing: 2,
            textInsets: 20,
            lineWidth: 760
        )
        let themeScript = try PreviewBridge.encodeThemeScript(themePayload)
        XCTAssertTrue(themeScript.hasPrefix("window.updateThemeAndLayout("))
        XCTAssertFalse(themeScript.contains("</script>"))
        XCTAssertTrue(themeScript.contains("Menlo"))

        XCTAssertEqual(PreviewBridge.scrollSyncScript(line: -3, progress: 1.5), "window.syncScrollToLine(0, 1.0)")
        XCTAssertEqual(PreviewBridge.scrollSyncScript(line: 12, progress: .nan), "window.syncScrollToLine(12, 0.0)")
        XCTAssertEqual(PreviewBridge.scrollSyncScript(line: 8, progress: 0.25), "window.syncScrollToLine(8, 0.25)")
    }

    func testBundledPreviewResourcesExistInAppBundle() {
        let bundle = Bundle(for: AppSettings.self)
        XCTAssertNotNil(bundle.url(forResource: "preview-shell", withExtension: "html"))
        XCTAssertNotNil(bundle.url(forResource: "marked.min", withExtension: "js"))
        XCTAssertNotNil(bundle.url(forResource: "highlight.min", withExtension: "js"))
        XCTAssertNotNil(bundle.url(forResource: "tex-svg", withExtension: "js"))
    }

    @MainActor
    func testPreviewControllerRendersMarkdownLaTeXAndThemeInWebView() async throws {
        let suiteName = "PreviewControllerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        settings.enableTOC = true
        settings.enableLaTeX = true
        settings.singleNewlineBreaks = true

        let controller = PreviewController()
        let config = WKWebViewConfiguration()
        let handler = LocalImageSchemeHandler(
            documentDirectoryProvider: { nil },
            authorizedFoldersProvider: { settings.authorizedFolders }
        )
        config.setURLSchemeHandler(handler, forURLScheme: LocalImageSchemeHandler.scheme)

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

        controller.applyThemeAndLayout(settings: settings)
        controller.scheduleRender(
            markdown: "# Heading One\n\nInline math $x^2 + y^2 = z^2$ and ![pic](chart.png)\n\n```swift\nlet value = 42\n```",
            settings: settings
        )
        await controller.flushRender()

        let html = try await webView.evaluateJavaScript("document.getElementById('content').innerHTML") as? String ?? ""
        let tocHTML = try await webView.evaluateJavaScript("document.getElementById('toc').innerHTML") as? String ?? ""
        let themeCSS = try await webView.evaluateJavaScript("document.getElementById('theme-css').textContent") as? String ?? ""

        XCTAssertTrue(html.contains("data-source-line=\"1\""))
        XCTAssertTrue(html.contains("Heading One"))
        XCTAssertTrue(html.contains("mjx-container"))
        XCTAssertTrue(html.contains("omd-local://doc/chart.png"))
        XCTAssertTrue(html.contains("hljs"))
        XCTAssertTrue(tocHTML.contains("Heading One"))
        XCTAssertTrue(themeCSS.contains("--bg"))
    }

    @MainActor
    func testLaTeXDelimiterProtectionMacrosScrollSyncAndPausedPreviewView() async throws {
        let suiteName = "PreviewEdgeCaseTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        settings.enableTOC = false
        settings.enableLaTeX = true
        settings.latexConfig = LaTeXConfig(
            inlineDollar: false,
            inlineParen: true,
            displayDoubleDollar: false,
            displayBracket: true,
            customMacros: "{\"RR\": \"\\\\mathbb{R}\"}"
        )

        let filler = (1...40).map { "Line \($0) filler paragraph." }.joined(separator: "\n\n")
        let markdown = "Disabled $x^2$ and code `$y$`\n\nEnabled \\(a_1 + b_2 = \\RR\\)\n\n" + filler

        let controller = PreviewController()
        let previewView = MarkdownPreviewView(
            markdown: markdown,
            documentURL: nil,
            isPaused: false,
            settings: settings,
            controller: controller
        )

        let coordinator = previewView.makeCoordinator()
        let webView = previewView.makeConfiguredWebView(coordinator: coordinator)
        webView.frame = NSRect(x: 0, y: 0, width: 700, height: 300)

        let loadedExpectation = XCTestExpectation(description: "MarkdownPreviewView shell loads")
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

        await controller.flushRender()

        let html = try await webView.evaluateJavaScript("document.getElementById('content').innerHTML") as? String ?? ""
        let tocHidden = try await webView.evaluateJavaScript("document.getElementById('toc').hidden") as? Bool ?? false
        let mjxCount = try await webView.evaluateJavaScript("document.querySelectorAll('#content mjx-container').length") as? Int ?? 0

        XCTAssertTrue(tocHidden)
        XCTAssertTrue(html.contains("Disabled $x^2$"))
        XCTAssertTrue(html.contains("<code>$y$</code>"))
        // Only the hidden macro preamble + the enabled \\(...\\) block should produce mjx-container, not disabled $x^2$
        XCTAssertEqual(mjxCount, 2)
        // Underscores inside \\(a_1 + b_2\\) must not be mangled into <em> tags
        XCTAssertFalse(html.contains("<em>"))

        controller.syncScroll(line: 50, progress: 0.5)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let scrollY = try await webView.evaluateJavaScript("window.scrollY") as? Double ?? 0
        XCTAssertGreaterThan(scrollY, 0)

        // When paused, updating markdown should not replace rendered content
        let pausedView = MarkdownPreviewView(
            markdown: "# Replaced While Paused",
            documentURL: nil,
            isPaused: true,
            settings: settings,
            controller: controller
        )
        pausedView.updateConfiguredWebView(webView, coordinator: coordinator)
        await controller.flushRender()
        let pausedHTML = try await webView.evaluateJavaScript("document.getElementById('content').innerHTML") as? String ?? ""
        XCTAssertFalse(pausedHTML.contains("Replaced While Paused"))
    }

    @MainActor
    func testLinkActivatedNavigationPolicyInterceptsExternalLinksAndBlocksShellReplacement() throws {
        var openedURLs: [URL] = []
        let controller = PreviewController(openExternalURL: { openedURLs.append($0) })
        let webView = WKWebView(frame: .zero)
        controller.attach(webView: webView)

        let shellURL = try XCTUnwrap(Bundle(for: AppSettings.self).url(forResource: "preview-shell", withExtension: "html"))

        func evaluatePolicy(_ type: WKNavigationType, url: URL) -> WKNavigationActionPolicy {
            var resolvedPolicy: WKNavigationActionPolicy?
            let action = MockNavigationAction(navigationType: type, url: url)
            controller.webView(webView, decidePolicyFor: action) { policy in
                resolvedPolicy = policy
            }
            return resolvedPolicy ?? .cancel
        }

        let httpsURL = URL(string: "https://example.com/docs")!
        XCTAssertEqual(evaluatePolicy(.linkActivated, url: httpsURL), .cancel)
        XCTAssertEqual(openedURLs, [httpsURL])

        let mailtoURL = URL(string: "mailto:hello@example.com")!
        XCTAssertEqual(evaluatePolicy(.linkActivated, url: mailtoURL), .cancel)
        XCTAssertEqual(openedURLs, [httpsURL, mailtoURL])

        let fragmentURL = URL(string: shellURL.absoluteString + "#heading-one")!
        XCTAssertEqual(evaluatePolicy(.linkActivated, url: fragmentURL), .allow)
        XCTAssertEqual(openedURLs.count, 2)

        let fileURL = URL(fileURLWithPath: "/tmp/other.md")
        XCTAssertEqual(evaluatePolicy(.linkActivated, url: fileURL), .cancel)
        XCTAssertEqual(openedURLs.count, 2)

        let otherFileFragmentURL = URL(string: shellURL.deletingLastPathComponent().appendingPathComponent("notes.md").absoluteString + "#sec")!
        XCTAssertEqual(evaluatePolicy(.linkActivated, url: otherFileFragmentURL), .cancel)
        XCTAssertEqual(openedURLs.count, 2)

        let localImageLinkURL = URL(string: "omd-local://doc/chart.png")!
        XCTAssertEqual(evaluatePolicy(.linkActivated, url: localImageLinkURL), .cancel)
        XCTAssertEqual(openedURLs.count, 2)

        XCTAssertEqual(evaluatePolicy(.other, url: shellURL), .allow)
    }

    @MainActor
    func testReattachingNewWebViewResetsLoadStateAndReloadsShell() async throws {
        let suiteName = "PreviewReattachTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        let controller = PreviewController()

        let webView1 = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        controller.attach(webView: webView1)
        controller.loadShellIfNeeded()

        let firstLoaded = XCTestExpectation(description: "First webView shell loads")
        let poll1 = Task {
            for _ in 0..<100 {
                if controller.isShellLoaded {
                    firstLoaded.fulfill()
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        await fulfillment(of: [firstLoaded], timeout: 6.0)
        poll1.cancel()

        controller.scheduleRender(markdown: "# First View", settings: settings)
        await controller.flushRender()
        let html1 = try await webView1.evaluateJavaScript("document.getElementById('content').innerHTML") as? String ?? ""
        XCTAssertTrue(html1.contains("First View"))

        let webView2 = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        controller.attach(webView: webView2)
        XCTAssertFalse(controller.isShellLoaded)

        controller.loadShellIfNeeded()
        let secondLoaded = XCTestExpectation(description: "Second webView shell loads")
        let poll2 = Task {
            for _ in 0..<100 {
                if controller.isShellLoaded {
                    secondLoaded.fulfill()
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        await fulfillment(of: [secondLoaded], timeout: 6.0)
        poll2.cancel()

        controller.scheduleRender(markdown: "# Second View", settings: settings)
        await controller.flushRender()
        let html2 = try await webView2.evaluateJavaScript("document.getElementById('content').innerHTML") as? String ?? ""
        XCTAssertTrue(html2.contains("Second View"))
    }
}
