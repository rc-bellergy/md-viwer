import Foundation
import Combine

enum ThemePolarity: String, Codable, Equatable {
    case light
    case dark
}

struct PreviewThemeDescriptor: Identifiable, Hashable {
    let id: String
    let displayName: String
    let css: String
    let polarity: ThemePolarity
    let isBuiltIn: Bool
}

final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    let customThemesDirectory: URL
    @Published private(set) var availableThemes: [PreviewThemeDescriptor] = []

    private struct BuiltInThemeSpec {
        let id: String
        let displayName: String
        let defaultPolarity: ThemePolarity
        let fallbackCSS: String
    }

    private static let builtInSpecs: [BuiltInThemeSpec] = [
        BuiltInThemeSpec(
            id: "one-teal",
            displayName: "One Teal",
            defaultPolarity: .light,
            fallbackCSS: """
            /* @appearance: light */
            :root {
                --bg: #ffffff;
                --fg: #24292e;
                --heading: #0f766e;
                --border: #dfe4ea;
                --th-bg: #f3f7f6;
                --code-bg: #f6f8fa;
                --link: #0d9488;
                --blockquote-border: #14b8a6;
            }
            """
        ),
        BuiltInThemeSpec(
            id: "github-clean",
            displayName: "GitHub Clean",
            defaultPolarity: .light,
            fallbackCSS: """
            /* @appearance: light */
            :root {
                --bg: #ffffff;
                --fg: #1f2328;
                --heading: #1f2328;
                --border: #d0d7de;
                --th-bg: #f6f8fa;
                --code-bg: #f6f8fa;
                --link: #0969da;
                --blockquote-border: #d0d7de;
            }
            """
        ),
        BuiltInThemeSpec(
            id: "dark-slate",
            displayName: "Dark Slate",
            defaultPolarity: .dark,
            fallbackCSS: """
            /* @appearance: dark */
            :root {
                --bg: #0f172a;
                --fg: #e2e8f0;
                --heading: #5eead4;
                --border: #334155;
                --th-bg: #1e293b;
                --code-bg: #1e293b;
                --link: #38bdf8;
                --blockquote-border: #2dd4bf;
            }
            """
        )
    ]

    init(customThemesDirectory: URL? = nil) {
        if let customThemesDirectory {
            self.customThemesDirectory = customThemesDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.customThemesDirectory = appSupport
                .appendingPathComponent("OneMarkdownClone", isDirectory: true)
                .appendingPathComponent("Themes", isDirectory: true)
        }
        self.availableThemes = loadAllThemes(customDirectory: self.customThemesDirectory)
    }

    func refreshThemes(customDirectory: URL? = nil) {
        availableThemes = allThemes(customDirectory: customDirectory)
    }

    func ensureCustomThemesDirectoryExists() {
        try? FileManager.default.createDirectory(at: customThemesDirectory, withIntermediateDirectories: true)
    }

    func allThemes(customDirectory: URL? = nil) -> [PreviewThemeDescriptor] {
        loadAllThemes(customDirectory: customDirectory ?? customThemesDirectory)
    }

    func theme(withID id: String, customDirectory: URL? = nil) -> PreviewThemeDescriptor {
        let themes = customDirectory != nil ? allThemes(customDirectory: customDirectory) : availableThemes
        if let matched = themes.first(where: { $0.id == id }) {
            return matched
        }
        return themes.first ?? builtInThemes().first!
    }

    func effectiveEditorAppearance(
        choice: EditorAppearanceChoice,
        themeID: String,
        customDirectory: URL? = nil
    ) -> ThemePolarity {
        switch choice {
        case .light:
            return .light
        case .dark:
            return .dark
        case .matchPreviewTheme:
            return theme(withID: themeID, customDirectory: customDirectory).polarity
        }
    }

    private func loadAllThemes(customDirectory: URL) -> [PreviewThemeDescriptor] {
        builtInThemes() + customThemes(in: customDirectory)
    }

    private func builtInThemes() -> [PreviewThemeDescriptor] {
        Self.builtInSpecs.map { spec in
            let css = loadBuiltInCSS(named: spec.id) ?? spec.fallbackCSS
            let polarity = parsePolarity(from: css) ?? spec.defaultPolarity
            return PreviewThemeDescriptor(
                id: spec.id,
                displayName: spec.displayName,
                css: css,
                polarity: polarity,
                isBuiltIn: true
            )
        }
    }

    private func customThemes(in directory: URL) -> [PreviewThemeDescriptor] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let cssURLs = urls
            .filter { $0.pathExtension.lowercased() == "css" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        return cssURLs.compactMap { url in
            guard let css = try? String(contentsOf: url, encoding: .utf8) else {
                return nil
            }
            let baseName = url.deletingPathExtension().lastPathComponent
            let displayName = baseName
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .capitalized
            let polarity = parsePolarity(from: css) ?? .light
            return PreviewThemeDescriptor(
                id: "custom:\(baseName)",
                displayName: "\(displayName) (Custom)",
                css: css,
                polarity: polarity,
                isBuiltIn: false
            )
        }
    }

    private func loadBuiltInCSS(named name: String) -> String? {
        let bundles = [Bundle.main, Bundle(for: ThemeManager.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: name, withExtension: "css", subdirectory: "Themes")
                ?? bundle.url(forResource: name, withExtension: "css"),
               let content = try? String(contentsOf: url, encoding: .utf8) {
                return content
            }
        }
        return nil
    }

    private func parsePolarity(from css: String) -> ThemePolarity? {
        let header = String(css.prefix(1024))
        guard let regex = try? NSRegularExpression(pattern: #"@appearance\s*:\s*(dark|light)"#, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(header.startIndex..<header.endIndex, in: header)
        guard let match = regex.firstMatch(in: header, options: [], range: range),
              let valueRange = Range(match.range(at: 1), in: header) else {
            return nil
        }
        return header[valueRange].lowercased() == "dark" ? .dark : .light
    }
}
