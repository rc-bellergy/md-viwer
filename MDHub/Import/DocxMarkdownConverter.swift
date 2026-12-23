import Foundation

enum DocxImageHandlingMode: String, CaseIterable, Identifiable {
    case extractToAssetsFolder
    case embedBase64
    case skip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .extractToAssetsFolder:
            return "Extract to _assets Folder"
        case .embedBase64:
            return "Embed as Base64 Data URI"
        case .skip:
            return "Skip Images"
        }
    }

    var subtitle: String {
        switch self {
        case .extractToAssetsFolder:
            return "Saves images alongside the Markdown file using clean relative links."
        case .embedBase64:
            return "Self-contained Markdown with inline data URIs; no external folder needed."
        case .skip:
            return "Omits embedded images and converts text, headings, lists, and tables only."
        }
    }
}

struct DocxConversionOptions: Equatable {
    var imageMode: DocxImageHandlingMode
    var assetsFolderName: String
    var preserveInlineFormatting: Bool = true
    var includeTables: Bool = true
    var includeFootnotes: Bool = true
    var includeHeadersAndFooters: Bool = false
    var convertMathToLaTeX: Bool = true
    var demoteTitleToH1: Bool = true

    static func defaultOptions(for document: DocxDocument) -> DocxConversionOptions {
        DocxConversionOptions(
            imageMode: .extractToAssetsFolder,
            assetsFolderName: DocxParser.defaultAssetsFolderName(for: document.fileName),
            preserveInlineFormatting: true,
            includeTables: true,
            includeFootnotes: true,
            includeHeadersAndFooters: false,
            convertMathToLaTeX: true,
            demoteTitleToH1: true
        )
    }
}

enum DocxMarkdownConverter {
    static func convert(
        document: DocxDocument,
        options: DocxConversionOptions,
        assetsPathPrefix: String? = nil,
        abbreviateBase64ForPreview: Bool = false
    ) -> String {
        var state = ConversionState(
            document: document,
            options: options,
            assetsPathPrefix: assetsPathPrefix,
            abbreviateBase64ForPreview: abbreviateBase64ForPreview
        )

        var sections: [String] = []

        if options.includeHeadersAndFooters && !document.headers.isEmpty {
            let headerText = renderBlocks(document.headers, state: &state)
            if !headerText.isEmpty {
                sections.append(headerText)
                sections.append("---")
            }
        }

        let bodyText = renderBlocks(document.blocks, state: &state)
        if !bodyText.isEmpty {
            sections.append(bodyText)
        }

        if options.includeHeadersAndFooters && !document.footers.isEmpty {
            let footerText = renderBlocks(document.footers, state: &state)
            if !footerText.isEmpty {
                sections.append("---")
                sections.append(footerText)
            }
        }

        if options.includeFootnotes {
            let notesSection = renderNoteDefinitions(state: &state)
            if !notesSection.isEmpty {
                sections.append(notesSection)
            }
        }

        let joined = sections.joined(separator: "\n\n")
        return normalizeFinalMarkdown(joined)
    }

    // MARK: - Conversion State

    private struct NoteKey: Hashable {
        let isEndnote: Bool
        let id: String
    }

    private struct ListCounterKey: Hashable {
        let numID: Int
        let level: Int
    }

    private struct ConversionState {
        let document: DocxDocument
        let options: DocxConversionOptions
        let assetsPathPrefix: String?
        let abbreviateBase64ForPreview: Bool

        var footnoteOrder: [NoteKey] = []
        var noteLabels: [NoteKey: String] = [:]
        var nextFootnoteNumber: Int = 1
        var nextEndnoteNumber: Int = 1

        var orderedCounters: [ListCounterKey: Int] = [:]
        var lastListNumID: Int?
        var lastListLevel: Int?

        mutating func labelForNote(id: String, isEndnote: Bool) -> String {
            let key = NoteKey(isEndnote: isEndnote, id: id)
            if let existing = noteLabels[key] {
                return existing
            }
            let label: String
            if isEndnote {
                label = "e\(nextEndnoteNumber)"
                nextEndnoteNumber += 1
            } else {
                label = "\(nextFootnoteNumber)"
                nextFootnoteNumber += 1
            }
            noteLabels[key] = label
            footnoteOrder.append(key)
            return label
        }

        mutating func nextNumber(numID: Int, level: Int, start: Int) -> Int {
            if let prevLevel = lastListLevel, level < prevLevel {
                // Reset deeper levels for this list when returning to an outer level
                orderedCounters = orderedCounters.filter { key, _ in
                    !(key.numID == numID && key.level > level)
                }
            }
            let key = ListCounterKey(numID: numID, level: level)
            let value: Int
            if let current = orderedCounters[key] {
                value = current + 1
            } else {
                value = max(1, start)
            }
            orderedCounters[key] = value
            lastListNumID = numID
            lastListLevel = level
            return value
        }

        mutating func noteNonListBlock() {
            lastListNumID = nil
            lastListLevel = nil
        }
    }

    // MARK: - Block Rendering

    private static func renderBlocks(_ blocks: [DocxBlock], state: inout ConversionState) -> String {
        var chunks: [String] = []
        var listBuffer: [String] = []
        var quoteBuffer: [String] = []

        func flushList() {
            if !listBuffer.isEmpty {
                chunks.append(listBuffer.joined(separator: "\n"))
                listBuffer.removeAll()
            }
        }

        func flushQuote() {
            if !quoteBuffer.isEmpty {
                chunks.append(quoteBuffer.joined(separator: "\n"))
                quoteBuffer.removeAll()
            }
        }

        for block in blocks {
            switch block {
            case .listItem(let ordered, let level, let numID, let start, let inlines):
                flushQuote()
                let rendered = renderInlines(inlines, state: &state, inTableCell: false, stripUniformBold: false)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rendered.isEmpty else { continue }
                let indent = String(repeating: "    ", count: max(0, level))
                let marker: String
                if ordered {
                    let num = state.nextNumber(numID: numID, level: level, start: start)
                    marker = "\(num). "
                } else {
                    marker = "- "
                }
                let lines = rendered.components(separatedBy: "\n")
                let firstLine = "\(indent)\(marker)\(lines[0])"
                if lines.count == 1 {
                    listBuffer.append(firstLine)
                } else {
                    let continuationIndent = indent + String(repeating: " ", count: marker.count)
                    let rest = lines.dropFirst().map { "\(continuationIndent)\($0)" }
                    listBuffer.append(([firstLine] + rest).joined(separator: "\n"))
                }

            case .blockquote(let inlines):
                flushList()
                state.noteNonListBlock()
                let rendered = renderInlines(inlines, state: &state, inTableCell: false, stripUniformBold: false)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rendered.isEmpty else { continue }
                let quotedLines = rendered.components(separatedBy: "\n").map { line in
                    line.isEmpty ? ">" : "> \(line)"
                }
                quoteBuffer.append(quotedLines.joined(separator: "\n"))

            case .heading(let level, let inlines, let isTitleStyle):
                flushList()
                flushQuote()
                state.noteNonListBlock()
                let rendered = renderInlines(inlines, state: &state, inTableCell: false, stripUniformBold: true)
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rendered.isEmpty else { continue }
                if isTitleStyle && !state.options.demoteTitleToH1 {
                    chunks.append("**\(rendered)**")
                } else {
                    let clamped = min(6, max(1, level))
                    chunks.append("\(String(repeating: "#", count: clamped)) \(rendered)")
                }

            case .paragraph(let inlines):
                flushList()
                flushQuote()
                state.noteNonListBlock()
                let rendered = renderInlines(inlines, state: &state, inTableCell: false, stripUniformBold: false)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rendered.isEmpty else { continue }
                chunks.append(rendered)

            case .codeBlock(let lines):
                flushList()
                flushQuote()
                state.noteNonListBlock()
                let trimmedLines = trimEmptyOuterLines(lines)
                guard !trimmedLines.isEmpty else { continue }
                let fence = codeFence(for: trimmedLines)
                chunks.append("\(fence)\n\(trimmedLines.joined(separator: "\n"))\n\(fence)")

            case .table(let table):
                flushList()
                flushQuote()
                state.noteNonListBlock()
                guard state.options.includeTables else { continue }
                let renderedTable = renderTable(table, state: &state)
                if !renderedTable.isEmpty {
                    chunks.append(renderedTable)
                }

            case .horizontalRule:
                flushList()
                flushQuote()
                state.noteNonListBlock()
                chunks.append("---")
            }
        }

        flushList()
        flushQuote()

        return chunks.joined(separator: "\n\n")
    }

    // MARK: - Table Rendering

    private static func renderTable(_ table: DocxTable, state: inout ConversionState) -> String {
        var expandedRows: [[String]] = []
        var maxCols = 0

        for row in table.rows {
            var cells: [String] = []
            for cell in row.cells {
                let cellText: String
                if cell.isVerticalMergeContinuation {
                    cellText = ""
                } else {
                    let renderedParagraphs = cell.paragraphs.compactMap { paragraphInlines -> String? in
                        let text = renderInlines(
                            paragraphInlines,
                            state: &state,
                            inTableCell: true,
                            stripUniformBold: row.isHeader
                        )
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        return text.isEmpty ? nil : text
                    }
                    let combined = renderedParagraphs.joined(separator: "<br>")
                    cellText = escapeTableCell(combined)
                }

                cells.append(cellText)
                if cell.gridSpan > 1 {
                    for _ in 1..<cell.gridSpan {
                        cells.append("")
                    }
                }
            }
            if !cells.isEmpty {
                maxCols = max(maxCols, cells.count)
                expandedRows.append(cells)
            }
        }

        guard maxCols > 0, !expandedRows.isEmpty else { return "" }

        func formatRow(_ cells: [String]) -> String {
            var padded = cells
            while padded.count < maxCols {
                padded.append("")
            }
            return "| " + padded.joined(separator: " | ") + " |"
        }

        var lines: [String] = []
        lines.append(formatRow(expandedRows[0]))
        lines.append("| " + [String](repeating: "---", count: maxCols).joined(separator: " | ") + " |")
        for row in expandedRows.dropFirst() {
            lines.append(formatRow(row))
        }
        return lines.joined(separator: "\n")
    }

    private static func escapeTableCell(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
            .replacingOccurrences(of: "|", with: "\\|")
    }

    // MARK: - Inline Rendering & Run Coalescing

    private static func renderInlines(
        _ inlines: [DocxInline],
        state: inout ConversionState,
        inTableCell: Bool,
        stripUniformBold: Bool
    ) -> String {
        let shouldStripBold = stripUniformBold && isUniformlyBold(inlines)
        let coalesced = coalesceInlines(
            inlines,
            preserveFormatting: state.options.preserveInlineFormatting,
            stripBold: shouldStripBold
        )

        var output = ""
        for inline in coalesced {
            switch inline {
            case .text(let text, let style):
                output.append(formatTextRun(text, style: style, preserveFormatting: state.options.preserveInlineFormatting))

            case .lineBreak:
                output.append(inTableCell ? "<br>" : "\n")

            case .link(let url, let children):
                let label = renderInlines(
                    children,
                    state: &state,
                    inTableCell: inTableCell,
                    stripUniformBold: stripUniformBold
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                let finalLabel = label.isEmpty ? escapeHTMLAngleBrackets(url) : label
                if let safeURL = sanitizeHyperlinkDestination(url) {
                    output.append("[\(finalLabel)](\(safeURL))")
                } else {
                    output.append(finalLabel)
                }

            case .image(let mediaID, let altText):
                if let imageMarkdown = renderImage(mediaID: mediaID, altText: altText, state: state) {
                    output.append(imageMarkdown)
                }

            case .footnoteRef(let id, let isEndnote):
                if state.options.includeFootnotes {
                    let label = state.labelForNote(id: id, isEndnote: isEndnote)
                    output.append("[^\(label)]")
                }

            case .math(let latex, let isDisplay):
                let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if state.options.convertMathToLaTeX {
                    let safeLatex = trimmed.replacingOccurrences(
                        of: #"<(?=[A-Za-z/!?])"#,
                        with: "< ",
                        options: .regularExpression
                    )
                    if isDisplay && !inTableCell {
                        if !output.isEmpty && !output.hasSuffix("\n") {
                            output.append("\n")
                        }
                        output.append("$$\n\(safeLatex)\n$$")
                    } else if isDisplay {
                        output.append("$$\(safeLatex)$$")
                    } else {
                        output.append("$\(safeLatex)$")
                    }
                } else {
                    output.append(escapeHTMLAngleBrackets(trimmed))
                }
            }
        }
        return output
    }

    private static func isUniformlyBold(_ inlines: [DocxInline]) -> Bool {
        var sawText = false
        for inline in inlines {
            switch inline {
            case .text(let s, let style):
                if s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                sawText = true
                if !style.bold { return false }
            case .link(_, let children):
                if !isUniformlyBold(children) { return false }
            default:
                continue
            }
        }
        return sawText
    }

    private static func coalesceInlines(
        _ inlines: [DocxInline],
        preserveFormatting: Bool,
        stripBold: Bool
    ) -> [DocxInline] {
        var result: [DocxInline] = []
        for inline in inlines {
            if case .text(let text, var style) = inline {
                if !preserveFormatting {
                    style = DocxRunStyle()
                } else if stripBold {
                    style.bold = false
                }
                if case .text(let prevText, let prevStyle)? = result.last, prevStyle == style {
                    result[result.count - 1] = .text(prevText + text, style: style)
                } else {
                    result.append(.text(text, style: style))
                }
            } else {
                result.append(inline)
            }
        }
        return result
    }

    private static func formatTextRun(
        _ text: String,
        style: DocxRunStyle,
        preserveFormatting: Bool
    ) -> String {
        guard !text.isEmpty else { return "" }
        guard preserveFormatting else { return escapeHTMLAngleBrackets(text) }

        let hasAnyStyle = style.bold || style.italic || style.strikethrough
            || style.code || style.superscript || style.subscriptText
        guard hasAnyStyle else { return escapeHTMLAngleBrackets(text) }

        // Split leading & trailing horizontal whitespace so Markdown markers wrap tight around non-space content
        let (leadingWS, core, trailingWS) = splitOuterWhitespace(text)
        guard !core.isEmpty else { return text }

        var formatted: String
        if style.code {
            formatted = wrapInlineCode(core)
        } else {
            formatted = escapeHTMLAngleBrackets(core)
        }

        if style.bold && style.italic {
            formatted = "***\(formatted)***"
        } else if style.bold {
            formatted = "**\(formatted)**"
        } else if style.italic {
            formatted = "*\(formatted)*"
        }

        if style.strikethrough {
            formatted = "~~\(formatted)~~"
        }

        if style.superscript {
            formatted = "<sup>\(formatted)</sup>"
        } else if style.subscriptText {
            formatted = "<sub>\(formatted)</sub>"
        }

        return leadingWS + formatted + trailingWS
    }

    private static func splitOuterWhitespace(_ text: String) -> (String, String, String) {
        var start = text.startIndex
        while start < text.endIndex && text[start].isWhitespace {
            start = text.index(after: start)
        }
        var end = text.endIndex
        while end > start {
            let before = text.index(before: end)
            if text[before].isWhitespace {
                end = before
            } else {
                break
            }
        }
        return (String(text[..<start]), String(text[start..<end]), String(text[end...]))
    }

    private static func wrapInlineCode(_ text: String) -> String {
        var maxRun = 0
        var currentRun = 0
        for ch in text {
            if ch == "`" {
                currentRun += 1
                maxRun = max(maxRun, currentRun)
            } else {
                currentRun = 0
            }
        }
        let fence = String(repeating: "`", count: maxRun + 1)
        let needsPadding = text.hasPrefix("`") || text.hasSuffix("`")
        if needsPadding {
            return "\(fence) \(text) \(fence)"
        }
        return "\(fence)\(text)\(fence)"
    }

    // MARK: - Image Rendering

    private static func renderImage(
        mediaID: String,
        altText: String,
        state: ConversionState
    ) -> String? {
        guard state.options.imageMode != .skip else {
            return nil
        }
        guard let mediaItem = state.document.media[mediaID] else {
            return nil
        }

        let cleanAlt = escapeHTMLAngleBrackets(
            altText
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        )
        .replacingOccurrences(of: "[", with: "\\[")
        .replacingOccurrences(of: "]", with: "\\]")

        switch state.options.imageMode {
        case .extractToAssetsFolder:
            let rawPrefix: String
            if let override = state.assetsPathPrefix?.trimmingCharacters(in: .whitespacesAndNewlines),
               !override.isEmpty {
                rawPrefix = override
            } else {
                let trimmedOption = state.options.assetsFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                rawPrefix = trimmedOption.isEmpty
                    ? DocxParser.defaultAssetsFolderName(for: state.document.fileName)
                    : trimmedOption
            }
            let normalizedPrefix = rawPrefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let joinedPath = normalizedPrefix.isEmpty
                ? mediaItem.suggestedFileName
                : "\(normalizedPrefix)/\(mediaItem.suggestedFileName)"
            let escapedPath = escapeMarkdownLinkDestination(joinedPath)
            return "![\(cleanAlt)](\(escapedPath))"

        case .embedBase64:
            if state.abbreviateBase64ForPreview {
                let byteDesc = ByteCountFormatter.string(
                    fromByteCount: Int64(mediaItem.data.count),
                    countStyle: .file
                )
                return "![\(cleanAlt)](data:\(mediaItem.mimeType);base64,…[\(byteDesc)])"
            }
            let encoded = mediaItem.data.base64EncodedString()
            return "![\(cleanAlt)](data:\(mediaItem.mimeType);base64,\(encoded))"

        case .skip:
            return nil
        }
    }

    // MARK: - Footnote & Endnote Definitions

    private static func renderNoteDefinitions(state: inout ConversionState) -> String {
        let footnotesByID = Dictionary(uniqueKeysWithValues: state.document.footnotes.map { ($0.id, $0) })
        let endnotesByID = Dictionary(uniqueKeysWithValues: state.document.endnotes.map { ($0.id, $0) })

        var orderedKeys = state.footnoteOrder
        let referencedSet = Set(orderedKeys)

        // Append any non-empty notes that weren't explicitly referenced in the body
        for note in state.document.footnotes {
            let key = NoteKey(isEndnote: false, id: note.id)
            if !referencedSet.contains(key) {
                _ = state.labelForNote(id: note.id, isEndnote: false)
                orderedKeys.append(key)
            }
        }
        for note in state.document.endnotes {
            let key = NoteKey(isEndnote: true, id: note.id)
            if !referencedSet.contains(key) {
                _ = state.labelForNote(id: note.id, isEndnote: true)
                orderedKeys.append(key)
            }
        }

        var definitions: [String] = []
        for key in orderedKeys {
            guard let label = state.noteLabels[key] else { continue }
            let note = key.isEndnote ? endnotesByID[key.id] : footnotesByID[key.id]
            guard let note else { continue }
            let body = renderBlocks(note.blocks, state: &state)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }

            let lines = body.components(separatedBy: "\n")
            if lines.count == 1 {
                definitions.append("[^\(label)]: \(lines[0])")
            } else {
                let continuation = lines.dropFirst().map { $0.isEmpty ? "" : "    \($0)" }
                definitions.append("[^\(label)]: \(lines[0])\n\(continuation.joined(separator: "\n"))")
            }
        }

        return definitions.joined(separator: "\n\n")
    }

    // MARK: - Helpers

    private static func escapeHTMLAngleBrackets(_ text: String) -> String {
        guard text.contains("<") || text.contains(">") else { return text }
        var output = ""
        output.reserveCapacity(text.count + 8)
        var consecutiveBackslashes = 0
        for ch in text {
            if ch == "\\" {
                consecutiveBackslashes += 1
                output.append(ch)
            } else if ch == "<" || ch == ">" {
                if consecutiveBackslashes % 2 == 1 {
                    output.append("\\")
                }
                output.append(ch == "<" ? "&lt;" : "&gt;")
                consecutiveBackslashes = 0
            } else {
                consecutiveBackslashes = 0
                output.append(ch)
            }
        }
        return output
    }

    private static func escapeMarkdownLinkDestination(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
            .replacingOccurrences(of: "<", with: "%3C")
            .replacingOccurrences(of: ">", with: "%3E")
    }

    private static func sanitizeHyperlinkDestination(_ rawURL: String) -> String? {
        let trimmed = rawURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { ch in
                guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return true }
                return scalar.value >= 0x20 && scalar.value != 0x7F
            }
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        let isAllowed = lower.hasPrefix("https://")
            || lower.hasPrefix("http://")
            || lower.hasPrefix("mailto:")
            || lower.hasPrefix("#")
        guard isAllowed else { return nil }

        return escapeMarkdownLinkDestination(trimmed)
    }

    private static func trimEmptyOuterLines(_ lines: [String]) -> [String] {
        var result = lines
        while let first = result.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            result.removeFirst()
        }
        while let last = result.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            result.removeLast()
        }
        return result
    }

    private static func codeFence(for lines: [String]) -> String {
        var maxBackticks = 2
        for line in lines {
            var run = 0
            for ch in line {
                if ch == "`" {
                    run += 1
                    maxBackticks = max(maxBackticks, run)
                } else {
                    run = 0
                }
            }
        }
        return String(repeating: "`", count: max(3, maxBackticks + 1))
    }

    private static func normalizeFinalMarkdown(_ raw: String) -> String {
        var result = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        while result.contains("\n\n\n") {
            result = result.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "" : trimmed + "\n"
    }
}
