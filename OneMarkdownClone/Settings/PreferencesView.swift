import AppKit
import SwiftUI

struct PreferencesView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var themeManager: ThemeManager

    init(settings: AppSettings = .shared, themeManager: ThemeManager = .shared) {
        self.settings = settings
        self.themeManager = themeManager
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
                            Toggle("Autocorrect Ordered List", isOn: $settings.autocorrectOrderedList)
                            Toggle("Undo and Redo records every typing character", isOn: $settings.perCharacterUndo)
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
                                        Image(systemName: "folder")
                                            .foregroundStyle(.secondary)
                                        Text(folder.path)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .tag(folder)
                                }
                            }
                            .frame(height: 84)
                            .listStyle(.bordered)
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
