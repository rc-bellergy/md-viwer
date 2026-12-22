import SwiftUI

enum DocxImportDestination {
    case replaceCurrent
    case appendToCurrent
    case saveAsNewAndOpen
}

struct DocxImportSheet: View {
    let document: DocxDocument
    let onCancel: () -> Void
    let onComplete: (DocxConversionOptions, DocxImportDestination) -> Void

    @State private var options: DocxConversionOptions

    init(
        document: DocxDocument,
        onCancel: @escaping () -> Void,
        onComplete: @escaping (DocxConversionOptions, DocxImportDestination) -> Void
    ) {
        self.document = document
        self.onCancel = onCancel
        self.onComplete = onComplete
        self._options = State(initialValue: DocxConversionOptions.defaultOptions(for: document))
    }

    private var previewMarkdown: String {
        DocxMarkdownConverter.convert(
            document: document,
            options: options,
            abbreviateBase64ForPreview: true
        )
    }

    private var headerSubtitle: String {
        var parts: [String] = [document.fileName]
        let s = document.summary
        if s.headingCount > 0 {
            parts.append("\(s.headingCount) \(s.headingCount == 1 ? "heading" : "headings")")
        }
        if s.tableCount > 0 {
            parts.append("\(s.tableCount) \(s.tableCount == 1 ? "table" : "tables")")
        }
        if s.imageCount > 0 {
            parts.append("\(s.imageCount) \(s.imageCount == 1 ? "image" : "images")")
        }
        let noteTotal = s.footnoteCount + s.endnoteCount
        if noteTotal > 0 {
            parts.append("\(noteTotal) \(noteTotal == 1 ? "note" : "notes")")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let rendered = previewMarkdown
        let stats = DocumentStats.compute(from: rendered)
        let isEmptyOutput = rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        VStack(spacing: 0) {
            // Top Header
            HStack(spacing: 10) {
                Image(systemName: "doc.richtext")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Word as Markdown")
                        .font(.headline)
                    Text(headerSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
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
                        summarySection
                        Divider()
                        imagesSection
                        Divider()
                        contentOptionsSection
                    }
                    .padding(16)
                }
                .frame(width: 280)
                .background(Color(nsColor: .controlBackgroundColor))

                Divider()

                // Right Live Markdown Preview
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text("Markdown Preview")
                            .font(.subheadline.weight(.semibold))
                        if options.imageMode == .embedBase64 && document.summary.imageCount > 0 {
                            Text("Base64 shortened in preview")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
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
                            "No Content to Import",
                            systemImage: "doc.text.magnifyingglass",
                            description: Text("This Word document produced no Markdown with the current options.")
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
                    onComplete(options, .appendToCurrent)
                }
                .disabled(isEmptyOutput)

                Button("Replace Document") {
                    onComplete(options, .replaceCurrent)
                }
                .disabled(isEmptyOutput)

                Button("Save as .md & Open…") {
                    onComplete(options, .saveAsNewAndOpen)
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

    private var summarySection: some View {
        let s = document.summary
        return VStack(alignment: .leading, spacing: 6) {
            Text("Detected Structure")
                .font(.subheadline.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                summaryRow("Headings", count: s.headingCount)
                summaryRow("Paragraphs", count: s.paragraphCount)
                summaryRow("List items", count: s.listItemCount)
                summaryRow("Tables", count: s.tableCount)
                summaryRow("Images", count: s.imageCount)
                if s.footnoteCount + s.endnoteCount > 0 {
                    summaryRow("Footnotes / Endnotes", count: s.footnoteCount + s.endnoteCount)
                }
                if s.mathCount > 0 {
                    summaryRow("Math equations", count: s.mathCount)
                }
            }
            .font(.caption)
        }
    }

    private func summaryRow(_ label: String, count: Int) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
            Text("\(count)")
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var imagesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Images")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(document.summary.imageCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if document.summary.imageCount == 0 {
                Text("No embedded images were found in this document.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Image Handling", selection: $options.imageMode) {
                    ForEach(DocxImageHandlingMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()

                if options.imageMode == .extractToAssetsFolder {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Assets Folder Name")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(
                            DocxParser.defaultAssetsFolderName(for: document.fileName),
                            text: $options.assetsFolderName
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        Text("You will choose a destination folder on export so images are saved alongside the Markdown file and automatically authorized.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                } else {
                    Text(options.imageMode.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var contentOptionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Conversion Options")
                .font(.subheadline.weight(.semibold))

            Toggle("Preserve inline formatting", isOn: $options.preserveInlineFormatting)
                .toggleStyle(.checkbox)

            Toggle("Include tables", isOn: $options.includeTables)
                .toggleStyle(.checkbox)
                .disabled(document.summary.tableCount == 0)

            if document.summary.footnoteCount + document.summary.endnoteCount > 0 {
                Toggle("Include footnotes & endnotes", isOn: $options.includeFootnotes)
                    .toggleStyle(.checkbox)
            }

            if document.summary.hasHeadersOrFooters {
                Toggle("Include headers & footers", isOn: $options.includeHeadersAndFooters)
                    .toggleStyle(.checkbox)
            }

            if document.summary.mathCount > 0 {
                Toggle("Convert math to LaTeX", isOn: $options.convertMathToLaTeX)
                    .toggleStyle(.checkbox)
            }
        }
    }
}
