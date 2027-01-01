import Foundation

struct DocxStyleMap: Equatable {
    var normalStyleID: String?
    var headingStyleIDs: [Int: String] = [:]
    var listParagraphStyleID: String?
    var quoteStyleID: String?
    var hyperlinkStyleID: String?
    var codeCharStyleID: String?
    var tableStyleID: String?
}

struct DocxTableRowFormat: Equatable {
    var trPrXML: String?
    var tcPrXML: String?
    var pPrXML: String?
    var rPrXML: String?
}

struct DocxTableFormat: Equatable {
    enum Source: String, Equatable, Hashable {
        case sampleTable
        case tableStyle
        case builtInDefault
    }

    var source: Source
    var tblPrXML: String
    var headerRow: DocxTableRowFormat
    var bodyRow: DocxTableRowFormat
    var alternatingBodyRow: DocxTableRowFormat?
}

struct DocxTemplateSummary: Equatable, Hashable {
    let hasHeader: Bool
    let hasFooter: Bool
    let hasStyles: Bool
    let hasTableFormat: Bool
    let hasContentPlaceholder: Bool
    let styleCount: Int
    let tableFormatSource: DocxTableFormat.Source

    var preservedBadges: [String] {
        var badges: [String] = []
        if hasHeader { badges.append("Header") }
        if hasFooter { badges.append("Footer") }
        if hasStyles { badges.append("Styles") }
        if hasTableFormat { badges.append("Table Format") }
        if hasContentPlaceholder { badges.append("{{CONTENT}}") }
        return badges
    }
}

struct InspectedDocxTemplate {
    let archive: ZipArchive
    let documentXML: XMLDocument
    let styleMap: DocxStyleMap
    let tableFormat: DocxTableFormat
    let sectPrXML: String?
    let contentWidthTwips: Int
    let contentHeightTwips: Int
    let hasContentPlaceholder: Bool
    let summary: DocxTemplateSummary
}

enum DocxTemplateInspectorError: LocalizedError {
    case missingDocumentXML
    case malformedDocumentXML

    var errorDescription: String? {
        switch self {
        case .missingDocumentXML:
            return "Master template is missing word/document.xml."
        case .malformedDocumentXML:
            return "Master template contains malformed XML in word/document.xml."
        }
    }
}

/// Inspects a Master Template (.docx / .dotx) to extract styles, headers/footers, section layout,
/// table formatting (from sample tables or styles.xml), and optional `{{CONTENT}}` placeholder.
enum DocxTemplateInspector {
    static let defaultA4WidthTwips = 11906
    static let defaultA4HeightTwips = 16838
    static let defaultMarginTwips = 1440
    static let contentPlaceholderToken = "{{CONTENT}}"

    static func inspect(archive: ZipArchive) throws -> InspectedDocxTemplate {
        guard let documentData = archive.data(for: "word/document.xml") else {
            throw DocxTemplateInspectorError.missingDocumentXML
        }

        let documentXML: XMLDocument
        do {
            documentXML = try XMLDocument(data: documentData, options: [.nodePreserveAll])
        } catch {
            throw DocxTemplateInspectorError.malformedDocumentXML
        }

        let (styleMap, styleCount) = parseStyles(from: archive.data(for: "word/styles.xml"))
        let sectPrNode = extractSectPr(from: documentXML)
        let sectPrXML = sectPrNode?.xmlString(options: [.nodePreserveAll])
        let contentWidthTwips = computeContentWidthTwips(from: sectPrNode)
        let contentHeightTwips = computeContentHeightTwips(from: sectPrNode)

        let hasHeaderInArchive = archive.orderedNames.contains { name in
            name.hasPrefix("word/header") && name.hasSuffix(".xml")
        }
        let hasFooterInArchive = archive.orderedNames.contains { name in
            name.hasPrefix("word/footer") && name.hasSuffix(".xml")
        }
        let hasHeaderRef = sectPrNode.map { !elements(named: "headerReference", in: $0).isEmpty } ?? false
        let hasFooterRef = sectPrNode.map { !elements(named: "footerReference", in: $0).isEmpty } ?? false
        let hasHeader = hasHeaderInArchive || hasHeaderRef
        let hasFooter = hasFooterInArchive || hasFooterRef

        let tableFormat = extractTableFormat(
            from: documentXML,
            styleMap: styleMap,
            contentWidthTwips: contentWidthTwips
        )
        let hasContentPlaceholder = detectContentPlaceholder(in: documentXML)

        let summary = DocxTemplateSummary(
            hasHeader: hasHeader,
            hasFooter: hasFooter,
            hasStyles: styleCount > 0,
            hasTableFormat: tableFormat.source != .builtInDefault,
            hasContentPlaceholder: hasContentPlaceholder,
            styleCount: styleCount,
            tableFormatSource: tableFormat.source
        )

        return InspectedDocxTemplate(
            archive: archive,
            documentXML: documentXML,
            styleMap: styleMap,
            tableFormat: tableFormat,
            sectPrXML: sectPrXML,
            contentWidthTwips: contentWidthTwips,
            contentHeightTwips: contentHeightTwips,
            hasContentPlaceholder: hasContentPlaceholder,
            summary: summary
        )
    }

    static func inspectSummary(at url: URL) throws -> DocxTemplateSummary {
        let archive = try ZipArchive(contentsOf: url)
        return try inspect(archive: archive).summary
    }

    /// Detects whether an OOXML archive contains VBA macro parts or macro-enabled content types.
    static func containsMacroParts(in archive: ZipArchive) -> Bool {
        for name in archive.orderedNames {
            let lower = name.lowercased()
            let fileName = (lower as NSString).lastPathComponent
            if fileName.hasPrefix("vbaproject") || fileName.hasPrefix("vbadata") {
                return true
            }
        }

        if let contentTypesData = archive.data(for: "[Content_Types].xml"),
           let contentTypesXML = String(data: contentTypesData, encoding: .utf8)?.lowercased() {
            if contentTypesXML.contains("macroenabled")
                || contentTypesXML.contains("vbaproject")
                || contentTypesXML.contains("vbadata") {
                return true
            }
        }

        return false
    }

    // MARK: - Styles Parsing

    private static func parseStyles(from stylesData: Data?) -> (DocxStyleMap, Int) {
        var map = DocxStyleMap()
        guard let stylesData,
              let stylesDoc = try? XMLDocument(data: stylesData, options: [.nodePreserveAll]),
              let root = stylesDoc.rootElement() else {
            return (map, 0)
        }

        let styleElements = directChildren(named: "style", in: root)
        var fallbackTableStyleID: String?
        var customTableStyleID: String?

        for styleEl in styleElements {
            let type = attributeValue(named: "type", on: styleEl)?.lowercased() ?? ""
            guard let styleID = attributeValue(named: "styleId", on: styleEl), !styleID.isEmpty else {
                continue
            }
            let isDefault = attributeValue(named: "default", on: styleEl) == "1"
            let styleName = directChild(named: "name", in: styleEl)
                .flatMap { attributeValue(named: "val", on: $0) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""

            switch type {
            case "paragraph":
                if isDefault && map.normalStyleID == nil {
                    map.normalStyleID = styleID
                }
                if styleName == "normal" || styleID.lowercased() == "normal" {
                    map.normalStyleID = styleID
                } else if styleName == "list paragraph" || styleID.lowercased() == "listparagraph" {
                    map.listParagraphStyleID = styleID
                } else if styleName == "quote" || styleName == "intense quote" || styleID.lowercased() == "quote" {
                    if map.quoteStyleID == nil || styleName == "quote" {
                        map.quoteStyleID = styleID
                    }
                } else {
                    for level in 1...6 {
                        if styleName == "heading \(level)"
                            || styleName == "heading\(level)"
                            || styleID.lowercased() == "heading\(level)"
                            || styleID.lowercased() == "h\(level)" {
                            if map.headingStyleIDs[level] == nil {
                                map.headingStyleIDs[level] = styleID
                            }
                        }
                    }
                }

            case "character":
                if styleName == "hyperlink" || styleID.lowercased() == "hyperlink" {
                    map.hyperlinkStyleID = styleID
                } else if styleName == "code"
                            || styleName == "verbatim char"
                            || styleName == "code char"
                            || styleID.lowercased() == "code"
                            || styleID.lowercased() == "codechar" {
                    if map.codeCharStyleID == nil {
                        map.codeCharStyleID = styleID
                    }
                }

            case "table":
                if isDefault || styleID.lowercased() == "tablenormal" || styleName == "normal table" {
                    if fallbackTableStyleID == nil {
                        fallbackTableStyleID = styleID
                    }
                } else if customTableStyleID == nil {
                    customTableStyleID = styleID
                }

            default:
                break
            }
        }

        map.tableStyleID = customTableStyleID ?? fallbackTableStyleID
        return (map, styleElements.count)
    }

    // MARK: - Section & Width

    private static func extractSectPr(from documentXML: XMLDocument) -> XMLElement? {
        guard let root = documentXML.rootElement(),
              let body = directChild(named: "body", in: root) else {
            return nil
        }
        return directChildren(named: "sectPr", in: body).last
    }

    private static func computeContentWidthTwips(from sectPr: XMLElement?) -> Int {
        guard let sectPr else {
            return defaultA4WidthTwips - (defaultMarginTwips * 2)
        }
        let pgSz = directChild(named: "pgSz", in: sectPr)
        let pgMar = directChild(named: "pgMar", in: sectPr)

        let pageWidth = pgSz.flatMap { attributeValue(named: "w", on: $0) }.flatMap(Int.init) ?? defaultA4WidthTwips
        let leftMargin = pgMar.flatMap { attributeValue(named: "left", on: $0) }.flatMap(Int.init) ?? defaultMarginTwips
        let rightMargin = pgMar.flatMap { attributeValue(named: "right", on: $0) }.flatMap(Int.init) ?? defaultMarginTwips

        return max(2880, pageWidth - leftMargin - rightMargin)
    }

    private static func computeContentHeightTwips(from sectPr: XMLElement?) -> Int {
        guard let sectPr else {
            return defaultA4HeightTwips - (defaultMarginTwips * 2)
        }
        let pgSz = directChild(named: "pgSz", in: sectPr)
        let pgMar = directChild(named: "pgMar", in: sectPr)

        let pageHeight = pgSz.flatMap { attributeValue(named: "h", on: $0) }.flatMap(Int.init) ?? defaultA4HeightTwips
        let topMargin = pgMar.flatMap { attributeValue(named: "top", on: $0) }.flatMap(Int.init) ?? defaultMarginTwips
        let bottomMargin = pgMar.flatMap { attributeValue(named: "bottom", on: $0) }.flatMap(Int.init) ?? defaultMarginTwips

        return max(4320, pageHeight - topMargin - bottomMargin)
    }

    // MARK: - Table Format Extraction

    private static func extractTableFormat(
        from documentXML: XMLDocument,
        styleMap: DocxStyleMap,
        contentWidthTwips: Int
    ) -> DocxTableFormat {
        if let root = documentXML.rootElement(),
           let body = directChild(named: "body", in: root) {
            let tables = elements(named: "tbl", in: body)
            // Prefer a sample table with at least 2 rows (header + body), otherwise fall back to first table
            let preferredTable = tables.first(where: { directChildren(named: "tr", in: $0).count >= 2 }) ?? tables.first
            if let sampleTable = preferredTable {
                return buildTableFormat(fromSampleTable: sampleTable, contentWidthTwips: contentWidthTwips)
            }
        }

        if let tableStyleID = styleMap.tableStyleID {
            return buildTableFormat(fromTableStyleID: tableStyleID, contentWidthTwips: contentWidthTwips)
        }

        return builtInDefaultTableFormat(contentWidthTwips: contentWidthTwips)
    }

    private static func buildTableFormat(
        fromSampleTable tbl: XMLElement,
        contentWidthTwips: Int
    ) -> DocxTableFormat {
        let tblPrXML: String
        if let tblPr = directChild(named: "tblPr", in: tbl) {
            tblPrXML = tblPr.xmlString(options: [.nodePreserveAll])
        } else {
            tblPrXML = defaultTblPrXML(tableStyleID: nil, contentWidthTwips: contentWidthTwips)
        }

        let rows = directChildren(named: "tr", in: tbl)
        let headerRow = extractRowFormat(from: rows.first, ensureHeaderFlag: true)
        let bodyRow = rows.count >= 2
            ? extractRowFormat(from: rows[1], ensureHeaderFlag: false)
            : DocxTableRowFormat(trPrXML: "<w:trPr><w:cantSplit/></w:trPr>", tcPrXML: nil, pPrXML: nil, rPrXML: nil)
        let alternatingRow: DocxTableRowFormat? = rows.count >= 3
            ? extractRowFormat(from: rows[2], ensureHeaderFlag: false)
            : nil

        return DocxTableFormat(
            source: .sampleTable,
            tblPrXML: tblPrXML,
            headerRow: headerRow,
            bodyRow: bodyRow,
            alternatingBodyRow: alternatingRow
        )
    }

    private static func extractRowFormat(from tr: XMLElement?, ensureHeaderFlag: Bool) -> DocxTableRowFormat {
        guard let tr else {
            let trPr = ensureHeaderFlag
                ? "<w:trPr><w:tblHeader/><w:cantSplit/></w:trPr>"
                : "<w:trPr><w:cantSplit/></w:trPr>"
            return DocxTableRowFormat(trPrXML: trPr, tcPrXML: nil, pPrXML: nil, rPrXML: nil)
        }

        var trPrXML = directChild(named: "trPr", in: tr)?.xmlString(options: [.nodePreserveAll])
        if ensureHeaderFlag {
            if let existing = trPrXML {
                if !existing.contains("tblHeader") {
                    if existing.hasSuffix("/>") {
                        trPrXML = String(existing.dropLast(2)) + "><w:tblHeader/></w:trPr>"
                    } else {
                        trPrXML = existing.replacingOccurrences(of: "</w:trPr>", with: "<w:tblHeader/></w:trPr>")
                    }
                }
            } else {
                trPrXML = "<w:trPr><w:tblHeader/><w:cantSplit/></w:trPr>"
            }
        }

        let cells = directChildren(named: "tc", in: tr)
        // For body rows, prefer column 2 (index 1) because corporate templates often bold column 1 (row keys/IDs)
        // while keeping normal text formatting in subsequent columns.
        let sampleCell: XMLElement? = (!ensureHeaderFlag && cells.count >= 2) ? cells[1] : cells.first
        let tcPrXML = sampleCell.flatMap { directChild(named: "tcPr", in: $0) }?
            .xmlString(options: [.nodePreserveAll])
        let sampleParagraph = sampleCell.flatMap { directChild(named: "p", in: $0) }
        let pPrXML = sampleParagraph.flatMap { directChild(named: "pPr", in: $0) }?
            .xmlString(options: [.nodePreserveAll])
        let sampleRun = sampleParagraph.flatMap { directChild(named: "r", in: $0) }
        let rawRPr = sampleRun.flatMap { directChild(named: "rPr", in: $0) }
        let rPrXML: String?
        if ensureHeaderFlag {
            rPrXML = rawRPr?.xmlString(options: [.nodePreserveAll])
        } else {
            // Strip bold/italic from body row default run properties so Markdown **bold** / *italic* remains distinct
            rPrXML = stripEmphasisFromBodyRPr(rawRPr)
        }

        return DocxTableRowFormat(
            trPrXML: trPrXML,
            tcPrXML: tcPrXML,
            pPrXML: pPrXML,
            rPrXML: rPrXML
        )
    }

    private static func stripEmphasisFromBodyRPr(_ rPr: XMLElement?) -> String? {
        guard let rPr, let copy = rPr.copy() as? XMLElement else { return nil }
        let emphasisTags: Set<String> = ["b", "bCs", "i", "iCs"]
        let indicesToRemove = (copy.children ?? []).enumerated().compactMap { index, node -> Int? in
            guard let el = node as? XMLElement else { return nil }
            let local = el.localName ?? el.name ?? ""
            return emphasisTags.contains(local) ? index : nil
        }
        for index in indicesToRemove.reversed() {
            copy.removeChild(at: index)
        }
        guard !(copy.children ?? []).isEmpty else { return nil }
        return copy.xmlString(options: [.nodePreserveAll])
    }

    private static func buildTableFormat(fromTableStyleID tableStyleID: String, contentWidthTwips: Int) -> DocxTableFormat {
        let tblPr = defaultTblPrXML(tableStyleID: tableStyleID, contentWidthTwips: contentWidthTwips)
        let headerRow = DocxTableRowFormat(
            trPrXML: "<w:trPr><w:tblHeader/><w:cantSplit/></w:trPr>",
            tcPrXML: nil,
            pPrXML: nil,
            rPrXML: "<w:rPr><w:b/></w:rPr>"
        )
        let bodyRow = DocxTableRowFormat(
            trPrXML: "<w:trPr><w:cantSplit/></w:trPr>",
            tcPrXML: nil,
            pPrXML: nil,
            rPrXML: nil
        )
        return DocxTableFormat(
            source: .tableStyle,
            tblPrXML: tblPr,
            headerRow: headerRow,
            bodyRow: bodyRow,
            alternatingBodyRow: nil
        )
    }

    static func builtInDefaultTableFormat(contentWidthTwips: Int) -> DocxTableFormat {
        let tblPr = """
        <w:tblPr>
          <w:tblW w:w="\(contentWidthTwips)" w:type="dxa"/>
          <w:tblBorders>
            <w:top w:val="single" w:sz="6" w:space="0" w:color="CBD5E1"/>
            <w:left w:val="single" w:sz="4" w:space="0" w:color="E2E8F0"/>
            <w:bottom w:val="single" w:sz="8" w:space="0" w:color="94A3B8"/>
            <w:right w:val="single" w:sz="4" w:space="0" w:color="E2E8F0"/>
            <w:insideH w:val="single" w:sz="4" w:space="0" w:color="E2E8F0"/>
            <w:insideV w:val="single" w:sz="4" w:space="0" w:color="E2E8F0"/>
          </w:tblBorders>
          <w:tblCellMar>
            <w:top w:w="100" w:type="dxa"/>
            <w:left w:w="140" w:type="dxa"/>
            <w:bottom w:w="100" w:type="dxa"/>
            <w:right w:w="140" w:type="dxa"/>
          </w:tblCellMar>
          <w:tblLook w:val="04A0" w:firstRow="1" w:lastRow="0" w:firstColumn="0" w:lastColumn="0" w:noHBand="0" w:noVBand="1"/>
        </w:tblPr>
        """
        let headerRow = DocxTableRowFormat(
            trPrXML: "<w:trPr><w:tblHeader/><w:cantSplit/></w:trPr>",
            tcPrXML: "<w:tcPr><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F1F5F9\"/><w:vAlign w:val=\"center\"/></w:tcPr>",
            pPrXML: "<w:pPr><w:spacing w:before=\"40\" w:after=\"40\"/></w:pPr>",
            rPrXML: "<w:rPr><w:b/><w:color w:val=\"0F172A\"/></w:rPr>"
        )
        let bodyRow = DocxTableRowFormat(
            trPrXML: "<w:trPr><w:cantSplit/></w:trPr>",
            tcPrXML: "<w:tcPr><w:vAlign w:val=\"center\"/></w:tcPr>",
            pPrXML: "<w:pPr><w:spacing w:before=\"40\" w:after=\"40\"/></w:pPr>",
            rPrXML: nil
        )
        return DocxTableFormat(
            source: .builtInDefault,
            tblPrXML: tblPr,
            headerRow: headerRow,
            bodyRow: bodyRow,
            alternatingBodyRow: nil
        )
    }

    private static func defaultTblPrXML(tableStyleID: String?, contentWidthTwips: Int) -> String {
        let styleTag = tableStyleID.map { "<w:tblStyle w:val=\"\(xmlEscape($0))\"/>" } ?? ""
        return """
        <w:tblPr>
          \(styleTag)
          <w:tblW w:w="\(contentWidthTwips)" w:type="dxa"/>
          <w:tblLook w:val="04A0" w:firstRow="1" w:lastRow="0" w:firstColumn="0" w:lastColumn="0" w:noHBand="0" w:noVBand="1"/>
        </w:tblPr>
        """
    }

    // MARK: - Placeholder Detection

    private static func detectContentPlaceholder(in documentXML: XMLDocument) -> Bool {
        guard let root = documentXML.rootElement(),
              let body = directChild(named: "body", in: root) else {
            return false
        }
        return directChildren(named: "p", in: body).contains { paragraph in
            (paragraph.stringValue ?? "").contains(contentPlaceholderToken)
        }
    }

    // MARK: - XML Helpers

    static func directChildren(named localName: String, in element: XMLElement) -> [XMLElement] {
        (element.children ?? []).compactMap { node in
            guard let child = node as? XMLElement else { return nil }
            let name = child.localName ?? child.name ?? ""
            return name == localName ? child : nil
        }
    }

    static func directChild(named localName: String, in element: XMLElement) -> XMLElement? {
        directChildren(named: localName, in: element).first
    }

    static func elements(named localName: String, in element: XMLElement) -> [XMLElement] {
        var matches: [XMLElement] = []
        for child in element.children ?? [] {
            guard let el = child as? XMLElement else { continue }
            if (el.localName ?? el.name ?? "") == localName {
                matches.append(el)
            }
            matches.append(contentsOf: elements(named: localName, in: el))
        }
        return matches
    }

    static func attributeValue(named localName: String, on element: XMLElement) -> String? {
        for attr in element.attributes ?? [] {
            let attrLocal = attr.localName ?? attr.name ?? ""
            if attrLocal == localName || attr.name == "w:\(localName)" {
                return attr.stringValue
            }
        }
        return nil
    }

    static func xmlEscape(_ text: String) -> String {
        let filteredScalars = text.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v == 0x09 || v == 0x0A || v == 0x0D || v >= 0x20
        }
        return String(String.UnicodeScalarView(filteredScalars))
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
