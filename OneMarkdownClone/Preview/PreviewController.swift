import AppKit
import Combine
import Foundation
import WebKit

@MainActor
final class PreviewController: NSObject, ObservableObject, WKNavigationDelegate {
    weak var webView: WKWebView?
    @Published private(set) var isShellLoaded: Bool = false

    private let themeManager: ThemeManager
    private let openExternalURL: (URL) -> Void
    private let debounceNanoseconds: UInt64 = 100_000_000

    private var hasInitiatedShellLoad = false
    private var loadedShellURL: URL?
    private var pendingRenderPayload: RenderPayload?
    private var pendingThemePayload: ThemeStylePayload?
    private var pendingScrollTarget: (line: Int, progress: Double)?
    private var debounceTask: Task<Void, Never>?
    private var activeRenderTask: Task<Void, Never>?

    init(
        themeManager: ThemeManager = .shared,
        openExternalURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.themeManager = themeManager
        self.openExternalURL = openExternalURL
        super.init()
    }

    deinit {
        debounceTask?.cancel()
        activeRenderTask?.cancel()
    }

    func attach(webView: WKWebView) {
        if self.webView !== webView {
            debounceTask?.cancel()
            debounceTask = nil
            activeRenderTask?.cancel()
            activeRenderTask = nil
            hasInitiatedShellLoad = false
            isShellLoaded = false
            loadedShellURL = nil
        }
        self.webView = webView
        webView.navigationDelegate = self
    }

    func loadShellIfNeeded() {
        guard !hasInitiatedShellLoad, let webView else { return }
        guard let shellURL = resolvePreviewShellURL() else { return }

        hasInitiatedShellLoad = true
        isShellLoaded = false
        loadedShellURL = shellURL
        webView.loadFileURL(shellURL, allowingReadAccessTo: shellURL.deletingLastPathComponent())
    }

    func scheduleRender(markdown: String, settings: AppSettings) {
        let payload = RenderPayload(
            markdown: markdown,
            breaks: settings.singleNewlineBreaks,
            enableTOC: settings.enableTOC,
            enableLaTeX: settings.enableLaTeX,
            latexConfig: settings.latexConfig,
            authorizationRevision: settings.authorizationRevision
        )
        pendingRenderPayload = payload
        debounceTask?.cancel()

        guard isShellLoaded else { return }

        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: self?.debounceNanoseconds ?? 100_000_000)
            guard !Task.isCancelled else { return }
            await self?.executePendingRender()
        }
    }

    func applyThemeAndLayout(settings: AppSettings) {
        let theme = themeManager.theme(withID: settings.selectedThemeID)
        let payload = ThemeStylePayload(
            themeCSS: theme.css,
            codeFontName: settings.fontName,
            fontSize: settings.previewFontSize,
            lineSpacing: settings.lineSpacing,
            textInsets: settings.textInsets,
            lineWidth: settings.lineWidth
        )
        pendingThemePayload = payload

        if isShellLoaded {
            applyPendingThemeIfNeeded()
        }
    }

    func syncScroll(line: Int, progress: Double) {
        guard isShellLoaded, let webView else {
            pendingScrollTarget = (line, progress)
            return
        }
        pendingScrollTarget = nil
        let script = PreviewBridge.scrollSyncScript(line: line, progress: progress)
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func deferScrollSync(line: Int, progress: Double) {
        pendingScrollTarget = (line, progress)
        if isShellLoaded,
           debounceTask == nil,
           activeRenderTask == nil,
           pendingRenderPayload == nil {
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self,
                      self.debounceTask == nil,
                      self.activeRenderTask == nil,
                      self.pendingRenderPayload == nil,
                      let target = self.pendingScrollTarget else {
                    return
                }
                self.syncScroll(line: target.line, progress: target.progress)
            }
        }
    }

    func flushRender() async {
        debounceTask?.cancel()
        debounceTask = nil

        guard isShellLoaded else { return }

        applyPendingThemeIfNeeded()

        if let inFlight = activeRenderTask {
            await inFlight.value
        }

        while pendingRenderPayload != nil {
            await executePendingRender()
        }

        if let pendingScroll = pendingScrollTarget {
            syncScroll(line: pendingScroll.line, progress: pendingScroll.progress)
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        isShellLoaded = true
        applyPendingThemeIfNeeded()

        if pendingRenderPayload != nil {
            debounceTask?.cancel()
            debounceTask = nil
            Task { [weak self] in
                await self?.executePendingRender()
                if let pendingScroll = self?.pendingScrollTarget {
                    self?.syncScroll(line: pendingScroll.line, progress: pendingScroll.progress)
                }
            }
        } else if let pendingScroll = pendingScrollTarget {
            syncScroll(line: pendingScroll.line, progress: pendingScroll.progress)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let policy = navigationPolicy(
            for: navigationAction.navigationType,
            url: navigationAction.request.url,
            currentShellURL: webView.url ?? loadedShellURL
        )
        decisionHandler(policy)
    }

    func navigationPolicy(
        for navigationType: WKNavigationType,
        url: URL?,
        currentShellURL: URL?
    ) -> WKNavigationActionPolicy {
        guard let url else {
            return .allow
        }

        if navigationType == .linkActivated {
            if let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" || scheme == "mailto" {
                openExternalURL(url)
                return .cancel
            }
            if isSameDocumentFragmentNavigation(url, currentShellURL: currentShellURL) {
                return .allow
            }
            return .cancel
        }

        return .allow
    }

    private func isSameDocumentFragmentNavigation(_ url: URL, currentShellURL: URL?) -> Bool {
        guard url.fragment != nil else { return false }
        let shellURL = currentShellURL ?? loadedShellURL ?? resolvePreviewShellURL()
        guard let shellURL else { return false }

        var targetComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var shellComponents = URLComponents(url: shellURL, resolvingAgainstBaseURL: false)
        targetComponents?.fragment = nil
        shellComponents?.fragment = nil

        guard let targetBase = targetComponents?.url,
              let shellBase = shellComponents?.url,
              targetBase.isFileURL,
              shellBase.isFileURL else {
            return false
        }

        return targetBase.standardizedFileURL.resolvingSymlinksInPath().path
            == shellBase.standardizedFileURL.resolvingSymlinksInPath().path
    }

    // MARK: - Private

    private func applyPendingThemeIfNeeded() {
        guard isShellLoaded,
              let webView,
              let payload = pendingThemePayload,
              let script = try? PreviewBridge.encodeThemeScript(payload) else {
            return
        }
        pendingThemePayload = nil
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func executePendingRender() async {
        if let inFlight = activeRenderTask {
            await inFlight.value
        }

        guard isShellLoaded,
              let webView,
              let payload = pendingRenderPayload else {
            return
        }
        pendingRenderPayload = nil

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let json = try PreviewBridge.encodeJSON(payload)
                _ = try await webView.callAsyncJavaScript(
                    "return await window.renderMarkdown(JSON.parse(payloadJSON));",
                    arguments: ["payloadJSON": json],
                    in: nil,
                    contentWorld: .page
                )
            } catch {
                // Keep controller resilient if WebView is torn down mid-render
            }
            if !Task.isCancelled, self.webView === webView {
                self.activeRenderTask = nil
            }
        }

        activeRenderTask = task
        await task.value

        if !Task.isCancelled,
           self.webView === webView,
           self.pendingRenderPayload == nil,
           let pendingScroll = self.pendingScrollTarget {
            syncScroll(line: pendingScroll.line, progress: pendingScroll.progress)
        }
    }

    private func resolvePreviewShellURL() -> URL? {
        let bundles = [Bundle.main, Bundle(for: PreviewController.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: "preview-shell", withExtension: "html")
                ?? bundle.url(forResource: "preview-shell", withExtension: "html", subdirectory: "Resources") {
                return url
            }
        }
        return nil
    }
}
