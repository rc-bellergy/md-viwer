import AppKit

enum KeyBindingManager {
    private static let orderedListPrefixRegex = try! NSRegularExpression(pattern: #"^(\s*)(\d+)\.\s+"#)
    private static let unorderedListPrefixRegex = try! NSRegularExpression(pattern: #"^(\s*)([-*+]\s+)"#)
    private static let anyListLineRegex = try! NSRegularExpression(pattern: #"^\s*(?:[-*+]|\d+\.)\s+"#)
    private static let headingPrefixRegex = try! NSRegularExpression(pattern: #"^(#{1,6})\s+"#)
    private static let indentUnit = "    "

    static func handleKeyEvent(_ event: NSEvent, preset: KeyBindingPreset, in textView: NSTextView) -> Bool {
        guard preset == .mweb, event.type == .keyDown else {
            return false
        }

        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = (event.charactersIgnoringModifiers ?? event.characters ?? "").lowercased()

        let isTab = event.keyCode == 48
            || event.charactersIgnoringModifiers == "\t"
            || event.characters == "\t"
            || event.characters == "\u{19}"

        if isTab && (flags == [] || flags == .shift) {
            return handleListIndentation(outdent: flags == .shift, in: textView)
        }

        if flags == .command {
            switch key {
            case "b":
                return toggleWrap(prefix: "**", suffix: "**", in: textView)
            case "i":
                return toggleWrap(prefix: "*", suffix: "*", in: textView)
            case "k":
                return insertLink(in: textView)
            case "1", "2", "3", "4", "5", "6":
                if let level = Int(key) {
                    return toggleHeading(level: level, in: textView)
                }
                return false
            default:
                return false
            }
        }

        if flags == [.command, .shift] {
            switch key {
            case "k":
                return toggleWrap(prefix: "`", suffix: "`", in: textView)
            case "l":
                return toggleList(ordered: false, in: textView)
            case "o":
                return toggleList(ordered: true, in: textView)
            default:
                return false
            }
        }

        return false
    }

    static func handleOrderedListReturn(in textView: NSTextView) -> Bool {
        let selectedRange = textView.selectedRange()
        guard selectedRange.length == 0 else { return false }

        let nsString = textView.string as NSString
        let lineContentRange = lineRangeWithoutTrailingNewline(for: selectedRange, in: nsString)
        guard lineContentRange.length > 0 else { return false }

        let lineText = nsString.substring(with: lineContentRange)
        let lineNSString = lineText as NSString
        guard let match = orderedListPrefixRegex.firstMatch(
            in: lineText,
            options: [],
            range: NSRange(location: 0, length: lineNSString.length)
        ) else {
            return false
        }

        let prefixEndLocation = lineContentRange.location + match.range.length
        guard selectedRange.location >= prefixEndLocation else {
            return false
        }

        let remainder = lineNSString.substring(from: match.range.length)
        if remainder.trimmingCharacters(in: .whitespaces).isEmpty {
            return replaceText(
                in: lineContentRange,
                with: "",
                newSelection: NSRange(location: lineContentRange.location, length: 0),
                in: textView
            )
        }

        let indent = lineNSString.substring(with: match.range(at: 1))
        let numberString = lineNSString.substring(with: match.range(at: 2))
        let nextNumber = (Int(numberString) ?? 1) + 1
        let insertion = "\n\(indent)\(nextNumber). "

        return replaceText(
            in: selectedRange,
            with: insertion,
            newSelection: NSRange(location: selectedRange.location + (insertion as NSString).length, length: 0),
            in: textView
        )
    }

    // MARK: - Inline Formatting

    private static func toggleWrap(prefix: String, suffix: String, in textView: NSTextView) -> Bool {
        let selectedRange = textView.selectedRange()
        let nsString = textView.string as NSString
        let prefixLen = (prefix as NSString).length
        let suffixLen = (suffix as NSString).length

        if selectedRange.length > 0 {
            let selectedText = nsString.substring(with: selectedRange)
            if selectedText.hasPrefix(prefix),
               selectedText.hasSuffix(suffix),
               (selectedText as NSString).length >= prefixLen + suffixLen {
                let unwrapped = (selectedText as NSString).substring(
                    with: NSRange(location: prefixLen, length: (selectedText as NSString).length - prefixLen - suffixLen)
                )
                return replaceText(
                    in: selectedRange,
                    with: unwrapped,
                    newSelection: NSRange(location: selectedRange.location, length: (unwrapped as NSString).length),
                    in: textView
                )
            }

            if selectedRange.location >= prefixLen,
               NSMaxRange(selectedRange) + suffixLen <= nsString.length {
                let outerRange = NSRange(
                    location: selectedRange.location - prefixLen,
                    length: selectedRange.length + prefixLen + suffixLen
                )
                let before = nsString.substring(with: NSRange(location: outerRange.location, length: prefixLen))
                let after = nsString.substring(with: NSRange(location: NSMaxRange(selectedRange), length: suffixLen))
                if before == prefix && after == suffix {
                    return replaceText(
                        in: outerRange,
                        with: selectedText,
                        newSelection: NSRange(location: outerRange.location, length: selectedRange.length),
                        in: textView
                    )
                }
            }

            let wrapped = prefix + selectedText + suffix
            return replaceText(
                in: selectedRange,
                with: wrapped,
                newSelection: NSRange(location: selectedRange.location + prefixLen, length: selectedRange.length),
                in: textView
            )
        }

        if selectedRange.location >= prefixLen,
           selectedRange.location + suffixLen <= nsString.length {
            let before = nsString.substring(with: NSRange(location: selectedRange.location - prefixLen, length: prefixLen))
            let after = nsString.substring(with: NSRange(location: selectedRange.location, length: suffixLen))
            if before == prefix && after == suffix {
                let emptyWrapperRange = NSRange(location: selectedRange.location - prefixLen, length: prefixLen + suffixLen)
                return replaceText(
                    in: emptyWrapperRange,
                    with: "",
                    newSelection: NSRange(location: emptyWrapperRange.location, length: 0),
                    in: textView
                )
            }
        }

        return replaceText(
            in: selectedRange,
            with: prefix + suffix,
            newSelection: NSRange(location: selectedRange.location + prefixLen, length: 0),
            in: textView
        )
    }

    private static func insertLink(in textView: NSTextView) -> Bool {
        let selectedRange = textView.selectedRange()
        let nsString = textView.string as NSString

        if selectedRange.length > 0 {
            let selectedText = nsString.substring(with: selectedRange)
            let replacement = "[\(selectedText)](url)"
            let urlLocation = selectedRange.location + 1 + (selectedText as NSString).length + 2
            return replaceText(
                in: selectedRange,
                with: replacement,
                newSelection: NSRange(location: urlLocation, length: 3),
                in: textView
            )
        } else {
            let replacement = "[](url)"
            return replaceText(
                in: selectedRange,
                with: replacement,
                newSelection: NSRange(location: selectedRange.location + 1, length: 0),
                in: textView
            )
        }
    }

    // MARK: - Block & List Formatting

    private static func toggleHeading(level: Int, in textView: NSTextView) -> Bool {
        let selectedRange = textView.selectedRange()
        let nsString = textView.string as NSString
        let lineRange = lineRangeWithoutTrailingNewline(for: selectedRange, in: nsString)
        let lineText = nsString.substring(with: lineRange)
        let lineNSString = lineText as NSString
        let targetPrefix = String(repeating: "#", count: level) + " "

        let updatedLine: String
        let delta: Int

        if let match = headingPrefixRegex.firstMatch(
            in: lineText,
            options: [],
            range: NSRange(location: 0, length: lineNSString.length)
        ) {
            let existingHashes = lineNSString.substring(with: match.range(at: 1))
            let remainder = lineNSString.substring(from: match.range.length)
            if existingHashes.count == level {
                updatedLine = remainder
                delta = -match.range.length
            } else {
                updatedLine = targetPrefix + remainder
                delta = (targetPrefix as NSString).length - match.range.length
            }
        } else {
            updatedLine = targetPrefix + lineText
            delta = (targetPrefix as NSString).length
        }

        let newCursorLocation = max(lineRange.location, selectedRange.location + delta)
        let newLength = selectedRange.length
        let clampedLocation = min(newCursorLocation, lineRange.location + (updatedLine as NSString).length)
        let maxLength = max(0, lineRange.location + (updatedLine as NSString).length - clampedLocation)
        return replaceText(
            in: lineRange,
            with: updatedLine,
            newSelection: NSRange(location: clampedLocation, length: min(newLength, maxLength)),
            in: textView
        )
    }

    private static func toggleList(ordered: Bool, in textView: NSTextView) -> Bool {
        let selectedRange = textView.selectedRange()
        let nsString = textView.string as NSString
        let blockRange = lineBlockRangeWithoutTrailingNewline(for: selectedRange, in: nsString)
        let blockText = nsString.substring(with: blockRange)
        let lines = blockText.components(separatedBy: "\n")

        let regex = ordered ? orderedListPrefixRegex : unorderedListPrefixRegex
        let targetLines = lines.enumerated().filter { index, line in
            lines.count == 1 || !line.trimmingCharacters(in: .whitespaces).isEmpty || index == 0
        }
        let allHavePrefix = !targetLines.isEmpty && targetLines.allSatisfy { _, line in
            let lineNS = line as NSString
            return regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: lineNS.length)) != nil
        }

        var itemNumber = 1
        let updatedLines = lines.map { line -> String in
            let lineNS = line as NSString
            if allHavePrefix {
                if let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: lineNS.length)) {
                    let indent = lineNS.substring(with: match.range(at: 1))
                    let rest = lineNS.substring(from: match.range.length)
                    return indent + rest
                }
                return line
            } else {
                if lines.count > 1 && line.trimmingCharacters(in: .whitespaces).isEmpty {
                    return line
                }
                let leadingSpacesCount = line.prefix(while: { $0 == " " || $0 == "\t" }).count
                let indent = String(line.prefix(leadingSpacesCount))
                let rest = String(line.dropFirst(leadingSpacesCount))
                let marker: String
                if ordered {
                    marker = "\(itemNumber). "
                    itemNumber += 1
                } else {
                    marker = "- "
                }
                return indent + marker + rest
            }
        }

        let replacement = updatedLines.joined(separator: "\n")
        let replacementLength = (replacement as NSString).length
        let newSelection: NSRange
        if selectedRange.length == 0 {
            let delta = replacementLength - blockRange.length
            let loc = max(blockRange.location, min(blockRange.location + replacementLength, selectedRange.location + delta))
            newSelection = NSRange(location: loc, length: 0)
        } else {
            newSelection = NSRange(location: blockRange.location, length: replacementLength)
        }
        return replaceText(in: blockRange, with: replacement, newSelection: newSelection, in: textView)
    }

    private static func handleListIndentation(outdent: Bool, in textView: NSTextView) -> Bool {
        let selectedRange = textView.selectedRange()
        let nsString = textView.string as NSString
        let blockRange = lineBlockRangeWithoutTrailingNewline(for: selectedRange, in: nsString)
        let blockText = nsString.substring(with: blockRange)
        let lines = blockText.components(separatedBy: "\n")

        let hasListLine = lines.contains { line in
            let lineNS = line as NSString
            return anyListLineRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: lineNS.length)) != nil
        }
        guard hasListLine else { return false }

        let updatedLines = lines.map { line -> String in
            let lineNS = line as NSString
            let isList = anyListLineRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: lineNS.length)) != nil
            guard isList || !line.trimmingCharacters(in: .whitespaces).isEmpty else {
                return line
            }
            if outdent {
                if line.hasPrefix(indentUnit) {
                    return String(line.dropFirst(indentUnit.count))
                } else if line.hasPrefix("\t") {
                    return String(line.dropFirst())
                } else {
                    let spacesToDrop = min(indentUnit.count, line.prefix(while: { $0 == " " }).count)
                    return String(line.dropFirst(spacesToDrop))
                }
            } else {
                return indentUnit + line
            }
        }

        let replacement = updatedLines.joined(separator: "\n")
        if replacement == blockText {
            return true
        }

        let replacementLength = (replacement as NSString).length
        let newSelection: NSRange
        if selectedRange.length == 0 {
            let delta = replacementLength - blockRange.length
            let loc = max(blockRange.location, min(blockRange.location + replacementLength, selectedRange.location + delta))
            newSelection = NSRange(location: loc, length: 0)
        } else {
            newSelection = NSRange(location: blockRange.location, length: replacementLength)
        }
        return replaceText(in: blockRange, with: replacement, newSelection: newSelection, in: textView)
    }

    // MARK: - Helpers

    private static func lineRangeWithoutTrailingNewline(for range: NSRange, in nsString: NSString) -> NSRange {
        let safeLocation = min(range.location, nsString.length)
        var lineRange = nsString.lineRange(for: NSRange(location: safeLocation, length: 0))
        while lineRange.length > 0 {
            let lastChar = nsString.character(at: NSMaxRange(lineRange) - 1)
            if lastChar == 0x0A || lastChar == 0x0D {
                lineRange.length -= 1
            } else {
                break
            }
        }
        return lineRange
    }

    private static func lineBlockRangeWithoutTrailingNewline(for range: NSRange, in nsString: NSString) -> NSRange {
        let safeLocation = min(range.location, nsString.length)
        let safeLength = min(range.length, max(0, nsString.length - safeLocation))
        var blockRange = nsString.lineRange(for: NSRange(location: safeLocation, length: safeLength))
        while blockRange.length > 0 {
            let lastChar = nsString.character(at: NSMaxRange(blockRange) - 1)
            if lastChar == 0x0A || lastChar == 0x0D {
                blockRange.length -= 1
            } else {
                break
            }
        }
        return blockRange
    }

    @discardableResult
    private static func replaceText(
        in range: NSRange,
        with replacement: String,
        newSelection: NSRange?,
        in textView: NSTextView
    ) -> Bool {
        guard textView.shouldChangeText(in: range, replacementString: replacement) else {
            return false
        }
        textView.textStorage?.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        if let newSelection {
            let maxLoc = (textView.string as NSString).length
            let safeLoc = min(max(0, newSelection.location), maxLoc)
            let safeLen = min(max(0, newSelection.length), maxLoc - safeLoc)
            textView.setSelectedRange(NSRange(location: safeLoc, length: safeLen))
        }
        return true
    }
}
