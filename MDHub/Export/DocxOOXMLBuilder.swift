import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Converts parsed `MarkdownBlock` AST into OOXML (`word/document.xml`, `word/numbering.xml`,
/// `word/_rels/document.xml.rels`, `word/media/*`, and `[Content_Types].xml`), preserving
/// Master Template styles, headers, footers, section properties, and table formatting.
enum DocxOOXMLBuilder {
    private static let wNamespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let rNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let relNamespace = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let ctNamespace = "http://schemas.openxmlformats.org/package/2006/content-types"

    private static let hyperlinkRelType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink"
    private static let imageRelType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
    private static let numberingRelType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering"
    private static let numberingContentType = "application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"
    private static let docxMainContentType = "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
    private static let dotxMainContentType = "application/vnd.openxmlformats-officedocument.wordprocessingml.template.main+xml"
    private static let docmMainContentType = "application/vnd.ms-word.document.macroEnabled.main+xml"
    private static let dotmMainContentType = "application/vnd.ms-word.template.macroEnabledTemplate.main+xml"

    struct BuildContext {
        let styleMap: DocxStyleMap
        let tableFormat: DocxTableFormat
        let contentWidthTwips: Int
        let contentHeightTwips: Int
        let documentDirectory: URL?
        let authorizedFolders: [URL]

        var nextRelationshipNumber: Int = 1
        var usedRelationshipIDs: Set<String> = []
        var addedRelationships: [(id: String, type: String, target: String, targetMode: String?)] = []
        var mediaFiles: [(archivePath: String, data: Data, fileExtension: String)] = []
        var nextImageIndex: Int = 1
        var nextDrawingDocPrID: Int = 1

        var numberingDefinitions: [NumberingDefinition] = []
        var nextAbstractNumID: Int = 1
        var nextNumID: Int = 1

        mutating func allocateRelID() -> String {
            while usedRelationshipIDs.contains("rId\(nextRelationshipNumber)") {
                nextRelationshipNumber += 1
            }
            let id = "rId\(nextRelationshipNumber)"
            usedRelationshipIDs.insert(id)
            nextRelationshipNumber += 1
            return id
        }

        mutating func registerHyperlink(url: String) -> String {
            let rId = allocateRelID()
            addedRelationships.append((id: rId, type: hyperlinkRelType, target: url, targetMode: "External"))
            return rId
        }

        mutating func registerImage(data: Data, fileExtension: String) -> String {
            let ext = fileExtension.lowercased()
            let fileName = "omd_img_\(nextImageIndex).\(ext)"
            nextImageIndex += 1
            let rId = allocateRelID()
            mediaFiles.append((archivePath: "word/media/\(fileName)", data: data, fileExtension: ext))
            addedRelationships.append((id: rId, type: imageRelType, target: "media/\(fileName)", targetMode: nil))
            return rId
        }

        mutating func allocateDrawingID() -> Int {
            let id = nextDrawingDocPrID
            nextDrawingDocPrID += 1
            return id
        }

        mutating func allocateListNumID(ordered: Bool, start: Int) -> Int {
            let abstractID = nextAbstractNumID
            let numID = nextNumID
            nextAbstractNumID += 1
            nextNumID += 1
            numberingDefinitions.append(NumberingDefinition(
                abstractNumID: abstractID,
                numID: numID,
                ordered: ordered,
                start: max(1, start)
            ))
            return numID
        }
    }

    struct NumberingDefinition {
        let abstractNumID: Int
        let numID: Int
        let ordered: Bool
        let start: Int
    }

    // MARK: - Public Entry Point

    static func buildArchive(
        blocks: [MarkdownBlock],
        template: InspectedDocxTemplate?,
        documentDirectory: URL?,
        authorizedFolders: [URL]
    ) throws -> ZipArchive {
        var archive: ZipArchive
        if let template {
            archive = template.archive
            sanitizeTemplateArchive(&archive)
        } else {
            archive = makeBuiltInBaseArchive()
        }

        // Inspect existing relationships & numbering IDs so we never collide with template assets
        let relsPath = "word/_rels/document.xml.rels"
        let existingRelsData = archive.data(for: relsPath)
        let (maxRelID, existingRelIDs) = existingRelationshipInfo(in: existingRelsData)

        let numberingPath = "word/numbering.xml"
        let existingNumberingData = archive.data(for: numberingPath)
        let (maxAbstractID, maxNumID) = highestNumberingIDs(in: existingNumberingData)

        let styleMap = template?.styleMap ?? defaultStyleMap()
        let contentWidthTwips = template?.contentWidthTwips
            ?? (DocxTemplateInspector.defaultA4WidthTwips - DocxTemplateInspector.defaultMarginTwips * 2)
        let contentHeightTwips = template?.contentHeightTwips
            ?? (DocxTemplateInspector.defaultA4HeightTwips - DocxTemplateInspector.defaultMarginTwips * 2)
        let tableFormat = template?.tableFormat
            ?? DocxTemplateInspector.builtInDefaultTableFormat(contentWidthTwips: contentWidthTwips)

        var context = BuildContext(
            styleMap: styleMap,
            tableFormat: tableFormat,
            contentWidthTwips: contentWidthTwips,
            contentHeightTwips: contentHeightTwips,
            documentDirectory: documentDirectory,
            authorizedFolders: authorizedFolders,
            nextRelationshipNumber: maxRelID + 1,
            usedRelationshipIDs: existingRelIDs,
            nextAbstractNumID: maxAbstractID + 1,
            nextNumID: maxNumID + 1
        )

        let renderedNodesXML = renderBlocks(blocks, context: &context)

        // Update word/document.xml
        let updatedDocumentData = try buildUpdatedDocumentXML(
            template: template,
            renderedNodesXML: renderedNodesXML
        )
        archive.setData(updatedDocumentData, for: "word/document.xml", compress: true)

        // Update word/numbering.xml if lists were used
        var addedNumberingPart = false
        if !context.numberingDefinitions.isEmpty {
            let (numberingData, didCreateNew) = try buildUpdatedNumberingXML(
                existingData: existingNumberingData,
                definitions: context.numberingDefinitions
            )
            archive.setData(numberingData, for: numberingPath, compress: true)
            addedNumberingPart = didCreateNew
        }

        if addedNumberingPart && !relationshipExists(type: numberingRelType, in: existingRelsData) {
            let relID = context.allocateRelID()
            context.addedRelationships.append((
                id: relID,
                type: numberingRelType,
                target: "numbering.xml",
                targetMode: nil
            ))
        }

        // Write embedded images
        for media in context.mediaFiles {
            archive.setData(media.data, for: media.archivePath, compress: false)
        }

        // Update word/_rels/document.xml.rels
        if !context.addedRelationships.isEmpty || existingRelsData == nil {
            let updatedRelsData = try buildUpdatedRelationshipsXML(
                existingData: existingRelsData,
                added: context.addedRelationships
            )
            archive.setData(updatedRelsData, for: relsPath, compress: true)
        }

        // Update [Content_Types].xml (ensure image extensions, numbering.xml, and .dotx -> .docx conversion)
        let updatedContentTypesData = try buildUpdatedContentTypesXML(
            existingData: archive.data(for: "[Content_Types].xml"),
            mediaExtensions: Set(context.mediaFiles.map(\.fileExtension)),
            ensureNumberingOverride: !context.numberingDefinitions.isEmpty
        )
        archive.setData(updatedContentTypesData, for: "[Content_Types].xml", compress: true)

        return archive
    }

    // MARK: - Document XML Assembly

    private static func buildUpdatedDocumentXML(
        template: InspectedDocxTemplate?,
        renderedNodesXML: [String]
    ) throws -> Data {
        let baseDoc: XMLDocument
        if let templateDoc = template?.documentXML.copy() as? XMLDocument {
            baseDoc = templateDoc
        } else {
            baseDoc = try XMLDocument(xmlString: builtInDocumentShellXML(), options: [.nodePreserveAll])
        }

        guard let root = baseDoc.rootElement(),
              let body = DocxTemplateInspector.directChild(named: "body", in: root) else {
            throw DocxTemplateInspectorError.malformedDocumentXML
        }

        ensureNamespace(prefix: "wp", uri: "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing", on: root)
        ensureNamespace(prefix: "a", uri: "http://schemas.openxmlformats.org/drawingml/2006/main", on: root)
        ensureNamespace(prefix: "pic", uri: "http://schemas.openxmlformats.org/drawingml/2006/picture", on: root)

        let newNodes = try parseXMLFragments(renderedNodesXML)

        if let template, template.hasContentPlaceholder {
            let children = body.children ?? []
            if let placeholderIndex = children.firstIndex(where: { node in
                guard let el = node as? XMLElement else { return false }
                let local = el.localName ?? el.name ?? ""
                return local == "p" && (el.stringValue ?? "").contains(DocxTemplateInspector.contentPlaceholderToken)
            }) {
                body.removeChild(at: placeholderIndex)
                for (offset, node) in newNodes.enumerated() {
                    body.insertChild(node, at: placeholderIndex + offset)
                }
            }
        } else {
            let sectPr = DocxTemplateInspector.directChildren(named: "sectPr", in: body).last?.copy() as? XMLElement
            body.setChildren(newNodes)
            if let sectPr {
                body.addChild(sectPr)
            }
        }

        return baseDoc.xmlData(options: [.nodePreserveAll])
    }

    private static func parseXMLFragments(_ fragments: [String]) throws -> [XMLElement] {
        guard !fragments.isEmpty else { return [] }
        let wrapper = """
        <w:body xmlns:w="\(wNamespace)"
                xmlns:r="\(rNamespace)"
                xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
                xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"
                xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml"
                xmlns:w15="http://schemas.microsoft.com/office/word/2012/wordml"
                xmlns:w16="http://schemas.microsoft.com/office/word/2018/wordml"
                xmlns:w16se="http://schemas.microsoft.com/office/word/2015/wordml/symex"
                xmlns:w16cid="http://schemas.microsoft.com/office/word/2016/wordml/cid"
                xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">
        \(fragments.joined(separator: "\n"))
        </w:body>
        """
        let doc = try XMLDocument(xmlString: wrapper, options: [.nodePreserveAll])
        guard let root = doc.rootElement() else { return [] }
        let children = (root.children ?? []).compactMap { $0 as? XMLElement }
        for child in children {
            child.detach()
        }
        return children
    }

    // MARK: - Block Rendering

    private static func renderBlocks(_ blocks: [MarkdownBlock], context: inout BuildContext) -> [String] {
        var result: [String] = []
        var previousWasTable = false
        for block in blocks {
            switch block {
            case .heading(let depth, let inlines):
                result.append(renderHeading(depth: depth, inlines: inlines, context: &context))
                previousWasTable = false

            case .paragraph(let inlines):
                result.append(renderParagraph(inlines: inlines, styleID: context.styleMap.normalStyleID, context: &context))
                previousWasTable = false

            case .table(let headers, let alignments, let rows):
                // Word merges immediately adjacent <w:tbl> elements into a single table, causing the first table's
                // <w:tblHeader> to bleed across page breaks into the second table. Insert a compact spacer paragraph.
                if previousWasTable {
                    result.append("""
                    <w:p>
                      <w:pPr>
                        <w:snapToGrid w:val="0"/>
                        <w:spacing w:before="0" w:after="100" w:line="100" w:lineRule="exact"/>
                      </w:pPr>
                    </w:p>
                    """)
                }
                result.append(renderTable(headers: headers, alignments: alignments, rows: rows, context: &context))
                previousWasTable = true

            case .list(let ordered, let start, let items):
                let numID = context.allocateListNumID(ordered: ordered, start: start)
                result.append(contentsOf: renderList(items: items, numID: numID, level: 0, context: &context))
                previousWasTable = false

            case .codeBlock(let language, let text):
                result.append(renderCodeBlock(language: language, text: text))
                previousWasTable = false

            case .blockquote(let innerBlocks):
                result.append(contentsOf: renderBlockquote(innerBlocks, context: &context))
                previousWasTable = false

            case .thematicBreak:
                result.append("""
                <w:p>
                  <w:pPr>
                    <w:pBdr>
                      <w:bottom w:val="single" w:sz="6" w:space="1" w:color="CBD5E1"/>
                    </w:pBdr>
                    <w:spacing w:before="120" w:after="120"/>
                  </w:pPr>
                </w:p>
                """)
                previousWasTable = false

            case .html(let raw):
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    result.append(renderParagraph(inlines: [.text(trimmed)], styleID: context.styleMap.normalStyleID, context: &context))
                    previousWasTable = false
                }
            }
        }
        return result
    }

    private static func renderHeading(depth: Int, inlines: [MarkdownInline], context: inout BuildContext) -> String {
        let clamped = min(6, max(1, depth))
        let styleID = context.styleMap.headingStyleIDs[clamped] ?? "Heading\(clamped)"
        let pPr = "<w:pPr><w:pStyle w:val=\"\(xmlEscape(styleID))\"/></w:pPr>"
        let runs = renderInlines(inlines, context: &context)
        return "<w:p>\(pPr)\(runs)</w:p>"
    }

    private static func renderParagraph(
        inlines: [MarkdownInline],
        styleID: String?,
        extraPPr: String = "",
        context: inout BuildContext
    ) -> String {
        let styleTag = styleID.map { "<w:pStyle w:val=\"\(xmlEscape($0))\"/>" } ?? ""
        let pPrContent = styleTag + extraPPr
        let pPr = pPrContent.isEmpty ? "" : "<w:pPr>\(pPrContent)</w:pPr>"
        let runs = renderInlines(inlines, context: &context)
        return "<w:p>\(pPr)\(runs)</w:p>"
    }

    private static func renderBlockquote(_ blocks: [MarkdownBlock], context: inout BuildContext) -> [String] {
        var nodes: [String] = []
        let quoteStyle = context.styleMap.quoteStyleID
        let quoteFallbackPPr = quoteStyle == nil
            ? """
              <w:pBdr><w:left w:val="single" w:sz="18" w:space="8" w:color="14B8A6"/></w:pBdr>
              <w:ind w:left="360"/>
              """
            : ""

        for block in blocks {
            switch block {
            case .paragraph(let inlines):
                nodes.append(renderParagraph(inlines: inlines, styleID: quoteStyle, extraPPr: quoteFallbackPPr, context: &context))
            case .blockquote(let nested):
                nodes.append(contentsOf: renderBlockquote(nested, context: &context))
            default:
                nodes.append(contentsOf: renderBlocks([block], context: &context))
            }
        }
        return nodes
    }

    private static func renderCodeBlock(language: String?, text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var runParts: [String] = []
        if let language, !language.isEmpty {
            runParts.append("""
            <w:r>
              <w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo" w:cs="Menlo"/><w:color w:val="64748B"/><w:sz w:val="16"/></w:rPr>
              <w:t xml:space="preserve">\(xmlEscape(language))</w:t>
              <w:br/>
            </w:r>
            """)
        }

        for (idx, line) in lines.enumerated() {
            let br = idx < lines.count - 1 ? "<w:br/>" : ""
            runParts.append("""
            <w:r>
              <w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo" w:cs="Menlo"/><w:color w:val="1E293B"/><w:sz w:val="19"/></w:rPr>
              <w:t xml:space="preserve">\(xmlEscape(line))</w:t>
              \(br)
            </w:r>
            """)
        }

        return """
        <w:p>
          <w:pPr>
            <w:pBdr>
              <w:top w:val="single" w:sz="4" w:space="4" w:color="E2E8F0"/>
              <w:left w:val="single" w:sz="4" w:space="6" w:color="E2E8F0"/>
              <w:bottom w:val="single" w:sz="4" w:space="4" w:color="E2E8F0"/>
              <w:right w:val="single" w:sz="4" w:space="6" w:color="E2E8F0"/>
            </w:pBdr>
            <w:shd w:val="clear" w:color="auto" w:fill="F8FAFC"/>
            <w:spacing w:before="100" w:after="100" w:line="260" w:lineRule="auto"/>
          </w:pPr>
          \(runParts.joined())
        </w:p>
        """
    }

    private static func renderList(
        items: [MarkdownListItem],
        numID: Int,
        level: Int,
        context: inout BuildContext
    ) -> [String] {
        var output: [String] = []
        let clampedLevel = min(8, max(0, level))
        let listStyleTag = context.styleMap.listParagraphStyleID.map { "<w:pStyle w:val=\"\(xmlEscape($0))\"/>" } ?? ""

        for item in items {
            var didEmitPrimaryParagraph = false

            for block in item.blocks {
                switch block {
                case .paragraph(let inlines):
                    let prefixInlines: [MarkdownInline]
                    if item.task && !didEmitPrimaryParagraph {
                        let box = item.checked ? "☑ " : "☐ "
                        prefixInlines = [.text(box)] + inlines
                    } else {
                        prefixInlines = inlines
                    }

                    let numPr = !didEmitPrimaryParagraph
                        ? "<w:numPr><w:ilvl w:val=\"\(clampedLevel)\"/><w:numId w:val=\"\(numID)\"/></w:numPr>"
                        : "<w:ind w:left=\"\(360 * (clampedLevel + 1))\"/>"
                    let pPr = "<w:pPr>\(listStyleTag)\(numPr)</w:pPr>"
                    let runs = renderInlines(prefixInlines, context: &context)
                    output.append("<w:p>\(pPr)\(runs)</w:p>")
                    didEmitPrimaryParagraph = true

                case .list(let subOrdered, let subStart, let subItems):
                    if !didEmitPrimaryParagraph {
                        let pPr = "<w:pPr>\(listStyleTag)<w:numPr><w:ilvl w:val=\"\(clampedLevel)\"/><w:numId w:val=\"\(numID)\"/></w:numPr></w:pPr>"
                        output.append("<w:p>\(pPr)</w:p>")
                        didEmitPrimaryParagraph = true
                    }
                    let subNumID = context.allocateListNumID(ordered: subOrdered, start: subStart)
                    output.append(contentsOf: renderList(items: subItems, numID: subNumID, level: clampedLevel + 1, context: &context))

                default:
                    output.append(contentsOf: renderBlocks([block], context: &context))
                }
            }

            if !didEmitPrimaryParagraph {
                let pPr = "<w:pPr>\(listStyleTag)<w:numPr><w:ilvl w:val=\"\(clampedLevel)\"/><w:numId w:val=\"\(numID)\"/></w:numPr></w:pPr>"
                output.append("<w:p>\(pPr)</w:p>")
            }
        }

        return output
    }

    // MARK: - Table Rendering (Preserving Master Template Format)

    private static let tblPrElementOrder: [String] = [
        "tblStyle", "tblpPr", "tblOverlap", "bidiVisual",
        "tblStyleRowBandSize", "tblStyleColBandSize", "tblW", "jc",
        "tblCellSpacing", "tblInd", "tblBorders", "shd", "tblLayout",
        "tblCellMar", "tblLook", "tblCaption", "tblDescription", "tblPrChange"
    ]

    private static let pPrElementOrder: [String] = [
        "pStyle", "keepNext", "keepLines", "pageBreakBefore", "framePr",
        "widowControl", "numPr", "suppressLineNumbers", "pBdr", "shd",
        "tabs", "suppressAutoHyphens", "kinsoku", "wordWrap", "overflowPunct",
        "topLinePunct", "autoSpaceDE", "autoSpaceDN", "bidi", "adjustRightInd",
        "snapToGrid", "spacing", "ind", "contextualSpacing", "mirrorIndents",
        "suppressOverlap", "jc", "textDirection", "textAlignment",
        "textboxTightWrap", "outlineLvl", "divId", "cnfStyle", "rPr", "sectPr", "pPrChange"
    ]

    private static let tcPrElementOrder: [String] = [
        "cnfStyle", "tcW", "gridSpan", "hMerge", "vMerge", "tcBorders",
        "shd", "noWrap", "tcMar", "textDirection", "tcFitText", "vAlign",
        "hideMark", "headers", "cellIns", "cellDel", "cellMerge", "tcPrChange"
    ]

    private static func renderTable(
        headers: [[MarkdownInline]],
        alignments: [MarkdownTableAlignment],
        rows: [[[MarkdownInline]]],
        context: inout BuildContext
    ) -> String {
        let columnCount = max(1, max(headers.count, rows.map(\.count).max() ?? 1))
        let colWidths = computeColumnWidths(
            headers: headers,
            rows: rows,
            columnCount: columnCount,
            totalWidthTwips: context.contentWidthTwips
        )
        let gridCols = colWidths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        let tblGrid = "<w:tblGrid>\(gridCols)</w:tblGrid>"
        let normalizedTblPr = normalizeTblPrXML(
            context.tableFormat.tblPrXML,
            totalWidthTwips: context.contentWidthTwips
        )

        var rowXMLs: [String] = []

        if !headers.isEmpty {
            rowXMLs.append(renderTableRow(
                cells: headers,
                colWidths: colWidths,
                alignments: alignments,
                rowFormat: context.tableFormat.headerRow,
                isHeader: true,
                context: &context
            ))
        }

        for (rowIndex, row) in rows.enumerated() {
            let rowFormat: DocxTableRowFormat
            if rowIndex % 2 == 1, let alt = context.tableFormat.alternatingBodyRow {
                rowFormat = alt
            } else {
                rowFormat = context.tableFormat.bodyRow
            }
            rowXMLs.append(renderTableRow(
                cells: row,
                colWidths: colWidths,
                alignments: alignments,
                rowFormat: rowFormat,
                isHeader: false,
                context: &context
            ))
        }

        return """
        <w:tbl>
          \(normalizedTblPr)
          \(tblGrid)
          \(rowXMLs.joined(separator: "\n"))
        </w:tbl>
        """
    }

    static func computeColumnWidths(
        headers: [[MarkdownInline]],
        rows: [[[MarkdownInline]]],
        columnCount: Int,
        totalWidthTwips: Int
    ) -> [Int] {
        guard columnCount > 1 else {
            return [max(720, totalWidthTwips)]
        }

        var weights = [Double](repeating: 1.0, count: columnCount)

        for col in 0..<columnCount {
            let headerText = col < headers.count ? plainText(from: headers[col]) : ""
            let headerLen = headerText.count
            var hasImage = col < headers.count && containsImage(in: headers[col])
            var lengths: [Int] = []

            for row in rows {
                guard col < row.count else { continue }
                let cell = row[col]
                if containsImage(in: cell) {
                    hasImage = true
                }
                let text = plainText(from: cell)
                if !text.isEmpty {
                    lengths.append(text.count)
                }
            }

            let sortedLengths = lengths.sorted()
            let maxLen = sortedLengths.last ?? 0
            let p85Len = sortedLengths.isEmpty ? 0 : sortedLengths[Int(Double(sortedLengths.count - 1) * 0.85)]

            if hasImage {
                // Image columns (e.g. Screenprint) need generous horizontal room without starving long text columns
                weights[col] = max(46.0, Double(max(headerLen, p85Len)) * 0.65)
            } else if maxLen <= 8 && headerLen <= 14 {
                // Compact columns like Step, #, ID, No., Status
                let effectiveChars = max(Double(max(headerLen, maxLen)), 3.0)
                weights[col] = min(13.0, max(6.5, effectiveChars * 1.15))
            } else if maxLen <= 24 && headerLen <= 20 {
                // Medium label/key columns (e.g. Field, Compliance Status, Tender Reference)
                weights[col] = max(14.0, min(28.0, Double(max(headerLen, p85Len)) * 1.1 + 4.0))
            } else {
                // Long descriptive prose columns (e.g. Main Flow & Expected Results, Detail)
                let score = Double(p85Len) * 0.65 + Double(maxLen) * 0.20 + Double(headerLen) * 0.35
                weights[col] = max(24.0, min(65.0, score))
            }
        }

        let weightSum = max(0.001, weights.reduce(0, +))
        let minColWidth = min(720, totalWidthTwips / columnCount)
        var rawWidths = weights.map { Int((($0 / weightSum) * Double(totalWidthTwips)).rounded()) }

        // Enforce minimum width floor per column
        var deficit = 0
        for i in 0..<columnCount where rawWidths[i] < minColWidth {
            deficit += (minColWidth - rawWidths[i])
            rawWidths[i] = minColWidth
        }

        if deficit > 0 {
            let adjustableIndices = (0..<columnCount).filter { rawWidths[$0] > minColWidth }
            let adjustableExcess = adjustableIndices.reduce(0) { $0 + (rawWidths[$1] - minColWidth) }
            if adjustableExcess > 0 {
                for idx in adjustableIndices {
                    let excess = rawWidths[idx] - minColWidth
                    let reduction = Int((Double(deficit) * Double(excess) / Double(adjustableExcess)).rounded())
                    rawWidths[idx] = max(minColWidth, rawWidths[idx] - reduction)
                }
            }
        }

        // Reconcile rounding difference on the widest column so total matches contentWidthTwips exactly
        let currentSum = rawWidths.reduce(0, +)
        let diff = totalWidthTwips - currentSum
        if diff != 0, let widestIdx = rawWidths.indices.max(by: { rawWidths[$0] < rawWidths[$1] }) {
            rawWidths[widestIdx] = max(minColWidth, rawWidths[widestIdx] + diff)
        }

        return rawWidths
    }

    private static func normalizeTblPrXML(_ tblPrXML: String, totalWidthTwips: Int) -> String {
        var elementByLocalName: [String: String] = [:]

        if let parsedDoc = try? XMLDocument(
            xmlString: "<w:wrapper xmlns:w=\"\(wNamespace)\">\(tblPrXML)</w:wrapper>",
            options: [.nodePreserveAll]
        ),
           let root = parsedDoc.rootElement(),
           let tblPrEl = DocxTemplateInspector.directChild(named: "tblPr", in: root) {
            for child in tblPrEl.children ?? [] {
                guard let el = child as? XMLElement else { continue }
                let local = el.localName ?? el.name ?? ""
                if !local.isEmpty, elementByLocalName[local] == nil {
                    elementByLocalName[local] = el.xmlString(options: [.nodePreserveAll])
                }
            }
        }

        elementByLocalName["tblW"] = "<w:tblW w:w=\"\(totalWidthTwips)\" w:type=\"dxa\"/>"
        elementByLocalName["tblLayout"] = "<w:tblLayout w:type=\"fixed\"/>"

        return assembleOrderedElement(tagName: "w:tblPr", order: tblPrElementOrder, elements: elementByLocalName)
    }

    private static func renderTableRow(
        cells: [[MarkdownInline]],
        colWidths: [Int],
        alignments: [MarkdownTableAlignment],
        rowFormat: DocxTableRowFormat,
        isHeader: Bool,
        context: inout BuildContext
    ) -> String {
        var cellXMLs: [String] = []
        let maxImageHeightTwips = max(2400, Int(Double(context.contentHeightTwips) * 0.45))

        for colIndex in 0..<colWidths.count {
            let colWidth = colWidths[colIndex]
            let cellInlines = colIndex < cells.count ? cells[colIndex] : []
            let alignment = colIndex < alignments.count ? alignments[colIndex] : .none
            let isImageOnly = !isHeader && isImageOnlyCell(cellInlines)

            let tcPr = applyCellWidth(colWidth, toTcPrXML: rowFormat.tcPrXML)
            let pPr = prepareTableCellPPr(
                alignment: isImageOnly && alignment == .none ? .center : alignment,
                isImageOnly: isImageOnly,
                basePPrXML: rowFormat.pPrXML
            )

            // Reserve horizontal margin inside the cell so embedded screenshots never overflow cell borders
            let cellHorizontalPadding = 260
            let maxCellImageWidthTwips = max(480, colWidth - cellHorizontalPadding)
            let runs = renderInlines(
                cellInlines,
                inheritedRPrXML: rowFormat.rPrXML,
                maxImageWidthTwips: maxCellImageWidthTwips,
                maxImageHeightTwips: maxImageHeightTwips,
                context: &context
            )

            cellXMLs.append("""
            <w:tc>
              \(tcPr)
              <w:p>\(pPr)\(runs)</w:p>
            </w:tc>
            """)
        }

        let trPr = rowFormat.trPrXML ?? ""
        return "<w:tr>\(trPr)\(cellXMLs.joined())</w:tr>"
    }

    private static func applyCellWidth(_ widthTwips: Int, toTcPrXML tcPrXML: String?) -> String {
        var elementByLocalName: [String: String] = [:]

        if let tcPrXML, !tcPrXML.isEmpty,
           let parsedDoc = try? XMLDocument(
               xmlString: "<w:wrapper xmlns:w=\"\(wNamespace)\">\(tcPrXML)</w:wrapper>",
               options: [.nodePreserveAll]
           ),
           let root = parsedDoc.rootElement(),
           let tcPrEl = DocxTemplateInspector.directChild(named: "tcPr", in: root) {
            for child in tcPrEl.children ?? [] {
                guard let el = child as? XMLElement else { continue }
                let local = el.localName ?? el.name ?? ""
                if !local.isEmpty, elementByLocalName[local] == nil {
                    elementByLocalName[local] = el.xmlString(options: [.nodePreserveAll])
                }
            }
        }

        elementByLocalName["tcW"] = "<w:tcW w:w=\"\(widthTwips)\" w:type=\"dxa\"/>"

        // Ensure comfortable top/bottom cell padding so text and screenshots don't touch cell borders
        if let existingMar = elementByLocalName["tcMar"] {
            if !existingMar.contains("w:top") && !existingMar.contains("w:bottom") {
                elementByLocalName["tcMar"] = existingMar.replacingOccurrences(
                    of: "<w:tcMar>",
                    with: "<w:tcMar><w:top w:w=\"80\" w:type=\"dxa\"/><w:bottom w:w=\"80\" w:type=\"dxa\"/>"
                )
            }
        } else {
            elementByLocalName["tcMar"] = """
            <w:tcMar><w:top w:w="80" w:type="dxa"/><w:left w:w="115" w:type="dxa"/><w:bottom w:w="80" w:type="dxa"/><w:right w:w="115" w:type="dxa"/></w:tcMar>
            """
        }

        return assembleOrderedElement(tagName: "w:tcPr", order: tcPrElementOrder, elements: elementByLocalName)
    }

    private static func prepareTableCellPPr(
        alignment: MarkdownTableAlignment,
        isImageOnly: Bool,
        basePPrXML: String?
    ) -> String {
        var elementByLocalName: [String: String] = [:]

        if let basePPrXML, !basePPrXML.isEmpty,
           let parsedDoc = try? XMLDocument(
               xmlString: "<w:wrapper xmlns:w=\"\(wNamespace)\">\(basePPrXML)</w:wrapper>",
               options: [.nodePreserveAll]
           ),
           let root = parsedDoc.rootElement(),
           let pPrEl = DocxTemplateInspector.directChild(named: "pPr", in: root) {
            for child in pPrEl.children ?? [] {
                guard let el = child as? XMLElement else { continue }
                let local = el.localName ?? el.name ?? ""
                if !local.isEmpty, elementByLocalName[local] == nil {
                    elementByLocalName[local] = el.xmlString(options: [.nodePreserveAll])
                }
            }
        }

        // Disable East Asian document grid snapping inside table cells so line spacing matches Markdown preview
        elementByLocalName["snapToGrid"] = "<w:snapToGrid w:val=\"0\"/>"

        if isImageOnly {
            elementByLocalName["spacing"] = "<w:spacing w:before=\"40\" w:after=\"40\"/>"
        } else {
            elementByLocalName["spacing"] = "<w:spacing w:before=\"40\" w:after=\"40\" w:line=\"240\" w:lineRule=\"auto\"/>"
        }

        switch alignment {
        case .left:
            elementByLocalName["jc"] = "<w:jc w:val=\"left\"/>"
        case .center:
            elementByLocalName["jc"] = "<w:jc w:val=\"center\"/>"
        case .right:
            elementByLocalName["jc"] = "<w:jc w:val=\"right\"/>"
        case .none:
            break
        }

        return assembleOrderedElement(tagName: "w:pPr", order: pPrElementOrder, elements: elementByLocalName)
    }

    private static func assembleOrderedElement(
        tagName: String,
        order: [String],
        elements: [String: String]
    ) -> String {
        guard !elements.isEmpty else { return "" }
        var orderedParts: [String] = []
        var emittedKeys = Set<String>()
        for key in order {
            if let xml = elements[key] {
                orderedParts.append(xml)
                emittedKeys.insert(key)
            }
        }
        for (key, xml) in elements where !emittedKeys.contains(key) {
            orderedParts.append(xml)
        }
        return "<\(tagName)>\(orderedParts.joined())</\(tagName)>"
    }

    private static func plainText(from inlines: [MarkdownInline]) -> String {
        var chunks: [String] = []
        for inline in inlines {
            switch inline {
            case .text(let s), .codeSpan(let s):
                chunks.append(s)
            case .strong(let children), .emphasis(let children), .strikethrough(let children), .link(_, _, let children):
                chunks.append(plainText(from: children))
            case .image, .lineBreak:
                break
            }
        }
        return chunks.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func containsImage(in inlines: [MarkdownInline]) -> Bool {
        for inline in inlines {
            switch inline {
            case .image:
                return true
            case .strong(let c), .emphasis(let c), .strikethrough(let c), .link(_, _, let c):
                if containsImage(in: c) { return true }
            default:
                break
            }
        }
        return false
    }

    private static func isImageOnlyCell(_ inlines: [MarkdownInline]) -> Bool {
        guard containsImage(in: inlines) else { return false }
        return plainText(from: inlines).isEmpty
    }

    // MARK: - Inline Rendering

    private struct InlineFormat {
        var bold = false
        var italic = false
        var strike = false
        var code = false
        var isLink = false
        var inheritedRPrXML: String?
        var maxImageWidthTwips: Int?
        var maxImageHeightTwips: Int?
    }

    private static func renderInlines(
        _ inlines: [MarkdownInline],
        inheritedRPrXML: String? = nil,
        maxImageWidthTwips: Int? = nil,
        maxImageHeightTwips: Int? = nil,
        context: inout BuildContext
    ) -> String {
        let baseFormat = InlineFormat(
            inheritedRPrXML: inheritedRPrXML,
            maxImageWidthTwips: maxImageWidthTwips,
            maxImageHeightTwips: maxImageHeightTwips
        )
        return renderInlines(inlines, format: baseFormat, context: &context)
    }

    private static func renderInlines(
        _ inlines: [MarkdownInline],
        format: InlineFormat,
        context: inout BuildContext
    ) -> String {
        var parts: [String] = []
        for inline in inlines {
            switch inline {
            case .text(let value):
                parts.append(renderTextRun(value, format: format, context: &context))

            case .strong(let children):
                var next = format
                next.bold = true
                parts.append(renderInlines(children, format: next, context: &context))

            case .emphasis(let children):
                var next = format
                next.italic = true
                parts.append(renderInlines(children, format: next, context: &context))

            case .strikethrough(let children):
                var next = format
                next.strike = true
                parts.append(renderInlines(children, format: next, context: &context))

            case .codeSpan(let code):
                var next = format
                next.code = true
                parts.append(renderTextRun(code, format: next, context: &context))

            case .link(let href, _, let children):
                var next = format
                next.isLink = true
                let innerRuns = renderInlines(children, format: next, context: &context)
                if isExternalHyperlink(href) {
                    let rId = context.registerHyperlink(url: href)
                    parts.append("<w:hyperlink r:id=\"\(rId)\" w:history=\"1\">\(innerRuns)</w:hyperlink>")
                } else {
                    parts.append(innerRuns)
                }

            case .image(let src, let alt, _):
                if let drawingXML = renderImageRun(
                    src: src,
                    alt: alt,
                    maxWidthTwips: format.maxImageWidthTwips,
                    maxHeightTwips: format.maxImageHeightTwips,
                    context: &context
                ) {
                    parts.append(drawingXML)
                } else {
                    let label = alt.isEmpty ? "[Image]" : "[\(alt)]"
                    parts.append(renderTextRun(label, format: format, context: &context))
                }

            case .lineBreak:
                parts.append("<w:r><w:br/></w:r>")
            }
        }
        return parts.joined()
    }

    private static func renderTextRun(_ text: String, format: InlineFormat, context: inout BuildContext) -> String {
        let rPr = buildRPrXML(format: format, styleMap: context.styleMap)
        return "<w:r>\(rPr)<w:t xml:space=\"preserve\">\(xmlEscape(text))</w:t></w:r>"
    }

    private static let rPrElementOrder: [String] = [
        "rStyle", "rFonts", "b", "bCs", "i", "iCs", "caps", "smallCaps",
        "strike", "dstrike", "outline", "shadow", "emboss", "imprint",
        "noProof", "snapToGrid", "vanish", "webHidden", "color", "spacing",
        "w", "kern", "position", "sz", "szCs", "highlight", "u", "effect",
        "bdr", "shd", "fitText", "vertAlign", "rtl", "cs", "em", "lang",
        "eastAsianLayout", "specVanish", "oMath"
    ]

    private static func buildRPrXML(format: InlineFormat, styleMap: DocxStyleMap) -> String {
        var elementByLocalName: [String: String] = [:]

        if let inherited = format.inheritedRPrXML,
           let parsedDoc = try? XMLDocument(
               xmlString: "<w:wrapper xmlns:w=\"\(wNamespace)\">\(inherited)</w:wrapper>",
               options: [.nodePreserveAll]
           ),
           let root = parsedDoc.rootElement(),
           let rPrEl = DocxTemplateInspector.directChild(named: "rPr", in: root) {
            for child in rPrEl.children ?? [] {
                guard let el = child as? XMLElement else { continue }
                let local = el.localName ?? el.name ?? ""
                if !local.isEmpty, elementByLocalName[local] == nil {
                    elementByLocalName[local] = el.xmlString(options: [.nodePreserveAll])
                }
            }
        }

        if format.isLink {
            if let linkStyle = styleMap.hyperlinkStyleID {
                elementByLocalName["rStyle"] = "<w:rStyle w:val=\"\(xmlEscape(linkStyle))\"/>"
            } else {
                elementByLocalName["color"] = "<w:color w:val=\"0D9488\"/>"
                elementByLocalName["u"] = "<w:u w:val=\"single\"/>"
            }
        }
        if format.bold {
            elementByLocalName["b"] = "<w:b/>"
        }
        if format.italic {
            elementByLocalName["i"] = "<w:i/>"
        }
        if format.strike {
            elementByLocalName["strike"] = "<w:strike/>"
        }
        if format.code {
            if let codeStyle = styleMap.codeCharStyleID {
                elementByLocalName["rStyle"] = "<w:rStyle w:val=\"\(xmlEscape(codeStyle))\"/>"
            } else {
                elementByLocalName["rFonts"] = "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/>"
                elementByLocalName["shd"] = "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F1F5F9\"/>"
            }
        }

        guard !elementByLocalName.isEmpty else { return "" }

        var orderedParts: [String] = []
        var emittedKeys = Set<String>()
        for key in rPrElementOrder {
            if let xml = elementByLocalName[key] {
                orderedParts.append(xml)
                emittedKeys.insert(key)
            }
        }
        for (key, xml) in elementByLocalName where !emittedKeys.contains(key) {
            orderedParts.append(xml)
        }
        return "<w:rPr>\(orderedParts.joined())</w:rPr>"
    }

    // MARK: - Local Image Embedding

    private static func renderImageRun(
        src: String,
        alt: String,
        maxWidthTwips: Int? = nil,
        maxHeightTwips: Int? = nil,
        context: inout BuildContext
    ) -> String? {
        guard let fileURL = resolveLocalImageURL(
            src: src,
            documentDirectory: context.documentDirectory,
            authorizedFolders: context.authorizedFolders
        ),
        let imageData = try? Data(contentsOf: fileURL) else {
            return nil
        }

        let ext = fileURL.pathExtension.isEmpty ? "png" : fileURL.pathExtension.lowercased()
        let supportedExts: Set<String> = ["png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff"]
        guard supportedExts.contains(ext) else {
            return nil
        }

        let (pixelWidth, pixelHeight) = imagePixelSize(from: imageData) ?? (480, 320)
        // 1 px @ 96 DPI = 9525 EMU; 1 twip = 635 EMU
        let effectiveMaxWidthTwips = maxWidthTwips ?? context.contentWidthTwips
        let effectiveMaxHeightTwips = maxHeightTwips ?? Int(Double(context.contentHeightTwips) * 0.85)
        let maxWidthEMU = Int64(max(360, effectiveMaxWidthTwips)) * 635
        let maxHeightEMU = Int64(max(360, effectiveMaxHeightTwips)) * 635

        var widthEMU = Int64(pixelWidth) * 9525
        var heightEMU = Int64(pixelHeight) * 9525
        if widthEMU > 0 && heightEMU > 0 {
            let widthScale = widthEMU > maxWidthEMU ? Double(maxWidthEMU) / Double(widthEMU) : 1.0
            let heightScale = heightEMU > maxHeightEMU ? Double(maxHeightEMU) / Double(heightEMU) : 1.0
            let scale = min(widthScale, heightScale)
            if scale < 1.0 {
                widthEMU = max(9525, Int64((Double(widthEMU) * scale).rounded(.down)))
                heightEMU = max(9525, Int64((Double(heightEMU) * scale).rounded(.down)))
            }
        }

        let rId = context.registerImage(data: imageData, fileExtension: ext)
        let docPrID = context.allocateDrawingID()
        let escapedAlt = xmlEscape(alt.isEmpty ? fileURL.lastPathComponent : alt)

        return """
        <w:r>
          <w:drawing>
            <wp:inline distT="0" distB="0" distL="0" distR="0">
              <wp:extent cx="\(widthEMU)" cy="\(heightEMU)"/>
              <wp:effectExtent l="0" t="0" r="0" b="0"/>
              <wp:docPr id="\(docPrID)" name="\(escapedAlt)"/>
              <wp:cNvGraphicFramePr>
                <a:graphicFrameLocks noChangeAspect="1"/>
              </wp:cNvGraphicFramePr>
              <a:graphic>
                <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">
                  <pic:pic>
                    <pic:nvPicPr>
                      <pic:cNvPr id="\(docPrID)" name="\(escapedAlt)"/>
                      <pic:cNvPicPr/>
                    </pic:nvPicPr>
                    <pic:blipFill>
                      <a:blip r:embed="\(rId)"/>
                      <a:stretch><a:fillRect/></a:stretch>
                    </pic:blipFill>
                    <pic:spPr>
                      <a:xfrm>
                        <a:off x="0" y="0"/>
                        <a:ext cx="\(widthEMU)" cy="\(heightEMU)"/>
                      </a:xfrm>
                      <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
                    </pic:spPr>
                  </pic:pic>
                </a:graphicData>
              </a:graphic>
            </wp:inline>
          </w:drawing>
        </w:r>
        """
    }

    private static func resolveLocalImageURL(
        src: String,
        documentDirectory: URL?,
        authorizedFolders: [URL]
    ) -> URL? {
        let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:") {
            return nil
        }

        let decodedPath: String
        if let url = URL(string: trimmed), url.isFileURL {
            decodedPath = url.path
        } else {
            decodedPath = trimmed.removingPercentEncoding ?? trimmed
        }

        var candidates: [URL] = []
        if decodedPath.hasPrefix("/") {
            candidates.append(URL(fileURLWithPath: decodedPath))
        } else {
            if let documentDirectory {
                candidates.append(documentDirectory.appendingPathComponent(decodedPath))
            }
            for folder in authorizedFolders {
                candidates.append(folder.appendingPathComponent(decodedPath))
                let folderPrefix = folder.lastPathComponent + "/"
                if decodedPath.hasPrefix(folderPrefix) {
                    let stripped = String(decodedPath.dropFirst(folderPrefix.count))
                    if !stripped.isEmpty {
                        candidates.append(folder.appendingPathComponent(stripped))
                    }
                }
            }
        }

        let allowedRoots = ([documentDirectory].compactMap { $0 } + authorizedFolders)
            .map { $0.standardizedFileURL.resolvingSymlinksInPath().path }

        for candidate in candidates {
            let canonical = candidate.standardizedFileURL.resolvingSymlinksInPath().path
            let isAllowed = allowedRoots.contains { root in
                canonical == root || canonical.hasPrefix(root == "/" ? "/" : root + "/")
            }
            guard isAllowed else { continue }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: canonical, isDirectory: &isDir), !isDir.boolValue {
                return candidate.standardizedFileURL
            }
        }
        return nil
    }

    private static func imagePixelSize(from data: Data) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else {
            return nil
        }
        return (width, height)
    }

    // MARK: - Numbering, Relationships & Content Types

    private static func existingRelationshipInfo(in data: Data?) -> (maxNumber: Int, ids: Set<String>) {
        guard let data,
              let doc = try? XMLDocument(data: data, options: [.nodePreserveAll]),
              let root = doc.rootElement() else {
            return (0, [])
        }
        var maxID = 0
        var ids = Set<String>()
        for child in root.children ?? [] {
            guard let el = child as? XMLElement,
                  let idVal = el.attribute(forName: "Id")?.stringValue else {
                continue
            }
            ids.insert(idVal)
            if idVal.lowercased().hasPrefix("rid"),
               let num = Int(idVal.dropFirst(3)) {
                maxID = max(maxID, num)
            }
        }
        return (maxID, ids)
    }

    private static func relationshipExists(type: String, in data: Data?) -> Bool {
        guard let data,
              let doc = try? XMLDocument(data: data, options: [.nodePreserveAll]),
              let root = doc.rootElement() else {
            return false
        }
        return (root.children ?? []).contains { node in
            guard let el = node as? XMLElement else { return false }
            return el.attribute(forName: "Type")?.stringValue == type
        }
    }

    private static func buildUpdatedRelationshipsXML(
        existingData: Data?,
        added: [(id: String, type: String, target: String, targetMode: String?)]
    ) throws -> Data {
        let doc: XMLDocument
        if let existingData, let parsed = try? XMLDocument(data: existingData, options: [.nodePreserveAll]) {
            doc = parsed
        } else {
            doc = try XMLDocument(
                xmlString: "<Relationships xmlns=\"\(relNamespace)\"></Relationships>",
                options: [.nodePreserveAll]
            )
        }

        guard let root = doc.rootElement() else {
            return doc.xmlData(options: [.nodePreserveAll])
        }

        for rel in added {
            let el = XMLElement(name: "Relationship")
            el.addAttribute(XMLNode.attribute(withName: "Id", stringValue: rel.id) as! XMLNode)
            el.addAttribute(XMLNode.attribute(withName: "Type", stringValue: rel.type) as! XMLNode)
            el.addAttribute(XMLNode.attribute(withName: "Target", stringValue: rel.target) as! XMLNode)
            if let mode = rel.targetMode {
                el.addAttribute(XMLNode.attribute(withName: "TargetMode", stringValue: mode) as! XMLNode)
            }
            root.addChild(el)
        }

        return doc.xmlData(options: [.nodePreserveAll])
    }

    private static func highestNumberingIDs(in data: Data?) -> (abstractMax: Int, numMax: Int) {
        guard let data,
              let doc = try? XMLDocument(data: data, options: [.nodePreserveAll]),
              let root = doc.rootElement() else {
            return (0, 0)
        }
        var maxAbstract = 0
        var maxNum = 0
        for child in root.children ?? [] {
            guard let el = child as? XMLElement else { continue }
            let local = el.localName ?? el.name ?? ""
            if local == "abstractNum",
               let val = DocxTemplateInspector.attributeValue(named: "abstractNumId", on: el).flatMap(Int.init) {
                maxAbstract = max(maxAbstract, val)
            } else if local == "num",
                      let val = DocxTemplateInspector.attributeValue(named: "numId", on: el).flatMap(Int.init) {
                maxNum = max(maxNum, val)
            }
        }
        return (maxAbstract, maxNum)
    }

    private static func buildUpdatedNumberingXML(
        existingData: Data?,
        definitions: [NumberingDefinition]
    ) throws -> (data: Data, createdNew: Bool) {
        let createdNew = existingData == nil
        let doc: XMLDocument
        if let existingData, let parsed = try? XMLDocument(data: existingData, options: [.nodePreserveAll]) {
            doc = parsed
        } else {
            doc = try XMLDocument(
                xmlString: "<w:numbering xmlns:w=\"\(wNamespace)\"></w:numbering>",
                options: [.nodePreserveAll]
            )
        }

        guard let root = doc.rootElement() else {
            return (doc.xmlData(options: [.nodePreserveAll]), createdNew)
        }

        var abstractFragments: [String] = []
        var numFragments: [String] = []

        for def in definitions {
            var levelsXML = ""
            let bullets = ["•", "◦", "▪", "•", "◦", "▪", "•", "◦", "▪"]
            for lvl in 0..<9 {
                let indent = 720 * (lvl + 1)
                if def.ordered {
                    let numFmt = (lvl % 3 == 0) ? "decimal" : (lvl % 3 == 1 ? "lowerLetter" : "lowerRoman")
                    let startVal = lvl == 0 ? def.start : 1
                    levelsXML += """
                    <w:lvl w:ilvl="\(lvl)">
                      <w:start w:val="\(startVal)"/>
                      <w:numFmt w:val="\(numFmt)"/>
                      <w:lvlText w:val="%\(lvl + 1)."/>
                      <w:lvlJc w:val="left"/>
                      <w:pPr><w:ind w:left="\(indent)" w:hanging="360"/></w:pPr>
                    </w:lvl>
                    """
                } else {
                    levelsXML += """
                    <w:lvl w:ilvl="\(lvl)">
                      <w:start w:val="1"/>
                      <w:numFmt w:val="bullet"/>
                      <w:lvlText w:val="\(bullets[lvl])"/>
                      <w:lvlJc w:val="left"/>
                      <w:pPr><w:ind w:left="\(indent)" w:hanging="360"/></w:pPr>
                    </w:lvl>
                    """
                }
            }

            abstractFragments.append("""
            <w:abstractNum w:abstractNumId="\(def.abstractNumID)">
              <w:multiLevelType w:val="hybridMultilevel"/>
              \(levelsXML)
            </w:abstractNum>
            """)

            numFragments.append("""
            <w:num w:numId="\(def.numID)">
              <w:abstractNumId w:val="\(def.abstractNumID)"/>
            </w:num>
            """)
        }

        // Insert abstractNum before existing num elements so OOXML schema order is preserved
        let wrapper = "<w:numbering xmlns:w=\"\(wNamespace)\">\(abstractFragments.joined())\(numFragments.joined())</w:numbering>"
        let parsedNew = try XMLDocument(xmlString: wrapper, options: [.nodePreserveAll])
        if let newRoot = parsedNew.rootElement() {
            let newAbstracts = DocxTemplateInspector.directChildren(named: "abstractNum", in: newRoot)
            let newNums = DocxTemplateInspector.directChildren(named: "num", in: newRoot)

            let firstNumIndex = (root.children ?? []).firstIndex { node in
                guard let el = node as? XMLElement else { return false }
                return (el.localName ?? el.name ?? "") == "num"
            } ?? (root.children?.count ?? 0)

            for (offset, el) in newAbstracts.enumerated() {
                el.detach()
                root.insertChild(el, at: firstNumIndex + offset)
            }
            for el in newNums {
                el.detach()
                root.addChild(el)
            }
        }

        return (doc.xmlData(options: [.nodePreserveAll]), createdNew)
    }

    private static func buildUpdatedContentTypesXML(
        existingData: Data?,
        mediaExtensions: Set<String>,
        ensureNumberingOverride: Bool
    ) throws -> Data {
        let doc: XMLDocument
        if let existingData, let parsed = try? XMLDocument(data: existingData, options: [.nodePreserveAll]) {
            doc = parsed
        } else {
            doc = try XMLDocument(
                xmlString: """
                <Types xmlns="\(ctNamespace)">
                  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
                  <Default Extension="xml" ContentType="application/xml"/>
                  <Override PartName="/word/document.xml" ContentType="\(docxMainContentType)"/>
                </Types>
                """,
                options: [.nodePreserveAll]
            )
        }

        guard let root = doc.rootElement() else {
            return doc.xmlData(options: [.nodePreserveAll])
        }

        // Normalize .dotx / .docm / .dotm main document content types to standard .docx
        // and strip any leftover Override/Default entries for macro, ActiveX, or OLE parts.
        let mainTypesToNormalize: Set<String> = [
            dotxMainContentType.lowercased(),
            docmMainContentType.lowercased(),
            dotmMainContentType.lowercased()
        ]
        var indicesToRemove: [Int] = []
        for (index, child) in (root.children ?? []).enumerated() {
            guard let el = child as? XMLElement else { continue }
            let local = el.localName ?? el.name ?? ""
            let contentType = el.attribute(forName: "ContentType")?.stringValue ?? ""
            let lowerCT = contentType.lowercased()

            if mainTypesToNormalize.contains(lowerCT) {
                el.attribute(forName: "ContentType")?.stringValue = docxMainContentType
                continue
            }

            if isDangerousContentType(lowerCT) {
                indicesToRemove.append(index)
                continue
            }

            if local == "Override",
               let partName = el.attribute(forName: "PartName")?.stringValue {
                let normalizedPart = partName.hasPrefix("/") ? String(partName.dropFirst()) : partName
                if isDangerousTemplateEntryPath(normalizedPart) {
                    indicesToRemove.append(index)
                }
            }
        }
        for index in indicesToRemove.reversed() {
            root.removeChild(at: index)
        }

        let existingDefaults = Set((root.children ?? []).compactMap { node -> String? in
            guard let el = node as? XMLElement, (el.localName ?? el.name) == "Default" else { return nil }
            return el.attribute(forName: "Extension")?.stringValue?.lowercased()
        })

        for ext in mediaExtensions.sorted() where !existingDefaults.contains(ext) {
            let contentType = mimeTypeForImageExtension(ext)
            let el = XMLElement(name: "Default")
            el.addAttribute(XMLNode.attribute(withName: "Extension", stringValue: ext) as! XMLNode)
            el.addAttribute(XMLNode.attribute(withName: "ContentType", stringValue: contentType) as! XMLNode)
            root.addChild(el)
        }

        if ensureNumberingOverride {
            let hasNumberingOverride = (root.children ?? []).contains { node in
                guard let el = node as? XMLElement, (el.localName ?? el.name) == "Override" else { return false }
                return el.attribute(forName: "PartName")?.stringValue == "/word/numbering.xml"
            }
            if !hasNumberingOverride {
                let el = XMLElement(name: "Override")
                el.addAttribute(XMLNode.attribute(withName: "PartName", stringValue: "/word/numbering.xml") as! XMLNode)
                el.addAttribute(XMLNode.attribute(withName: "ContentType", stringValue: numberingContentType) as! XMLNode)
                root.addChild(el)
            }
        }

        return doc.xmlData(options: [.nodePreserveAll])
    }

    // MARK: - Built-in Fallback Archive

    private static func makeBuiltInBaseArchive() -> ZipArchive {
        var archive = ZipArchive()

        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="\(relNamespace)">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """
        archive.setData(Data(rootRels.utf8), for: "_rels/.rels")

        let docRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="\(relNamespace)">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """
        archive.setData(Data(docRels.utf8), for: "word/_rels/document.xml.rels")

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="\(ctNamespace)">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="\(docxMainContentType)"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
        </Types>
        """
        archive.setData(Data(contentTypes.utf8), for: "[Content_Types].xml")

        archive.setData(Data(builtInStylesXML().utf8), for: "word/styles.xml")
        archive.setData(Data(builtInDocumentShellXML().utf8), for: "word/document.xml")
        return archive
    }

    private static func defaultStyleMap() -> DocxStyleMap {
        DocxStyleMap(
            normalStyleID: "Normal",
            headingStyleIDs: [1: "Heading1", 2: "Heading2", 3: "Heading3", 4: "Heading4", 5: "Heading5", 6: "Heading6"],
            listParagraphStyleID: "ListParagraph",
            quoteStyleID: "Quote",
            hyperlinkStyleID: nil,
            codeCharStyleID: nil,
            tableStyleID: nil
        )
    }

    private static func builtInDocumentShellXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(wNamespace)"
                    xmlns:r="\(rNamespace)"
                    xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
                    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                    xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
          <w:body>
            <w:sectPr>
              <w:pgSz w:w="11906" w:h="16838"/>
              <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/>
            </w:sectPr>
          </w:body>
        </w:document>
        """
    }

    private static func builtInStylesXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="\(wNamespace)">
          <w:docDefaults>
            <w:rPrDefault>
              <w:rPr>
                <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="PingFang TC" w:cs="Calibri"/>
                <w:sz w:val="22"/>
                <w:szCs w:val="22"/>
                <w:color w:val="1E293B"/>
              </w:rPr>
            </w:rPrDefault>
            <w:pPrDefault>
              <w:pPr>
                <w:spacing w:after="140" w:line="276" w:lineRule="auto"/>
              </w:pPr>
            </w:pPrDefault>
          </w:docDefaults>
          <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
            <w:name w:val="Normal"/>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading1">
            <w:name w:val="heading 1"/>
            <w:basedOn w:val="Normal"/>
            <w:pPr><w:keepNext/><w:spacing w:before="280" w:after="120"/></w:pPr>
            <w:rPr><w:b/><w:color w:val="0F766E"/><w:sz w:val="40"/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading2">
            <w:name w:val="heading 2"/>
            <w:basedOn w:val="Normal"/>
            <w:pPr><w:keepNext/><w:spacing w:before="240" w:after="100"/></w:pPr>
            <w:rPr><w:b/><w:color w:val="0F766E"/><w:sz w:val="32"/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading3">
            <w:name w:val="heading 3"/>
            <w:basedOn w:val="Normal"/>
            <w:pPr><w:keepNext/><w:spacing w:before="200" w:after="80"/></w:pPr>
            <w:rPr><w:b/><w:color w:val="0F172A"/><w:sz w:val="26"/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading4">
            <w:name w:val="heading 4"/>
            <w:basedOn w:val="Normal"/>
            <w:pPr><w:keepNext/><w:spacing w:before="160" w:after="60"/></w:pPr>
            <w:rPr><w:b/><w:sz w:val="24"/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading5">
            <w:name w:val="heading 5"/>
            <w:basedOn w:val="Normal"/>
            <w:pPr><w:keepNext/><w:spacing w:before="140" w:after="60"/></w:pPr>
            <w:rPr><w:b/><w:sz w:val="22"/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading6">
            <w:name w:val="heading 6"/>
            <w:basedOn w:val="Normal"/>
            <w:pPr><w:keepNext/><w:spacing w:before="120" w:after="60"/></w:pPr>
            <w:rPr><w:b/><w:i/><w:color w:val="475569"/><w:sz w:val="22"/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="ListParagraph">
            <w:name w:val="List Paragraph"/>
            <w:basedOn w:val="Normal"/>
            <w:pPr><w:spacing w:after="80"/></w:pPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Quote">
            <w:name w:val="Quote"/>
            <w:basedOn w:val="Normal"/>
            <w:pPr>
              <w:pBdr><w:left w:val="single" w:sz="18" w:space="8" w:color="14B8A6"/></w:pBdr>
              <w:ind w:left="360"/>
            </w:pPr>
            <w:rPr><w:i/><w:color w:val="475569"/></w:rPr>
          </w:style>
        </w:styles>
        """
    }

    // MARK: - Template Security Sanitization (L1)

    /// Removes active or risky template parts (VBA macros, ActiveX controls, OLE embeddings,
    /// attached templates, customUI, and non-hyperlink external relationships) before export.
    static func sanitizeTemplateArchive(_ archive: inout ZipArchive) {
        let dangerousEntries = archive.orderedNames.filter { isDangerousTemplateEntryPath($0) }
        let removedLowerPaths = Set(dangerousEntries.map { $0.lowercased() })
        for entryName in dangerousEntries {
            archive.removeEntry(named: entryName)
        }

        // Strip <w:attachedTemplate> and <w:subDoc> from word/settings.xml
        if let settingsData = archive.data(for: "word/settings.xml"),
           let cleanedSettings = sanitizeSettingsXML(settingsData) {
            archive.setData(cleanedSettings, for: "word/settings.xml", compress: true)
        }

        // Sanitize all .rels files across the package
        let relsEntries = archive.orderedNames.filter { $0.lowercased().hasSuffix(".rels") }
        for relsPath in relsEntries {
            guard let relsData = archive.data(for: relsPath),
                  let cleanedRels = sanitizeRelationshipsXML(
                      relsData,
                      relsPath: relsPath,
                      removedLowerPaths: removedLowerPaths
                  ) else {
                continue
            }
            archive.setData(cleanedRels, for: relsPath, compress: true)
        }
    }

    private static func isDangerousTemplateEntryPath(_ path: String) -> Bool {
        let normalized = path
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        if normalized.hasPrefix("word/activex/")
            || normalized.hasPrefix("word/embeddings/")
            || normalized.hasPrefix("customui/") {
            return true
        }
        let fileName = (normalized as NSString).lastPathComponent
        if fileName.hasPrefix("vbaproject") || fileName.hasPrefix("vbadata") {
            return true
        }
        return false
    }

    private static func isDangerousContentType(_ lowerContentType: String) -> Bool {
        lowerContentType.contains("vbaproject")
            || lowerContentType.contains("vbadata")
            || lowerContentType.contains("activex")
            || lowerContentType.contains("oleobject")
            || lowerContentType.contains("macroenabled")
    }

    private static func isDangerousRelationshipType(_ lowerRelType: String) -> Bool {
        lowerRelType.contains("vbaproject")
            || lowerRelType.contains("vbadata")
            || lowerRelType.contains("attachedtemplate")
            || lowerRelType.contains("activex")
            || lowerRelType.hasSuffix("/control")
            || lowerRelType.contains("oleobject")
            || lowerRelType.hasSuffix("/package")
            || lowerRelType.hasSuffix("/subdocument")
            || lowerRelType.hasSuffix("/frame")
            || lowerRelType.contains("customui")
    }

    private static func sanitizeSettingsXML(_ data: Data) -> Data? {
        guard let doc = try? XMLDocument(data: data, options: [.nodePreserveAll]),
              let root = doc.rootElement() else {
            return nil
        }
        var didModify = false
        for (index, child) in (root.children ?? []).enumerated().reversed() {
            guard let el = child as? XMLElement else { continue }
            let local = (el.localName ?? el.name ?? "").lowercased()
            if local == "attachedtemplate" || local == "subdoc" {
                root.removeChild(at: index)
                didModify = true
            }
        }
        return didModify ? doc.xmlData(options: [.nodePreserveAll]) : nil
    }

    private static func sanitizeRelationshipsXML(
        _ data: Data,
        relsPath: String,
        removedLowerPaths: Set<String>
    ) -> Data? {
        guard let doc = try? XMLDocument(data: data, options: [.nodePreserveAll]),
              let root = doc.rootElement() else {
            return nil
        }

        let ownerBaseDir = ownerDirectoryForRelsPath(relsPath)
        var didModify = false

        for (index, child) in (root.children ?? []).enumerated().reversed() {
            guard let el = child as? XMLElement,
                  (el.localName ?? el.name ?? "").lowercased() == "relationship" else {
                continue
            }

            let relType = (el.attribute(forName: "Type")?.stringValue ?? "").lowercased()
            let target = el.attribute(forName: "Target")?.stringValue ?? ""
            let targetMode = (el.attribute(forName: "TargetMode")?.stringValue ?? "").lowercased()

            var shouldRemove = isDangerousRelationshipType(relType)

            if !shouldRemove && targetMode == "external" {
                let isSafeHyperlink = relType.hasSuffix("/hyperlink") && isExternalHyperlink(target)
                if !isSafeHyperlink {
                    shouldRemove = true
                }
            }

            if !shouldRemove && targetMode != "external" {
                let resolvedTarget = resolveRelationshipTarget(target, baseDir: ownerBaseDir).lowercased()
                if removedLowerPaths.contains(resolvedTarget) || isDangerousTemplateEntryPath(resolvedTarget) {
                    shouldRemove = true
                }
            }

            if shouldRemove {
                root.removeChild(at: index)
                didModify = true
            }
        }

        return didModify ? doc.xmlData(options: [.nodePreserveAll]) : nil
    }

    private static func ownerDirectoryForRelsPath(_ relsPath: String) -> String {
        let normalized = relsPath.replacingOccurrences(of: "\\", with: "/")
        guard let range = normalized.range(of: "_rels/", options: .caseInsensitive) else {
            return ""
        }
        return String(normalized[..<range.lowerBound])
    }

    private static func resolveRelationshipTarget(_ target: String, baseDir: String) -> String {
        let cleaned = target.replacingOccurrences(of: "\\", with: "/")
        let rawPath = cleaned.hasPrefix("/") ? String(cleaned.dropFirst()) : (baseDir + cleaned)
        var components: [String] = []
        for segment in rawPath.split(separator: "/") {
            if segment == "." || segment.isEmpty {
                continue
            } else if segment == ".." {
                if !components.isEmpty {
                    components.removeLast()
                }
            } else {
                components.append(String(segment))
            }
        }
        return components.joined(separator: "/")
    }

    // MARK: - Helpers

    private static func ensureNamespace(prefix: String, uri: String, on element: XMLElement) {
        if element.namespace(forPrefix: prefix) == nil,
           let nsNode = XMLNode.namespace(withName: prefix, stringValue: uri) as? XMLNode {
            element.addNamespace(nsNode)
        }
    }

    private static func isExternalHyperlink(_ href: String) -> Bool {
        let lower = href.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:")
    }

    private static func mimeTypeForImageExtension(_ ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "bmp": return "image/bmp"
        case "tif", "tiff": return "image/tiff"
        default:
            return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }

    private static func xmlEscape(_ text: String) -> String {
        DocxTemplateInspector.xmlEscape(text)
    }
}
