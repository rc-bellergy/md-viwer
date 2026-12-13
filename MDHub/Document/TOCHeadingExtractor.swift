import Foundation

struct TOCHeading: Identifiable, Equatable {
    let id: String
    let level: Int
    let title: String
    let line: Int
}

enum TOCHeadingExtractor {
    static func extractHeadings(from markdown: String) -> [TOCHeading] {
        guard !markdown.isEmpty else { return [] }

        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var headings: [TOCHeading] = []
        var activeFenceChar: Character?
        var activeFenceLength = 0
        var titleCounts: [String: Int] = [:]

        for index in lines.indices {
            let lineNumber = index + 1
            let rawLine = lines[index]

            if let fence = parseFenceOpener(rawLine) {
                if let openChar = activeFenceChar {
                    if fence.char == openChar && fence.length >= activeFenceLength && fence.isClosingOnly {
                        activeFenceChar = nil
                        activeFenceLength = 0
                    }
                } else {
                    activeFenceChar = fence.char
                    activeFenceLength = fence.length
                }
                continue
            }

            if activeFenceChar != nil {
                continue
            }

            if let atx = parseATXHeading(rawLine) {
                let cleanTitle = stripInlineMarkdown(atx.rawTitle)
                let displayTitle = cleanTitle.isEmpty ? "Heading \(atx.level)" : cleanTitle
                let occurrence = (titleCounts[displayTitle] ?? 0) + 1
                titleCounts[displayTitle] = occurrence
                headings.append(
                    TOCHeading(
                        id: "\(lineNumber)-\(atx.level)-\(occurrence)",
                        level: atx.level,
                        title: displayTitle,
                        line: lineNumber
                    )
                )
                continue
            }

            if index > 0,
               let setextLevel = parseSetextUnderline(rawLine),
               let previousHeadingTitle = validSetextPreviousTitle(lines[index - 1]) {
                let cleanTitle = stripInlineMarkdown(previousHeadingTitle)
                if !cleanTitle.isEmpty {
                    let headingLine = index // 1-based line number of previous line
                    let occurrence = (titleCounts[cleanTitle] ?? 0) + 1
                    titleCounts[cleanTitle] = occurrence
                    headings.append(
                        TOCHeading(
                            id: "\(headingLine)-\(setextLevel)-\(occurrence)",
                            level: setextLevel,
                            title: cleanTitle,
                            line: headingLine
                        )
                    )
                }
            }
        }

        return headings
    }

    static func activeHeadingID(in headings: [TOCHeading], visibleLine: Int) -> String? {
        var active: TOCHeading?
        for heading in headings {
            if heading.line <= visibleLine {
                active = heading
            } else {
                break
            }
        }
        return active?.id
    }

    private static func leadingSpaceCount(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    private static func parseFenceOpener(_ line: String) -> (char: Character, length: Int, isClosingOnly: Bool)? {
        let indent = leadingSpaceCount(line)
        guard indent <= 3 else { return nil }
        let trimmed = line.dropFirst(indent)
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }

        var length = 0
        for ch in trimmed {
            if ch == first {
                length += 1
            } else {
                break
            }
        }
        guard length >= 3 else { return nil }
        let rest = trimmed.dropFirst(length)
        if first == "`" && rest.contains("`") {
            return (first, length, false)
        }
        let isClosingOnly = rest.trimmingCharacters(in: .whitespaces).isEmpty
        return (first, length, isClosingOnly)
    }

    private static func parseATXHeading(_ line: String) -> (level: Int, rawTitle: String)? {
        let indent = leadingSpaceCount(line)
        guard indent <= 3 else { return nil }
        let content = line.dropFirst(indent)
        guard content.first == "#" else { return nil }

        var level = 0
        for ch in content {
            if ch == "#" {
                level += 1
            } else {
                break
            }
        }
        guard (1...6).contains(level) else { return nil }

        let afterHashes = content.dropFirst(level)
        guard afterHashes.isEmpty || afterHashes.first == " " || afterHashes.first == "\t" else {
            return nil
        }

        var rawTitle = String(afterHashes).trimmingCharacters(in: .whitespaces)
        if !rawTitle.isEmpty {
            // Strip optional closing ATX hashes preceded by whitespace (or all hashes).
            var end = rawTitle.endIndex
            while end > rawTitle.startIndex {
                let prev = rawTitle.index(before: end)
                if rawTitle[prev] == "#" {
                    end = prev
                } else {
                    break
                }
            }
            if end < rawTitle.endIndex {
                if end == rawTitle.startIndex || rawTitle[rawTitle.index(before: end)].isWhitespace {
                    rawTitle = String(rawTitle[..<end]).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return (level, rawTitle)
    }

    private static func parseSetextUnderline(_ line: String) -> Int? {
        let indent = leadingSpaceCount(line)
        guard indent <= 3 else { return nil }
        let trimmed = line.dropFirst(indent).trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, first == "=" || first == "-" else { return nil }
        guard trimmed.allSatisfy({ $0 == first }) else { return nil }
        return first == "=" ? 1 : 2
    }

    private static func validSetextPreviousTitle(_ line: String) -> String? {
        let indent = leadingSpaceCount(line)
        guard indent <= 3 else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if parseATXHeading(line) != nil || parseFenceOpener(line) != nil {
            return nil
        }
        return trimmed
    }

    private static func stripInlineMarkdown(_ text: String) -> String {
        var result = text
        // Images ![alt](url) -> alt, Links [label](url) -> label
        result = result.replacingOccurrences(
            of: #"!?\[([^\]]*)\]\([^)]*\)"#,
            with: "$1",
            options: .regularExpression
        )
        // Reference links [label][ref] -> label
        result = result.replacingOccurrences(
            of: #"\[([^\]]+)\]\[[^\]]*\]"#,
            with: "$1",
            options: .regularExpression
        )
        // Inline code `code` -> code
        result = result.replacingOccurrences(
            of: #"`([^`]+)`"#,
            with: "$1",
            options: .regularExpression
        )
        // Bold / italic / strikethrough markers
        for pattern in [#"\*\*([^*]+)\*\*"#, #"__([^_]+)__"#, #"\*([^*]+)\*"#, #"_([^_]+)_"#, #"~~([^~]+)~~"#] {
            result = result.replacingOccurrences(of: pattern, with: "$1", options: .regularExpression)
        }
        // HTML tags
        result = result.replacingOccurrences(
            of: #"<[^>]+>"#,
            with: "",
            options: .regularExpression
        )
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
