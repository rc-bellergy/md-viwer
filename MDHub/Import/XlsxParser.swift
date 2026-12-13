import Foundation

enum XlsxParserError: LocalizedError {
    case invalidWorkbook(String)
    case noWorksheetsFound
    case xmlParsingFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidWorkbook(let detail):
            return "Invalid Excel (.xlsx) workbook: \(detail)"
        case .noWorksheetsFound:
            return "No worksheets were found in this Excel (.xlsx) file."
        case .xmlParsingFailed(let detail):
            return "Failed to parse worksheet XML: \(detail)"
        }
    }
}

struct XlsxCellRange: Equatable, Hashable {
    let startRow: Int
    let startCol: Int
    let endRow: Int
    let endCol: Int

    var rowSpan: Int { endRow - startRow + 1 }
    var colSpan: Int { endCol - startCol + 1 }
}

struct XlsxSheet: Identifiable, Equatable {
    let id: Int
    let name: String
    let rows: [[String]]
    let mergedRanges: [XlsxCellRange]

    var rowCount: Int { rows.count }

    var columnCount: Int {
        rows.map(\.count).max() ?? 0
    }

    var nonEmptyRowCount: Int {
        rows.filter { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }.count
    }
}

struct XlsxWorkbook: Identifiable, Equatable {
    let id: UUID
    let fileName: String
    let sheets: [XlsxSheet]

    init(id: UUID = UUID(), fileName: String, sheets: [XlsxSheet]) {
        self.id = id
        self.fileName = fileName
        self.sheets = sheets
    }
}

enum XlsxParser {
    static func parse(url: URL) throws -> XlsxWorkbook {
        let data = try Data(contentsOf: url)
        return try parse(data: data, fileName: url.lastPathComponent)
    }

    static func parse(data: Data, fileName: String = "Workbook.xlsx") throws -> XlsxWorkbook {
        let archive = try ZipArchive(data: data)

        guard let workbookData = archive.data(for: "xl/workbook.xml") else {
            throw XlsxParserError.invalidWorkbook("Missing xl/workbook.xml.")
        }

        let workbookInfo = try parseWorkbookXML(workbookData)
        guard !workbookInfo.sheets.isEmpty else {
            throw XlsxParserError.noWorksheetsFound
        }

        let relsMap: [String: String]
        if let relsData = archive.data(for: "xl/_rels/workbook.xml.rels") {
            relsMap = try parseRelationshipsXML(relsData)
        } else {
            relsMap = [:]
        }

        let sharedStrings: [String]
        if let sharedStringsData = archive.data(for: "xl/sharedStrings.xml") {
            sharedStrings = try parseSharedStringsXML(sharedStringsData)
        } else {
            sharedStrings = []
        }

        let styles: XlsxStyles
        if let stylesData = archive.data(for: "xl/styles.xml") {
            styles = (try? parseStylesXML(stylesData)) ?? XlsxStyles()
        } else {
            styles = XlsxStyles()
        }

        var parsedSheets: [XlsxSheet] = []
        for (index, sheetMeta) in workbookInfo.sheets.enumerated() {
            let sheetPath: String
            if let relID = sheetMeta.relationshipID, let target = relsMap[relID] {
                sheetPath = normalizeArchivePath(target, relativeTo: "xl/")
            } else {
                sheetPath = "xl/worksheets/sheet\(index + 1).xml"
            }

            guard let sheetData = archive.data(for: sheetPath) else {
                continue
            }

            let parsed = try parseWorksheetXML(
                sheetData,
                sharedStrings: sharedStrings,
                styles: styles,
                use1904DateSystem: workbookInfo.use1904DateSystem
            )

            parsedSheets.append(
                XlsxSheet(
                    id: index,
                    name: sheetMeta.name,
                    rows: parsed.rows,
                    mergedRanges: parsed.mergedRanges
                )
            )
        }

        guard !parsedSheets.isEmpty else {
            throw XlsxParserError.noWorksheetsFound
        }

        return XlsxWorkbook(fileName: fileName, sheets: parsedSheets)
    }

    // MARK: - Cell Reference Helpers

    static func parseCellReference(_ ref: String) -> (row: Int, col: Int)? {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return nil }

        var col = 0
        var rowDigits = ""
        var seenDigit = false

        for scalar in trimmed.unicodeScalars {
            if scalar.value >= 65 && scalar.value <= 90 && !seenDigit {
                col = col * 26 + Int(scalar.value - 64)
            } else if scalar.value >= 48 && scalar.value <= 57 {
                seenDigit = true
                rowDigits.unicodeScalars.append(scalar)
            } else if scalar == "$" {
                continue
            } else {
                return nil
            }
        }

        guard col > 0, let rowOneBased = Int(rowDigits), rowOneBased > 0 else {
            return nil
        }

        return (row: rowOneBased - 1, col: col - 1)
    }

    static func parseCellRange(_ ref: String) -> XlsxCellRange? {
        let parts = ref.split(separator: ":", maxSplits: 1).map(String.init)
        guard let start = parseCellReference(parts[0]) else { return nil }
        let end = parts.count > 1 ? (parseCellReference(parts[1]) ?? start) : start
        return XlsxCellRange(
            startRow: min(start.row, end.row),
            startCol: min(start.col, end.col),
            endRow: max(start.row, end.row),
            endCol: max(start.col, end.col)
        )
    }

    // MARK: - Path Normalization

    private static func normalizeArchivePath(_ target: String, relativeTo baseDir: String) -> String {
        let cleaned = target.replacingOccurrences(of: "\\", with: "/")
        let rawPath: String
        if cleaned.hasPrefix("/") {
            rawPath = String(cleaned.dropFirst())
        } else if cleaned.hasPrefix(baseDir) {
            rawPath = cleaned
        } else {
            rawPath = baseDir + cleaned
        }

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

    // MARK: - XML Parsers

    private struct WorkbookSheetMeta {
        let name: String
        let relationshipID: String?
    }

    private struct WorkbookInfo {
        let sheets: [WorkbookSheetMeta]
        let use1904DateSystem: Bool
    }

    private static func parseWorkbookXML(_ data: Data) throws -> WorkbookInfo {
        final class Delegate: NSObject, XMLParserDelegate {
            var sheets: [WorkbookSheetMeta] = []
            var use1904 = false

            func parser(
                _ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]
            ) {
                let localName = XlsxParser.localElementName(elementName)
                if localName == "workbookPr" {
                    let value = attributeDict["date1904"]?.lowercased()
                    if value == "1" || value == "true" {
                        use1904 = true
                    }
                } else if localName == "sheet" {
                    let name = attributeDict["name"] ?? "Sheet \(sheets.count + 1)"
                    let relID = attributeDict["r:id"]
                        ?? attributeDict.first(where: { $0.key.hasSuffix(":id") })?.value
                        ?? attributeDict["id"]
                    let state = attributeDict["state"]?.lowercased()
                    if state != "veryhidden" {
                        sheets.append(WorkbookSheetMeta(name: name, relationshipID: relID))
                    }
                }
            }
        }

        let delegate = Delegate()
        try runXMLParser(data: data, delegate: delegate, context: "xl/workbook.xml")
        return WorkbookInfo(sheets: delegate.sheets, use1904DateSystem: delegate.use1904)
    }

    private static func parseRelationshipsXML(_ data: Data) throws -> [String: String] {
        final class Delegate: NSObject, XMLParserDelegate {
            var map: [String: String] = [:]

            func parser(
                _ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]
            ) {
                if XlsxParser.localElementName(elementName) == "Relationship",
                   let id = attributeDict["Id"],
                   let target = attributeDict["Target"] {
                    map[id] = target
                }
            }
        }

        let delegate = Delegate()
        try runXMLParser(data: data, delegate: delegate, context: "xl/_rels/workbook.xml.rels")
        return delegate.map
    }

    private static func parseSharedStringsXML(_ data: Data) throws -> [String] {
        final class Delegate: NSObject, XMLParserDelegate {
            var strings: [String] = []
            var inSI = false
            var inText = false
            var phoneticDepth = 0
            var currentSI = ""

            func parser(
                _ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]
            ) {
                switch XlsxParser.localElementName(elementName) {
                case "si":
                    inSI = true
                    currentSI = ""
                case "rPh":
                    phoneticDepth += 1
                case "t":
                    if inSI && phoneticDepth == 0 {
                        inText = true
                    }
                default:
                    break
                }
            }

            func parser(_ parser: XMLParser, foundCharacters string: String) {
                if inSI && inText && phoneticDepth == 0 {
                    currentSI.append(string)
                }
            }

            func parser(
                _ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?
            ) {
                switch XlsxParser.localElementName(elementName) {
                case "t":
                    inText = false
                case "rPh":
                    phoneticDepth = max(0, phoneticDepth - 1)
                case "si":
                    strings.append(XlsxParser.normalizeNewlines(currentSI))
                    inSI = false
                    inText = false
                default:
                    break
                }
            }
        }

        let delegate = Delegate()
        try runXMLParser(data: data, delegate: delegate, context: "xl/sharedStrings.xml")
        return delegate.strings
    }

    private struct XlsxStyles {
        var customNumFmts: [Int: String] = [:]
        var cellXfNumFmtIDs: [Int] = []

        func dateFormatKind(forStyleIndex index: Int?) -> DateFormatKind? {
            guard let index, index >= 0, index < cellXfNumFmtIDs.count else { return nil }
            let numFmtID = cellXfNumFmtIDs[index]

            switch numFmtID {
            case 14...17:
                return .dateOnly
            case 18...21, 45...47:
                return .timeOnly
            case 22:
                return .dateTime
            default:
                break
            }

            guard let formatCode = customNumFmts[numFmtID] else { return nil }
            let cleaned = stripNonDateTokens(from: formatCode).lowercased()
            let hasDate = cleaned.contains("y") || cleaned.contains("d")
            let hasTime = cleaned.contains("h") || cleaned.contains("s")
            if hasDate && hasTime {
                return .dateTime
            } else if hasDate {
                return .dateOnly
            } else if hasTime {
                return .timeOnly
            }
            return nil
        }

        private func stripNonDateTokens(from code: String) -> String {
            var result = ""
            var inQuotes = false
            var inBrackets = false
            var escaped = false

            for ch in code {
                if escaped {
                    escaped = false
                    continue
                }
                if ch == "\\" {
                    escaped = true
                    continue
                }
                if ch == "\"" {
                    inQuotes.toggle()
                    continue
                }
                if inQuotes { continue }
                if ch == "[" {
                    inBrackets = true
                    continue
                }
                if ch == "]" {
                    inBrackets = false
                    continue
                }
                if inBrackets { continue }
                result.append(ch)
            }
            return result
        }
    }

    private enum DateFormatKind {
        case dateOnly
        case timeOnly
        case dateTime
    }

    private static func parseStylesXML(_ data: Data) throws -> XlsxStyles {
        final class Delegate: NSObject, XMLParserDelegate {
            var styles = XlsxStyles()
            var inCellXfs = false

            func parser(
                _ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]
            ) {
                switch XlsxParser.localElementName(elementName) {
                case "numFmt":
                    if let idStr = attributeDict["numFmtId"],
                       let id = Int(idStr),
                       let code = attributeDict["formatCode"] {
                        styles.customNumFmts[id] = code
                    }
                case "cellXfs":
                    inCellXfs = true
                case "xf":
                    if inCellXfs {
                        let numFmtID = attributeDict["numFmtId"].flatMap(Int.init) ?? 0
                        styles.cellXfNumFmtIDs.append(numFmtID)
                    }
                default:
                    break
                }
            }

            func parser(
                _ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?
            ) {
                if XlsxParser.localElementName(elementName) == "cellXfs" {
                    inCellXfs = false
                }
            }
        }

        let delegate = Delegate()
        try runXMLParser(data: data, delegate: delegate, context: "xl/styles.xml")
        return delegate.styles
    }

    private struct ParsedWorksheet {
        let rows: [[String]]
        let mergedRanges: [XlsxCellRange]
    }

    private static func parseWorksheetXML(
        _ data: Data,
        sharedStrings: [String],
        styles: XlsxStyles,
        use1904DateSystem: Bool
    ) throws -> ParsedWorksheet {
        final class Delegate: NSObject, XMLParserDelegate {
            let sharedStrings: [String]
            let styles: XlsxStyles
            let use1904DateSystem: Bool

            var rowMap: [Int: [Int: String]] = [:]
            var maxRowIndex = -1
            var maxColIndex = -1
            var mergedRanges: [XlsxCellRange] = []

            var currentRowIndex = -1
            var currentColIndex = -1
            var currentCellType: String?
            var currentStyleIndex: Int?
            var inCell = false
            var inValue = false
            var inInlineString = false
            var inInlineText = false
            var valueBuffer = ""
            var inlineBuffer = ""

            init(sharedStrings: [String], styles: XlsxStyles, use1904DateSystem: Bool) {
                self.sharedStrings = sharedStrings
                self.styles = styles
                self.use1904DateSystem = use1904DateSystem
            }

            func parser(
                _ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]
            ) {
                switch XlsxParser.localElementName(elementName) {
                case "row":
                    if let rAttr = attributeDict["r"], let rowOneBased = Int(rAttr), rowOneBased > 0 {
                        currentRowIndex = rowOneBased - 1
                    } else {
                        currentRowIndex += 1
                    }
                    currentColIndex = -1

                case "c":
                    inCell = true
                    currentCellType = attributeDict["t"]
                    currentStyleIndex = attributeDict["s"].flatMap(Int.init)
                    valueBuffer = ""
                    inlineBuffer = ""
                    inValue = false
                    inInlineString = false
                    inInlineText = false

                    if let ref = attributeDict["r"], let parsed = XlsxParser.parseCellReference(ref) {
                        currentRowIndex = parsed.row
                        currentColIndex = parsed.col
                    } else {
                        currentColIndex += 1
                    }

                case "v":
                    if inCell {
                        inValue = true
                    }

                case "is":
                    if inCell {
                        inInlineString = true
                    }

                case "t":
                    if inCell && inInlineString {
                        inInlineText = true
                    }

                case "mergeCell":
                    if let ref = attributeDict["ref"], let range = XlsxParser.parseCellRange(ref) {
                        mergedRanges.append(range)
                    }

                default:
                    break
                }
            }

            func parser(_ parser: XMLParser, foundCharacters string: String) {
                if inValue {
                    valueBuffer.append(string)
                } else if inInlineText {
                    inlineBuffer.append(string)
                }
            }

            func parser(
                _ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?
            ) {
                switch XlsxParser.localElementName(elementName) {
                case "v":
                    inValue = false
                case "t":
                    inInlineText = false
                case "is":
                    inInlineString = false
                case "c":
                    if inCell, currentRowIndex >= 0, currentColIndex >= 0 {
                        let resolved = resolveCellValue()
                        if !resolved.isEmpty {
                            rowMap[currentRowIndex, default: [:]][currentColIndex] = resolved
                            if currentRowIndex > maxRowIndex { maxRowIndex = currentRowIndex }
                            if currentColIndex > maxColIndex { maxColIndex = currentColIndex }
                        }
                    }
                    inCell = false
                    inValue = false
                    inInlineString = false
                    inInlineText = false
                default:
                    break
                }
            }

            private func resolveCellValue() -> String {
                switch currentCellType {
                case "s":
                    let trimmed = valueBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let idx = Int(trimmed), idx >= 0, idx < sharedStrings.count {
                        return sharedStrings[idx]
                    }
                    return ""

                case "inlineStr":
                    return XlsxParser.normalizeNewlines(inlineBuffer)

                case "str", "e":
                    return XlsxParser.normalizeNewlines(valueBuffer)

                case "b":
                    let trimmed = valueBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (trimmed == "1" || trimmed.lowercased() == "true") ? "TRUE" : "FALSE"

                default:
                    let raw = valueBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !raw.isEmpty else { return "" }

                    if let number = Double(raw),
                       let dateKind = styles.dateFormatKind(forStyleIndex: currentStyleIndex) {
                        return XlsxParser.formatExcelDate(
                            serial: number,
                            kind: dateKind,
                            use1904DateSystem: use1904DateSystem
                        )
                    }

                    return XlsxParser.formatNumericString(raw)
                }
            }
        }

        let delegate = Delegate(
            sharedStrings: sharedStrings,
            styles: styles,
            use1904DateSystem: use1904DateSystem
        )
        try runXMLParser(data: data, delegate: delegate, context: "worksheet")

        guard delegate.maxRowIndex >= 0, delegate.maxColIndex >= 0 else {
            return ParsedWorksheet(rows: [], mergedRanges: delegate.mergedRanges)
        }

        let colCount = delegate.maxColIndex + 1
        var denseRows: [[String]] = []
        denseRows.reserveCapacity(delegate.maxRowIndex + 1)

        for rowIdx in 0...delegate.maxRowIndex {
            var row = [String](repeating: "", count: colCount)
            if let cols = delegate.rowMap[rowIdx] {
                for (colIdx, value) in cols where colIdx < colCount {
                    row[colIdx] = value
                }
            }
            denseRows.append(row)
        }

        return ParsedWorksheet(rows: denseRows, mergedRanges: delegate.mergedRanges)
    }

    // MARK: - Formatting & XML Helpers

    private static func runXMLParser(data: Data, delegate: XMLParserDelegate, context: String) throws {
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        if !parser.parse() {
            let reason = parser.parserError?.localizedDescription ?? "Malformed XML"
            throw XlsxParserError.xmlParsingFailed("\(context): \(reason)")
        }
    }

    private static func localElementName(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") {
            return String(name[name.index(after: colon)...])
        }
        return name
    }

    private static func normalizeNewlines(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func formatNumericString(_ raw: String) -> String {
        // Trim redundant ".0" on integer values written as floats
        if let value = Double(raw), value.isFinite {
            if raw.contains(".") && !raw.contains("e") && !raw.contains("E") {
                if value == value.rounded() && abs(value) < 1e15 {
                    return String(Int64(value))
                }
            }
        }
        return raw
    }

    private static func formatExcelDate(
        serial: Double,
        kind: DateFormatKind,
        use1904DateSystem: Bool
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let wholeDays = Int(floor(serial))
        let fractionalDay = serial - Double(wholeDays)
        let secondsInDay = Int((fractionalDay * 86_400.0).rounded())

        if kind == .timeOnly {
            let totalSeconds = max(0, secondsInDay)
            let hours = (totalSeconds / 3600) % 24
            let minutes = (totalSeconds % 3600) / 60
            return String(format: "%02d:%02d", hours, minutes)
        }

        let baseComponents: DateComponents
        let adjustedDays: Int
        if use1904DateSystem {
            baseComponents = DateComponents(year: 1904, month: 1, day: 1)
            adjustedDays = wholeDays
        } else {
            // Excel 1900 date system includes the non-existent 1900-02-29 (serial 60)
            baseComponents = DateComponents(year: 1899, month: 12, day: 30)
            adjustedDays = wholeDays < 60 ? wholeDays + 1 : wholeDays
        }

        guard let baseDate = calendar.date(from: baseComponents),
              let date = calendar.date(byAdding: .day, value: adjustedDays, to: baseDate),
              let finalDate = calendar.date(byAdding: .second, value: secondsInDay, to: date) else {
            return String(serial)
        }

        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: finalDate)
        let y = comps.year ?? 1900
        let m = comps.month ?? 1
        let d = comps.day ?? 1

        if kind == .dateTime && secondsInDay > 0 {
            let hh = comps.hour ?? 0
            let mm = comps.minute ?? 0
            return String(format: "%04d-%02d-%02d %02d:%02d", y, m, d, hh, mm)
        }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }
}
