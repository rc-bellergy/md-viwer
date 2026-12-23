import Foundation

struct RenderPayload: Encodable, Equatable {
    let markdown: String
    let breaks: Bool
    let enableTOC: Bool
    let enableLaTeX: Bool
    let latexConfig: LaTeXConfig
    let authorizationRevision: Int
    let allowRemoteImages: Bool

    init(
        markdown: String,
        breaks: Bool,
        enableTOC: Bool,
        enableLaTeX: Bool,
        latexConfig: LaTeXConfig,
        authorizationRevision: Int = 0,
        allowRemoteImages: Bool = false
    ) {
        self.markdown = markdown
        self.breaks = breaks
        self.enableTOC = enableTOC
        self.enableLaTeX = enableLaTeX
        self.latexConfig = latexConfig
        self.authorizationRevision = authorizationRevision
        self.allowRemoteImages = allowRemoteImages
    }
}

struct ThemeStylePayload: Encodable, Equatable {
    let themeCSS: String
    let codeFontName: String
    let fontSize: Double
    let lineSpacing: Double
    let textInsets: Double
    let lineWidth: Double
}

enum PreviewBridgeError: Error {
    case utf8EncodingFailed
}

enum PreviewBridge {
    static func encodeJSON<T: Encodable>(_ payload: T) throws -> String {
        let encoder = JSONEncoder()
        let data = try encoder.encode(payload)
        guard let rawJSON = String(data: data, encoding: .utf8) else {
            throw PreviewBridgeError.utf8EncodingFailed
        }
        return rawJSON
            .replacingOccurrences(of: "<", with: "\\u003C")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    static func encodeRenderScript(_ payload: RenderPayload) throws -> String {
        let json = try encodeJSON(payload)
        return "window.renderMarkdown(\(json))"
    }

    static func encodeThemeScript(_ payload: ThemeStylePayload) throws -> String {
        let json = try encodeJSON(payload)
        return "window.updateThemeAndLayout(\(json))"
    }

    static func scrollSyncScript(line: Int, progress: Double) -> String {
        let clampedLine = max(0, line)
        let safeProgress = progress.isFinite ? min(max(progress, 0.0), 1.0) : 0.0
        return "window.syncScrollToLine(\(clampedLine), \(safeProgress))"
    }
}
