import AppKit
import CryptoKit
import WebKit
import XCTest
@testable import MDHub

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

        let allowedURL = URL(string: "mdhub-local://doc/chart.png")!
        XCTAssertEqual(handler.resolveURL(for: allowedURL)?.standardizedFileURL, okFile.standardizedFileURL)

        let traversalURL = URL(string: "mdhub-local://doc/../outside/secret.png")!
        XCTAssertNil(handler.resolveURL(for: traversalURL))

        let absTraversalURL = URL(string: "mdhub-local://abs" + secretFile.path)!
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

        XCTAssertNil(handler.resolveURL(for: URL(string: "mdhub-local://doc/escape.png")!))
        XCTAssertNil(handler.resolveURL(for: URL(string: "mdhub-local://doc/../docs-secret/secret.png")!))
        XCTAssertNil(handler.resolveURL(for: URL(string: "mdhub-local://abs" + secretFile.path)!))

        let allowedShared = URL(string: "mdhub-local://abs" + sharedFile.path)!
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

        let okTask = MockURLSchemeTask(url: URL(string: "mdhub-local://doc/photo.png")!)
        handler.webView(webView, start: okTask)
        XCTAssertTrue(okTask.didFinishCalled)
        XCTAssertNil(okTask.error)
        XCTAssertEqual((okTask.response as? HTTPURLResponse)?.mimeType, "image/png")
        XCTAssertEqual(okTask.receivedData, pngData)

        let missingTask = MockURLSchemeTask(url: URL(string: "mdhub-local://doc/missing.png")!)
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
        XCTAssertNotNil(bundle.url(forResource: "mermaid.min", withExtension: "js"))
        XCTAssertNotNil(bundle.url(forResource: "purify.min", withExtension: "js"))
        XCTAssertNotNil(bundle.url(forResource: "mathjax-config", withExtension: "js"))
        XCTAssertNotNil(bundle.url(forResource: "preview-shell", withExtension: "js"))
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
        XCTAssertTrue(html.contains("mdhub-local://doc?path=chart.png"))
        XCTAssertTrue(html.contains("hljs"))
        XCTAssertTrue(tocHTML.contains("Heading One"))
        XCTAssertTrue(themeCSS.contains("--bg"))
    }

    func testLocalImageSchemeHandlerResolvesQueryPathAndAuthorizedFoldersFallback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("notes")
        let sharedDir = root.appendingPathComponent("shared")
        let outsideDir = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let logoFile = sharedDir.appendingPathComponent("logo.png")
        let secretFile = outsideDir.appendingPathComponent("secret.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: logoFile)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: secretFile)

        let handler = LocalImageSchemeHandler(
            documentDirectoryProvider: { docDir },
            authorizedFoldersProvider: { [sharedDir] }
        )

        // Encoded query path avoids WKWebView dot-collapsing ../shared/logo.png
        let siblingQueryURL = URL(string: "mdhub-local://doc?path=..%2Fshared%2Flogo.png")!
        XCTAssertEqual(handler.resolveURL(for: siblingQueryURL)?.standardizedFileURL, logoFile.standardizedFileURL)

        let rawSiblingQueryURL = URL(string: "mdhub-local://doc?path=../shared/logo.png")!
        XCTAssertEqual(handler.resolveURL(for: rawSiblingQueryURL)?.standardizedFileURL, logoFile.standardizedFileURL)

        // Direct fallback into authorizedFolders even when documentDirectory is non-nil
        let directFallbackURL = URL(string: "mdhub-local://doc?path=logo.png")!
        XCTAssertEqual(handler.resolveURL(for: directFallbackURL)?.standardizedFileURL, logoFile.standardizedFileURL)

        // Unauthorized sibling traversal remains blocked
        let outsideQueryURL = URL(string: "mdhub-local://doc?path=../outside/secret.png")!
        XCTAssertNil(handler.resolveURL(for: outsideQueryURL))

        // Absolute query path respects authorized roots
        var absAllowedComponents = URLComponents(string: "mdhub-local://abs")!
        absAllowedComponents.queryItems = [URLQueryItem(name: "path", value: logoFile.path)]
        XCTAssertEqual(handler.resolveURL(for: absAllowedComponents.url!)?.standardizedFileURL, logoFile.standardizedFileURL)

        var absBlockedComponents = URLComponents(string: "mdhub-local://abs")!
        absBlockedComponents.queryItems = [URLQueryItem(name: "path", value: secretFile.path)]
        XCTAssertNil(handler.resolveURL(for: absBlockedComponents.url!))
    }

    @MainActor
    func testPreviewRewriteImageURLPreservesDotSegmentsInWebView() async throws {
        let suiteName = "PreviewRewriteURLTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        let controller = PreviewController()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        controller.attach(webView: webView)
        controller.loadShellIfNeeded()

        let loadedExpectation = XCTestExpectation(description: "Preview shell loads for rewrite test")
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

        controller.scheduleRender(
            markdown: "![sibling](../shared/logo.png)\n\n![abs](/tmp/pic.png)",
            settings: settings
        )
        await controller.flushRender()

        let srcs = try await webView.evaluateJavaScript(
            "Array.from(document.querySelectorAll('#content img')).map(el => el.getAttribute('src'))"
        ) as? [String] ?? []

        XCTAssertEqual(srcs, [
            "mdhub-local://doc?path=..%2Fshared%2Flogo.png",
            "mdhub-local://abs?path=%2Ftmp%2Fpic.png"
        ])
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
        XCTAssertFalse(webView.configuration.websiteDataStore.isPersistent)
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

        func evaluatePolicy(
            _ type: WKNavigationType,
            url: URL,
            isMainFrame: Bool = true
        ) -> WKNavigationActionPolicy {
            controller.navigationPolicy(
                for: type,
                url: url,
                isMainFrame: isMainFrame,
                currentShellURL: shellURL
            )
        }

        func evaluateDelegateActionWithNilTargetFrame(
            _ type: WKNavigationType,
            url: URL
        ) -> WKNavigationActionPolicy {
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

        let localImageLinkURL = URL(string: "mdhub-local://doc/chart.png")!
        XCTAssertEqual(evaluatePolicy(.linkActivated, url: localImageLinkURL), .cancel)
        XCTAssertEqual(openedURLs.count, 2)

        XCTAssertEqual(evaluatePolicy(.other, url: shellURL), .allow)
        XCTAssertEqual(evaluatePolicy(.other, url: fragmentURL), .allow)

        // target="_blank" (targetFrame == nil in WKNavigationDelegate) external user clicks open externally and cancel WebView load
        let blankExternal = URL(string: "https://example.com/blank")!
        XCTAssertEqual(evaluateDelegateActionWithNilTargetFrame(.linkActivated, url: blankExternal), .cancel)
        XCTAssertEqual(openedURLs.last, blankExternal)
        XCTAssertEqual(evaluateDelegateActionWithNilTargetFrame(.other, url: shellURL), .cancel)

        // Block non-linkActivated navigations to mdhub-local://, remote sites, and arbitrary files (H2 / M1)
        XCTAssertEqual(evaluatePolicy(.other, url: URL(string: "mdhub-local://doc?path=evil.html")!), .cancel)
        XCTAssertEqual(evaluatePolicy(.other, url: URL(string: "mdhub-local://doc?path=diagram.svg")!), .cancel)
        XCTAssertEqual(evaluatePolicy(.other, url: httpsURL), .cancel)
        XCTAssertEqual(evaluatePolicy(.formSubmitted, url: httpsURL), .cancel)
        XCTAssertEqual(evaluatePolicy(.other, url: fileURL), .cancel)

        // Block all subframe navigations (isMainFrame == false) including shell, fragment, mdhub-local://, and https://
        XCTAssertEqual(evaluatePolicy(.other, url: shellURL, isMainFrame: false), .cancel)
        XCTAssertEqual(evaluatePolicy(.other, url: fragmentURL, isMainFrame: false), .cancel)
        XCTAssertEqual(evaluatePolicy(.linkActivated, url: fragmentURL, isMainFrame: false), .cancel)
        XCTAssertEqual(evaluatePolicy(.other, url: localImageLinkURL, isMainFrame: false), .cancel)
        XCTAssertEqual(evaluatePolicy(.other, url: httpsURL, isMainFrame: false), .cancel)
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

    @MainActor
    func testDeferScrollSyncAppliesAfterRevealRenderSettles() async throws {
        let suiteName = "PreviewDeferScrollTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        let controller = PreviewController()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 700, height: 300))
        controller.attach(webView: webView)
        controller.loadShellIfNeeded()

        let loadedExpectation = XCTestExpectation(description: "Shell loads for deferScrollSync")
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

        let filler = (1...50).map { "Line \($0) paragraph content for scroll test." }.joined(separator: "\n\n")
        controller.scheduleRender(markdown: filler, settings: settings)
        controller.deferScrollSync(line: 60, progress: 0.25)

        // Wait past debounce + render completion
        try? await Task.sleep(nanoseconds: 350_000_000)
        await controller.flushRender()

        let scrollY = try await webView.evaluateJavaScript("window.scrollY") as? Double ?? 0
        XCTAssertGreaterThan(scrollY, 0)
    }

    @MainActor
    func testReattachingDuringActiveRenderDoesNotClearNewWebViewRender() async throws {
        let suiteName = "PreviewCancelGuardTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        let controller = PreviewController()

        let webView1 = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        controller.attach(webView: webView1)
        controller.loadShellIfNeeded()

        let firstLoaded = XCTestExpectation(description: "WebView1 loads")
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

        // Start a render on webView1 without awaiting completion, then immediately reattach webView2
        let largeMarkdown = (1...80).map { "# Heading \($0)\n\n$x^{\($0)} + y^{\($0)}$" }.joined(separator: "\n\n")
        controller.scheduleRender(markdown: largeMarkdown, settings: settings)
        try? await Task.sleep(nanoseconds: 120_000_000)

        let webView2 = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        controller.attach(webView: webView2)
        controller.loadShellIfNeeded()

        let secondLoaded = XCTestExpectation(description: "WebView2 loads")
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

        controller.scheduleRender(markdown: "# Fresh View", settings: settings)
        await controller.flushRender()
        let html2 = try await webView2.evaluateJavaScript("document.getElementById('content').innerHTML") as? String ?? ""
        XCTAssertTrue(html2.contains("Fresh View"))
    }

    func testLocalImageSchemeHandlerMatchesSubfolderPrefixAndIgnoresRevisionQueryParam() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("docs")
        let assetsDir = docDir.appendingPathComponent("assets")
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let imageURL = assetsDir.appendingPathComponent("step4.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: imageURL)

        // Only the "assets" subfolder is authorized, while Markdown references "assets/step4.png"
        let handler = LocalImageSchemeHandler(
            documentDirectoryProvider: { nil },
            authorizedFoldersProvider: { [assetsDir] }
        )

        let url = URL(string: "mdhub-local://doc?path=assets%2Fstep4.png&rev=2")!
        XCTAssertEqual(handler.resolveURL(for: url)?.standardizedFileURL, imageURL.standardizedFileURL)
    }

    func testPreviewBridgeEncodesAuthorizationRevisionInRenderPayload() throws {
        let payload = RenderPayload(
            markdown: "![pic](pic.png)",
            breaks: true,
            enableTOC: false,
            enableLaTeX: false,
            latexConfig: .default,
            authorizationRevision: 3
        )
        let script = try PreviewBridge.encodeRenderScript(payload)
        XCTAssertTrue(script.contains("\"authorizationRevision\":3"))
    }

    @MainActor
    func testCustomizeContextMenuRetargetsImageItemsAndInsertsCopyAddress() {
        let controller = PreviewController()
        let menu = NSMenu()

        let openItem = NSMenuItem(title: "Open Image in New Window", action: nil, keyEquivalent: "")
        openItem.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenImageInNewWindow")
        let saveItem = NSMenuItem(title: "Save Image to \"Downloads\"", action: nil, keyEquivalent: "")
        saveItem.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierDownloadImage")
        let copyItem = NSMenuItem(title: "Copy Image", action: nil, keyEquivalent: "")
        copyItem.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierCopyImage")

        menu.addItem(openItem)
        menu.addItem(saveItem)
        menu.addItem(copyItem)

        controller.customizeContextMenu(menu, at: NSPoint(x: 42, y: 84))

        XCTAssertTrue(openItem.target === controller)
        XCTAssertEqual(openItem.action, #selector(PreviewController.handleContextMenuOpenImage(_:)))
        XCTAssertTrue(saveItem.target === controller)
        XCTAssertEqual(saveItem.title, "Save Image As…")
        XCTAssertEqual(saveItem.action, #selector(PreviewController.handleContextMenuSaveImage(_:)))
        XCTAssertTrue(copyItem.target === controller)
        XCTAssertEqual(copyItem.action, #selector(PreviewController.handleContextMenuCopyImage(_:)))

        XCTAssertEqual(menu.items.count, 4)
        let addressItem = menu.items[3]
        XCTAssertEqual(addressItem.title, "Copy Image Address")
        XCTAssertTrue(addressItem.target === controller)
        XCTAssertEqual(addressItem.action, #selector(PreviewController.handleContextMenuCopyImageAddress(_:)))

        // Non-image menu should remain untouched
        let textMenu = NSMenu()
        let plainCopy = NSMenuItem(title: "Copy", action: nil, keyEquivalent: "")
        plainCopy.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierCopy")
        textMenu.addItem(plainCopy)
        controller.customizeContextMenu(textMenu, at: NSPoint(x: 10, y: 10))
        XCTAssertEqual(textMenu.items.count, 1)
    }

    @MainActor
    func testImageContextMenuActionsForLocalAndDataURLs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("notes")
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1x1 valid PNG
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let pngData = Data(base64Encoded: pngBase64)!
        let imageFile = docDir.appendingPathComponent("pixel.png")
        try pngData.write(to: imageFile)

        let handler = LocalImageSchemeHandler(
            documentDirectoryProvider: { docDir },
            authorizedFoldersProvider: { [] }
        )

        var openedURLs: [URL] = []
        let controller = PreviewController(openExternalURL: { openedURLs.append($0) })
        let webView = PreviewWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        controller.attach(webView: webView, localImageSchemeHandler: handler)

        XCTAssertTrue(webView.uiDelegate === controller)
        XCTAssertTrue(webView.contextMenuHandler === controller)

        let localImageURL = URL(string: "mdhub-local://doc/pixel.png")!
        await controller.openImage(url: localImageURL)
        XCTAssertEqual(openedURLs.last?.standardizedFileURL, imageFile.standardizedFileURL)

        let remoteURL = URL(string: "https://example.com/banner.png")!
        await controller.openImage(url: remoteURL)
        XCTAssertEqual(openedURLs.last, remoteURL)

        let dataURL = URL(string: "data:image/png;base64,\(pngBase64)")!
        await controller.openImage(url: dataURL)
        let tempOpened = try XCTUnwrap(openedURLs.last)
        XCTAssertTrue(tempOpened.isFileURL)
        XCTAssertEqual(tempOpened.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: tempOpened), pngData)
        try? FileManager.default.removeItem(at: tempOpened)

        // Copy image address
        controller.copyImageAddress(url: localImageURL)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), imageFile.path)

        controller.copyImageAddress(url: remoteURL)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), remoteURL.absoluteString)

        // Copy image
        await controller.copyImage(url: localImageURL)
        let copiedImages = NSPasteboard.general.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage]
        XCTAssertEqual(copiedImages?.count, 1)

        // WKUIDelegate createWebViewWith blocks local file / mdhub-local / script window.open (M3)
        // and only opens external http/https/mailto for .linkActivated
        let countBeforeCreate = openedURLs.count
        let localWindowOpen = MockNavigationAction(navigationType: .other, url: localImageURL)
        XCTAssertNil(
            controller.webView(
                webView,
                createWebViewWith: WKWebViewConfiguration(),
                for: localWindowOpen,
                windowFeatures: WKWindowFeatures()
            )
        )
        let fileWindowOpen = MockNavigationAction(
            navigationType: .linkActivated,
            url: URL(fileURLWithPath: "/System/Applications/Calculator.app")
        )
        XCTAssertNil(
            controller.webView(
                webView,
                createWebViewWith: WKWebViewConfiguration(),
                for: fileWindowOpen,
                windowFeatures: WKWindowFeatures()
            )
        )
        let scriptRemoteWindowOpen = MockNavigationAction(navigationType: .other, url: remoteURL)
        XCTAssertNil(
            controller.webView(
                webView,
                createWebViewWith: WKWebViewConfiguration(),
                for: scriptRemoteWindowOpen,
                windowFeatures: WKWindowFeatures()
            )
        )
        XCTAssertEqual(openedURLs.count, countBeforeCreate)

        let userBlankLink = MockNavigationAction(navigationType: .linkActivated, url: remoteURL)
        XCTAssertNil(
            controller.webView(
                webView,
                createWebViewWith: WKWebViewConfiguration(),
                for: userBlankLink,
                windowFeatures: WKWindowFeatures()
            )
        )
        XCTAssertEqual(openedURLs.count, countBeforeCreate + 1)
        XCTAssertEqual(openedURLs.last, remoteURL)

        // M8: openImage blocks file://, non-image data: MIME types, and script-bearing SVG data: URLs
        let countBeforeBlockedOpens = openedURLs.count
        await controller.openImage(url: URL(fileURLWithPath: imageFile.path))
        let htmlDataURL = URL(string: "data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==")!
        await controller.openImage(url: htmlDataURL)
        let rawNoMimeDataURL = URL(string: "data:,hello")!
        await controller.openImage(url: rawNoMimeDataURL)
        let evilSVG = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" onload=\"alert(1)\"></svg>".utf8).base64EncodedString()
        let evilSVGDataURL = URL(string: "data:image/svg+xml;base64,\(evilSVG)")!
        await controller.openImage(url: evilSVGDataURL)
        XCTAssertEqual(openedURLs.count, countBeforeBlockedOpens)

        // Benign SVG data: URL is still allowed
        let cleanSVG = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"></svg>".utf8).base64EncodedString()
        await controller.openImage(url: URL(string: "data:image/svg+xml;base64,\(cleanSVG)")!)
        XCTAssertEqual(openedURLs.count, countBeforeBlockedOpens + 1)
        if let cleanTempSVG = openedURLs.last, cleanTempSVG.isFileURL {
            XCTAssertEqual(cleanTempSVG.pathExtension, "svg")
            try? FileManager.default.removeItem(at: cleanTempSVG)
        }

        // copyImageAddress & copyImage refuse raw file:// and data:text/html
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("SENTINEL", forType: .string)
        controller.copyImageAddress(url: URL(fileURLWithPath: imageFile.path))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "SENTINEL")
        controller.copyImageAddress(url: htmlDataURL)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "SENTINEL")
    }

    func testParseDataURLSupportsBase64AndPercentEncodedPayloads() {
        let base64URL = URL(string: "data:image/png;base64,iVBORw0KGgo=")!
        let parsedBase64 = PreviewController.parseDataURL(base64URL)
        XCTAssertEqual(parsedBase64?.mimeType, "image/png")
        XCTAssertEqual(parsedBase64?.data, Data(base64Encoded: "iVBORw0KGgo="))

        let svgURL = URL(string: "data:image/svg+xml,%3Csvg%3E%3C/svg%3E")!
        let parsedSVG = PreviewController.parseDataURL(svgURL)
        XCTAssertEqual(parsedSVG?.mimeType, "image/svg+xml")
        XCTAssertEqual(String(data: parsedSVG?.data ?? Data(), encoding: .utf8), "<svg></svg>")
    }

    @MainActor
    func testPreviewControllerRendersMermaidDiagramInWebView() async throws {
        let suiteName = "PreviewControllerMermaidTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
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
        let markdown = """
        # Architecture

        ```mermaid
        flowchart LR
            Users["Web Users & Admins\\n(IoTER Portal & Reports)"]
            Schools["99 Schools (Edge)\\n~60,000+ IoT Devices\\n(15-min Telemetry)"]
            EdgeBuf["Edge Gateway Buffer\\nStore-and-Forward\\nPreserves Timestamps\\nControlled Resend"]
            Users --> Schools
            Schools --> EdgeBuf
        ```
        """
        controller.scheduleRender(markdown: markdown, settings: settings)
        await controller.flushRender()

        let svgCount = try await webView.evaluateJavaScript(
            "document.querySelectorAll('#content .mermaid-block svg').length"
        ) as? Int ?? 0
        let sourceLine = try await webView.evaluateJavaScript(
            "document.querySelector('#content .mermaid-block')?.getAttribute('data-source-line')"
        ) as? String

        XCTAssertEqual(svgCount, 1)
        XCTAssertEqual(sourceLine, "3")
    }

    @MainActor
    func testLocalImageSchemeHandlerBlocksNonImageFilesSymlinkDisguisesAndSetsDefensiveHeaders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("notes")
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let secretText = docDir.appendingPathComponent("secret.txt")
        let evilHTML = docDir.appendingPathComponent("evil.html")
        let commandScript = docDir.appendingPathComponent("run.command")
        let noExtFile = docDir.appendingPathComponent("id_rsa")
        let validPNG = docDir.appendingPathComponent("ok.png")
        let validSVG = docDir.appendingPathComponent("diagram.svg")

        try Data("TOP-SECRET-VALUE".utf8).write(to: secretText)
        try Data("<script>alert(1)</script>".utf8).write(to: evilHTML)
        try Data("#!/bin/sh\necho pwn\n".utf8).write(to: commandScript)
        try Data("PRIVATE-KEY".utf8).write(to: noExtFile)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: validPNG)
        try Data("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".utf8).write(to: validSVG)

        // Same-directory symlinks trying to disguise a non-image target or non-image link name
        let disguisedPNG = docDir.appendingPathComponent("disguised.png")
        try FileManager.default.createSymbolicLink(at: disguisedPNG, withDestinationURL: secretText)
        let disguisedTXT = docDir.appendingPathComponent("disguised.txt")
        try FileManager.default.createSymbolicLink(at: disguisedTXT, withDestinationURL: validPNG)

        let handler = LocalImageSchemeHandler(
            documentDirectoryProvider: { docDir },
            authorizedFoldersProvider: { [docDir] }
        )

        XCTAssertNil(handler.resolveURL(for: URL(string: "mdhub-local://doc?path=secret.txt")!))
        XCTAssertNil(handler.resolveURL(for: URL(string: "mdhub-local://doc?path=evil.html")!))
        XCTAssertNil(handler.resolveURL(for: URL(string: "mdhub-local://doc?path=run.command")!))
        XCTAssertNil(handler.resolveURL(for: URL(string: "mdhub-local://doc?path=id_rsa")!))
        XCTAssertNil(handler.resolveURL(for: URL(string: "mdhub-local://doc?path=disguised.png")!))
        XCTAssertNil(handler.resolveURL(for: URL(string: "mdhub-local://doc?path=disguised.txt")!))

        XCTAssertEqual(handler.resolveURL(for: URL(string: "mdhub-local://doc?path=ok.png")!)?.standardizedFileURL, validPNG.standardizedFileURL)
        XCTAssertEqual(handler.resolveURL(for: URL(string: "mdhub-local://doc?path=diagram.svg")!)?.standardizedFileURL, validSVG.standardizedFileURL)

        let webView = WKWebView(frame: .zero)
        let blockedTask = MockURLSchemeTask(url: URL(string: "mdhub-local://doc?path=secret.txt")!)
        handler.webView(webView, start: blockedTask)
        let blockedBody = String(data: blockedTask.receivedData, encoding: .utf8) ?? ""
        XCTAssertFalse(blockedBody.contains("TOP-SECRET-VALUE"))
        XCTAssertTrue(blockedBody.contains("Image unavailable"))

        let okTask = MockURLSchemeTask(url: URL(string: "mdhub-local://doc?path=diagram.svg")!)
        handler.webView(webView, start: okTask)
        let httpResponse = try XCTUnwrap(okTask.response as? HTTPURLResponse)
        XCTAssertEqual(httpResponse.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff")
        let csp = httpResponse.value(forHTTPHeaderField: "Content-Security-Policy") ?? ""
        XCTAssertTrue(csp.contains("sandbox"))
        XCTAssertTrue(csp.contains("default-src 'none'"))
        XCTAssertTrue(csp.contains("frame-ancestors 'none'"))

        // L4: Oversized image files fall back to the unavailable placeholder instead of reading unbounded bytes
        let tinyCapHandler = LocalImageSchemeHandler(
            documentDirectoryProvider: { docDir },
            authorizedFoldersProvider: { [docDir] },
            maxImageFileSizeBytes: 2
        )
        let oversizedTask = MockURLSchemeTask(url: URL(string: "mdhub-local://doc?path=ok.png")!)
        tinyCapHandler.webView(webView, start: oversizedTask)
        let oversizedBody = String(data: oversizedTask.receivedData, encoding: .utf8) ?? ""
        XCTAssertTrue(oversizedBody.contains("Image unavailable"))
    }

    @MainActor
    func testPreviewSanitizesRawHTMLBlocksXSSNavigationAndPreservesGFMFeatures() async throws {
        let suiteName = "PreviewSecurityRegressionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("SECRET-CONTENT".utf8).write(to: root.appendingPathComponent("secret.txt"))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: root.appendingPathComponent("local.png"))

        let settings = AppSettings(userDefaults: defaults)
        settings.enableLaTeX = true

        let controller = PreviewController()
        let config = WKWebViewConfiguration()
        let handler = LocalImageSchemeHandler(
            documentDirectoryProvider: { root },
            authorizedFoldersProvider: { [root] }
        )
        config.setURLSchemeHandler(handler, forURLScheme: LocalImageSchemeHandler.scheme)

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        controller.attach(webView: webView, localImageSchemeHandler: handler)
        controller.loadShellIfNeeded()

        let loadedExpectation = XCTestExpectation(description: "Preview shell loads for security test")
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

        let maliciousAndLegitMarkdown = """
        # Security Check

        <img src=x onerror="window.__xss='img-onerror'">
        <svg onload="window.__xss='svg-onload'"><script>window.__xss='svg-script'</script></svg>
        <script>window.__xss='script-tag'</script>
        <iframe src="mdhub-local://doc?path=secret.txt"></iframe>
        <meta http-equiv="refresh" content="0;url=https://example.com">
        <form action="https://example.com"><input type="password" value="spoof"><button>Login</button></form>
        <style>body { background: url('https://evil.example/leak'); }</style>
        <div id="styled-div" style="background: url(https://evil.example/inline)">Styled text</div>
        <a id="evil-link" href="javascript:window.__xss='js-link'">Evil Link</a>

        | Header | Notes |
        | --- | --- |
        | Cell | First<br>Second |

        - [x] Completed item

        Press <kbd>Cmd</kbd>

        <details><summary>Expand</summary>Details body</details>

        <img id="raw-local" src="local.png" width="240">

        Formula $a^2 + b^2 = c^2$
        """

        controller.scheduleRender(markdown: maliciousAndLegitMarkdown, settings: settings)
        await controller.flushRender()

        _ = try? await webView.evaluateJavaScript("document.getElementById('evil-link')?.click();")
        try? await Task.sleep(nanoseconds: 100_000_000)

        let checkScript = """
        return {
            xss: window.__xss || null,
            currentURL: window.location.href,
            forbiddenCount: document.querySelectorAll('#content script, #content iframe, #content form, #content style, #content meta, #content button').length,
            nonCheckboxInputCount: Array.from(document.querySelectorAll('#content input')).filter(el => el.type !== 'checkbox' || !el.disabled).length,
            checkboxCount: document.querySelectorAll('#content input[type="checkbox"][disabled]').length,
            evilHref: document.getElementById('evil-link')?.getAttribute('href') || null,
            styledAttr: document.getElementById('styled-div')?.getAttribute('style') || null,
            hasTableBr: Boolean(document.querySelector('#content td br')),
            hasKbd: Boolean(document.querySelector('#content kbd')),
            hasDetails: Boolean(document.querySelector('#content details summary')),
            rawLocalSrc: document.getElementById('raw-local')?.getAttribute('src') || null,
            rawLocalWidth: document.getElementById('raw-local')?.getAttribute('width') || null,
            hasMath: Boolean(document.querySelector('#content mjx-container')),
            renderBridgeLocked: (function () {
                const d = Object.getOwnPropertyDescriptor(window, 'renderMarkdown');
                return Boolean(d && d.writable === false && d.configurable === false);
            })()
        };
        """
        let rawSummary = try await webView.callAsyncJavaScript(
            checkScript,
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? [String: Any]
        let summary = try XCTUnwrap(rawSummary)

        XCTAssertTrue(summary["xss"] is NSNull)
        let currentURL = summary["currentURL"] as? String ?? ""
        XCTAssertTrue(currentURL.contains("preview-shell.html"))
        XCTAssertEqual(summary["forbiddenCount"] as? Int, 0)
        XCTAssertEqual(summary["nonCheckboxInputCount"] as? Int, 0)
        XCTAssertEqual(summary["checkboxCount"] as? Int, 1)
        XCTAssertTrue(summary["evilHref"] is NSNull)
        XCTAssertTrue(summary["styledAttr"] is NSNull)
        XCTAssertEqual(summary["hasTableBr"] as? Bool, true)
        XCTAssertEqual(summary["hasKbd"] as? Bool, true)
        XCTAssertEqual(summary["hasDetails"] as? Bool, true)
        XCTAssertEqual(summary["rawLocalSrc"] as? String, "mdhub-local://doc?path=local.png")
        XCTAssertEqual(summary["rawLocalWidth"] as? String, "240")
        XCTAssertEqual(summary["hasMath"] as? Bool, true)
        XCTAssertEqual(summary["renderBridgeLocked"] as? Bool, true)
    }

    @MainActor
    func testRemoteImagesDefaultDisabledOnlyHTTPSAllowedWhenEnabledAndPlainHTTPBlocked() async throws {
        let suiteName = "PreviewRemoteImagePolicyTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        XCTAssertFalse(settings.allowRemoteImages)

        let controller = PreviewController()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        controller.attach(webView: webView)
        controller.loadShellIfNeeded()

        let loadedExpectation = XCTestExpectation(description: "Preview shell loads for remote image policy test")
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

        let markdown = """
        ![HTTPS MD](https://example.invalid/md.png)

        ![HTTP MD](http://example.invalid/plain.png)

        <img id="raw-https" src="https://example.invalid/raw.png" alt="Raw HTTPS">
        <img id="raw-http" src="http://example.invalid/raw-plain.png" alt="Raw HTTP">
        """

        // 1. Default (allowRemoteImages == false): neither https:// nor http:// has a src attribute
        controller.scheduleRender(markdown: markdown, settings: settings)
        await controller.flushRender()

        let inspectScript = """
        const imgs = Array.from(document.querySelectorAll('#content img'));
        return {
            csp: document.querySelector('meta[http-equiv="Content-Security-Policy"]')?.getAttribute('content') || '',
            items: imgs.map(el => ({
                alt: el.getAttribute('alt') || '',
                src: el.getAttribute('src'),
                blocked: el.getAttribute('data-remote-blocked')
            }))
        };
        """

        let rawDisabled = try await webView.callAsyncJavaScript(
            inspectScript,
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? [String: Any]
        let disabledResult = try XCTUnwrap(rawDisabled)
        let csp = disabledResult["csp"] as? String ?? ""
        XCTAssertTrue(csp.contains("img-src mdhub-local: data: https:;"))
        XCTAssertFalse(csp.contains("http:;"))

        let disabledItems = try XCTUnwrap(disabledResult["items"] as? [[String: Any]])
        XCTAssertEqual(disabledItems.count, 4)
        for item in disabledItems {
            XCTAssertTrue(item["src"] is NSNull, "Expected no src when remote images disabled, got \(item)")
            XCTAssertEqual(item["blocked"] as? String, "true")
        }

        // 2. Opt-in (allowRemoteImages == true): https:// is allowed, plaintext http:// remains blocked
        settings.allowRemoteImages = true
        controller.scheduleRender(markdown: markdown, settings: settings)
        await controller.flushRender()

        let rawEnabled = try await webView.callAsyncJavaScript(
            inspectScript,
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? [String: Any]
        let enabledResult = try XCTUnwrap(rawEnabled)
        let enabledItems = try XCTUnwrap(enabledResult["items"] as? [[String: Any]])
        XCTAssertEqual(enabledItems.count, 4)

        let byAlt = Dictionary(uniqueKeysWithValues: enabledItems.compactMap { dict -> (String, [String: Any])? in
            guard let alt = dict["alt"] as? String else { return nil }
            return (alt, dict)
        })

        XCTAssertEqual(byAlt["HTTPS MD"]?["src"] as? String, "https://example.invalid/md.png")
        XCTAssertTrue(byAlt["HTTPS MD"]?["blocked"] is NSNull)
        XCTAssertEqual(byAlt["Raw HTTPS"]?["src"] as? String, "https://example.invalid/raw.png")
        XCTAssertTrue(byAlt["Raw HTTPS"]?["blocked"] is NSNull)

        XCTAssertTrue(byAlt["HTTP MD"]?["src"] is NSNull)
        XCTAssertEqual(byAlt["HTTP MD"]?["blocked"] as? String, "true")
        XCTAssertTrue(byAlt["Raw HTTP"]?["src"] is NSNull)
        XCTAssertEqual(byAlt["Raw HTTP"]?["blocked"] as? String, "true")
    }

    @MainActor
    func testMathJaxDisablesHTMLAndRequirePackagesWhileRenderingStandardLaTeX() async throws {
        let suiteName = "PreviewMathJaxHardeningTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        settings.enableLaTeX = true

        let controller = PreviewController()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        controller.attach(webView: webView)
        controller.loadShellIfNeeded()

        let loadedExpectation = XCTestExpectation(description: "Preview shell loads for MathJax test")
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

        let markdown = """
        Regular math: $x^2 + \\frac{1}{2}$

        Blocked HTML macros: $\\href{javascript:alert(1)}{click}$ and $\\style{color:red}{styled}$ and $\\class{evil}{cls}$ and $\\require{html}$
        """
        controller.scheduleRender(markdown: markdown, settings: settings)
        await controller.flushRender()

        let checkScript = """
        return {
            mjxCount: document.querySelectorAll('#content mjx-container').length,
            hrefAnchorsInMath: document.querySelectorAll('#content mjx-container a, #content mjx-container [href], #content mjx-container [xlink\\\\:href]').length,
            evilClassCount: document.querySelectorAll('#content mjx-container .evil').length,
            redStyleCount: Array.from(document.querySelectorAll('#content mjx-container [style]')).filter(el => (el.getAttribute('style') || '').includes('color:red')).length
        };
        """
        let rawResult = try await webView.callAsyncJavaScript(
            checkScript,
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? [String: Any]
        let result = try XCTUnwrap(rawResult)

        XCTAssertGreaterThanOrEqual(result["mjxCount"] as? Int ?? 0, 1)
        XCTAssertEqual(result["hrefAnchorsInMath"] as? Int, 0)
        XCTAssertEqual(result["evilClassCount"] as? Int, 0)
        XCTAssertEqual(result["redStyleCount"] as? Int, 0)
    }

    func testBundledVendorJSManifestMatchesSHA256Checksums() throws {
        struct VendorManifest: Decodable {
            struct Library: Decodable {
                let name: String
                let version: String
                let file: String
                let sha256: String
            }
            let schemaVersion: Int
            let libraries: [Library]
        }

        let bundle = Bundle(for: AppSettings.self)
        let manifestURL = try XCTUnwrap(
            bundle.url(forResource: "vendor-manifest", withExtension: "json", subdirectory: "JS")
                ?? bundle.url(forResource: "vendor-manifest", withExtension: "json")
        )
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(VendorManifest.self, from: manifestData)

        XCTAssertEqual(manifest.schemaVersion, 1)
        XCTAssertEqual(manifest.libraries.count, 5)

        for lib in manifest.libraries {
            let fileName = (lib.file as NSString).deletingPathExtension
            let ext = (lib.file as NSString).pathExtension
            let fileURL = try XCTUnwrap(
                bundle.url(forResource: fileName, withExtension: ext, subdirectory: "JS")
                    ?? bundle.url(forResource: fileName, withExtension: ext),
                "Missing bundled JS asset: \(lib.file)"
            )
            let data = try Data(contentsOf: fileURL)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(digest, lib.sha256, "SHA-256 mismatch for \(lib.name) (\(lib.file))")
        }
    }
}
