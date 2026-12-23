import Foundation

enum ExcelOutputStyle: String, CaseIterable, Identifiable {
    case pointForm
    case table

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pointForm:
            return "Point-Form (List)"
        case .table:
            return "Markdown Table"
        }
    }
}

enum ExcelHeaderRowMode: Equatable, Hashable {
    case auto
    case custom(Int) // 1-based row number
}

enum ExcelTitleColumnMode: Equatable, Hashable {
    case auto
    case column(Int) // 0-based column index
    case rowNumber
}

struct ExcelConversionOptions: Equatable {
    var style: ExcelOutputStyle = .pointForm
    var selectedSheetIndices: Set<Int>
    var headerRowMode: ExcelHeaderRowMode = .auto
    var titleColumnMode: ExcelTitleColumnMode = .auto
    var includeBannerRows: Bool = true
    var skipEmptyFields: Bool = true

    init(
        style: ExcelOutputStyle = .pointForm,
        selectedSheetIndices: Set<Int> = [],
        headerRowMode: ExcelHeaderRowMode = .auto,
        titleColumnMode: ExcelTitleColumnMode = .auto,
        includeBannerRows: Bool = true,
        skipEmptyFields: Bool = true
    ) {
        self.style = style
        self.selectedSheetIndices = selectedSheetIndices
        self.headerRowMode = headerRowMode
        self.titleColumnMode = titleColumnMode
        self.includeBannerRows = includeBannerRows
        self.skipEmptyFields = skipEmptyFields
    }

    static func defaultOptions(for workbook: XlsxWorkbook) -> ExcelConversionOptions {
        ExcelConversionOptions(
            style: .pointForm,
            selectedSheetIndices: Set(workbook.sheets.map(\.id)),
            headerRowMode: .auto,
            titleColumnMode: .auto,
            includeBannerRows: true,
            skipEmptyFields: true
        )
    }
}

struct DetectedSheetStructure: Equatable {
    let bannerRows: [String]
    let headerRowIndex: Int?
    let headers: [String]
    let dataRows: [[String]]
}

enum ExcelMarkdownConverter {
    static func convert(workbook: XlsxWorkbook, options: ExcelConversionOptions) -> String {
        let selectedSheets = workbook.sheets.filter { options.selectedSheetIndices.contains($0.id) }
        guard !selectedSheets.isEmpty else { return "" }

        let multipleSheets = selectedSheets.count > 1
        var sections: [String] = []

        for sheet in selectedSheets {
            let section = convert(sheet: sheet, options: options, isMultiSheetOutput: multipleSheets)
            if !section.isEmpty {
                sections.append(section)
            }
        }

        return sections.joined(separator: "\n\n---\n\n") + (sections.isEmpty ? "" : "\n")
    }

    static func convert(
        sheet: XlsxSheet,
        options: ExcelConversionOptions,
        isMultiSheetOutput: Bool = false
    ) -> String {
        let structure = analyzeSheet(sheet, headerRowMode: options.headerRowMode)
        var blocks: [String] = []

        // Top-level heading and banner rows
        if isMultiSheetOutput {
            blocks.append("# \(sanitizeInlineHeading(sheet.name))")
            if options.includeBannerRows && !structure.bannerRows.isEmpty {
                let quoteLines = structure.bannerRows.enumerated().map { idx, text -> String in
                    let clean = escapeHTMLAngleBrackets(collapseToSingleLine(text))
                    return idx == 0 ? "> **\(clean)**" : "> \(clean)"
                }
                blocks.append(quoteLines.joined(separator: "\n"))
            }
        } else {
            if options.includeBannerRows && !structure.bannerRows.isEmpty {
                blocks.append("# \(sanitizeInlineHeading(structure.bannerRows[0]))")
                if structure.bannerRows.count > 1 {
                    let subBanners = structure.bannerRows.dropFirst().map {
                        "> \(escapeHTMLAngleBrackets(collapseToSingleLine($0)))"
                    }
                    blocks.append(subBanners.joined(separator: "\n"))
                }
            } else {
                blocks.append("# \(sanitizeInlineHeading(sheet.name))")
            }
        }

        guard !structure.headers.isEmpty else {
            return blocks.joined(separator: "\n\n")
        }

        switch options.style {
        case .pointForm:
            let recordBlocks = formatPointForm(structure: structure, options: options)
            blocks.append(contentsOf: recordBlocks)
        case .table:
            let tableBlock = formatMarkdownTable(structure: structure)
            if !tableBlock.isEmpty {
                blocks.append(tableBlock)
            }
        }

        return blocks.joined(separator: "\n\n")
    }

    // MARK: - Structure Detection

    static func analyzeSheet(
        _ sheet: XlsxSheet,
        headerRowMode: ExcelHeaderRowMode = .auto
    ) -> DetectedSheetStructure {
        guard !sheet.rows.isEmpty else {
            return DetectedSheetStructure(bannerRows: [], headerRowIndex: nil, headers: [], dataRows: [])
        }

        let headerRowIndex: Int?
        switch headerRowMode {
        case .auto:
            headerRowIndex = detectHeaderRowIndex(in: sheet)
        case .custom(let oneBasedRow):
            let clamped = max(0, min(oneBasedRow - 1, sheet.rows.count - 1))
            headerRowIndex = clamped
        }

        guard let headerIdx = headerRowIndex else {
            // Sheet only has single-column banner/note rows
            let banners = sheet.rows.compactMap { row -> String? in
                let nonEmpty = row.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                return nonEmpty.isEmpty ? nil : nonEmpty.joined(separator: " — ")
            }
            return DetectedSheetStructure(bannerRows: banners, headerRowIndex: nil, headers: [], dataRows: [])
        }

        // Collect banner rows above headerIdx
        var bannerRows: [String] = []
        if headerIdx > 0 {
            for r in 0..<headerIdx {
                let nonEmpty = sheet.rows[r]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !nonEmpty.isEmpty {
                    bannerRows.append(nonEmpty.joined(separator: "  |  "))
                }
            }
        }

        // Collect non-empty data rows below headerIdx
        var dataRows: [[String]] = []
        if headerIdx + 1 < sheet.rows.count {
            for r in (headerIdx + 1)..<sheet.rows.count {
                let row = sheet.rows[r]
                let hasContent = row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if hasContent {
                    dataRows.append(row)
                }
            }
        }

        // Determine active column count (trim completely empty trailing columns)
        let rawHeaderRow = sheet.rows[headerIdx]
        var activeColCount = rawHeaderRow.count
        for row in dataRows {
            activeColCount = max(activeColCount, row.count)
        }
        while activeColCount > 0 {
            let colIdx = activeColCount - 1
            let headerNonEmpty = colIdx < rawHeaderRow.count
                && !rawHeaderRow[colIdx].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let anyDataNonEmpty = dataRows.contains { row in
                colIdx < row.count && !row[colIdx].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if headerNonEmpty || anyDataNonEmpty {
                break
            }
            activeColCount -= 1
        }

        var headers: [String] = []
        headers.reserveCapacity(activeColCount)
        for colIdx in 0..<activeColCount {
            let raw = colIdx < rawHeaderRow.count ? rawHeaderRow[colIdx] : ""
            let cleaned = collapseToSingleLine(raw)
            headers.append(cleaned.isEmpty ? "Column \(colIdx + 1)" : cleaned)
        }

        let normalizedDataRows = dataRows.map { row -> [String] in
            (0..<activeColCount).map { colIdx in
                colIdx < row.count ? row[colIdx] : ""
            }
        }

        return DetectedSheetStructure(
            bannerRows: bannerRows,
            headerRowIndex: headerIdx,
            headers: headers,
            dataRows: normalizedDataRows
        )
    }

    private static func detectHeaderRowIndex(in sheet: XlsxSheet) -> Int? {
        // First pass: find the first row with >= 2 non-empty cells (not a full-width merged banner)
        for (rowIndex, row) in sheet.rows.enumerated() {
            let nonEmptyCount = row.reduce(0) { count, cell in
                count + (cell.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1)
            }
            if nonEmptyCount >= 2 {
                return rowIndex
            }
        }

        // Second pass: if every row only has 1 cell, treat the first non-empty row as header if there's more than 1 non-empty row
        let nonEmptyIndices = sheet.rows.enumerated().compactMap { idx, row -> Int? in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ? idx : nil
        }
        if nonEmptyIndices.count >= 2 {
            return nonEmptyIndices.first
        }

        return nil
    }

    // MARK: - Point-Form Formatting

    private static func formatPointForm(
        structure: DetectedSheetStructure,
        options: ExcelConversionOptions
    ) -> [String] {
        var recordBlocks: [String] = []
        recordBlocks.reserveCapacity(structure.dataRows.count)

        for (recordIdx, row) in structure.dataRows.enumerated() {
            let (title, consumedColumns) = resolveRecordTitle(
                row: row,
                recordIndex: recordIdx,
                mode: options.titleColumnMode
            )

            var lines: [String] = ["## \(sanitizeInlineHeading(title))", ""]
            var hasField = false

            for (colIdx, header) in structure.headers.enumerated() {
                if consumedColumns.contains(colIdx) {
                    continue
                }

                let rawValue = colIdx < row.count ? row[colIdx] : ""
                let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)

                if trimmed.isEmpty && options.skipEmptyFields {
                    continue
                }

                hasField = true
                let formattedField = formatPointFormField(header: header, value: trimmed)
                lines.append(formattedField)
            }

            if !hasField {
                // If all columns were consumed or empty, keep at least the heading
                lines.removeLast()
            }

            recordBlocks.append(lines.joined(separator: "\n"))
        }

        return recordBlocks
    }

    private static func resolveRecordTitle(
        row: [String],
        recordIndex: Int,
        mode: ExcelTitleColumnMode
    ) -> (title: String, consumedColumns: Set<Int>) {
        switch mode {
        case .rowNumber:
            return ("Item \(recordIndex + 1)", [])

        case .column(let colIdx):
            if colIdx >= 0 && colIdx < row.count {
                let value = firstMeaningfulLine(of: row[colIdx])
                if !value.isEmpty {
                    return (value, [colIdx])
                }
            }
            return ("Item \(recordIndex + 1)", [])

        case .auto:
            let col0 = row.indices.contains(0) ? row[0].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let col1 = row.indices.contains(1) ? row[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""

            let col0IsShortSingleLine = !col0.isEmpty && !col0.contains("\n") && col0.count <= 40
            let col1IsShortSingleLine = !col1.isEmpty && !col1.contains("\n") && col1.count <= 120

            if row.count >= 3 && col0IsShortSingleLine && col1IsShortSingleLine {
                return ("\(col0) — \(col1)", [0, 1])
            }
            if !col0.isEmpty && !col0.contains("\n") && col0.count <= 140 {
                return (col0, [0])
            }
            if !col0.isEmpty {
                let firstLine = firstMeaningfulLine(of: col0)
                if !firstLine.isEmpty && firstLine.count <= 120 {
                    return (firstLine, [])
                }
            }
            return ("Item \(recordIndex + 1)", [])
        }
    }

    private static func formatPointFormField(header: String, value: String) -> String {
        let label = "**\(escapeHTMLAngleBrackets(header)):**"
        guard !value.isEmpty else {
            return "- \(label) —"
        }

        if !value.contains("\n") {
            return "- \(label) \(escapeHTMLAngleBrackets(value))"
        }

        let rawLines = value.components(separatedBy: "\n")
        var bodyLines: [String] = []
        var previousWasBlank = false
        var previousWasBullet = false

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !bodyLines.isEmpty && !previousWasBlank {
                    bodyLines.append("")
                    previousWasBlank = true
                }
                previousWasBullet = false
                continue
            }

            if let bulletBody = extractBulletContent(from: trimmed) {
                if !bodyLines.isEmpty && !previousWasBlank && !previousWasBullet {
                    bodyLines.append("")
                }
                bodyLines.append("  - \(escapeHTMLAngleBrackets(bulletBody))")
                previousWasBlank = false
                previousWasBullet = true
            } else {
                if !bodyLines.isEmpty && !previousWasBlank && previousWasBullet {
                    bodyLines.append("")
                }
                bodyLines.append("  \(escapeHTMLAngleBrackets(trimmed))")
                previousWasBlank = false
                previousWasBullet = false
            }
        }

        while bodyLines.last?.isEmpty == true {
            bodyLines.removeLast()
        }

        return "- \(label)\n\n" + bodyLines.joined(separator: "\n") + "\n"
    }

    private static func extractBulletContent(from trimmedLine: String) -> String? {
        let bulletPrefixes = ["• ", "•\t", "•", "▪ ", "▪", "◦ ", "◦", "● ", "●", "‣ ", "- ", "* ", "– "]
        for prefix in bulletPrefixes {
            if trimmedLine.hasPrefix(prefix) {
                let rest = trimmedLine.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    return rest
                }
            }
        }
        return nil
    }

    // MARK: - Table Formatting

    private static func formatMarkdownTable(structure: DetectedSheetStructure) -> String {
        guard !structure.headers.isEmpty else { return "" }

        let headerLine = "| " + structure.headers.map(escapeTableCell).joined(separator: " | ") + " |"
        let separatorLine = "| " + structure.headers.map { _ in "---" }.joined(separator: " | ") + " |"
        let bodyLines = structure.dataRows.map { row in
            "| " + row.map(escapeTableCell).joined(separator: " | ") + " |"
        }

        return ([headerLine, separatorLine] + bodyLines).joined(separator: "\n")
    }

    private static func escapeTableCell(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return escapeHTMLAngleBrackets(trimmed)
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    // MARK: - String Helpers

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

    private static func collapseToSingleLine(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func sanitizeInlineHeading(_ text: String) -> String {
        escapeHTMLAngleBrackets(collapseToSingleLine(text))
    }

    private static func firstMeaningfulLine(of text: String) -> String {
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return ""
    }
}
