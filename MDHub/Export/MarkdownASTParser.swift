import Foundation
import JavaScriptCore

enum MarkdownTableAlignment: String, Equatable {
    case left
    case center
    case right
    case none
}

struct MarkdownListItem: Equatable {
    let task: Bool
    let checked: Bool
    let blocks: [MarkdownBlock]
}

indirect enum MarkdownInline: Equatable {
    case text(String)
    case strong([MarkdownInline])
    case emphasis([MarkdownInline])
    case strikethrough([MarkdownInline])
    case codeSpan(String)
    case link(href: String, title: String?, children: [MarkdownInline])
    case image(src: String, alt: String, title: String?)
    case lineBreak
}

indirect enum MarkdownBlock: Equatable {
    case heading(depth: Int, inlines: [MarkdownInline])
    case paragraph([MarkdownInline])
    case table(headers: [[MarkdownInline]], alignments: [MarkdownTableAlignment], rows: [[[MarkdownInline]]])
    case list(ordered: Bool, start: Int, items: [MarkdownListItem])
    case codeBlock(language: String?, text: String)
    case blockquote([MarkdownBlock])
    case thematicBreak
    case html(String)
}

enum MarkdownASTParserError: LocalizedError {
    case missingMarkedJS
    case inputTooLarge(actualBytes: Int, maxBytes: Int)
    case jsContextFailure(String)
    case invalidASTPayload

    var errorDescription: String? {
        switch self {
        case .missingMarkedJS:
            return "Could not locate bundled marked.min.js for Markdown parsing."
        case .inputTooLarge(let actualBytes, let maxBytes):
            let actualStr = ByteCountFormatter.string(fromByteCount: Int64(actualBytes), countStyle: .file)
            let maxStr = ByteCountFormatter.string(fromByteCount: Int64(maxBytes), countStyle: .file)
            return "Markdown input is too large to export (\(actualStr); maximum supported size is \(maxStr))."
        case .jsContextFailure(let message):
            return "Markdown parser error: \(message)"
        case .invalidASTPayload:
            return "Failed to decode Markdown AST tokens."
        }
    }
}

/// Parses Markdown into structured blocks & inlines using the bundled `marked.min.js` via JavaScriptCore,
/// matching the exact GFM dialect used in the live preview.
enum MarkdownASTParser {
    static let maxMarkdownBytes = 16 * 1024 * 1024

    private static let markedScriptSource: String? = {
        let bundles = [Bundle.main, Bundle(for: AppSettings.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: "marked.min", withExtension: "js", subdirectory: "JS")
                ?? bundle.url(forResource: "marked.min", withExtension: "js"),
               let source = try? String(contentsOf: url, encoding: .utf8) {
                return source
            }
        }
        return nil
    }()

    static func parse(
        _ markdown: String,
        breaks: Bool = true,
        maxBytes: Int = maxMarkdownBytes
    ) throws -> [MarkdownBlock] {
        let byteCount = markdown.utf8.count
        guard byteCount <= maxBytes else {
            throw MarkdownASTParserError.inputTooLarge(actualBytes: byteCount, maxBytes: maxBytes)
        }
        guard let scriptSource = markedScriptSource else {
            throw MarkdownASTParserError.missingMarkedJS
        }
        guard let context = JSContext() else {
            throw MarkdownASTParserError.jsContextFailure("Unable to initialize JSContext.")
        }

        var capturedException: String?
        context.exceptionHandler = { _, exception in
            capturedException = exception?.toString()
        }

        context.evaluateScript(scriptSource)
        if let capturedException {
            throw MarkdownASTParserError.jsContextFailure(capturedException)
        }

        context.setObject(markdown, forKeyedSubscript: "__mdSource" as NSString)
        context.setObject(breaks, forKeyedSubscript: "__mdBreaks" as NSString)

        let jsonString = context.evaluateScript("""
            (function() {
                var tokens = marked.lexer(__mdSource, { gfm: true, breaks: !!__mdBreaks });
                return JSON.stringify(tokens);
            })();
        """)?.toString()

        if let capturedException {
            throw MarkdownASTParserError.jsContextFailure(capturedException)
        }

        guard let jsonString,
              let jsonData = jsonString.data(using: .utf8),
              let rawTokens = try JSONSerialization.jsonObject(with: jsonData) as? [[String: Any]] else {
            throw MarkdownASTParserError.invalidASTPayload
        }

        return parseBlocks(rawTokens)
    }

    // MARK: - Block Decoding

    private static func parseBlocks(_ tokens: [[String: Any]]) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        blocks.reserveCapacity(tokens.count)

        for token in tokens {
            guard let type = token["type"] as? String else { continue }
            switch type {
            case "space":
                continue

            case "heading":
                let depth = min(6, max(1, (token["depth"] as? Int) ?? 1))
                let inlines = parseInlines(
                    token["tokens"] as? [[String: Any]],
                    fallbackText: token["text"] as? String
                )
                blocks.append(.heading(depth: depth, inlines: inlines))

            case "paragraph":
                let inlines = parseInlines(
                    token["tokens"] as? [[String: Any]],
                    fallbackText: token["text"] as? String
                )
                blocks.append(.paragraph(inlines))

            case "text":
                let inlines = parseInlines(
                    token["tokens"] as? [[String: Any]],
                    fallbackText: token["text"] as? String
                )
                if !inlines.isEmpty {
                    blocks.append(.paragraph(inlines))
                }

            case "code":
                let lang = (token["lang"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = (token["text"] as? String) ?? ""
                blocks.append(.codeBlock(language: (lang?.isEmpty == false) ? lang : nil, text: text))

            case "blockquote":
                let inner = parseBlocks((token["tokens"] as? [[String: Any]]) ?? [])
                blocks.append(.blockquote(inner))

            case "hr":
                blocks.append(.thematicBreak)

            case "html":
                let raw = (token["text"] as? String) ?? (token["raw"] as? String) ?? ""
                if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(.html(raw))
                }

            case "list":
                let ordered = (token["ordered"] as? Bool) ?? false
                let start = (token["start"] as? Int) ?? 1
                let rawItems = (token["items"] as? [[String: Any]]) ?? []
                let items = rawItems.map { item -> MarkdownListItem in
                    let task = (item["task"] as? Bool) ?? false
                    let checked = (item["checked"] as? Bool) ?? false
                    let itemTokens = (item["tokens"] as? [[String: Any]]) ?? []
                    let itemBlocks = parseBlocks(itemTokens)
                    return MarkdownListItem(task: task, checked: checked, blocks: itemBlocks)
                }
                blocks.append(.list(ordered: ordered, start: start, items: items))

            case "table":
                let rawHeader = (token["header"] as? [[String: Any]]) ?? []
                let headers = rawHeader.map { cell in
                    parseInlines(cell["tokens"] as? [[String: Any]], fallbackText: cell["text"] as? String)
                }

                let rawAlign = token["align"] as? [Any] ?? []
                let alignments = rawAlign.map { item -> MarkdownTableAlignment in
                    guard let value = item as? String else { return .none }
                    return MarkdownTableAlignment(rawValue: value.lowercased()) ?? .none
                }

                let rawRows = (token["rows"] as? [[[String: Any]]]) ?? []
                let rows = rawRows.map { row in
                    row.map { cell in
                        parseInlines(cell["tokens"] as? [[String: Any]], fallbackText: cell["text"] as? String)
                    }
                }

                blocks.append(.table(headers: headers, alignments: alignments, rows: rows))

            default:
                if let nestedTokens = token["tokens"] as? [[String: Any]] {
                    blocks.append(contentsOf: parseBlocks(nestedTokens))
                } else if let text = token["text"] as? String, !text.isEmpty {
                    blocks.append(.paragraph([.text(decodeHTMLEntities(text))]))
                }
            }
        }

        return blocks
    }

    // MARK: - Inline Decoding

    private static func parseInlines(_ tokens: [[String: Any]]?, fallbackText: String?) -> [MarkdownInline] {
        guard let tokens, !tokens.isEmpty else {
            if let fallbackText, !fallbackText.isEmpty {
                return [.text(decodeHTMLEntities(fallbackText))]
            }
            return []
        }

        var inlines: [MarkdownInline] = []
        inlines.reserveCapacity(tokens.count)

        for token in tokens {
            guard let type = token["type"] as? String else { continue }
            switch type {
            case "text":
                if let nested = token["tokens"] as? [[String: Any]], !nested.isEmpty {
                    inlines.append(contentsOf: parseInlines(nested, fallbackText: nil))
                } else if let text = token["text"] as? String {
                    inlines.append(.text(decodeHTMLEntities(text)))
                }

            case "escape":
                if let text = token["text"] as? String {
                    inlines.append(.text(decodeHTMLEntities(text)))
                }

            case "strong":
                let children = parseInlines(
                    token["tokens"] as? [[String: Any]],
                    fallbackText: token["text"] as? String
                )
                inlines.append(.strong(children))

            case "em":
                let children = parseInlines(
                    token["tokens"] as? [[String: Any]],
                    fallbackText: token["text"] as? String
                )
                inlines.append(.emphasis(children))

            case "del":
                let children = parseInlines(
                    token["tokens"] as? [[String: Any]],
                    fallbackText: token["text"] as? String
                )
                inlines.append(.strikethrough(children))

            case "codespan":
                let text = (token["text"] as? String) ?? ""
                inlines.append(.codeSpan(decodeHTMLEntities(text)))

            case "link":
                let href = (token["href"] as? String) ?? ""
                let title = token["title"] as? String
                let children = parseInlines(
                    token["tokens"] as? [[String: Any]],
                    fallbackText: token["text"] as? String ?? href
                )
                inlines.append(.link(href: href, title: title, children: children))

            case "image":
                let src = (token["href"] as? String) ?? ""
                let alt = (token["text"] as? String) ?? ""
                let title = token["title"] as? String
                inlines.append(.image(src: src, alt: alt, title: title))

            case "br":
                inlines.append(.lineBreak)

            case "html":
                if let raw = token["raw"] as? String ?? token["text"] as? String {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if trimmed == "<br>" || trimmed == "<br/>" || trimmed == "<br />" {
                        inlines.append(.lineBreak)
                    } else {
                        inlines.append(.text(raw))
                    }
                }

            default:
                if let nested = token["tokens"] as? [[String: Any]] {
                    inlines.append(contentsOf: parseInlines(nested, fallbackText: nil))
                } else if let text = token["text"] as? String {
                    inlines.append(.text(decodeHTMLEntities(text)))
                }
            }
        }

        return inlines
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: "\u{00A0}")
    }
}
