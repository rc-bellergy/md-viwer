import AppKit

struct EditorPalette: Equatable {
    let background: NSColor
    let text: NSColor
    let heading: NSColor
    let accent: NSColor
    let muted: NSColor
    let codeBackground: NSColor
    let activeLine: NSColor

    static let light = EditorPalette(
        background: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        text: NSColor(srgbRed: 0.141, green: 0.161, blue: 0.180, alpha: 1.0),
        heading: NSColor(srgbRed: 0.059, green: 0.463, blue: 0.431, alpha: 1.0),
        accent: NSColor(srgbRed: 0.051, green: 0.580, blue: 0.533, alpha: 1.0),
        muted: NSColor(srgbRed: 0.420, green: 0.447, blue: 0.502, alpha: 1.0),
        codeBackground: NSColor(srgbRed: 0.953, green: 0.957, blue: 0.965, alpha: 1.0),
        activeLine: NSColor(srgbRed: 0.051, green: 0.580, blue: 0.533, alpha: 0.07)
    )

    static let dark = EditorPalette(
        background: NSColor(srgbRed: 0.059, green: 0.090, blue: 0.165, alpha: 1.0),
        text: NSColor(srgbRed: 0.886, green: 0.910, blue: 0.941, alpha: 1.0),
        heading: NSColor(srgbRed: 0.369, green: 0.918, blue: 0.831, alpha: 1.0),
        accent: NSColor(srgbRed: 0.176, green: 0.831, blue: 0.749, alpha: 1.0),
        muted: NSColor(srgbRed: 0.580, green: 0.639, blue: 0.722, alpha: 1.0),
        codeBackground: NSColor(srgbRed: 0.118, green: 0.161, blue: 0.231, alpha: 1.0),
        activeLine: NSColor(srgbRed: 0.176, green: 0.831, blue: 0.749, alpha: 0.10)
    )

    static func palette(for polarity: ThemePolarity) -> EditorPalette {
        polarity == .dark ? .dark : .light
    }
}

final class MarkdownSyntaxHighlighter {
    private static let fencedCodeRegex = try! NSRegularExpression(
        pattern: #"^(```|~~~)[^\n]*\n[\s\S]*?^\1[ \t]*$"#,
        options: [.anchorsMatchLines]
    )
    private static let headingRegex = try! NSRegularExpression(
        pattern: #"^(#{1,6})(\s+.+)$"#,
        options: [.anchorsMatchLines]
    )
    private static let blockquoteRegex = try! NSRegularExpression(
        pattern: #"^(>\s?)(.*)$"#,
        options: [.anchorsMatchLines]
    )
    private static let listMarkerRegex = try! NSRegularExpression(
        pattern: #"^(\s*(?:[-*+]|\d+\.)\s+(?:\[[ xX]\]\s+)?)"#,
        options: [.anchorsMatchLines]
    )
    private static let inlineCodeRegex = try! NSRegularExpression(
        pattern: #"`[^`\n]+`"#
    )
    private static let linkRegex = try! NSRegularExpression(
        pattern: #"!?\[([^\]]+)\]\(([^)\s]+)\)"#
    )
    private static let boldAsteriskRegex = try! NSRegularExpression(
        pattern: #"\*\*([^*\n]+?)\*\*"#
    )
    private static let boldUnderscoreRegex = try! NSRegularExpression(
        pattern: #"__([^_\n]+?)__"#
    )
    private static let italicAsteriskRegex = try! NSRegularExpression(
        pattern: #"(?<!\*)\*(?!\*)([^*\n]+?)(?<!\*)\*(?!\*)"#
    )
    private static let italicUnderscoreRegex = try! NSRegularExpression(
        pattern: #"(?<![\w_])_([^_\n]+?)_(?![\w_])"#
    )

    func apply(to textStorage: NSTextStorage, font: NSFont, lineSpacing: CGFloat, palette: EditorPalette) {
        let length = textStorage.length
        guard length > 0 else { return }

        let string = textStorage.string
        let fullRange = NSRange(location: 0, length: length)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing

        let boldFont = fontWithTrait(.boldFontMask, from: font)
        let italicFont = fontWithTrait(.italicFontMask, from: font)
        let codeFont = NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: palette.text,
            .paragraphStyle: paragraphStyle
        ]

        textStorage.beginEditing()
        defer { textStorage.endEditing() }

        textStorage.setAttributes(baseAttributes, range: fullRange)

        let excludedIndices = NSMutableIndexSet()

        // 1. Fenced code blocks take precedence over all inline/line constructs inside them.
        Self.fencedCodeRegex.enumerateMatches(in: string, options: [], range: fullRange) { match, _, _ in
            guard let match else { return }
            let range = match.range
            textStorage.addAttributes([
                .font: codeFont,
                .foregroundColor: palette.text,
                .backgroundColor: palette.codeBackground
            ], range: range)
            excludedIndices.add(in: range)
        }

        // 2. Headings
        Self.headingRegex.enumerateMatches(in: string, options: [], range: fullRange) { match, _, _ in
            guard let match, !intersects(match.range, excludedIndices) else { return }
            let markerRange = match.range(at: 1)
            let contentRange = match.range(at: 2)
            textStorage.addAttributes([
                .font: boldFont,
                .foregroundColor: palette.muted
            ], range: markerRange)
            textStorage.addAttributes([
                .font: boldFont,
                .foregroundColor: palette.heading
            ], range: contentRange)
        }

        // 3. Blockquotes
        Self.blockquoteRegex.enumerateMatches(in: string, options: [], range: fullRange) { match, _, _ in
            guard let match, !intersects(match.range, excludedIndices) else { return }
            textStorage.addAttribute(.foregroundColor, value: palette.accent, range: match.range(at: 1))
            if match.range(at: 2).length > 0 {
                textStorage.addAttribute(.foregroundColor, value: palette.muted, range: match.range(at: 2))
            }
        }

        // 4. List markers (-, *, +, 1.)
        Self.listMarkerRegex.enumerateMatches(in: string, options: [], range: fullRange) { match, _, _ in
            guard let match, !intersects(match.range, excludedIndices) else { return }
            textStorage.addAttributes([
                .font: boldFont,
                .foregroundColor: palette.accent
            ], range: match.range(at: 1))
        }

        // 5. Inline code (also excluded from bold/italic/links inside it)
        Self.inlineCodeRegex.enumerateMatches(in: string, options: [], range: fullRange) { match, _, _ in
            guard let match, !intersects(match.range, excludedIndices) else { return }
            textStorage.addAttributes([
                .font: codeFont,
                .foregroundColor: palette.accent,
                .backgroundColor: palette.codeBackground
            ], range: match.range)
            excludedIndices.add(in: match.range)
        }

        // 6. Links & images
        Self.linkRegex.enumerateMatches(in: string, options: [], range: fullRange) { match, _, _ in
            guard let match, !intersects(match.range, excludedIndices) else { return }
            textStorage.addAttribute(.foregroundColor, value: palette.muted, range: match.range)
            textStorage.addAttributes([
                .foregroundColor: palette.accent,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: match.range(at: 1))
        }

        // 7. Bold (**...** and __...__)
        for regex in [Self.boldAsteriskRegex, Self.boldUnderscoreRegex] {
            regex.enumerateMatches(in: string, options: [], range: fullRange) { match, _, _ in
                guard let match, !intersects(match.range, excludedIndices) else { return }
                let range = match.range
                let innerRange = match.range(at: 1)
                let prefixRange = NSRange(location: range.location, length: innerRange.location - range.location)
                let suffixStart = NSMaxRange(innerRange)
                let suffixRange = NSRange(location: suffixStart, length: NSMaxRange(range) - suffixStart)

                textStorage.addAttribute(.foregroundColor, value: palette.muted, range: prefixRange)
                textStorage.addAttribute(.foregroundColor, value: palette.muted, range: suffixRange)
                applyFontTrait(.boldFontMask, to: textStorage, range: innerRange, fallbackFont: boldFont)
            }
        }

        // 8. Italic (*...* and _..._)
        for regex in [Self.italicAsteriskRegex, Self.italicUnderscoreRegex] {
            regex.enumerateMatches(in: string, options: [], range: fullRange) { match, _, _ in
                guard let match, !intersects(match.range, excludedIndices) else { return }
                let range = match.range
                let innerRange = match.range(at: 1)
                let prefixRange = NSRange(location: range.location, length: innerRange.location - range.location)
                let suffixStart = NSMaxRange(innerRange)
                let suffixRange = NSRange(location: suffixStart, length: NSMaxRange(range) - suffixStart)

                textStorage.addAttribute(.foregroundColor, value: palette.muted, range: prefixRange)
                textStorage.addAttribute(.foregroundColor, value: palette.muted, range: suffixRange)
                applyFontTrait(.italicFontMask, to: textStorage, range: innerRange, fallbackFont: italicFont)
            }
        }
    }

    private func intersects(_ range: NSRange, _ indexSet: NSIndexSet) -> Bool {
        range.length > 0 && indexSet.intersects(in: range)
    }

    private func fontWithTrait(_ trait: NSFontTraitMask, from baseFont: NSFont) -> NSFont {
        let converted = NSFontManager.shared.convert(baseFont, toHaveTrait: trait)
        if NSFontManager.shared.traits(of: converted).contains(trait) {
            return converted
        }
        let symbolicTrait: NSFontDescriptor.SymbolicTraits = trait == .boldFontMask ? .bold : .italic
        let descriptor = baseFont.fontDescriptor.withSymbolicTraits(
            baseFont.fontDescriptor.symbolicTraits.union(symbolicTrait)
        )
        return NSFont(descriptor: descriptor, size: baseFont.pointSize) ?? converted
    }

    private func applyFontTrait(
        _ trait: NSFontTraitMask,
        to textStorage: NSTextStorage,
        range: NSRange,
        fallbackFont: NSFont
    ) {
        textStorage.enumerateAttribute(.font, in: range, options: []) { value, subrange, _ in
            let current = (value as? NSFont) ?? fallbackFont
            let updated = fontWithTrait(trait, from: current)
            textStorage.addAttribute(.font, value: updated, range: subrange)
        }
    }
}
