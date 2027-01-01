import AppKit
import SwiftUI
import WebKit

struct MarkdownPreviewView: NSViewRepresentable {
    let markdown: String
    let documentURL: URL?
    var workspaceRootURL: URL? = nil
    let isPaused: Bool
    @ObservedObject var settings: AppSettings
    @ObservedObject var controller: PreviewController

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        makeConfiguredWebView(coordinator: context.coordinator)
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        updateConfiguredWebView(webView, coordinator: context.coordinator)
    }

    func makeConfiguredWebView(coordinator: Coordinator) -> WKWebView {
        coordinator.documentDirectory = documentURL?.deletingLastPathComponent().standardizedFileURL
        coordinator.authorizedFolders = settings.effectiveAuthorizedFolders(including: workspaceRootURL)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let schemeHandler = LocalImageSchemeHandler(
            documentDirectoryProvider: { [weak coordinator] in
                coordinator?.documentDirectory
            },
            authorizedFoldersProvider: { [weak coordinator] in
                coordinator?.authorizedFolders ?? []
            }
        )
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: LocalImageSchemeHandler.scheme)

        let webView = PreviewWebView(frame: .zero, configuration: configuration)
        webView.underPageBackgroundColor = .clear

        controller.attach(webView: webView, localImageSchemeHandler: schemeHandler)
        controller.loadShellIfNeeded()
        syncControllerState(coordinator: coordinator, force: true)
        return webView
    }

    func updateConfiguredWebView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.documentDirectory = documentURL?.deletingLastPathComponent().standardizedFileURL
        coordinator.authorizedFolders = settings.effectiveAuthorizedFolders(including: workspaceRootURL)
        syncControllerState(coordinator: coordinator, force: false)
    }

    private func syncControllerState(coordinator: Coordinator, force: Bool) {
        let themeSignature = ThemeSignature(
            selectedThemeID: settings.selectedThemeID,
            fontName: settings.fontName,
            fontSize: settings.previewFontSize,
            lineSpacing: settings.lineSpacing,
            textInsets: settings.textInsets,
            lineWidth: settings.lineWidth
        )

        if force || coordinator.lastThemeSignature != themeSignature {
            coordinator.lastThemeSignature = themeSignature
            controller.applyThemeAndLayout(settings: settings)
        }

        guard !isPaused else {
            coordinator.wasPaused = true
            return
        }

        let renderSignature = RenderSignature(
            markdown: markdown,
            singleNewlineBreaks: settings.singleNewlineBreaks,
            enableTOC: settings.enableTOC,
            enableLaTeX: settings.enableLaTeX,
            allowRemoteImages: settings.allowRemoteImages,
            latexConfig: settings.latexConfig,
            documentURL: documentURL?.standardizedFileURL,
            documentDirectory: coordinator.documentDirectory,
            authorizedFolders: coordinator.authorizedFolders,
            authorizationRevision: settings.authorizationRevision,
            sanitizationRevision: controller.sanitizationRevision
        )

        if force || coordinator.wasPaused || coordinator.lastRenderSignature != renderSignature {
            coordinator.lastRenderSignature = renderSignature
            coordinator.wasPaused = false
            controller.scheduleRender(markdown: markdown, settings: settings)
        }
    }

    final class Coordinator {
        var documentDirectory: URL?
        var authorizedFolders: [URL] = []
        var lastThemeSignature: ThemeSignature?
        var lastRenderSignature: RenderSignature?
        var wasPaused = false
    }

    struct ThemeSignature: Equatable {
        let selectedThemeID: String
        let fontName: String
        let fontSize: Double
        let lineSpacing: Double
        let textInsets: Double
        let lineWidth: Double
    }

    struct RenderSignature: Equatable {
        let markdown: String
        let singleNewlineBreaks: Bool
        let enableTOC: Bool
        let enableLaTeX: Bool
        let allowRemoteImages: Bool
        let latexConfig: LaTeXConfig
        let documentURL: URL?
        let documentDirectory: URL?
        let authorizedFolders: [URL]
        let authorizationRevision: Int
        let sanitizationRevision: UInt64
    }
}

final class PreviewWebView: WKWebView {
    weak var contextMenuHandler: PreviewController?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let pointInView = convert(event.locationInWindow, from: nil)
        let cssY = isFlipped ? pointInView.y : (bounds.height - pointInView.y)
        contextMenuHandler?.customizeContextMenu(menu, at: NSPoint(x: pointInView.x, y: cssY))
    }
}
