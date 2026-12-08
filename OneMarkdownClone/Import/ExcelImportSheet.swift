import SwiftUI

enum ExcelImportDestination {
    case replaceCurrent
    case appendToCurrent
    case saveAsNewAndOpen
}

struct ExcelImportSheet: View {
    let workbook: XlsxWorkbook
    let onCancel: () -> Void
    let onComplete: (String, ExcelImportDestination) -> Void

    @State private var options: ExcelConversionOptions

    init(
        workbook: XlsxWorkbook,
        onCancel: @escaping () -> Void,
        onComplete: @escaping (String, ExcelImportDestination) -> Void
    ) {
        self.workbook = workbook
        self.onCancel = onCancel
        self.onComplete = onComplete
        self._options = State(initialValue: ExcelConversionOptions.defaultOptions(for: workbook))
    }

    private var previewMarkdown: String {
        ExcelMarkdownConverter.convert(workbook: workbook, options: options)
    }

    private var primarySelectedSheet: XlsxSheet? {
        workbook.sheets.first { options.selectedSheetIndices.contains($0.id) }
            ?? workbook.sheets.first
    }

    private var detectedHeadersForPrimarySheet: [String] {
        guard let sheet = primarySelectedSheet else { return [] }
        return ExcelMarkdownConverter.analyzeSheet(sheet, headerRowMode: options.headerRowMode).headers
    }

    private var maxSelectableHeaderRow: Int {
        let maxRows = primarySelectedSheet?.rowCount ?? 1
        return max(1, min(maxRows, 15))
    }

    var body: some View {
        let rendered = previewMarkdown
        let stats = DocumentStats.compute(from: rendered)
        let isEmptyOutput = rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        VStack(spacing: 0) {
            // Top Header
            HStack(spacing: 10) {
                Image(systemName: "tablecells")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Excel as Markdown")
                        .font(.headline)
                    Text("\(workbook.fileName) · \(workbook.sheets.count) \(workbook.sheets.count == 1 ? "worksheet" : "worksheets")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.bar)

            Divider()

            // Main Split Area
            HStack(spacing: 0) {
                // Left Options Sidebar
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        worksheetsSection
                        Divider()
                        formatSection
                        Divider()
                        structureSection
                    }
                    .padding(16)
                }
                .frame(width: 280)
                .background(Color(nsColor: .controlBackgroundColor))

                Divider()

                // Right Live Markdown Preview
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Markdown Preview")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if !isEmptyOutput {
                            Text("\(stats.words) words · \(stats.lines) lines")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.bar)

                    Divider()

                    if isEmptyOutput {
                        ContentUnavailableView(
                            "No Content Selected",
                            systemImage: "doc.text.magnifyingglass",
                            description: Text("Select at least one non-empty worksheet on the left to preview the Markdown output.")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView([.vertical, .horizontal]) {
                            Text(rendered)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                        }
                        .background(Color(nsColor: .textBackgroundColor))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            // Bottom Action Bar
            HStack(spacing: 10) {
                Button("Cancel") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Append to Document") {
                    onComplete(rendered, .appendToCurrent)
                }
                .disabled(isEmptyOutput)

                Button("Replace Document") {
                    onComplete(rendered, .replaceCurrent)
                }
                .disabled(isEmptyOutput)

                Button("Save as .md & Open…") {
                    onComplete(rendered, .saveAsNewAndOpen)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isEmptyOutput)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .frame(minWidth: 780, idealWidth: 920, minHeight: 540, idealHeight: 620)
    }

    // MARK: - Sidebar Sections

    private var worksheetsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Worksheets")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if workbook.sheets.count > 1 {
                    Button("All") {
                        options.selectedSheetIndices = Set(workbook.sheets.map(\.id))
                    }
                    .buttonStyle(.link)
                    .font(.caption)

                    Button("None") {
                        options.selectedSheetIndices.removeAll()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(workbook.sheets) { sheet in
                    Toggle(isOn: sheetBinding(for: sheet.id)) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(sheet.name)
                                .lineLimit(1)
                            Text("\(sheet.nonEmptyRowCount) rows · \(sheet.columnCount) cols")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
        }
    }

    private var formatSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Output Style")
                .font(.subheadline.weight(.semibold))

            Picker("Output Style", selection: $options.style) {
                ForEach(ExcelOutputStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
        }
    }

    private var structureSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Structure Options")
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 4) {
                Text("Header Row")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Header Row", selection: $options.headerRowMode) {
                    Text("Auto-detect").tag(ExcelHeaderRowMode.auto)
                    Divider()
                    ForEach(1...maxSelectableHeaderRow, id: \.self) { rowNum in
                        Text("Row \(rowNum)").tag(ExcelHeaderRowMode.custom(rowNum))
                    }
                }
                .labelsHidden()
            }

            if options.style == .pointForm {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Item Heading Column")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Picker("Item Heading Column", selection: $options.titleColumnMode) {
                        Text("Auto (Smart)").tag(ExcelTitleColumnMode.auto)
                        Text("Row Number (Item 1, 2…)").tag(ExcelTitleColumnMode.rowNumber)
                        if !detectedHeadersForPrimarySheet.isEmpty {
                            Divider()
                            ForEach(Array(detectedHeadersForPrimarySheet.enumerated()), id: \.offset) { idx, header in
                                Text(header).tag(ExcelTitleColumnMode.column(idx))
                            }
                        }
                    }
                    .labelsHidden()
                }

                Toggle("Skip empty fields", isOn: $options.skipEmptyFields)
                    .toggleStyle(.checkbox)
            }

            Toggle("Include top banner rows", isOn: $options.includeBannerRows)
                .toggleStyle(.checkbox)
        }
    }

    private func sheetBinding(for id: Int) -> Binding<Bool> {
        Binding(
            get: { options.selectedSheetIndices.contains(id) },
            set: { isSelected in
                if isSelected {
                    options.selectedSheetIndices.insert(id)
                } else {
                    options.selectedSheetIndices.remove(id)
                }
            }
        )
    }
}
