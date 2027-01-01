import Foundation
import UniformTypeIdentifiers

enum DocxParserError: LocalizedError {
    case invalidArchive(String)
    case missingDocumentXML
    case malformedXML(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive(let detail):
            return "Invalid Word (.docx) archive: \(detail)"
        case .missingDocumentXML:
            return "This Word (.docx) file is missing word/document.xml."
        case .malformedXML(let detail):
            return "Failed to parse Word XML: \(detail)"
        }
    }
}

struct DocxRunStyle: Equatable, Hashable {
    var bold: Bool = false
    var italic: Bool = false
    var strikethrough: Bool = false
    var code: Bool = false
    var superscript: Bool = false
    var subscriptText: Bool = false
}

indirect enum DocxInline: Equatable {
    case text(String, style: DocxRunStyle)
    case lineBreak
    case link(url: String, children: [DocxInline])
    case image(mediaID: String, altText: String)
    case footnoteRef(id: String, isEndnote: Bool)
    case math(latex: String, isDisplay: Bool)
}

struct DocxTableCell: Equatable {
    let paragraphs: [[DocxInline]]
    let gridSpan: Int
    let isVerticalMergeContinuation: Bool
}

struct DocxTableRow: Equatable {
    let cells: [DocxTableCell]
    let isHeader: Bool
}

struct DocxTable: Equatable {
    let rows: [DocxTableRow]
}

enum DocxBlock: Equatable {
    case heading(level: Int, inlines: [DocxInline], isTitleStyle: Bool)
    case paragraph(inlines: [DocxInline])
    case listItem(ordered: Bool, level: Int, numID: Int, start: Int, inlines: [DocxInline])
    case blockquote(inlines: [DocxInline])
    case codeBlock(lines: [String])
    case table(DocxTable)
    case horizontalRule
}

struct DocxNote: Equatable, Identifiable {
    let id: String
    let isEndnote: Bool
    let blocks: [DocxBlock]
}

struct DocxMediaItem: Equatable, Identifiable {
    let id: String
    let originalFileName: String
    let suggestedFileName: String
    let fileExtension: String
    let mimeType: String
    let data: Data
}

struct DocxDocumentSummary: Equatable {
    let headingCount: Int
    let paragraphCount: Int
    let listItemCount: Int
    let tableCount: Int
    let imageCount: Int
    let footnoteCount: Int
    let endnoteCount: Int
    let mathCount: Int
    let hasHeadersOrFooters: Bool
}

struct DocxDocument: Identifiable, Equatable {
    let id: UUID
    let fileName: String
    let blocks: [DocxBlock]
    let headers: [DocxBlock]
    let footers: [DocxBlock]
    let footnotes: [DocxNote]
    let endnotes: [DocxNote]
    let media: [String: DocxMediaItem]
    let orderedMediaIDs: [String]
    let summary: DocxDocumentSummary

    init(
        id: UUID = UUID(),
        fileName: String,
        blocks: [DocxBlock],
        headers: [DocxBlock] = [],
        footers: [DocxBlock] = [],
        footnotes: [DocxNote] = [],
        endnotes: [DocxNote] = [],
        media: [String: DocxMediaItem] = [:],
        orderedMediaIDs: [String] = [],
        summary: DocxDocumentSummary
    ) {
        self.id = id
        self.fileName = fileName
        self.blocks = blocks
        self.headers = headers
        self.footers = footers
        self.footnotes = footnotes
        self.endnotes = endnotes
        self.media = media
        self.orderedMediaIDs = orderedMediaIDs
        self.summary = summary
    }
}

/// Pure-Swift, App-Sandbox-safe OOXML (.docx) parser using `ZipArchive` and Foundation `XMLDocument`.
enum DocxParser {
    private static let monospaceFontTokens: [String] = [
        "menlo", "monaco", "courier", "consolas", "sf mono", "sfmono",
        "fira code", "firacode", "jetbrains mono", "source code pro",
        "dejavu sans mono", "andale mono", "lucida console", "inconsolata",
        "pt mono", "ubuntu mono", "roboto mono", "ibm plex mono", "monospace"
    ]

    static func parse(url: URL) throws -> DocxDocument {
        let archive: ZipArchive
        do {
            archive = try ZipArchive(contentsOf: url)
        } catch {
            throw DocxParserError.invalidArchive(error.localizedDescription)
        }
        return try parse(archive: archive, fileName: url.lastPathComponent)
    }

    static func parse(data: Data, fileName: String = "Document.docx") throws -> DocxDocument {
        let archive: ZipArchive
        do {
            archive = try ZipArchive(data: data)
        } catch {
            throw DocxParserError.invalidArchive(error.localizedDescription)
        }
        return try parse(archive: archive, fileName: fileName)
    }

    private static func parse(archive: ZipArchive, fileName: String) throws -> DocxDocument {

        let lookup = ArchiveLookup(archive: archive)
        let mainDocumentPath = resolveMainDocumentPath(in: lookup) ?? "word/document.xml"
        guard let documentData = lookup.data(for: mainDocumentPath) else {
            throw DocxParserError.missingDocumentXML
        }

        let documentXML: XMLDocument
        do {
            documentXML = try XMLDocument(data: documentData, options: [.nodePreserveAll])
        } catch {
            throw DocxParserError.malformedXML("\(mainDocumentPath): \(error.localizedDescription)")
        }

        let baseDir = directoryPrefix(of: mainDocumentPath)
        let docRelsPath = relationshipsPath(for: mainDocumentPath)
        let documentRels = parseRelationships(data: lookup.data(for: docRelsPath))

        let stylesPath = resolveRelatedTarget(
            in: documentRels,
            typeSuffix: "/styles",
            baseDir: baseDir
        ) ?? "\(baseDir)styles.xml"
        let styles = parseStyles(data: lookup.data(for: stylesPath))

        let numberingPath = resolveRelatedTarget(
            in: documentRels,
            typeSuffix: "/numbering",
            baseDir: baseDir
        ) ?? "\(baseDir)numbering.xml"
        let numbering = parseNumbering(data: lookup.data(for: numberingPath))

        var mediaRegistry = MediaRegistry()

        // Parse footnotes & endnotes first so we know valid note IDs
        let footnotesPath = resolveRelatedTarget(
            in: documentRels,
            typeSuffix: "/footnotes",
            baseDir: baseDir
        ) ?? "\(baseDir)footnotes.xml"
        let footnotesRels = parseRelationships(data: lookup.data(for: relationshipsPath(for: footnotesPath)))
        let footnotes = parseNotes(
            data: lookup.data(for: footnotesPath),
            itemElementName: "footnote",
            isEndnote: false,
            baseDir: directoryPrefix(of: footnotesPath),
            rels: footnotesRels,
            lookup: lookup,
            styles: styles,
            numbering: numbering,
            mediaRegistry: &mediaRegistry
        )

        let endnotesPath = resolveRelatedTarget(
            in: documentRels,
            typeSuffix: "/endnotes",
            baseDir: baseDir
        ) ?? "\(baseDir)endnotes.xml"
        let endnotesRels = parseRelationships(data: lookup.data(for: relationshipsPath(for: endnotesPath)))
        let endnotes = parseNotes(
            data: lookup.data(for: endnotesPath),
            itemElementName: "endnote",
            isEndnote: true,
            baseDir: directoryPrefix(of: endnotesPath),
            rels: endnotesRels,
            lookup: lookup,
            styles: styles,
            numbering: numbering,
            mediaRegistry: &mediaRegistry
        )

        let validFootnoteIDs = Set(footnotes.map(\.id))
        let validEndnoteIDs = Set(endnotes.map(\.id))

        // Parse body blocks
        guard let root = documentXML.rootElement(),
              let body = directChild(named: "body", in: root) else {
            throw DocxParserError.malformedXML("\(mainDocumentPath) does not contain a <w:body> element.")
        }

        var context = ParseContext(
            lookup: lookup,
            baseDir: baseDir,
            rels: documentRels,
            styles: styles,
            numbering: numbering,
            validFootnoteIDs: validFootnoteIDs,
            validEndnoteIDs: validEndnoteIDs,
            mediaRegistry: mediaRegistry
        )

        let rawBodyBlocks = parseContainerChildren(body, context: &context)
        let bodyBlocks = coalesceAdjacentCodeBlocks(rawBodyBlocks)

        // Parse referenced headers & footers from sectPr (default type first, deduplicated)
        let (headers, footers) = parseHeadersAndFooters(
            body: body,
            context: &context
        )

        let summary = computeSummary(
            blocks: bodyBlocks,
            headers: headers,
            footers: footers,
            footnotes: footnotes,
            endnotes: endnotes,
            mediaCount: context.mediaRegistry.orderedIDs.count
        )

        return DocxDocument(
            fileName: fileName,
            blocks: bodyBlocks,
            headers: headers,
            footers: footers,
            footnotes: footnotes,
            endnotes: endnotes,
            media: context.mediaRegistry.items,
            orderedMediaIDs: context.mediaRegistry.orderedIDs,
            summary: summary
        )
    }

    static func defaultAssetsFolderName(for fileName: String) -> String {
        let stripped = fileName
            .replacingOccurrences(of: ".docx", with: "", options: [.caseInsensitive, .anchored, .backwards])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let safeParts = stripped
            .components(separatedBy: forbidden)
            .filter { !$0.isEmpty }
        let safeBase = safeParts
            .joined(separator: "_")
            .replacingOccurrences(of: " ", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        let base = safeBase.isEmpty ? "Document" : safeBase
        return "\(base)_assets"
    }

    // MARK: - Archive Lookup & Relationships

    private struct ArchiveLookup {
        let archive: ZipArchive
        let lowercaseMap: [String: String]

        init(archive: ZipArchive) {
            self.archive = archive
            var map: [String: String] = [:]
            for name in archive.orderedNames {
                let normalized = DocxParser.normalizeArchivePath(name, relativeTo: "")
                map[normalized.lowercased()] = name
            }
            self.lowercaseMap = map
        }

        func data(for path: String) -> Data? {
            let normalized = DocxParser.normalizeArchivePath(path, relativeTo: "")
            if let exact = archive.data(for: normalized) {
                return exact
            }
            if let exactRaw = archive.data(for: path) {
                return exactRaw
            }
            if let actualKey = lowercaseMap[normalized.lowercased()] {
                return archive.data(for: actualKey)
            }
            return nil
        }

        func canonicalPath(for path: String) -> String {
            let normalized = DocxParser.normalizeArchivePath(path, relativeTo: "")
            if archive.contains(normalized) {
                return normalized
            }
            if let actualKey = lowercaseMap[normalized.lowercased()] {
                return DocxParser.normalizeArchivePath(actualKey, relativeTo: "")
            }
            return normalized
        }
    }

    private struct RelationshipEntry {
        let id: String
        let type: String
        let target: String
        let targetMode: String?
    }

    private static func resolveMainDocumentPath(in lookup: ArchiveLookup) -> String? {
        guard let relsData = lookup.data(for: "_rels/.rels") else { return nil }
        let rels = parseRelationships(data: relsData)
        if let entry = rels.values.first(where: { $0.type.lowercased().hasSuffix("/officedocument") }) {
            return normalizeArchivePath(entry.target, relativeTo: "")
        }
        return nil
    }

    private static func parseRelationships(data: Data?) -> [String: RelationshipEntry] {
        guard let data,
              let xml = try? XMLDocument(data: data, options: [.nodePreserveAll]),
              let root = xml.rootElement() else {
            return [:]
        }
        var map: [String: RelationshipEntry] = [:]
        for el in directChildren(named: "Relationship", in: root) {
            guard let id = attributeValue(named: "Id", on: el),
                  let target = attributeValue(named: "Target", on: el) else {
                continue
            }
            let type = attributeValue(named: "Type", on: el) ?? ""
            let mode = attributeValue(named: "TargetMode", on: el)
            map[id] = RelationshipEntry(id: id, type: type, target: target, targetMode: mode)
        }
        return map
    }

    private static func resolveRelatedTarget(
        in rels: [String: RelationshipEntry],
        typeSuffix: String,
        baseDir: String
    ) -> String? {
        let lowerSuffix = typeSuffix.lowercased()
        guard let match = rels.values.first(where: { $0.type.lowercased().hasSuffix(lowerSuffix) }) else {
            return nil
        }
        return normalizeArchivePath(match.target, relativeTo: baseDir)
    }

    private static func relationshipsPath(for partPath: String) -> String {
        let normalized = normalizeArchivePath(partPath, relativeTo: "")
        if let slash = normalized.lastIndex(of: "/") {
            let dir = String(normalized[...slash])
            let file = String(normalized[normalized.index(after: slash)...])
            return "\(dir)_rels/\(file).rels"
        }
        return "_rels/\(normalized).rels"
    }

    private static func directoryPrefix(of path: String) -> String {
        let normalized = normalizeArchivePath(path, relativeTo: "")
        if let slash = normalized.lastIndex(of: "/") {
            return String(normalized[...slash])
        }
        return ""
    }

    private static func normalizeArchivePath(_ target: String, relativeTo baseDir: String) -> String {
        let cleaned = target.replacingOccurrences(of: "\\", with: "/")
        let rawPath: String
        if cleaned.hasPrefix("/") {
            rawPath = String(cleaned.dropFirst())
        } else if !baseDir.isEmpty && !cleaned.hasPrefix(baseDir) {
            rawPath = baseDir + cleaned
        } else {
            rawPath = cleaned
        }

        var segments: [String] = []
        for segment in rawPath.split(separator: "/") {
            if segment == "." || segment.isEmpty {
                continue
            } else if segment == ".." {
                if !segments.isEmpty {
                    segments.removeLast()
                }
            } else {
                segments.append(String(segment))
            }
        }
        return segments.joined(separator: "/")
    }

    // MARK: - Styles Parsing & Resolution

    private struct TriStateRunStyle {
        var bold: Bool?
        var italic: Bool?
        var strikethrough: Bool?
        var code: Bool?
        var superscript: Bool?
        var subscriptText: Bool?

        mutating func applyOverlay(_ overlay: TriStateRunStyle) {
            if let v = overlay.bold { bold = v }
            if let v = overlay.italic { italic = v }
            if let v = overlay.strikethrough { strikethrough = v }
            if let v = overlay.code { code = v }
            if let v = overlay.superscript { superscript = v }
            if let v = overlay.subscriptText { subscriptText = v }
        }

        func resolved() -> DocxRunStyle {
            DocxRunStyle(
                bold: bold ?? false,
                italic: italic ?? false,
                strikethrough: strikethrough ?? false,
                code: code ?? false,
                superscript: superscript ?? false,
                subscriptText: subscriptText ?? false
            )
        }
    }

    private struct RawStyle {
        let styleID: String
        let type: String
        let name: String
        let basedOn: String?
        let outlineLvl: Int?
        let numID: Int?
        let ilvl: Int?
        let hasLeftBorder: Bool
        let hasBoxBorder: Bool
        let hasShading: Bool
        let runStyle: TriStateRunStyle
    }

    private struct ResolvedParagraphStyle {
        var headingLevel: Int?
        var isTitleStyle: Bool = false
        var isQuote: Bool = false
        var isCodeBlock: Bool = false
        var numID: Int?
        var ilvl: Int?
        var runStyle: TriStateRunStyle = TriStateRunStyle()
    }

    private struct StyleSheet {
        var stylesByID: [String: RawStyle] = [:]
        var defaultParagraphStyleID: String?
        var defaultRunStyle: TriStateRunStyle = TriStateRunStyle()

        func resolveParagraphStyle(styleID: String?) -> ResolvedParagraphStyle {
            var chain: [RawStyle] = []
            var visited = Set<String>()
            var currentID = styleID ?? defaultParagraphStyleID
            var depth = 0
            while let id = currentID, !id.isEmpty, depth < 20, !visited.contains(id) {
                visited.insert(id)
                if let style = stylesByID[id] {
                    chain.append(style)
                    currentID = style.basedOn
                } else {
                    break
                }
                depth += 1
            }

            // Build inherited run style from base -> derived
            var result = ResolvedParagraphStyle()
            result.runStyle = defaultRunStyle
            for style in chain.reversed() {
                result.runStyle.applyOverlay(style.runStyle)
            }

            // Heading level & semantic roles: check most-derived style first so derived outlineLvl/name overrides parent
            for style in chain {
                if result.headingLevel == nil {
                    if let ownOutline = style.outlineLvl, (0...5).contains(ownOutline) {
                        result.headingLevel = ownOutline + 1
                    } else if let (level, isTitle) = DocxParser.headingLevelFromStyleName(style.name, styleID: style.styleID) {
                        result.headingLevel = level
                        result.isTitleStyle = isTitle
                    }
                }
                if !result.isQuote {
                    let lowerName = style.name.lowercased()
                    let lowerID = style.styleID.lowercased()
                    if lowerName.contains("quote") || lowerID.contains("quote")
                        || lowerName.contains("引用") || (style.hasLeftBorder && !style.hasBoxBorder) {
                        result.isQuote = true
                    }
                }
                if !result.isCodeBlock {
                    if DocxParser.isCodeStyleName(style.name, styleID: style.styleID) {
                        result.isCodeBlock = true
                    }
                }
                if result.numID == nil, let numID = style.numID {
                    result.numID = numID
                    result.ilvl = style.ilvl
                }
            }

            // If a styleID wasn't defined in styles.xml, still recognize built-in Word style IDs
            if chain.isEmpty, let styleID {
                if let (level, isTitle) = DocxParser.headingLevelFromStyleName("", styleID: styleID) {
                    result.headingLevel = level
                    result.isTitleStyle = isTitle
                } else if styleID.lowercased().contains("quote") {
                    result.isQuote = true
                } else if DocxParser.isCodeStyleName("", styleID: styleID) {
                    result.isCodeBlock = true
                }
            }

            return result
        }

        func resolveCharacterRunStyle(styleID: String?) -> TriStateRunStyle {
            guard let styleID, !styleID.isEmpty else { return TriStateRunStyle() }
            var chain: [RawStyle] = []
            var visited = Set<String>()
            var currentID: String? = styleID
            var depth = 0
            while let id = currentID, !id.isEmpty, depth < 20, !visited.contains(id) {
                visited.insert(id)
                if let style = stylesByID[id] {
                    chain.append(style)
                    currentID = style.basedOn
                } else {
                    break
                }
                depth += 1
            }

            var combined = TriStateRunStyle()
            for style in chain.reversed() {
                combined.applyOverlay(style.runStyle)
                if DocxParser.isCodeStyleName(style.name, styleID: style.styleID) {
                    combined.code = true
                }
            }
            if chain.isEmpty && DocxParser.isCodeStyleName("", styleID: styleID) {
                combined.code = true
            }
            return combined
        }
    }

    private static func parseStyles(data: Data?) -> StyleSheet {
        var sheet = StyleSheet()
        guard let data,
              let xml = try? XMLDocument(data: data, options: [.nodePreserveAll]),
              let root = xml.rootElement() else {
            return sheet
        }

        if let docDefaults = directChild(named: "docDefaults", in: root),
           let rPrDefault = directChild(named: "rPrDefault", in: docDefaults),
           let rPr = directChild(named: "rPr", in: rPrDefault) {
            sheet.defaultRunStyle = parseRunProperties(rPr)
        }

        for styleEl in directChildren(named: "style", in: root) {
            guard let styleID = attributeValue(named: "styleId", on: styleEl), !styleID.isEmpty else {
                continue
            }
            let type = attributeValue(named: "type", on: styleEl)?.lowercased() ?? "paragraph"
            let isDefault = attributeValue(named: "default", on: styleEl) == "1"
            let name = directChild(named: "name", in: styleEl)
                .flatMap { attributeValue(named: "val", on: $0) } ?? ""
            let basedOn = directChild(named: "basedOn", in: styleEl)
                .flatMap { attributeValue(named: "val", on: $0) }

            let pPr = directChild(named: "pPr", in: styleEl)
            let outlineLvl = pPr.flatMap { directChild(named: "outlineLvl", in: $0) }
                .flatMap { attributeValue(named: "val", on: $0) }
                .flatMap(Int.init)
            let numPr = pPr.flatMap { directChild(named: "numPr", in: $0) }
            let numID = numPr.flatMap { directChild(named: "numId", in: $0) }
                .flatMap { attributeValue(named: "val", on: $0) }
                .flatMap(Int.init)
            let ilvl = numPr.flatMap { directChild(named: "ilvl", in: $0) }
                .flatMap { attributeValue(named: "val", on: $0) }
                .flatMap(Int.init)
            let borderFlags = inspectParagraphBorders(pPr)
            let hasShading = pPr.flatMap { directChild(named: "shd", in: $0) } != nil

            let rPr = directChild(named: "rPr", in: styleEl)
            let runStyle = rPr.map(parseRunProperties) ?? TriStateRunStyle()

            let raw = RawStyle(
                styleID: styleID,
                type: type,
                name: name,
                basedOn: basedOn,
                outlineLvl: outlineLvl,
                numID: numID,
                ilvl: ilvl,
                hasLeftBorder: borderFlags.hasLeft,
                hasBoxBorder: borderFlags.isBox,
                hasShading: hasShading,
                runStyle: runStyle
            )
            sheet.stylesByID[styleID] = raw

            if type == "paragraph" && isDefault && sheet.defaultParagraphStyleID == nil {
                sheet.defaultParagraphStyleID = styleID
            }
        }

        return sheet
    }

    private static func headingLevelFromStyleName(_ name: String, styleID: String) -> (level: Int, isTitleStyle: Bool)? {
        let candidates = [
            name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            styleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        ].filter { !$0.isEmpty }

        for candidate in candidates {
            if candidate == "title" || candidate == "標題" || candidate == "标题" {
                return (1, true)
            }
            if candidate == "subtitle" || candidate == "副標題" || candidate == "副标题" {
                return (2, false)
            }
            for level in 1...6 {
                if candidate == "heading \(level)"
                    || candidate == "heading\(level)"
                    || candidate == "h\(level)"
                    || candidate == "標題 \(level)"
                    || candidate == "標題\(level)"
                    || candidate == "标题 \(level)"
                    || candidate == "标题\(level)"
                    || candidate == "titre \(level)"
                    || candidate == "titre\(level)"
                    || candidate == "überschrift \(level)"
                    || candidate == "überschrift\(level)" {
                    return (level, false)
                }
            }
        }
        return nil
    }

    private static func isCodeStyleName(_ name: String, styleID: String) -> Bool {
        let candidates = [
            name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            styleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        ]
        for candidate in candidates where !candidate.isEmpty {
            if candidate == "code"
                || candidate == "code char"
                || candidate == "codechar"
                || candidate == "code block"
                || candidate == "codeblock"
                || candidate == "source code"
                || candidate == "sourcecode"
                || candidate == "verbatim"
                || candidate == "verbatim char"
                || candidate == "html preformatted"
                || candidate == "monospace" {
                return true
            }
        }
        return false
    }

    private static func parseRunProperties(_ rPr: XMLElement) -> TriStateRunStyle {
        var style = TriStateRunStyle()

        if let bEl = directChild(named: "b", in: rPr) ?? directChild(named: "bCs", in: rPr) {
            style.bold = parseOOXMLBool(bEl)
        }
        if let iEl = directChild(named: "i", in: rPr) ?? directChild(named: "iCs", in: rPr) {
            style.italic = parseOOXMLBool(iEl)
        }
        if let strikeEl = directChild(named: "strike", in: rPr) ?? directChild(named: "dstrike", in: rPr) {
            style.strikethrough = parseOOXMLBool(strikeEl)
        }
        if let vertEl = directChild(named: "vertAlign", in: rPr),
           let val = attributeValue(named: "val", on: vertEl)?.lowercased() {
            if val == "superscript" {
                style.superscript = true
                style.subscriptText = false
            } else if val == "subscript" {
                style.subscriptText = true
                style.superscript = false
            } else if val == "baseline" {
                style.superscript = false
                style.subscriptText = false
            }
        }
        if let rFonts = directChild(named: "rFonts", in: rPr) {
            let fontNames = [
                attributeValue(named: "ascii", on: rFonts),
                attributeValue(named: "hAnsi", on: rFonts),
                attributeValue(named: "cs", on: rFonts)
            ].compactMap { $0?.lowercased() }

            if !fontNames.isEmpty {
                let isMono = fontNames.contains { font in
                    monospaceFontTokens.contains { font.contains($0) }
                }
                if isMono {
                    style.code = true
                }
            }
        }

        return style
    }

    private static func parseOOXMLBool(_ element: XMLElement) -> Bool {
        guard let val = attributeValue(named: "val", on: element)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !val.isEmpty else {
            return true
        }
        return !(val == "0" || val == "false" || val == "off" || val == "none")
    }

    private struct BorderFlags {
        let hasTop: Bool
        let hasLeft: Bool
        let hasBottom: Bool
        let hasRight: Bool

        var isBox: Bool { hasTop && hasLeft && hasBottom && hasRight }
    }

    private static func inspectParagraphBorders(_ pPr: XMLElement?) -> BorderFlags {
        guard let pPr, let pBdr = directChild(named: "pBdr", in: pPr) else {
            return BorderFlags(hasTop: false, hasLeft: false, hasBottom: false, hasRight: false)
        }
        func hasVisibleBorder(_ side: String) -> Bool {
            guard let el = directChild(named: side, in: pBdr) else { return false }
            let val = attributeValue(named: "val", on: el)?.lowercased() ?? "single"
            return val != "none" && val != "nil"
        }
        return BorderFlags(
            hasTop: hasVisibleBorder("top"),
            hasLeft: hasVisibleBorder("left"),
            hasBottom: hasVisibleBorder("bottom"),
            hasRight: hasVisibleBorder("right")
        )
    }

    // MARK: - Numbering Parsing

    private struct NumberingLevel {
        let ordered: Bool
        let start: Int
    }

    private struct NumberingTable {
        var abstractLevels: [Int: [Int: NumberingLevel]] = [:]
        var numToAbstract: [Int: Int] = [:]
        var numOverrides: [Int: [Int: NumberingLevel]] = [:]

        func levelInfo(numID: Int, ilvl: Int) -> NumberingLevel {
            if let override = numOverrides[numID]?[ilvl] {
                return override
            }
            if let abstractID = numToAbstract[numID],
               let level = abstractLevels[abstractID]?[ilvl] {
                return level
            }
            return NumberingLevel(ordered: false, start: 1)
        }
    }

    private static func parseNumbering(data: Data?) -> NumberingTable {
        var table = NumberingTable()
        guard let data,
              let xml = try? XMLDocument(data: data, options: [.nodePreserveAll]),
              let root = xml.rootElement() else {
            return table
        }

        for abstractEl in directChildren(named: "abstractNum", in: root) {
            guard let abstractID = attributeValue(named: "abstractNumId", on: abstractEl).flatMap(Int.init) else {
                continue
            }
            var levels: [Int: NumberingLevel] = [:]
            for lvlEl in directChildren(named: "lvl", in: abstractEl) {
                guard let ilvl = attributeValue(named: "ilvl", on: lvlEl).flatMap(Int.init) else { continue }
                let numFmt = directChild(named: "numFmt", in: lvlEl)
                    .flatMap { attributeValue(named: "val", on: $0) }?.lowercased() ?? "bullet"
                let start = directChild(named: "start", in: lvlEl)
                    .flatMap { attributeValue(named: "val", on: $0) }
                    .flatMap(Int.init) ?? 1
                levels[ilvl] = NumberingLevel(ordered: isOrderedNumFmt(numFmt), start: max(1, start))
            }
            table.abstractLevels[abstractID] = levels
        }

        for numEl in directChildren(named: "num", in: root) {
            guard let numID = attributeValue(named: "numId", on: numEl).flatMap(Int.init),
                  let abstractID = directChild(named: "abstractNumId", in: numEl)
                    .flatMap({ attributeValue(named: "val", on: $0) })
                    .flatMap(Int.init) else {
                continue
            }
            table.numToAbstract[numID] = abstractID

            for overrideEl in directChildren(named: "lvlOverride", in: numEl) {
                guard let ilvl = attributeValue(named: "ilvl", on: overrideEl).flatMap(Int.init) else { continue }
                let baseLevel = table.abstractLevels[abstractID]?[ilvl] ?? NumberingLevel(ordered: false, start: 1)
                let startOverride = directChild(named: "startOverride", in: overrideEl)
                    .flatMap { attributeValue(named: "val", on: $0) }
                    .flatMap(Int.init)
                if let lvlEl = directChild(named: "lvl", in: overrideEl) {
                    let numFmt = directChild(named: "numFmt", in: lvlEl)
                        .flatMap { attributeValue(named: "val", on: $0) }?.lowercased() ?? "bullet"
                    let start = startOverride ?? (directChild(named: "start", in: lvlEl)
                        .flatMap { attributeValue(named: "val", on: $0) }
                        .flatMap(Int.init) ?? baseLevel.start)
                    table.numOverrides[numID, default: [:]][ilvl] = NumberingLevel(
                        ordered: isOrderedNumFmt(numFmt),
                        start: max(1, start)
                    )
                } else if let startOverride {
                    table.numOverrides[numID, default: [:]][ilvl] = NumberingLevel(
                        ordered: baseLevel.ordered,
                        start: max(1, startOverride)
                    )
                }
            }
        }

        return table
    }

    private static func isOrderedNumFmt(_ fmt: String) -> Bool {
        switch fmt {
        case "bullet", "none":
            return false
        default:
            return true
        }
    }

    // MARK: - Media Security Limits (L3)

    static let maxMediaCount = 200
    static let maxSingleMediaBytes = 20 * 1024 * 1024
    static let maxTotalMediaBytes = 100 * 1024 * 1024

    /// Strict allowlist of safe raster image extensions permitted for DOCX media extraction.
    /// Excludes active/scriptable formats (e.g. `.html`, `.svg`, `.command`, `.js`, `.bin`).
    static func allowedMediaMIMEType(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "tif", "tiff": return "image/tiff"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "avif": return "image/avif"
        default:
            return nil
        }
    }

    // MARK: - Media Registry

    private struct MediaRegistry {
        var items: [String: DocxMediaItem] = [:]
        var orderedIDs: [String] = []
        var usedSuggestedNames: Set<String> = []
        var totalBytes: Int = 0

        mutating func register(archivePath: String, data: Data) -> DocxMediaItem? {
            if let existing = items[archivePath] {
                return existing
            }
            let originalFileName = (archivePath as NSString).lastPathComponent
            let ext = (originalFileName as NSString).pathExtension.lowercased()
            guard !ext.isEmpty,
                  let mime = DocxParser.allowedMediaMIMEType(forExtension: ext) else {
                return nil
            }
            guard !data.isEmpty,
                  data.count <= DocxParser.maxSingleMediaBytes,
                  orderedIDs.count < DocxParser.maxMediaCount,
                  totalBytes + data.count <= DocxParser.maxTotalMediaBytes else {
                return nil
            }

            let stem = (originalFileName as NSString).deletingPathExtension
            let cleanStem = sanitizeMediaStem(stem.isEmpty ? "image" : stem)
            let suggestedName = uniqueSuggestedFileName(stem: cleanStem, ext: ext)

            let item = DocxMediaItem(
                id: archivePath,
                originalFileName: originalFileName,
                suggestedFileName: suggestedName,
                fileExtension: ext,
                mimeType: mime,
                data: data
            )
            items[archivePath] = item
            orderedIDs.append(archivePath)
            totalBytes += data.count
            return item
        }

        private mutating func uniqueSuggestedFileName(stem: String, ext: String) -> String {
            var candidate = "\(stem).\(ext)"
            var suffix = 2
            while usedSuggestedNames.contains(candidate.lowercased()) {
                candidate = "\(stem)_\(suffix).\(ext)"
                suffix += 1
            }
            usedSuggestedNames.insert(candidate.lowercased())
            return candidate
        }

        private func sanitizeMediaStem(_ raw: String) -> String {
            let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<> ")
            let cleaned = raw.components(separatedBy: forbidden).filter { !$0.isEmpty }.joined(separator: "_")
            return cleaned.isEmpty ? "image" : cleaned
        }
    }

    // MARK: - Parse Context & Block Traversal

    private struct ParseContext {
        let lookup: ArchiveLookup
        var baseDir: String
        var rels: [String: RelationshipEntry]
        let styles: StyleSheet
        let numbering: NumberingTable
        let validFootnoteIDs: Set<String>
        let validEndnoteIDs: Set<String>
        var mediaRegistry: MediaRegistry
    }

    private static func parseContainerChildren(
        _ container: XMLElement,
        context: inout ParseContext
    ) -> [DocxBlock] {
        var blocks: [DocxBlock] = []
        for node in container.children ?? [] {
            guard let el = node as? XMLElement else { continue }
            switch localName(of: el) {
            case "p":
                if let block = parseParagraph(el, context: &context) {
                    blocks.append(block)
                }
            case "tbl":
                if let table = parseTable(el, context: &context) {
                    blocks.append(.table(table))
                }
            case "sdt":
                if let content = directChild(named: "sdtContent", in: el) {
                    blocks.append(contentsOf: parseContainerChildren(content, context: &context))
                }
            case "ins", "moveTo", "customXml":
                blocks.append(contentsOf: parseContainerChildren(el, context: &context))
            case "del", "moveFrom", "sectPr", "bookmarkStart", "bookmarkEnd":
                continue
            default:
                break
            }
        }
        return blocks
    }

    private static func parseParagraph(
        _ p: XMLElement,
        context: inout ParseContext
    ) -> DocxBlock? {
        let pPr = directChild(named: "pPr", in: p)
        let styleID = pPr.flatMap { directChild(named: "pStyle", in: $0) }
            .flatMap { attributeValue(named: "val", on: $0) }
        let resolvedStyle = context.styles.resolveParagraphStyle(styleID: styleID)

        // Direct paragraph outlineLvl overrides style outlineLvl
        let directOutlineLvl = pPr.flatMap { directChild(named: "outlineLvl", in: $0) }
            .flatMap { attributeValue(named: "val", on: $0) }
            .flatMap(Int.init)
        let headingLevel: Int?
        let isTitleStyle: Bool
        if let directOutlineLvl, (0...5).contains(directOutlineLvl) {
            headingLevel = directOutlineLvl + 1
            isTitleStyle = false
        } else {
            headingLevel = resolvedStyle.headingLevel
            isTitleStyle = resolvedStyle.isTitleStyle
        }

        // Direct paragraph rPr overrides paragraph style rPr.
        // For Heading and Quote styles, suppress the paragraph style's decorative bold/italic
        // so Word's default Heading (bold) and Quote (italic) visual styling doesn't add noisy
        // outer ** / * markers in Markdown while still honoring explicit run-level formatting.
        var paragraphRunBase = resolvedStyle.runStyle
        if headingLevel != nil {
            paragraphRunBase.bold = nil
            paragraphRunBase.italic = nil
        } else if resolvedStyle.isQuote {
            paragraphRunBase.italic = nil
        }
        if let directPPrRPr = pPr.flatMap({ directChild(named: "rPr", in: $0) }) {
            paragraphRunBase.applyOverlay(parseRunProperties(directPPrRPr))
        }

        let borderFlags = inspectParagraphBorders(pPr)
        let hasShading = pPr.flatMap { directChild(named: "shd", in: $0) } != nil

        // Parse inline contents
        let inlines = parseParagraphInlines(p, paragraphRunBase: paragraphRunBase, context: &context)

        // Check horizontal rule (empty paragraph with visible bottom border)
        if !hasVisibleContent(inlines) {
            if borderFlags.hasBottom && !borderFlags.isBox {
                return .horizontalRule
            }
            return nil
        }

        // 1. Heading
        if let headingLevel {
            return .heading(level: headingLevel, inlines: inlines, isTitleStyle: isTitleStyle)
        }

        // 2. List item (direct numPr or style-inherited numPr; numId == 0 disables numbering)
        let directNumPr = pPr.flatMap { directChild(named: "numPr", in: $0) }
        let directNumID = directNumPr.flatMap { directChild(named: "numId", in: $0) }
            .flatMap { attributeValue(named: "val", on: $0) }
            .flatMap(Int.init)
        let directIlvl = directNumPr.flatMap { directChild(named: "ilvl", in: $0) }
            .flatMap { attributeValue(named: "val", on: $0) }
            .flatMap(Int.init)

        let effectiveNumID: Int?
        let effectiveIlvl: Int
        if let directNumID {
            effectiveNumID = directNumID > 0 ? directNumID : nil
            effectiveIlvl = directIlvl ?? 0
        } else if let styleNumID = resolvedStyle.numID, styleNumID > 0 {
            effectiveNumID = styleNumID
            effectiveIlvl = directIlvl ?? resolvedStyle.ilvl ?? 0
        } else {
            effectiveNumID = nil
            effectiveIlvl = 0
        }

        if let numID = effectiveNumID {
            let levelInfo = context.numbering.levelInfo(numID: numID, ilvl: effectiveIlvl)
            return .listItem(
                ordered: levelInfo.ordered,
                level: max(0, effectiveIlvl),
                numID: numID,
                start: levelInfo.start,
                inlines: inlines
            )
        }

        // 3. Code block detection (code style, or boxed/shaded all-monospace paragraph)
        let allTextIsCode = isParagraphPureCode(inlines)
        if resolvedStyle.isCodeBlock || ((borderFlags.isBox || hasShading) && allTextIsCode) {
            let lines = extractPlainCodeLines(from: inlines)
            if !lines.isEmpty {
                return .codeBlock(lines: lines)
            }
        }

        // 4. Blockquote
        if resolvedStyle.isQuote || (borderFlags.hasLeft && !borderFlags.isBox) {
            return .blockquote(inlines: inlines)
        }

        // 5. Regular paragraph
        return .paragraph(inlines: inlines)
    }

    private static func coalesceAdjacentCodeBlocks(_ blocks: [DocxBlock]) -> [DocxBlock] {
        var result: [DocxBlock] = []
        for block in blocks {
            if case .codeBlock(let lines) = block,
               case .codeBlock(let prevLines)? = result.last {
                result[result.count - 1] = .codeBlock(lines: prevLines + lines)
            } else {
                result.append(block)
            }
        }
        return result
    }

    // MARK: - Paragraph Inline Parsing (including Complex Field Hyperlinks)

    private struct FieldHyperlinkState {
        var depth: Int = 0
        var inInstruction: Bool = false
        var inDisplay: Bool = false
        var instructionBuffer: String = ""
        var displayInlines: [DocxInline] = []
    }

    private static func emitInline(
        _ inline: DocxInline,
        into result: inout [DocxInline],
        fieldState: inout FieldHyperlinkState
    ) {
        if fieldState.depth > 0 && fieldState.inDisplay {
            fieldState.displayInlines.append(inline)
        } else if fieldState.depth > 0 && fieldState.inInstruction {
            // Suppress instruction display output
        } else {
            result.append(inline)
        }
    }

    private static func parseParagraphInlines(
        _ container: XMLElement,
        paragraphRunBase: TriStateRunStyle,
        context: inout ParseContext
    ) -> [DocxInline] {
        var result: [DocxInline] = []
        var fieldState = FieldHyperlinkState()

        func visitElement(_ el: XMLElement) {
            switch localName(of: el) {
            case "r":
                processRun(
                    el,
                    paragraphRunBase: paragraphRunBase,
                    result: &result,
                    fieldState: &fieldState,
                    context: &context
                )

            case "hyperlink":
                let relID = attributeValue(named: "id", on: el)
                let anchor = attributeValue(named: "anchor", on: el)
                let url: String?
                if let relID, let entry = context.rels[relID] {
                    url = entry.target
                } else if let anchor, !anchor.isEmpty {
                    url = "#\(anchor)"
                } else {
                    url = nil
                }
                let children = parseParagraphInlines(el, paragraphRunBase: paragraphRunBase, context: &context)
                if let url, !url.isEmpty {
                    emitInline(.link(url: url, children: children), into: &result, fieldState: &fieldState)
                } else {
                    for child in children {
                        emitInline(child, into: &result, fieldState: &fieldState)
                    }
                }

            case "fldSimple":
                let instr = attributeValue(named: "instr", on: el) ?? ""
                let children = parseParagraphInlines(el, paragraphRunBase: paragraphRunBase, context: &context)
                if let url = extractHyperlinkURL(fromFieldInstruction: instr) {
                    emitInline(.link(url: url, children: children), into: &result, fieldState: &fieldState)
                } else {
                    for child in children {
                        emitInline(child, into: &result, fieldState: &fieldState)
                    }
                }

            case "ins", "moveTo", "smartTag", "customXml":
                for child in el.children ?? [] {
                    if let childEl = child as? XMLElement {
                        visitElement(childEl)
                    }
                }

            case "sdt":
                if let content = directChild(named: "sdtContent", in: el) {
                    for child in content.children ?? [] {
                        if let childEl = child as? XMLElement {
                            visitElement(childEl)
                        }
                    }
                }

            case "oMathPara":
                let mathElements = directChildren(named: "oMath", in: el)
                let latex = mathElements.map(convertOMMLToLaTeX).joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !latex.isEmpty {
                    emitInline(.math(latex: latex, isDisplay: true), into: &result, fieldState: &fieldState)
                }

            case "oMath":
                let latex = convertOMMLToLaTeX(el).trimmingCharacters(in: .whitespacesAndNewlines)
                if !latex.isEmpty {
                    emitInline(.math(latex: latex, isDisplay: false), into: &result, fieldState: &fieldState)
                }

            case "del", "moveFrom", "pPr", "proofErr", "bookmarkStart", "bookmarkEnd", "commentRangeStart", "commentRangeEnd":
                break

            default:
                break
            }
        }

        for node in container.children ?? [] {
            if let el = node as? XMLElement {
                visitElement(el)
            }
        }

        // Flush any unclosed field display runs safely
        if !fieldState.displayInlines.isEmpty {
            result.append(contentsOf: fieldState.displayInlines)
        }

        return result
    }

    private static func processRun(
        _ runEl: XMLElement,
        paragraphRunBase: TriStateRunStyle,
        result: inout [DocxInline],
        fieldState: inout FieldHyperlinkState,
        context: inout ParseContext
    ) {
        let rPr = directChild(named: "rPr", in: runEl)
        var effectiveStyle = paragraphRunBase
        if let rStyleID = rPr.flatMap({ directChild(named: "rStyle", in: $0) })
            .flatMap({ attributeValue(named: "val", on: $0) }) {
            effectiveStyle.applyOverlay(context.styles.resolveCharacterRunStyle(styleID: rStyleID))
        }
        if let rPr {
            effectiveStyle.applyOverlay(parseRunProperties(rPr))
        }
        let resolvedRunStyle = effectiveStyle.resolved()

        for node in runEl.children ?? [] {
            guard let child = node as? XMLElement else { continue }
            switch localName(of: child) {
            case "fldChar":
                let charType = attributeValue(named: "fldCharType", on: child)?.lowercased()
                switch charType {
                case "begin":
                    if fieldState.depth == 0 {
                        fieldState.inInstruction = true
                        fieldState.inDisplay = false
                        fieldState.instructionBuffer = ""
                        fieldState.displayInlines = []
                    }
                    fieldState.depth += 1
                case "separate":
                    if fieldState.depth == 1 {
                        fieldState.inInstruction = false
                        fieldState.inDisplay = true
                    }
                case "end":
                    if fieldState.depth > 0 {
                        fieldState.depth -= 1
                        if fieldState.depth == 0 {
                            let instr = fieldState.instructionBuffer
                            let display = fieldState.displayInlines
                            fieldState.inInstruction = false
                            fieldState.inDisplay = false
                            fieldState.instructionBuffer = ""
                            fieldState.displayInlines = []

                            if let url = extractHyperlinkURL(fromFieldInstruction: instr) {
                                result.append(.link(url: url, children: display))
                            } else {
                                result.append(contentsOf: display)
                            }
                        }
                    }
                default:
                    break
                }

            case "instrText":
                if fieldState.depth > 0 && fieldState.inInstruction {
                    fieldState.instructionBuffer.append(child.stringValue ?? "")
                }

            case "t":
                let text = child.stringValue ?? ""
                if !text.isEmpty {
                    emitInline(.text(text, style: resolvedRunStyle), into: &result, fieldState: &fieldState)
                }

            case "tab":
                emitInline(.text("\t", style: resolvedRunStyle), into: &result, fieldState: &fieldState)

            case "br":
                let brType = attributeValue(named: "type", on: child)?.lowercased()
                if brType != "page" && brType != "column" {
                    emitInline(.lineBreak, into: &result, fieldState: &fieldState)
                }

            case "cr":
                emitInline(.lineBreak, into: &result, fieldState: &fieldState)

            case "noBreakHyphen":
                emitInline(.text("-", style: resolvedRunStyle), into: &result, fieldState: &fieldState)

            case "drawing":
                if let imageInline = parseDrawingImage(child, context: &context) {
                    emitInline(imageInline, into: &result, fieldState: &fieldState)
                }

            case "pict":
                if let imageInline = parsePictImage(child, context: &context) {
                    emitInline(imageInline, into: &result, fieldState: &fieldState)
                }

            case "footnoteReference":
                if let id = attributeValue(named: "id", on: child),
                   context.validFootnoteIDs.contains(id) {
                    emitInline(.footnoteRef(id: id, isEndnote: false), into: &result, fieldState: &fieldState)
                }

            case "endnoteReference":
                if let id = attributeValue(named: "id", on: child),
                   context.validEndnoteIDs.contains(id) {
                    emitInline(.footnoteRef(id: id, isEndnote: true), into: &result, fieldState: &fieldState)
                }

            default:
                break
            }
        }
    }

    private static func extractHyperlinkURL(fromFieldInstruction instruction: String) -> String? {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.uppercased().hasPrefix("HYPERLINK") else { return nil }
        let remainder = String(trimmed.dropFirst("HYPERLINK".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Match quoted URL: HYPERLINK "https://..." or HYPERLINK \l "anchor"
        if remainder.hasPrefix("\"") {
            let afterOpen = remainder.dropFirst()
            if let closeQuote = afterOpen.firstIndex(of: "\"") {
                let url = String(afterOpen[..<closeQuote]).trimmingCharacters(in: .whitespacesAndNewlines)
                return url.isEmpty ? nil : url
            }
        } else if remainder.lowercased().hasPrefix("\\l ") {
            let afterFlag = String(remainder.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            let cleaned = afterFlag.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return cleaned.isEmpty ? nil : "#\(cleaned)"
        } else if let firstToken = remainder.split(whereSeparator: \.isWhitespace).first {
            let url = String(firstToken)
            return url.isEmpty ? nil : url
        }
        return nil
    }

    // MARK: - Image Parsing (DrawingML & Legacy VML)

    private static func parseDrawingImage(_ drawingEl: XMLElement, context: inout ParseContext) -> DocxInline? {
        guard let blip = firstDescendant(named: "blip", in: drawingEl) else {
            return nil
        }
        guard let relID = attributeValue(named: "embed", on: blip)
            ?? attributeValue(named: "link", on: blip),
              let rel = context.rels[relID] else {
            return nil
        }

        let archivePath = context.lookup.canonicalPath(
            for: normalizeArchivePath(rel.target, relativeTo: context.baseDir)
        )
        guard let mediaData = context.lookup.data(for: archivePath) else {
            return nil
        }

        guard let item = context.mediaRegistry.register(archivePath: archivePath, data: mediaData) else {
            return nil
        }
        let docPr = firstDescendant(named: "docPr", in: drawingEl)
        let altText = [
            docPr.flatMap { attributeValue(named: "descr", on: $0) },
            docPr.flatMap { attributeValue(named: "title", on: $0) },
            docPr.flatMap { attributeValue(named: "name", on: $0) },
            (item.originalFileName as NSString).deletingPathExtension
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first(where: { !$0.isEmpty }) ?? "Image"

        return .image(mediaID: item.id, altText: altText)
    }

    private static func parsePictImage(_ pictEl: XMLElement, context: inout ParseContext) -> DocxInline? {
        guard let imageDataEl = firstDescendant(named: "imagedata", in: pictEl) else {
            return nil
        }
        guard let relID = attributeValue(named: "id", on: imageDataEl),
              let rel = context.rels[relID] else {
            return nil
        }

        let archivePath = context.lookup.canonicalPath(
            for: normalizeArchivePath(rel.target, relativeTo: context.baseDir)
        )
        guard let mediaData = context.lookup.data(for: archivePath) else {
            return nil
        }

        guard let item = context.mediaRegistry.register(archivePath: archivePath, data: mediaData) else {
            return nil
        }
        let alt = attributeValue(named: "title", on: imageDataEl)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let altText = (alt?.isEmpty == false)
            ? alt!
            : (item.originalFileName as NSString).deletingPathExtension
        return .image(mediaID: item.id, altText: altText.isEmpty ? "Image" : altText)
    }

    // MARK: - Table Parsing

    private static func parseTable(_ tblEl: XMLElement, context: inout ParseContext) -> DocxTable? {
        var rows: [DocxTableRow] = []
        for trEl in directChildren(named: "tr", in: tblEl) {
            let trPr = directChild(named: "trPr", in: trEl)
            let isHeader = trPr.flatMap { directChild(named: "tblHeader", in: $0) } != nil

            var cells: [DocxTableCell] = []
            for tcEl in directChildren(named: "tc", in: trEl) {
                let tcPr = directChild(named: "tcPr", in: tcEl)
                let gridSpan = max(
                    1,
                    tcPr.flatMap { directChild(named: "gridSpan", in: $0) }
                        .flatMap { attributeValue(named: "val", on: $0) }
                        .flatMap(Int.init) ?? 1
                )

                var isVMergeContinuation = false
                if let vMergeEl = tcPr.flatMap({ directChild(named: "vMerge", in: $0) }) {
                    let val = attributeValue(named: "val", on: vMergeEl)?.lowercased()
                    if val == nil || val == "continue" || val == "" {
                        isVMergeContinuation = true
                    }
                }

                let cellParagraphs = parseTableCellParagraphs(tcEl, context: &context)
                cells.append(
                    DocxTableCell(
                        paragraphs: cellParagraphs,
                        gridSpan: gridSpan,
                        isVerticalMergeContinuation: isVMergeContinuation
                    )
                )
            }

            if !cells.isEmpty {
                rows.append(DocxTableRow(cells: cells, isHeader: isHeader))
            }
        }

        guard !rows.isEmpty else { return nil }
        return DocxTable(rows: rows)
    }

    private static func parseTableCellParagraphs(
        _ tcEl: XMLElement,
        context: inout ParseContext
    ) -> [[DocxInline]] {
        var paragraphs: [[DocxInline]] = []
        for node in tcEl.children ?? [] {
            guard let child = node as? XMLElement else { continue }
            switch localName(of: child) {
            case "p":
                if let block = parseParagraph(child, context: &context) {
                    paragraphs.append(contentsOf: inlinesFromCellBlock(block))
                }
            case "tbl":
                // Flatten nested table rows into cell lines so content isn't lost
                if let nested = parseTable(child, context: &context) {
                    for row in nested.rows {
                        var rowInlines: [DocxInline] = []
                        for (idx, cell) in row.cells.enumerated() {
                            if idx > 0 {
                                rowInlines.append(.text(" / ", style: DocxRunStyle()))
                            }
                            for (pIdx, p) in cell.paragraphs.enumerated() {
                                if pIdx > 0 {
                                    rowInlines.append(.text(" ", style: DocxRunStyle()))
                                }
                                rowInlines.append(contentsOf: p)
                            }
                        }
                        if hasVisibleContent(rowInlines) {
                            paragraphs.append(rowInlines)
                        }
                    }
                }
            case "sdt":
                if let content = directChild(named: "sdtContent", in: child) {
                    paragraphs.append(contentsOf: parseTableCellParagraphs(content, context: &context))
                }
            default:
                break
            }
        }
        return paragraphs
    }

    private static func inlinesFromCellBlock(_ block: DocxBlock) -> [[DocxInline]] {
        switch block {
        case .heading(_, let inlines, _),
             .paragraph(let inlines),
             .blockquote(let inlines):
            return [inlines]
        case .listItem(let ordered, _, _, _, let inlines):
            let bullet = ordered ? "• " : "- "
            return [[.text(bullet, style: DocxRunStyle())] + inlines]
        case .codeBlock(let lines):
            return lines.map { [.text($0, style: DocxRunStyle(code: true))] }
        case .table, .horizontalRule:
            return []
        }
    }

    // MARK: - Notes (Footnotes / Endnotes) & Headers / Footers

    private static func parseNotes(
        data: Data?,
        itemElementName: String,
        isEndnote: Bool,
        baseDir: String,
        rels: [String: RelationshipEntry],
        lookup: ArchiveLookup,
        styles: StyleSheet,
        numbering: NumberingTable,
        mediaRegistry: inout MediaRegistry
    ) -> [DocxNote] {
        guard let data,
              let xml = try? XMLDocument(data: data, options: [.nodePreserveAll]),
              let root = xml.rootElement() else {
            return []
        }

        var notes: [DocxNote] = []
        var noteContext = ParseContext(
            lookup: lookup,
            baseDir: baseDir,
            rels: rels,
            styles: styles,
            numbering: numbering,
            validFootnoteIDs: [],
            validEndnoteIDs: [],
            mediaRegistry: mediaRegistry
        )

        for noteEl in directChildren(named: itemElementName, in: root) {
            guard let id = attributeValue(named: "id", on: noteEl) else { continue }
            if let numericID = Int(id), numericID <= 0 { continue }
            let noteType = attributeValue(named: "type", on: noteEl)?.lowercased()
            if noteType == "separator" || noteType == "continuationseparator" || noteType == "continuationnotice" {
                continue
            }

            let blocks = coalesceAdjacentCodeBlocks(parseContainerChildren(noteEl, context: &noteContext))
            if !blocks.isEmpty {
                notes.append(DocxNote(id: id, isEndnote: isEndnote, blocks: blocks))
            }
        }

        mediaRegistry = noteContext.mediaRegistry
        return notes
    }

    private static func parseHeadersAndFooters(
        body: XMLElement,
        context: inout ParseContext
    ) -> (headers: [DocxBlock], footers: [DocxBlock]) {
        let sectPrElements = elements(named: "sectPr", in: body)
        var seenHeaderPaths = Set<String>()
        var seenFooterPaths = Set<String>()
        var headerBlocks: [DocxBlock] = []
        var footerBlocks: [DocxBlock] = []

        for sectPr in sectPrElements {
            for ref in directChildren(named: "headerReference", in: sectPr) {
                guard let relID = attributeValue(named: "id", on: ref),
                      let rel = context.rels[relID] else { continue }
                let partPath = context.lookup.canonicalPath(
                    for: normalizeArchivePath(rel.target, relativeTo: context.baseDir)
                )
                guard seenHeaderPaths.insert(partPath).inserted else { continue }
                headerBlocks.append(contentsOf: parseAuxiliaryPart(at: partPath, context: &context))
            }

            for ref in directChildren(named: "footerReference", in: sectPr) {
                guard let relID = attributeValue(named: "id", on: ref),
                      let rel = context.rels[relID] else { continue }
                let partPath = context.lookup.canonicalPath(
                    for: normalizeArchivePath(rel.target, relativeTo: context.baseDir)
                )
                guard seenFooterPaths.insert(partPath).inserted else { continue }
                footerBlocks.append(contentsOf: parseAuxiliaryPart(at: partPath, context: &context))
            }
        }

        return (
            coalesceAdjacentCodeBlocks(headerBlocks),
            coalesceAdjacentCodeBlocks(footerBlocks)
        )
    }

    private static func parseAuxiliaryPart(
        at partPath: String,
        context: inout ParseContext
    ) -> [DocxBlock] {
        guard let data = context.lookup.data(for: partPath),
              let xml = try? XMLDocument(data: data, options: [.nodePreserveAll]),
              let root = xml.rootElement() else {
            return []
        }

        let partRels = parseRelationships(data: context.lookup.data(for: relationshipsPath(for: partPath)))
        let savedRels = context.rels
        let savedBaseDir = context.baseDir
        context.rels = partRels.isEmpty ? savedRels : partRels
        context.baseDir = directoryPrefix(of: partPath)
        defer {
            context.rels = savedRels
            context.baseDir = savedBaseDir
        }

        return parseContainerChildren(root, context: &context)
    }

    // MARK: - OMML Math to LaTeX

    private static func convertOMMLToLaTeX(_ element: XMLElement) -> String {
        switch localName(of: element) {
        case "t":
            return element.stringValue ?? ""

        case "r":
            return (element.children ?? [])
                .compactMap { $0 as? XMLElement }
                .filter { localName(of: $0) == "t" }
                .map { $0.stringValue ?? "" }
                .joined()

        case "f":
            let num = directChild(named: "num", in: element).map(convertOMMLChildren) ?? ""
            let den = directChild(named: "den", in: element).map(convertOMMLChildren) ?? ""
            return "\\frac{\(num)}{\(den)}"

        case "sSup":
            let base = directChild(named: "e", in: element).map(convertOMMLChildren) ?? ""
            let sup = directChild(named: "sup", in: element).map(convertOMMLChildren) ?? ""
            return "{\(base)}^{\(sup)}"

        case "sSub":
            let base = directChild(named: "e", in: element).map(convertOMMLChildren) ?? ""
            let sub = directChild(named: "sub", in: element).map(convertOMMLChildren) ?? ""
            return "{\(base)}_{\(sub)}"

        case "sSubSup":
            let base = directChild(named: "e", in: element).map(convertOMMLChildren) ?? ""
            let sub = directChild(named: "sub", in: element).map(convertOMMLChildren) ?? ""
            let sup = directChild(named: "sup", in: element).map(convertOMMLChildren) ?? ""
            return "{\(base)}_{\(sub)}^{\(sup)}"

        case "rad":
            let deg = directChild(named: "deg", in: element).map(convertOMMLChildren)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let body = directChild(named: "e", in: element).map(convertOMMLChildren) ?? ""
            if deg.isEmpty {
                return "\\sqrt{\(body)}"
            }
            return "\\sqrt[\(deg)]{\(body)}"

        case "d":
            let dPr = directChild(named: "dPr", in: element)
            let begChr = dPr.flatMap { directChild(named: "begChr", in: $0) }
                .flatMap { attributeValue(named: "val", on: $0) } ?? "("
            let endChr = dPr.flatMap { directChild(named: "endChr", in: $0) }
                .flatMap { attributeValue(named: "val", on: $0) } ?? ")"
            let inner = directChildren(named: "e", in: element)
                .map(convertOMMLChildren)
                .joined(separator: ", ")
            let leftDelim = begChr.isEmpty ? "." : begChr
            let rightDelim = endChr.isEmpty ? "." : endChr
            return "\\left\(leftDelim)\(inner)\\right\(rightDelim)"

        case "nary":
            let naryPr = directChild(named: "naryPr", in: element)
            let chr = naryPr.flatMap { directChild(named: "chr", in: $0) }
                .flatMap { attributeValue(named: "val", on: $0) } ?? "∫"
            let op: String
            switch chr {
            case "∑": op = "\\sum"
            case "∏": op = "\\prod"
            case "∫": op = "\\int"
            case "∬": op = "\\iint"
            case "∮": op = "\\oint"
            default: op = chr
            }
            let sub = directChild(named: "sub", in: element).map(convertOMMLChildren)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let sup = directChild(named: "sup", in: element).map(convertOMMLChildren)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let body = directChild(named: "e", in: element).map(convertOMMLChildren) ?? ""
            var out = op
            if !sub.isEmpty { out += "_{\(sub)}" }
            if !sup.isEmpty { out += "^{\(sup)}" }
            if !body.isEmpty { out += " \(body)" }
            return out

        case "m":
            let rows = directChildren(named: "mr", in: element).map { mr in
                directChildren(named: "e", in: mr).map(convertOMMLChildren).joined(separator: " & ")
            }
            return "\\begin{matrix}\(rows.joined(separator: " \\\\ "))\\end{matrix}"

        case "func":
            let fName = directChild(named: "fName", in: element).map(convertOMMLChildren) ?? ""
            let body = directChild(named: "e", in: element).map(convertOMMLChildren) ?? ""
            return "\(fName)\(body)"

        case "bar":
            let body = directChild(named: "e", in: element).map(convertOMMLChildren) ?? ""
            return "\\overline{\(body)}"

        case "acc":
            let body = directChild(named: "e", in: element).map(convertOMMLChildren) ?? ""
            return "\\hat{\(body)}"

        case "rPr", "ctrlPr", "fPr", "sSupPr", "sSubPr", "sSubSupPr", "radPr", "dPr", "naryPr", "mPr", "barPr", "accPr", "funcPr":
            return ""

        default:
            return convertOMMLChildren(element)
        }
    }

    private static func convertOMMLChildren(_ element: XMLElement) -> String {
        (element.children ?? [])
            .compactMap { $0 as? XMLElement }
            .map(convertOMMLToLaTeX)
            .joined()
    }

    // MARK: - Content & Code Helpers

    private static func hasVisibleContent(_ inlines: [DocxInline]) -> Bool {
        for inline in inlines {
            switch inline {
            case .text(let s, _):
                if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
            case .image, .math, .footnoteRef:
                return true
            case .link(_, let children):
                if hasVisibleContent(children) {
                    return true
                }
            case .lineBreak:
                continue
            }
        }
        return false
    }

    private static func isParagraphPureCode(_ inlines: [DocxInline]) -> Bool {
        var sawCodeText = false
        for inline in inlines {
            switch inline {
            case .text(let s, let style):
                if s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continue
                }
                if style.code {
                    sawCodeText = true
                } else {
                    return false
                }
            case .lineBreak:
                continue
            case .link, .image, .footnoteRef, .math:
                return false
            }
        }
        return sawCodeText
    }

    private static func extractPlainCodeLines(from inlines: [DocxInline]) -> [String] {
        var buffer = ""
        for inline in inlines {
            switch inline {
            case .text(let s, _):
                buffer.append(s)
            case .lineBreak:
                buffer.append("\n")
            case .link(_, let children):
                buffer.append(extractPlainCodeLines(from: children).joined(separator: "\n"))
            case .math(let latex, _):
                buffer.append(latex)
            case .image, .footnoteRef:
                break
            }
        }
        let normalized = buffer
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.components(separatedBy: "\n")
    }

    // MARK: - Summary Computation

    private static func computeSummary(
        blocks: [DocxBlock],
        headers: [DocxBlock],
        footers: [DocxBlock],
        footnotes: [DocxNote],
        endnotes: [DocxNote],
        mediaCount: Int
    ) -> DocxDocumentSummary {
        var headings = 0
        var paragraphs = 0
        var listItems = 0
        var tables = 0
        var mathCount = 0

        func countMath(in inlines: [DocxInline]) {
            for inline in inlines {
                switch inline {
                case .math:
                    mathCount += 1
                case .link(_, let children):
                    countMath(in: children)
                default:
                    break
                }
            }
        }

        for block in blocks {
            switch block {
            case .heading(_, let inlines, _):
                headings += 1
                countMath(in: inlines)
            case .paragraph(let inlines):
                paragraphs += 1
                countMath(in: inlines)
            case .listItem(_, _, _, _, let inlines):
                listItems += 1
                countMath(in: inlines)
            case .blockquote(let inlines):
                paragraphs += 1
                countMath(in: inlines)
            case .codeBlock:
                paragraphs += 1
            case .table(let table):
                tables += 1
                for row in table.rows {
                    for cell in row.cells {
                        for p in cell.paragraphs {
                            countMath(in: p)
                        }
                    }
                }
            case .horizontalRule:
                break
            }
        }

        return DocxDocumentSummary(
            headingCount: headings,
            paragraphCount: paragraphs,
            listItemCount: listItems,
            tableCount: tables,
            imageCount: mediaCount,
            footnoteCount: footnotes.count,
            endnoteCount: endnotes.count,
            mathCount: mathCount,
            hasHeadersOrFooters: !headers.isEmpty || !footers.isEmpty
        )
    }

    // MARK: - XML Helpers

    private static func localName(of element: XMLElement) -> String {
        if let local = element.localName, !local.isEmpty {
            return local
        }
        if let full = element.name {
            if let colon = full.lastIndex(of: ":") {
                return String(full[full.index(after: colon)...])
            }
            return full
        }
        return ""
    }

    private static func directChildren(named target: String, in element: XMLElement) -> [XMLElement] {
        (element.children ?? []).compactMap { node in
            guard let child = node as? XMLElement else { return nil }
            return localName(of: child) == target ? child : nil
        }
    }

    private static func directChild(named target: String, in element: XMLElement) -> XMLElement? {
        directChildren(named: target, in: element).first
    }

    private static func elements(named target: String, in element: XMLElement) -> [XMLElement] {
        var matches: [XMLElement] = []
        for child in element.children ?? [] {
            guard let el = child as? XMLElement else { continue }
            if localName(of: el) == target {
                matches.append(el)
            }
            matches.append(contentsOf: elements(named: target, in: el))
        }
        return matches
    }

    private static func firstDescendant(named target: String, in element: XMLElement) -> XMLElement? {
        for child in element.children ?? [] {
            guard let el = child as? XMLElement else { continue }
            if localName(of: el) == target {
                return el
            }
            if let nested = firstDescendant(named: target, in: el) {
                return nested
            }
        }
        return nil
    }

    private static func attributeValue(named target: String, on element: XMLElement) -> String? {
        for attr in element.attributes ?? [] {
            let local = attr.localName ?? {
                if let name = attr.name, let colon = name.lastIndex(of: ":") {
                    return String(name[name.index(after: colon)...])
                }
                return attr.name ?? ""
            }()
            if local == target {
                return attr.stringValue
            }
        }
        return nil
    }
}
