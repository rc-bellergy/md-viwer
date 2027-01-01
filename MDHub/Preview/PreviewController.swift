import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import WebKit

@MainActor
final class PreviewController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, NSMenuItemValidation {
    weak var webView: WKWebView?
    @Published private(set) var isShellLoaded: Bool = false
    @Published private(set) var sanitizationRevision: UInt64 = 0

    private static let clearConfidentialDOMScript = "(function() { if (window.renderMarkdown) { const t = document.getElementById('toc'); if (t) { t.innerHTML = ''; t.hidden = true; } const c = document.getElementById('content'); if (c) { c.innerHTML = ''; c.className = 'mdhub-no-math'; } window.scrollTo(0, 0); } return true; })();"

    private let themeManager: ThemeManager
    private let openExternalURL: (URL) -> Void
    private let debounceNanoseconds: UInt64 = 100_000_000

    private var localImageSchemeHandler: LocalImageSchemeHandler?
    private var lastContextMenuPoint: NSPoint?
    private var hasInitiatedShellLoad = false
    private var loadedShellURL: URL?
    private var pendingRenderPayload: RenderPayload?
    private var pendingThemePayload: ThemeStylePayload?
    private var pendingScrollTarget: (line: Int, progress: Double)?
    private var debounceTask: Task<Void, Never>?
    private var activeRenderTask: Task<Void, Never>?
    private var renderGeneration: UInt64 = 0
    private var activeRenderGeneration: UInt64 = 0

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

    func attach(webView: WKWebView, localImageSchemeHandler: LocalImageSchemeHandler? = nil) {
        if self.webView !== webView {
            renderGeneration &+= 1
            debounceTask?.cancel()
            debounceTask = nil
            activeRenderTask?.cancel()
            activeRenderTask = nil
            lastContextMenuPoint = nil
            hasInitiatedShellLoad = false
            if isShellLoaded {
                isShellLoaded = false
            }
            loadedShellURL = nil
        }
        self.webView = webView
        self.localImageSchemeHandler = localImageSchemeHandler
        webView.navigationDelegate = self
        webView.uiDelegate = self
        if let previewWebView = webView as? PreviewWebView {
            previewWebView.contextMenuHandler = self
        }
    }

    func loadShellIfNeeded() {
        guard !hasInitiatedShellLoad, let webView else { return }
        guard let shellURL = resolvePreviewShellURL() else { return }

        hasInitiatedShellLoad = true
        if isShellLoaded {
            isShellLoaded = false
        }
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
            authorizationRevision: settings.authorizationRevision,
            allowRemoteImages: settings.allowRemoteImages
        )
        renderGeneration &+= 1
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
            let generation = renderGeneration
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self,
                      self.renderGeneration == generation,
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

    func clearConfidentialContentImmediately() {
        renderGeneration &+= 1
        sanitizationRevision &+= 1
        let clearGeneration = renderGeneration
        debounceTask?.cancel()
        debounceTask = nil
        let inFlight = activeRenderTask
        inFlight?.cancel()
        pendingRenderPayload = nil
        pendingScrollTarget = nil
        lastContextMenuPoint = nil

        guard let webView else { return }
        webView.evaluateJavaScript(Self.clearConfidentialDOMScript, completionHandler: nil)

        if let inFlight {
            Task { @MainActor [weak self, weak webView] in
                await inFlight.value
                guard let self,
                      let webView,
                      self.webView === webView,
                      self.renderGeneration == clearGeneration else {
                    return
                }
                _ = try? await webView.evaluateJavaScript(Self.clearConfidentialDOMScript)
            }
        }
    }

    func clearConfidentialContent() async {
        renderGeneration &+= 1
        sanitizationRevision &+= 1
        let clearGeneration = renderGeneration
        debounceTask?.cancel()
        debounceTask = nil
        let inFlight = activeRenderTask
        inFlight?.cancel()
        pendingRenderPayload = nil
        pendingScrollTarget = nil
        lastContextMenuPoint = nil

        if let inFlight {
            await inFlight.value
        }

        guard let webView,
              self.webView === webView,
              self.renderGeneration == clearGeneration else {
            return
        }
        _ = try? await webView.evaluateJavaScript(Self.clearConfidentialDOMScript)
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
            let generation = renderGeneration
            Task { [weak self] in
                await self?.executePendingRender()
                guard let self, self.renderGeneration == generation else { return }
                if let pendingScroll = self.pendingScrollTarget {
                    self.syncScroll(line: pendingScroll.line, progress: pendingScroll.progress)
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
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? false
        let policy = navigationPolicy(
            for: navigationAction.navigationType,
            url: navigationAction.request.url,
            isMainFrame: isMainFrame,
            currentShellURL: webView.url ?? loadedShellURL
        )
        decisionHandler(policy)
    }

    func navigationPolicy(
        for navigationType: WKNavigationType,
        url: URL?,
        isMainFrame: Bool = true,
        currentShellURL: URL?
    ) -> WKNavigationActionPolicy {
        guard let url else {
            return .cancel
        }

        if navigationType == .linkActivated {
            if let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" || scheme == "mailto" {
                openExternalURL(url)
                return .cancel
            }
            if isMainFrame, isSameDocumentFragmentNavigation(url, currentShellURL: currentShellURL) {
                return .allow
            }
            return .cancel
        }

        guard isMainFrame else {
            return .cancel
        }

        if navigationType == .other {
            if isPreviewShellFileURL(url, currentShellURL: currentShellURL) {
                return .allow
            }
            if isSameDocumentFragmentNavigation(url, currentShellURL: currentShellURL) {
                return .allow
            }
        }

        return .cancel
    }

    private func isPreviewShellFileURL(_ url: URL, currentShellURL: URL?) -> Bool {
        guard url.isFileURL else { return false }
        let shellURL = currentShellURL ?? loadedShellURL ?? resolvePreviewShellURL()
        guard let shellURL, shellURL.isFileURL else { return false }

        let targetComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard targetComponents?.query == nil, targetComponents?.fragment == nil else {
            return false
        }

        return url.standardizedFileURL.resolvingSymlinksInPath().path
            == shellURL.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func isSameDocumentFragmentNavigation(_ url: URL, currentShellURL: URL?) -> Bool {
        guard url.fragment != nil else { return false }
        let shellURL = currentShellURL ?? loadedShellURL ?? resolvePreviewShellURL()
        guard let shellURL else { return false }

        var targetComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var shellComponents = URLComponents(url: shellURL, resolvingAgainstBaseURL: false)
        guard targetComponents?.query == shellComponents?.query else {
            return false
        }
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

    func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        download.delegate = self
    }

    func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        download.delegate = self
    }

    // MARK: - WKUIDelegate

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" || scheme == "mailto" {
            openExternalURL(url)
        }
        return nil
    }

    // MARK: - WKDownloadDelegate

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let fallbackName = suggestedFilename.isEmpty ? "image" : suggestedFilename
        Task { @MainActor [weak self] in
            let destination = await self?.promptSavePanel(
                suggestedFilename: fallbackName,
                fileExtension: (fallbackName as NSString).pathExtension
            )
            completionHandler(destination)
        }
    }

    // MARK: - Image Context Menu

    private static let openImageIdentifier = "WKMenuItemIdentifierOpenImageInNewWindow"
    private static let downloadImageIdentifier = "WKMenuItemIdentifierDownloadImage"
    private static let copyImageIdentifier = "WKMenuItemIdentifierCopyImage"
    private static let copyImageAddressIdentifier = "MDHubMenuItemCopyImageAddress"

    func customizeContextMenu(_ menu: NSMenu, at cssPoint: NSPoint) {
        lastContextMenuPoint = cssPoint
        var hasImageItem = false
        var insertAddressIndex: Int?

        for (index, item) in menu.items.enumerated() {
            switch item.identifier?.rawValue {
            case Self.openImageIdentifier:
                item.target = self
                item.action = #selector(handleContextMenuOpenImage(_:))
                hasImageItem = true
            case Self.downloadImageIdentifier:
                item.title = "Save Image As…"
                item.target = self
                item.action = #selector(handleContextMenuSaveImage(_:))
                hasImageItem = true
            case Self.copyImageIdentifier:
                item.target = self
                item.action = #selector(handleContextMenuCopyImage(_:))
                hasImageItem = true
                insertAddressIndex = index + 1
            default:
                break
            }
        }

        if hasImageItem,
           !menu.items.contains(where: { $0.identifier?.rawValue == Self.copyImageAddressIdentifier }) {
            let copyAddressItem = NSMenuItem(
                title: "Copy Image Address",
                action: #selector(handleContextMenuCopyImageAddress(_:)),
                keyEquivalent: ""
            )
            copyAddressItem.target = self
            copyAddressItem.identifier = NSUserInterfaceItemIdentifier(Self.copyImageAddressIdentifier)
            let insertionIndex = min(insertAddressIndex ?? menu.items.count, menu.items.count)
            menu.insertItem(copyAddressItem, at: insertionIndex)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(handleContextMenuOpenImage(_:)),
             #selector(handleContextMenuSaveImage(_:)),
             #selector(handleContextMenuCopyImage(_:)),
             #selector(handleContextMenuCopyImageAddress(_:)):
            return true
        default:
            return true
        }
    }

    @objc func handleContextMenuOpenImage(_ sender: NSMenuItem) {
        performImageAction { [weak self] info in
            guard let self, let url = URL(string: info.src) else {
                NSSound.beep()
                return
            }
            await self.openImage(url: url)
        }
    }

    @objc func handleContextMenuSaveImage(_ sender: NSMenuItem) {
        performImageAction { [weak self] info in
            guard let self, let url = URL(string: info.src) else {
                NSSound.beep()
                return
            }
            await self.saveImage(url: url, alt: info.alt)
        }
    }

    @objc func handleContextMenuCopyImage(_ sender: NSMenuItem) {
        performImageAction { [weak self] info in
            guard let self, let url = URL(string: info.src) else {
                NSSound.beep()
                return
            }
            await self.copyImage(url: url)
        }
    }

    @objc func handleContextMenuCopyImageAddress(_ sender: NSMenuItem) {
        performImageAction { [weak self] info in
            guard let self, let url = URL(string: info.src) else {
                NSSound.beep()
                return
            }
            self.copyImageAddress(url: url)
        }
    }

    func openImage(url: URL) async {
        let scheme = url.scheme?.lowercased()
        if scheme == "data" {
            guard let parsed = Self.parseDataURL(url),
                  let ext = Self.supportedImageExtension(forMIMEType: parsed.mimeType) else {
                NSSound.beep()
                return
            }
            if ext == "svg", Self.svgContainsActiveContent(parsed.data) {
                NSSound.beep()
                return
            }
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("MDHub-Image-\(UUID().uuidString).\(ext)")
            do {
                try parsed.data.write(to: tempURL, options: .atomic)
                openExternalURL(tempURL)
            } catch {
                NSSound.beep()
            }
            return
        }

        if scheme == "mailto" {
            NSSound.beep()
            return
        }

        if !openURLInExternalApp(url) {
            NSSound.beep()
        }
    }

    func saveImage(url: URL, alt: String = "") async {
        guard let loaded = await loadImageData(for: url, alt: alt) else {
            NSSound.beep()
            return
        }
        guard let destinationURL = await promptSavePanel(
            suggestedFilename: loaded.suggestedFilename,
            fileExtension: loaded.fileExtension
        ) else {
            return
        }
        do {
            try loaded.data.write(to: destinationURL, options: .atomic)
        } catch {
            NSSound.beep()
        }
    }

    func copyImage(url: URL) async {
        guard let loaded = await loadImageData(for: url, alt: "") else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if let image = NSImage(data: loaded.data) {
            pasteboard.writeObjects([image])
        } else if let ext = loaded.fileExtension,
                  let utType = UTType(filenameExtension: ext) {
            pasteboard.setData(loaded.data, forType: NSPasteboard.PasteboardType(utType.identifier))
        } else {
            NSSound.beep()
        }
    }

    func copyImageAddress(url: URL) {
        let scheme = url.scheme?.lowercased()
        let address: String
        if scheme == LocalImageSchemeHandler.scheme {
            guard let resolved = localImageSchemeHandler?.resolveURL(for: url) else {
                NSSound.beep()
                return
            }
            address = resolved.path
        } else if scheme == "https" || scheme == "http" {
            address = url.absoluteString
        } else if scheme == "data" {
            guard let parsed = Self.parseDataURL(url),
                  Self.supportedImageExtension(forMIMEType: parsed.mimeType) != nil else {
                NSSound.beep()
                return
            }
            address = url.absoluteString
        } else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(address, forType: .string)
    }

    @discardableResult
    private func openURLInExternalApp(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == LocalImageSchemeHandler.scheme {
            guard let resolved = localImageSchemeHandler?.resolveURL(for: url) else {
                return false
            }
            openExternalURL(resolved)
            return true
        }
        if scheme == "http" || scheme == "https" || scheme == "mailto" {
            openExternalURL(url)
            return true
        }
        return false
    }

    private func performImageAction(_ body: @escaping @MainActor ((src: String, alt: String)) async -> Void) {
        guard let point = lastContextMenuPoint else {
            NSSound.beep()
            return
        }
        Task { @MainActor [weak self] in
            guard let self, let info = await self.fetchImageInfo(at: point) else {
                NSSound.beep()
                return
            }
            await body(info)
        }
    }

    private func fetchImageInfo(at cssPoint: NSPoint) async -> (src: String, alt: String)? {
        guard let webView else { return nil }
        let script = """
        const el = document.elementFromPoint(x, y);
        if (!el) return null;
        const img = (el.tagName && el.tagName.toLowerCase() === 'img') ? el : (el.closest ? el.closest('img') : null);
        if (!img) return null;
        return {
            src: img.currentSrc || img.getAttribute('src') || img.src || '',
            alt: img.getAttribute('alt') || ''
        };
        """
        guard let result = try? await webView.callAsyncJavaScript(
            script,
            arguments: ["x": cssPoint.x, "y": cssPoint.y],
            in: nil,
            contentWorld: .page
        ) as? [String: Any],
        let src = result["src"] as? String,
        !src.isEmpty else {
            return nil
        }
        let alt = result["alt"] as? String ?? ""
        return (src: src, alt: alt)
    }

    private func loadImageData(
        for url: URL,
        alt: String
    ) async -> (data: Data, suggestedFilename: String, fileExtension: String?)? {
        let scheme = url.scheme?.lowercased()
        if scheme == LocalImageSchemeHandler.scheme {
            guard let fileURL = localImageSchemeHandler?.resolveURL(for: url) else {
                return nil
            }
            let canonicalURL = fileURL.resolvingSymlinksInPath()
            if let fileSize = (try? canonicalURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
               fileSize > LocalImageSchemeHandler.maxImageFileSizeBytes {
                return nil
            }
            guard let data = try? Data(contentsOf: canonicalURL),
                  data.count <= LocalImageSchemeHandler.maxImageFileSizeBytes else {
                return nil
            }
            let ext = fileURL.pathExtension.isEmpty ? nil : fileURL.pathExtension
            return (data, fileURL.lastPathComponent, ext)
        }

        if scheme == "data" {
            guard let parsed = Self.parseDataURL(url),
                  parsed.data.count <= LocalImageSchemeHandler.maxImageFileSizeBytes,
                  let ext = Self.supportedImageExtension(forMIMEType: parsed.mimeType) else {
                return nil
            }
            let base = Self.sanitizedFilenameBase(alt, fallback: "image")
            return (parsed.data, "\(base).\(ext)", ext)
        }

        if scheme == "https" {
            let maxRemoteImageBytes = 32 * 1024 * 1024
            guard let (bytes, response) = try? await URLSession.shared.bytes(from: url) else {
                return nil
            }
            if let httpResponse = response as? HTTPURLResponse,
               !(200..<300).contains(httpResponse.statusCode) {
                return nil
            }
            if response.expectedContentLength > Int64(maxRemoteImageBytes) {
                return nil
            }
            var data = Data()
            if response.expectedContentLength > 0 {
                data.reserveCapacity(min(Int(response.expectedContentLength), 256 * 1024))
            }
            do {
                for try await byte in bytes {
                    if data.count >= maxRemoteImageBytes {
                        return nil
                    }
                    data.append(byte)
                }
            } catch {
                return nil
            }
            let rawName = response.suggestedFilename ?? url.lastPathComponent
            let cleanName = (rawName.isEmpty || rawName == "/") ? "image" : (rawName as NSString).lastPathComponent
            let extFromName = (cleanName as NSString).pathExtension
            let validExtFromName: String? = (!extFromName.isEmpty
                && LocalImageSchemeHandler.supportedImageMIMEType(for: URL(fileURLWithPath: "x.\(extFromName)")) != nil)
                ? extFromName.lowercased()
                : nil
            let extFromMime = Self.supportedImageExtension(forMIMEType: response.mimeType)
            guard let finalExt = extFromMime ?? validExtFromName else {
                return nil
            }
            let basePart = (cleanName as NSString).deletingPathExtension
            let safeBase = Self.sanitizedFilenameBase(basePart, fallback: "image")
            return (data, "\(safeBase).\(finalExt)", finalExt)
        }

        return nil
    }

    private func promptSavePanel(suggestedFilename: String, fileExtension: String?) async -> URL? {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = "Save Image"
        panel.prompt = "Save"
        panel.nameFieldStringValue = suggestedFilename
        if let fileExtension, !fileExtension.isEmpty,
           let utType = UTType(filenameExtension: fileExtension) {
            panel.allowedContentTypes = [utType]
        }

        let response: NSApplication.ModalResponse
        if let window = webView?.window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        return response == .OK ? panel.url : nil
    }

    nonisolated static func parseDataURL(_ url: URL) -> (data: Data, mimeType: String?)? {
        let raw = url.absoluteString
        guard raw.lowercased().hasPrefix("data:") else { return nil }
        let afterScheme = String(raw.dropFirst(5))
        guard let commaIndex = afterScheme.firstIndex(of: ",") else { return nil }

        let header = String(afterScheme[..<commaIndex])
        let payload = String(afterScheme[afterScheme.index(after: commaIndex)...])
        let parts = header.split(separator: ";").map(String.init)
        let mimeType = parts.first(where: { $0.contains("/") })
        let isBase64 = parts.contains { $0.caseInsensitiveCompare("base64") == .orderedSame }

        if isBase64 {
            guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) else {
                return nil
            }
            return (data, mimeType)
        }
        guard let decoded = payload.removingPercentEncoding else { return nil }
        return (Data(decoded.utf8), mimeType)
    }

    nonisolated static func supportedImageExtension(forMIMEType mimeType: String?) -> String? {
        guard let normalized = mimeType?
            .lowercased()
            .split(separator: ";")
            .first
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) else {
            return nil
        }
        switch normalized {
        case "image/png": return "png"
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/svg+xml": return "svg"
        case "image/bmp", "image/x-ms-bmp": return "bmp"
        case "image/tiff": return "tiff"
        case "image/x-icon", "image/vnd.microsoft.icon": return "ico"
        case "image/heic": return "heic"
        case "image/heif": return "heif"
        case "image/avif": return "avif"
        default:
            return nil
        }
    }

    nonisolated private static func svgContainsActiveContent(_ data: Data) -> Bool {
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        if text.isEmpty {
            return true
        }
        let pattern = #"<\s*script\b|<\s*foreignobject\b|javascript\s*:|\bon[a-z]+\s*="#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func sanitizedFilenameBase(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let cleaned = trimmed.replacingOccurrences(
            of: "[^A-Za-z0-9._-]+",
            with: "-",
            options: .regularExpression
        ).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return cleaned.isEmpty ? fallback : cleaned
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
        let taskGeneration = renderGeneration
        activeRenderGeneration = taskGeneration

        let task = Task { [weak self] in
            guard let self else { return }
            if !Task.isCancelled,
               self.renderGeneration == taskGeneration,
               self.webView === webView {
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
            }
            if self.activeRenderGeneration == taskGeneration, self.webView === webView {
                self.activeRenderTask = nil
            }
        }

        activeRenderTask = task
        await task.value

        if !Task.isCancelled,
           self.renderGeneration == taskGeneration,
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
