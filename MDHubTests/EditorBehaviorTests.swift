import XCTest
import AppKit
import SwiftUI
@testable import MDHub

final class EditorBehaviorTests: XCTestCase {
    private func makeTextView(text: String) -> HighlightingTextView {
        let storage = NSTextStorage(string: text)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        let tv = HighlightingTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        return tv
    }

    func testSyntaxHighlighterAppliesHeadingAndBoldAttributesWithoutMutatingText() {
        let original = "# Heading\n\nSome **bold** and `code` text."
        let tv = makeTextView(text: original)
        let highlighter = MarkdownSyntaxHighlighter()
        let palette = EditorPalette.palette(for: .light)
        highlighter.apply(to: tv.textStorage!, font: .monospacedSystemFont(ofSize: 16, weight: .regular), lineSpacing: 2, palette: palette)

        XCTAssertEqual(tv.string, original)
        let headingColor = tv.textStorage!.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor
        XCTAssertEqual(headingColor, palette.heading)
    }

    func testOrderedListReturnIncrementsAndClearsEmptyItem() {
        let tv = makeTextView(text: "1. First item")
        tv.setSelectedRange(NSRange(location: tv.string.count, length: 0))
        XCTAssertTrue(KeyBindingManager.handleOrderedListReturn(in: tv))
        XCTAssertEqual(tv.string, "1. First item\n2. ")

        tv.setSelectedRange(NSRange(location: tv.string.count, length: 0))
        XCTAssertTrue(KeyBindingManager.handleOrderedListReturn(in: tv))
        XCTAssertEqual(tv.string, "1. First item\n")
    }

    func testMWebBoldShortcutWrapsSelectionWhileStandardPresetDoesNotIntercept() {
        let tv = makeTextView(text: "hello world")
        tv.setSelectedRange(NSRange(location: 6, length: 5))

        let boldEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "b",
            charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11
        )!

        XCTAssertFalse(KeyBindingManager.handleKeyEvent(boldEvent, preset: .standard, in: tv))
        XCTAssertEqual(tv.string, "hello world")

        XCTAssertTrue(KeyBindingManager.handleKeyEvent(boldEvent, preset: .mweb, in: tv))
        XCTAssertEqual(tv.string, "hello **world**")
    }

    func testPerCharacterUndoCreatesDistinctUndoSteps() {
        let tv = makeTextView(text: "")
        tv.allowsUndo = true
        tv.perCharacterUndo = true

        tv.insertText("a", replacementRange: NSRange(location: 0, length: 0))
        tv.didProcessTextChangeForTest()
        tv.insertText("b", replacementRange: NSRange(location: 1, length: 0))
        tv.didProcessTextChangeForTest()

        XCTAssertEqual(tv.string, "ab")
        tv.undoManager?.undo()
        XCTAssertEqual(tv.string, "a")
        tv.undoManager?.undo()
        XCTAssertEqual(tv.string, "")
    }

    func testHighlighterSkipsWhenIMEHasMarkedText() {
        let tv = makeTextView(text: "nihao")
        tv.setMarkedText("你好", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 5))
        XCTAssertTrue(tv.hasMarkedText())
        XCTAssertFalse(tv.shouldApplyLiveSyntaxHighlighting())
    }

    func testAdditionalSyntaxConstructsAndAppearance() {
        let original = "```swift\nlet x = 1\n```\n> quote\n- item with [link](https://example.com) and *em*"
        let tv = makeTextView(text: original)
        let highlighter = MarkdownSyntaxHighlighter()
        let darkPalette = EditorPalette.palette(for: .dark)

        highlighter.apply(
            to: tv.textStorage!,
            font: .monospacedSystemFont(ofSize: 15, weight: .regular),
            lineSpacing: 3,
            palette: darkPalette
        )
        XCTAssertEqual(tv.string, original)

        let codeBg = tv.textStorage!.attribute(.backgroundColor, at: 9, effectiveRange: nil) as? NSColor
        XCTAssertEqual(codeBg, darkPalette.codeBackground)

        let quoteRange = (original as NSString).range(of: "quote")
        let quoteColor = tv.textStorage!.attribute(.foregroundColor, at: quoteRange.location, effectiveRange: nil) as? NSColor
        XCTAssertEqual(quoteColor, darkPalette.muted)

        let linkRange = (original as NSString).range(of: "link")
        let linkColor = tv.textStorage!.attribute(.foregroundColor, at: linkRange.location, effectiveRange: nil) as? NSColor
        XCTAssertEqual(linkColor, darkPalette.accent)

        tv.applyEditorAppearance(.dark)
        XCTAssertEqual(tv.appearance?.name, .darkAqua)
        XCTAssertEqual(tv.backgroundColor, darkPalette.background)

        tv.applyEditorAppearance(.light)
        XCTAssertEqual(tv.appearance?.name, .aqua)
        XCTAssertEqual(tv.backgroundColor, EditorPalette.palette(for: .light).background)
    }

    func testMWebShortcutsHeadingListLinkCodeAndIndent() {
        let tv = makeTextView(text: "Title\n1. One")
        tv.allowsUndo = true

        // Cmd+2 toggles "## " on first line
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        let h2Event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "2",
            charactersIgnoringModifiers: "2", isARepeat: false, keyCode: 19
        )!
        XCTAssertTrue(KeyBindingManager.handleKeyEvent(h2Event, preset: .mweb, in: tv))
        XCTAssertTrue(tv.string.hasPrefix("## Title"))

        // Pressing Cmd+2 again toggles "## " off
        XCTAssertTrue(KeyBindingManager.handleKeyEvent(h2Event, preset: .mweb, in: tv))
        XCTAssertTrue(tv.string.hasPrefix("Title"))

        // Tab on ordered list line indents
        let listLoc = (tv.string as NSString).range(of: "1. One").location
        tv.setSelectedRange(NSRange(location: listLoc + 3, length: 0))
        let tabEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: "\t",
            charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48
        )!
        XCTAssertTrue(KeyBindingManager.handleKeyEvent(tabEvent, preset: .mweb, in: tv))
        XCTAssertTrue(tv.string.contains("\n    1. One") || tv.string.contains("\n  1. One"))

        // Shift+Tab outdents
        let shiftTabEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .shift,
            timestamp: 0, windowNumber: 0, context: nil, characters: "\u{19}",
            charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48
        )!
        XCTAssertTrue(KeyBindingManager.handleKeyEvent(shiftTabEvent, preset: .mweb, in: tv))
        XCTAssertEqual(tv.string, "Title\n1. One")

        // Cmd+K creates link around selection
        tv.setSelectedRange(NSRange(location: 0, length: 5))
        let linkEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "k",
            charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40
        )!
        XCTAssertTrue(KeyBindingManager.handleKeyEvent(linkEvent, preset: .mweb, in: tv))
        XCTAssertTrue(tv.string.hasPrefix("[Title](url)"))
    }

    func testMWebItalicCodeAndListShortcutsAndTopVisibleLine() {
        let tv = makeTextView(text: "hello")
        tv.allowsUndo = true

        // Cmd+I wraps selection with *
        tv.setSelectedRange(NSRange(location: 0, length: 5))
        let italicEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "i",
            charactersIgnoringModifiers: "i", isARepeat: false, keyCode: 34
        )!
        XCTAssertTrue(KeyBindingManager.handleKeyEvent(italicEvent, preset: .mweb, in: tv))
        XCTAssertEqual(tv.string, "*hello*")

        // Cmd+Shift+K wraps selection with `
        tv.setSelectedRange(NSRange(location: 1, length: 5))
        let codeEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: 0, context: nil, characters: "K",
            charactersIgnoringModifiers: "K", isARepeat: false, keyCode: 40
        )!
        XCTAssertTrue(KeyBindingManager.handleKeyEvent(codeEvent, preset: .mweb, in: tv))
        XCTAssertEqual(tv.string, "*`hello`*")

        // Cmd+Shift+L and Cmd+Shift+O toggle unordered/ordered list prefixes
        let listEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: 0, context: nil, characters: "L",
            charactersIgnoringModifiers: "L", isARepeat: false, keyCode: 37
        )!
        XCTAssertTrue(KeyBindingManager.handleKeyEvent(listEvent, preset: .mweb, in: tv))
        XCTAssertEqual(tv.string, "- *`hello`*")
        XCTAssertTrue(KeyBindingManager.handleKeyEvent(listEvent, preset: .mweb, in: tv))
        XCTAssertEqual(tv.string, "*`hello`*")

        let orderedListEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: 0, context: nil, characters: "O",
            charactersIgnoringModifiers: "O", isARepeat: false, keyCode: 31
        )!
        XCTAssertTrue(KeyBindingManager.handleKeyEvent(orderedListEvent, preset: .mweb, in: tv))
        XCTAssertEqual(tv.string, "1. *`hello`*")

        // Highlighter does not pollute undo stack
        XCTAssertTrue(tv.undoManager?.canUndo == true)
        tv.undoManager?.removeAllActions()
        tv.applySyntaxHighlightingIfAllowed()
        XCTAssertFalse(tv.undoManager?.canUndo ?? false)

        // topVisibleSourceLineAndProgress returns (1, 0.0) at top
        let (line, progress) = tv.topVisibleSourceLineAndProgress()
        XCTAssertEqual(line, 1)
        XCTAssertEqual(progress, 0.0, accuracy: 0.001)
    }

    @MainActor
    func testCollapsedEditorIgnoresScrollNotificationsAndPreservesUndoAndSelection() {
        let suiteName = "CollapsedEditorTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        var text = "Line 1\nLine 2\nLine 3"
        let binding = SwiftUI.Binding(get: { text }, set: { text = $0 })

        var scrollCallbacks = 0
        let expandedView = MarkdownEditorView(
            text: binding,
            documentURL: nil,
            isCollapsed: false,
            settings: settings
        ) { _, _ in
            scrollCallbacks += 1
        }
        let coordinator = expandedView.makeCoordinator()
        let scrollView = expandedView.makeConfiguredScrollView(coordinator: coordinator)
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        scrollView.layoutSubtreeIfNeeded()

        let textView = scrollView.documentView as! HighlightingTextView
        textView.insertText(" extra", replacementRange: NSRange(location: textView.string.count, length: 0))
        textView.didProcessTextChangeForTest()
        textView.setSelectedRange(NSRange(location: 4, length: 2))

        textView.notifyVisibleLineChanged()
        XCTAssertEqual(scrollCallbacks, 1)

        // Collapse editor (simulating .previewOnly)
        let collapsedView = MarkdownEditorView(
            text: binding,
            documentURL: nil,
            isCollapsed: true,
            settings: settings
        ) { _, _ in
            scrollCallbacks += 1
        }
        collapsedView.updateConfiguredScrollView(scrollView, coordinator: coordinator)
        scrollView.frame = NSRect(x: 0, y: 0, width: 0, height: 400)
        scrollView.layoutSubtreeIfNeeded()

        textView.notifyVisibleLineChanged()
        XCTAssertEqual(scrollCallbacks, 1)

        // Restore from collapsed state
        expandedView.updateConfiguredScrollView(scrollView, coordinator: coordinator)
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        scrollView.layoutSubtreeIfNeeded()

        XCTAssertEqual(textView.selectedRange(), NSRange(location: 4, length: 2))
        XCTAssertTrue(textView.undoManager?.canUndo == true)
        textView.notifyVisibleLineChanged()
        XCTAssertEqual(scrollCallbacks, 2)
    }

    func testFindBarEnabledAndActionBridgeTriggersFindPanelAction() {
        var text = "Alpha beta gamma alpha"
        let binding = Binding(get: { text }, set: { text = $0 })
        let settings = AppSettings.shared
        let bridge = EditorActionBridge()

        let editorView = MarkdownEditorView(
            text: binding,
            documentURL: nil,
            isCollapsed: false,
            settings: settings,
            actionBridge: bridge
        )
        let coordinator = editorView.makeCoordinator()
        let scrollView = editorView.makeConfiguredScrollView(coordinator: coordinator)
        let textView = scrollView.documentView as! HighlightingTextView

        XCTAssertTrue(textView.usesFindBar)
        XCTAssertTrue(textView.isIncrementalSearchingEnabled)
        XCTAssertNotNil(bridge.performFind)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = scrollView

        bridge.performFind?(.showFindInterface)
        XCTAssertTrue(scrollView.isFindBarVisible)
    }

    func testScrollToLineMovesSelectionAndScrollsWithoutCrashing() {
        var text = (1...50).map { "Line \($0)" }.joined(separator: "\n")
        let binding = Binding(get: { text }, set: { text = $0 })
        let settings = AppSettings.shared
        let bridge = EditorActionBridge()

        let editorView = MarkdownEditorView(
            text: binding,
            documentURL: nil,
            isCollapsed: false,
            settings: settings,
            actionBridge: bridge
        )
        let coordinator = editorView.makeCoordinator()
        let scrollView = editorView.makeConfiguredScrollView(coordinator: coordinator)
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 200)
        let textView = scrollView.documentView as! HighlightingTextView
        textView.frame = NSRect(x: 0, y: 0, width: 500, height: 200)
        scrollView.layoutSubtreeIfNeeded()

        XCTAssertNotNil(bridge.scrollToLine)
        bridge.scrollToLine?(30)
        scrollView.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(scrollView.contentView.bounds.origin.y, 0)
        let selectedLocation = textView.selectedRange().location
        let expectedRange = (text as NSString).range(of: "Line 30")
        XCTAssertEqual(selectedLocation, expectedRange.location)

        // Out-of-bounds and empty text should clamp safely without crashing
        textView.scrollToLine(999)
        textView.string = ""
        textView.scrollToLine(1)
        textView.scrollToLine(0)
    }
}
