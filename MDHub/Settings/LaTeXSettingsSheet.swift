import SwiftUI

struct LaTeXSettingsSheet: View {
    @ObservedObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("LaTeX Math Settings")
                .font(.headline)

            GroupBox("Inline Delimiters") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Enable $ ... $", isOn: $settings.latexConfig.inlineDollar)
                    Toggle("Enable \\( ... \\)", isOn: $settings.latexConfig.inlineParen)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            GroupBox("Display Delimiters") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Enable $$ ... $$", isOn: $settings.latexConfig.displayDoubleDollar)
                    Toggle("Enable \\[ ... \\]", isOn: $settings.latexConfig.displayBracket)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            GroupBox("Custom MathJax Macros (JSON or key-value pairs)") {
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: $settings.latexConfig.customMacros)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 100)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                        )

                    Text("Example: {\"RR\": \"\\\\mathbb{R}\", \"vec\": [\"\\\\mathbf{#1}\", 1]}")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }

            HStack {
                Button("Reset to Defaults") {
                    settings.latexConfig = .default
                }
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 440, minHeight: 380)
    }
}
