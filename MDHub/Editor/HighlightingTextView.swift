import AppKit

final class HighlightingTextView: NSTextView {
    var highlightCurrentLine: Bool = true {
        didSet {
            if oldValue != highlightCurrentLine {
                needsDisplay = true
            }
        }
    }

    var editorPalette: EditorPalette = .light {
        didSet {
            if oldValue != editorPalette {
                needsDisplay = true
            }
        }
    }

    var keyBindingPreset: KeyBindingPreset = .mweb
    var autocorrectOrderedList: Bool = true
    var perCharacterUndo: Bool = true
    var isCollapsed: Bool = false
    var onVisibleLineChange: ((Int, Double) -> Void)?

    var editorFont: NSFont = .monospacedSystemFont(ofSize: 16, weight: .regular)
    var editorLineSpacing: CGFloat = 2
    var inlineImageController: InlineImageController?

    private let syntaxHighlighter = MarkdownSyntaxHighlighter()
    private let fallbackUndoManager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()
    private var didOpenFallbackUndoGroup = false
    private var isApplyingSyntaxHighlighting = false
    private var suppressScrollNotifications = false
    private(set) var isResettingConfidentialState = false

    override var undoManager: UndoManager? {
        if let manager = super.undoManager {
            return manager
        }
        return allowsUndo ? fallbackUndoManager : nil
    }

    func applyEditorAppearance(_ polarity: ThemePolarity) {
        self.appearance = NSAppearance(named: polarity == .dark ? .darkAqua : .aqua)
        let palette = EditorPalette.palette(for: polarity)
        self.editorPalette = palette
        self.backgroundColor = palette.background
        self.insertionPointColor = palette.accent
        self.textColor = palette.text
        updateTypingAttributes()
        applySyntaxHighlightingIfAllowed()
        needsDisplay = true
    }

    func shouldApplyLiveSyntaxHighlighting() -> Bool {
        !isResettingConfidentialState && !hasMarkedText()
    }

    func applySyntaxHighlightingIfAllowed() {
        guard shouldApplyLiveSyntaxHighlighting(),
              !isApplyingSyntaxHighlighting,
              let textStorage else {
            return
        }
        isApplyingSyntaxHighlighting = true
        defer { isApplyingSyntaxHighlighting = false }

        syntaxHighlighter.apply(
            to: textStorage,
            font: editorFont,
            lineSpacing: editorLineSpacing,
            palette: editorPalette
        )
        updateTypingAttributes()
    }

    func didProcessTextChangeForTest() {
        guard perCharacterUndo, !hasMarkedText() else { return }
        breakUndoCoalescing()
        if didOpenFallbackUndoGroup,
           !fallbackUndoManager.isUndoing,
           !fallbackUndoManager.isRedoing,
           fallbackUndoManager.groupingLevel > 0 {
            didOpenFallbackUndoGroup = false
            fallbackUndoManager.endUndoGrouping()
        }
    }

    func setSuppressScrollNotifications(_ suppress: Bool) {
        suppressScrollNotifications = suppress
    }

    func triggerFindPanelAction(_ action: NSTextFinder.Action) {
        window?.makeFirstResponder(self)
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        performFindPanelAction(sender)
    }

    func resetConfidentialState() {
        isResettingConfidentialState = true
        let previousSuppress = suppressScrollNotifications
        suppressScrollNotifications = true
        defer {
            suppressScrollNotifications = previousSuppress
            isResettingConfidentialState = false
        }

        if enclosingScrollView?.isFindBarVisible == true {
            let sender = NSMenuItem()
            sender.tag = NSTextFinder.Action.hideFindInterface.rawValue
            performFindPanelAction(sender)
            if enclosingScrollView?.isFindBarVisible == true {
                enclosingScrollView?.isFindBarVisible = false
            }
        }

        inputContext?.discardMarkedText()
        didOpenFallbackUndoGroup = false
        while fallbackUndoManager.groupingLevel > 0 {
            fallbackUndoManager.endUndoGrouping()
        }

        string = ""
        if hasMarkedText() {
            unmarkText()
        }
        setSelectedRange(NSRange(location: 0, length: 0))
        undoManager?.removeAllActions()
        fallbackUndoManager.removeAllActions()
        inlineImageController?.clear()

        if let scrollView = enclosingScrollView {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        needsDisplay = true
    }

    func notifyVisibleLineChanged() {
        guard !suppressScrollNotifications,
              !isCollapsed,
              bounds.width > 1,
              (superview == nil || visibleRect.width > 1) else {
            return
        }
        let (line, progress) = topVisibleSourceLineAndProgress()
        onVisibleLineChange?(line, progress)
    }

    func topVisibleSourceLineAndProgress() -> (Int, Double) {
        guard let layoutManager, let textContainer else {
            return (1, 0.0)
        }
        let nsString = string as NSString
        guard nsString.length > 0 else {
            return (1, 0.0)
        }

        let visible = visibleRect
        if visible.minY <= textContainerOrigin.y {
            return (1, 0.0)
        }

        layoutManager.ensureLayout(forBoundingRect: visible, in: textContainer)
        let targetPoint = NSPoint(
            x: textContainer.lineFragmentPadding,
            y: max(visible.minY - textContainerOrigin.y, 0)
        )
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: targetPoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        let charIndex = min(layoutManager.characterIndexForGlyph(at: glyphIndex), nsString.length - 1)

        var lineNumber = 1
        var index = 0
        while index < charIndex {
            if nsString.character(at: index) == 0x0A {
                lineNumber += 1
            }
            index += 1
        }

        let sourceLineRange = nsString.lineRange(for: NSRange(location: charIndex, length: 0))
        let lineGlyphRange = layoutManager.glyphRange(forCharacterRange: sourceLineRange, actualCharacterRange: nil)
        let lineRect = layoutManager.boundingRect(forGlyphRange: lineGlyphRange, in: textContainer)
        let lineTopY = lineRect.minY + textContainerOrigin.y
        let lineHeight = max(lineRect.height, 1.0)
        let progress = Double(min(max((visible.minY - lineTopY) / lineHeight, 0.0), 1.0))

        return (lineNumber, progress)
    }

    // MARK: - AppKit Overrides

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        let openedHere: Bool
        if super.undoManager == nil,
           allowsUndo,
           !isResettingConfidentialState,
           !fallbackUndoManager.isUndoing,
           !fallbackUndoManager.isRedoing,
           fallbackUndoManager.groupingLevel == 0 {
            fallbackUndoManager.beginUndoGrouping()
            didOpenFallbackUndoGroup = true
            openedHere = true
        } else {
            openedHere = false
        }

        let allowed = super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
        if !allowed, openedHere, fallbackUndoManager.groupingLevel > 0 {
            didOpenFallbackUndoGroup = false
            fallbackUndoManager.endUndoGrouping()
        }
        return allowed
    }

    override func didChangeText() {
        guard !isResettingConfidentialState else { return }
        super.didChangeText()
        applySyntaxHighlightingIfAllowed()
        if perCharacterUndo && !hasMarkedText() {
            breakUndoCoalescing()
            if didOpenFallbackUndoGroup,
               super.undoManager == nil,
               allowsUndo,
               !fallbackUndoManager.isUndoing,
               !fallbackUndoManager.isRedoing,
               fallbackUndoManager.groupingLevel > 0 {
                didOpenFallbackUndoGroup = false
                fallbackUndoManager.endUndoGrouping()
            }
        }
        needsDisplay = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if (window == nil || window?.firstResponder === self),
           !hasMarkedText(),
           KeyBindingManager.handleKeyEvent(event, preset: keyBindingPreset, in: self) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(),
           KeyBindingManager.handleKeyEvent(event, preset: keyBindingPreset, in: self) {
            return
        }
        super.keyDown(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        if autocorrectOrderedList,
           !hasMarkedText(),
           KeyBindingManager.handleOrderedListReturn(in: self) {
            return
        }
        super.insertNewline(sender)
    }

    override func setSelectedRanges(
        _ ranges: [NSValue],
        affinity: NSSelectionAffinity,
        stillSelecting stillSelectingFlag: Bool
    ) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        if highlightCurrentLine {
            needsDisplay = true
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard highlightCurrentLine,
              let lineRect = activeLineHighlightRect() else {
            return
        }
        if lineRect.intersects(rect) {
            editorPalette.activeLine.setFill()
            lineRect.fill()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let layoutManager, let textContainer else {
            return
        }
        inlineImageController?.drawImages(
            in: self,
            layoutManager: layoutManager,
            textContainer: textContainer,
            dirtyRect: dirtyRect
        )
    }

    private func updateTypingAttributes() {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = editorLineSpacing
        typingAttributes = [
            .font: editorFont,
            .foregroundColor: editorPalette.text,
            .paragraphStyle: paragraphStyle
        ]
    }

    private func activeLineHighlightRect() -> NSRect? {
        guard let layoutManager, let textContainer else {
            return nil
        }

        let nsString = string as NSString
        let caretLocation = min(selectedRange().location, nsString.length)

        if nsString.length == 0 {
            layoutManager.ensureLayout(for: textContainer)
            let extra = layoutManager.extraLineFragmentRect
            let height = extra.height > 0 ? extra.height : defaultLineHeight()
            let y = (extra.height > 0 ? extra.minY : 0) + textContainerOrigin.y
            return NSRect(x: 0, y: y, width: bounds.width, height: height)
        }

        layoutManager.ensureLayout(for: textContainer)

        let lineRect: NSRect
        if caretLocation == nsString.length && nsString.character(at: nsString.length - 1) == 0x0A {
            let extra = layoutManager.extraLineFragmentRect
            if extra.height > 0 {
                lineRect = extra
            } else {
                let lastGlyphIndex = max(0, layoutManager.numberOfGlyphs - 1)
                let prevRect = layoutManager.lineFragmentRect(forGlyphAt: lastGlyphIndex, effectiveRange: nil)
                lineRect = NSRect(x: prevRect.minX, y: prevRect.maxY, width: prevRect.width, height: defaultLineHeight())
            }
        } else {
            let safeCharIndex = min(caretLocation, nsString.length - 1)
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: safeCharIndex)
            lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        }

        return NSRect(
            x: 0,
            y: lineRect.minY + textContainerOrigin.y,
            width: bounds.width,
            height: lineRect.height
        )
    }

    private func defaultLineHeight() -> CGFloat {
        if let layoutManager {
            return layoutManager.defaultLineHeight(for: editorFont) + editorLineSpacing
        }
        return editorFont.pointSize * 1.3 + editorLineSpacing
    }

    func scrollToLine(_ line: Int) {
        let nsString = string as NSString
        guard nsString.length > 0 else {
            setSelectedRange(NSRange(location: 0, length: 0))
            enclosingScrollView?.contentView.scroll(to: .zero)
            enclosingScrollView?.reflectScrolledClipView(enclosingScrollView!.contentView)
            return
        }

        let targetLine = max(1, line)
        var currentLine = 1
        var targetIndex = 0
        while currentLine < targetLine && targetIndex < nsString.length {
            let lineRange = nsString.lineRange(for: NSRange(location: targetIndex, length: 0))
            let nextIndex = NSMaxRange(lineRange)
            if nextIndex <= targetIndex || nextIndex >= nsString.length {
                targetIndex = min(lineRange.location, nsString.length)
                break
            }
            targetIndex = nextIndex
            currentLine += 1
        }

        let clampedLocation = min(max(0, targetIndex), nsString.length)
        setSelectedRange(NSRange(location: clampedLocation, length: 0))

        guard let layoutManager, let textContainer else {
            scrollRangeToVisible(NSRange(location: clampedLocation, length: 0))
            return
        }

        layoutManager.ensureLayout(for: textContainer)
        let glyphIndex: Int
        if clampedLocation < nsString.length {
            glyphIndex = layoutManager.glyphIndexForCharacter(at: clampedLocation)
        } else {
            glyphIndex = max(0, layoutManager.numberOfGlyphs - 1)
        }

        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        let targetY = max(0, lineRect.minY + textContainerOrigin.y - textContainerInset.height)

        if let scrollView = enclosingScrollView {
            let clipView = scrollView.contentView
            let maxY = max(0, frame.height - clipView.bounds.height)
            let clampedY = min(targetY, maxY)
            clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: clampedY))
            scrollView.reflectScrolledClipView(clipView)
        } else {
            scrollRangeToVisible(NSRange(location: clampedLocation, length: 0))
        }
        needsDisplay = true
    }
}
