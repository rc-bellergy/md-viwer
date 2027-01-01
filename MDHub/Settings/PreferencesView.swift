import AppKit
import SwiftUI

struct PreferencesView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var themeManager: ThemeManager
    @ObservedObject var docxTemplateManager: DocxTemplateManager

    init(
        settings: AppSettings = .shared,
        themeManager: ThemeManager = .shared,
        docxTemplateManager: DocxTemplateManager = .shared
    ) {
        self.settings = settings
        self.themeManager = themeManager
        self.docxTemplateManager = docxTemplateManager
    }

    var body: some View {
        TabView {
            GeneralPreferencesTab(settings: settings)
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            ThemesPreferencesTab(settings: settings, themeManager: themeManager)
                .tabItem {
                    Label("Themes", systemImage: "paintbrush")
                }

            ExportPreferencesTab(settings: settings, templateManager: docxTemplateManager)
                .tabItem {
                    Label("Export", systemImage: "doc.richtext")
                }
        }
        .frame(width: 580, height: 730)
    }
}

private struct GeneralPreferencesTab: View {
    @ObservedObject var settings: AppSettings
    @State private var showingLaTeXSheet = false
    @State private var selectedFolderID: URL?

    private var availableFonts: [String] {
        let preferred = [
            "Menlo",
            "SF Mono",
            "Monaco",
            "Courier New",
            "JetBrains Mono",
            "Fira Code",
            "IBM Plex Mono",
            "Source Code Pro"
        ]
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        var list = preferred.filter { $0 == "Menlo" || $0 == "SF Mono" || installed.contains($0) }
        if !list.contains(settings.fontName) {
            list.insert(settings.fontName, at: 0)
        }
        return list
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Editor & Preview Layout") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Font Name")
                                .frame(width: 150, alignment: .trailing)
                            Picker("", selection: $settings.fontName) {
                                ForEach(availableFonts, id: \.self) { font in
                                    Text(font).tag(font)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 240)
                        }

                        sliderRow(
                            title: "Editor Font Size",
                            value: $settings.fontSize,
                            range: 11...28,
                            step: 1,
                            formatted: "\(Int(settings.fontSize)) pt"
                        )

                        sliderRow(
                            title: "Preview Font Size",
                            value: $settings.previewFontSize,
                            range: 11...28,
                            step: 1,
                            formatted: "\(Int(settings.previewFontSize)) pt"
                        )

                        sliderRow(
                            title: "Line Spacing",
                            value: $settings.lineSpacing,
                            range: 0...16,
                            step: 1,
                            formatted: "\(Int(settings.lineSpacing)) pt"
                        )

                        sliderRow(
                            title: "Text Insets",
                            value: $settings.textInsets,
                            range: 8...64,
                            step: 2,
                            formatted: "\(Int(settings.textInsets)) px"
                        )

                        sliderRow(
                            title: "Line Width",
                            value: $settings.lineWidth,
                            range: 520...1200,
                            step: 20,
                            formatted: "\(Int(settings.lineWidth)) px"
                        )
                    }
                    .padding(8)
                }

                GroupBox("Behavior") {
                    VStack(alignment: .leading, spacing: 10) {
                        pickerRow(title: "Key Bindings", selection: $settings.keyBindingPreset)
                        pickerRow(title: "Editor Images", selection: $settings.editorImageMode)
                        pickerRow(title: "Prefer Tabs or Windows", selection: $settings.windowTabbingPreference)

                        Divider()
                            .padding(.vertical, 2)

                        VStack(alignment: .leading, spacing: 7) {
                            Toggle("Highlight Current Line", isOn: $settings.highlightCurrentLine)

                            HStack(spacing: 12) {
                                Toggle("Enable LaTeX", isOn: $settings.enableLaTeX)
                                Button("LaTeX more setting...") {
                                    showingLaTeXSheet = true
                                }
                                .controlSize(.small)
                            }

                            Toggle("Single Newline Breaks", isOn: $settings.singleNewlineBreaks)
                            Toggle("Table of Contents (TOC)", isOn: $settings.enableTOC)
                            Toggle("Allow Remote Images (HTTPS)", isOn: $settings.allowRemoteImages)
                            Toggle("Autocorrect Ordered List", isOn: $settings.autocorrectOrderedList)
                            Toggle("Undo and Redo records every typing character", isOn: $settings.perCharacterUndo)
                        }
                        .padding(.leading, 158)
                    }
                    .padding(8)
                }

                GroupBox("Security") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Auto-Lock Encrypted Notes")
                                .frame(width: 150, alignment: .trailing)
                            Picker("", selection: $settings.autoLockInterval) {
                                ForEach(AutoLockInterval.allCases) { option in
                                    Text(option.title).tag(option)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 260)
                        }

                        VStack(alignment: .leading, spacing: 7) {
                            Toggle("Lock immediately when switching to another file", isOn: $settings.lockOnFileSwitch)
                        }
                        .padding(.leading, 158)
                    }
                    .padding(8)
                }

                GroupBox("Authorized Image Folders") {
                    VStack(alignment: .leading, spacing: 8) {
                        if settings.authorizedFolders.isEmpty {
                            Text("No folders authorized yet. Add a folder to allow loading local images referenced outside the document sandbox.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                        } else {
                            List(selection: $selectedFolderID) {
                                ForEach(settings.authorizedFolders, id: \.self) { folder in
                                    HStack(spacing: 6) {
                                        Image(systemName: AppSettings.isBroadScopeFolder(folder) ? "exclamationmark.triangle.fill" : "folder")
                                            .foregroundStyle(AppSettings.isBroadScopeFolder(folder) ? .orange : .secondary)
                                        Text(folder.path)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .help(
                                        AppSettings.isBroadScopeFolder(folder)
                                            ? "Broad folder scope: consider replacing with a specific project or assets subfolder."
                                            : folder.path
                                    )
                                    .tag(folder)
                                }
                            }
                            .frame(height: 84)
                            .listStyle(.bordered)

                            if settings.authorizedFolders.contains(where: { AppSettings.isBroadScopeFolder($0) }) {
                                Text("Warning: One or more authorized folders grant broad access (such as Home or root). Consider replacing them with specific image subfolders.")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }

                        HStack {
                            Button("Add Folder…") {
                                settings.addFolder()
                            }
                            Button("Remove") {
                                removeSelectedFolder()
                            }
                            .disabled(selectedFolderID == nil)
                            Spacer()
                        }
                    }
                    .padding(8)
                }
            }
            .padding(18)
        }
        .sheet(isPresented: $showingLaTeXSheet) {
            LaTeXSettingsSheet(settings: settings)
        }
    }

    private func sliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        formatted: String
    ) -> some View {
        HStack {
            Text(title)
                .frame(width: 150, alignment: .trailing)
            Slider(value: value, in: range, step: step)
                .frame(maxWidth: 240)
            Text(formatted)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
        }
    }

    private func pickerRow<T: Hashable & CaseIterable & Identifiable & RawRepresentable>(
        title: String,
        selection: Binding<T>
    ) -> some View where T.RawValue == String, T.AllCases: RandomAccessCollection {
        HStack {
            Text(title)
                .frame(width: 150, alignment: .trailing)
            Picker("", selection: selection) {
                ForEach(T.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 260)
        }
    }

    private func removeSelectedFolder() {
        guard let selected = selectedFolderID,
              let index = settings.authorizedFolders.firstIndex(of: selected) else {
            return
        }
        settings.removeFolder(at: IndexSet(integer: index))
        selectedFolderID = nil
    }
}

private struct ThemesPreferencesTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var themeManager: ThemeManager

    private var selectedTheme: PreviewThemeDescriptor {
        themeManager.theme(withID: settings.selectedThemeID)
    }

    private var effectiveAppearance: ThemePolarity {
        themeManager.effectiveEditorAppearance(
            choice: settings.editorAppearance,
            themeID: settings.selectedThemeID
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox("Preview Theme") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Preview Theme")
                            .frame(width: 140, alignment: .trailing)
                        Picker("", selection: $settings.selectedThemeID) {
                            ForEach(themeManager.availableThemes) { theme in
                                Text(theme.displayName).tag(theme.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                    }

                    HStack(spacing: 10) {
                        Spacer()
                            .frame(width: 140)
                        Button("Open Themes Folder") {
                            themeManager.ensureCustomThemesDirectoryExists()
                            NSWorkspace.shared.open(themeManager.customThemesDirectory)
                        }
                        Button("Refresh Themes") {
                            themeManager.refreshThemes()
                        }
                    }

                    Text("Place custom .css files in the Themes folder. Add /* @appearance: dark */ on the first line for dark themes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 148)
                }
                .padding(10)
            }

            GroupBox("Editor Appearance") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Editor Appearance")
                            .frame(width: 140, alignment: .trailing)
                        Picker("", selection: $settings.editorAppearance) {
                            ForEach(EditorAppearanceChoice.allCases) { choice in
                                Text(choice.rawValue).tag(choice)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                    }

                    Text("Editor appearance is controlled independently from macOS System Appearance.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 148)

                    HStack(spacing: 16) {
                        Spacer()
                            .frame(width: 140)
                        Label(
                            "Preview: \(selectedTheme.displayName) (\(selectedTheme.polarity.rawValue.capitalized))",
                            systemImage: selectedTheme.polarity == .dark ? "moon.fill" : "sun.max.fill"
                        )
                        .font(.caption)
                        Label(
                            "Editor: \(effectiveAppearance.rawValue.capitalized)",
                            systemImage: effectiveAppearance == .dark ? "moon.stars" : "sun.min"
                        )
                        .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                }
                .padding(10)
            }

            Spacer()
        }
        .padding(18)
        .onAppear {
            themeManager.refreshThemes()
        }
    }
}

private struct ExportPreferencesTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var templateManager: DocxTemplateManager
    @State private var selectedTemplateID: String?
    @State private var importErrorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox("Default Word (.docx) Master Template") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Default Template")
                            .frame(width: 140, alignment: .trailing)
                        Picker("", selection: $settings.selectedDocxTemplateID) {
                            Text("Built-in Default").tag("")
                            if !templateManager.availableTemplates.isEmpty {
                                Divider()
                                ForEach(templateManager.availableTemplates) { template in
                                    Text(template.displayName).tag(template.id)
                                }
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 280)
                    }

                    Text("When exporting to Word (.docx), the selected Master Template preserves its headers, footers, styles, and table formatting.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 148)
                }
                .padding(10)
            }

            GroupBox("Uploaded Master Templates") {
                VStack(alignment: .leading, spacing: 10) {
                    if templateManager.availableTemplates.isEmpty {
                        Text("No Master Templates uploaded yet. Upload a .docx or .dotx file to use its headers, footers, styles, and table format.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 12)
                    } else {
                        List(selection: $selectedTemplateID) {
                            ForEach(templateManager.availableTemplates) { template in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Image(systemName: "doc.richtext")
                                            .foregroundStyle(.secondary)
                                        Text(template.displayName)
                                            .fontWeight(.medium)
                                        Spacer()
                                        if settings.selectedDocxTemplateID == template.id {
                                            Text("Default")
                                                .font(.caption2)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.accentColor.opacity(0.15))
                                                .clipShape(Capsule())
                                        }
                                    }
                                    HStack(spacing: 6) {
                                        ForEach(template.summary.preservedBadges, id: \.self) { badge in
                                            Text(badge)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.secondary.opacity(0.12))
                                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                        }
                                        if template.summary.preservedBadges.isEmpty {
                                            Text("Basic document template")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.leading, 22)
                                }
                                .padding(.vertical, 3)
                                .tag(template.id)
                            }
                        }
                        .frame(height: 180)
                        .listStyle(.bordered)
                    }

                    if let importErrorMessage {
                        Text(importErrorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    HStack(spacing: 10) {
                        Button("Upload Template…") {
                            uploadTemplate()
                        }
                        Button("Set as Default") {
                            if let selectedTemplateID {
                                settings.selectedDocxTemplateID = selectedTemplateID
                            }
                        }
                        .disabled(selectedTemplateID == nil)

                        Button("Remove") {
                            removeSelectedTemplate()
                        }
                        .disabled(selectedTemplateID == nil)

                        Spacer()

                        Button("Open Folder") {
                            templateManager.ensureTemplatesDirectoryExists()
                            NSWorkspace.shared.open(templateManager.templatesDirectory)
                        }
                        Button("Refresh") {
                            templateManager.refreshTemplates()
                        }
                    }

                    Text("Tip: Include a {{CONTENT}} paragraph in your Master Template to keep cover pages or preface sections before the exported Markdown; otherwise existing sample body text is replaced while keeping headers, footers, styles, and table formatting.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
            }

            Spacer()
        }
        .padding(18)
        .onAppear {
            templateManager.refreshTemplates()
        }
    }

    @MainActor
    private func uploadTemplate() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = DocxTemplateManager.supportedContentTypes
        panel.prompt = "Upload"
        panel.message = "Select a Word Master Template (.docx or .dotx)."

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let imported = try templateManager.importTemplate(from: url)
            selectedTemplateID = imported.id
            if settings.selectedDocxTemplateID.isEmpty {
                settings.selectedDocxTemplateID = imported.id
            }
            importErrorMessage = nil
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func removeSelectedTemplate() {
        guard let targetID = selectedTemplateID else { return }
        do {
            try templateManager.deleteTemplate(id: targetID)
            if settings.selectedDocxTemplateID == targetID {
                settings.selectedDocxTemplateID = ""
            }
            selectedTemplateID = nil
            importErrorMessage = nil
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }
}
