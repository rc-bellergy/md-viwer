import AppKit
import SwiftUI

struct MarkdownEditorView: NSViewRepresentable {
    @Binding var text: String
    let documentURL: URL?
    @ObservedObject var settings: AppSettings
    var onVisibleLineChange: ((Int, Double) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true

        textStorage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(textContainer)

        let textView = HighlightingTextView(frame: .zero, textContainer: textContainer)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.delegate = context.coordinator

        scrollView.documentView = textView

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.contentViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        context.coordinator.textView = textView
        applySettingsAndText(to: textView, in: scrollView, coordinator: context.coordinator, forceHighlight: true)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? HighlightingTextView else { return }
        applySettingsAndText(to: textView, in: scrollView, coordinator: context.coordinator, forceHighlight: false)
    }

    private func applySettingsAndText(
        to textView: HighlightingTextView,
        in scrollView: NSScrollView,
        coordinator: Coordinator,
        forceHighlight: Bool
    ) {
        textView.onVisibleLineChange = onVisibleLineChange
        textView.highlightCurrentLine = settings.highlightCurrentLine
        textView.keyBindingPreset = settings.keyBindingPreset
        textView.autocorrectOrderedList = settings.autocorrectOrderedList
        textView.perCharacterUndo = settings.perCharacterUndo

        let font = NSFont(name: settings.fontName, size: CGFloat(settings.fontSize))
            ?? NSFont.monospacedSystemFont(ofSize: CGFloat(settings.fontSize), weight: .regular)
        let lineSpacing = CGFloat(settings.lineSpacing)
        let inset = CGFloat(settings.textInsets)
        let polarity = ThemeManager.shared.effectiveEditorAppearance(
            choice: settings.editorAppearance,
            themeID: settings.selectedThemeID
        )

        let appearanceSignature = "\(settings.fontName)|\(settings.fontSize)|\(settings.lineSpacing)|\(polarity.rawValue)"
        let needsAppearanceRefresh = forceHighlight || coordinator.lastAppearanceSignature != appearanceSignature

        textView.editorFont = font
        textView.editorLineSpacing = lineSpacing
        textView.textContainerInset = NSSize(width: inset, height: inset)

        var textReplaced = false
        if !coordinator.isUpdatingFromTextView,
           !textView.hasMarkedText(),
           textView.string != text {
            textView.setSuppressScrollNotifications(true)
            let previousSelection = textView.selectedRange()
            textView.string = text
            let maxLength = (text as NSString).length
            let clampedLocation = min(previousSelection.location, maxLength)
            let clampedLength = min(previousSelection.length, maxLength - clampedLocation)
            textView.setSelectedRange(NSRange(location: clampedLocation, length: clampedLength))
            textView.setSuppressScrollNotifications(false)
            textReplaced = true
        }

        if needsAppearanceRefresh || textReplaced {
            coordinator.lastAppearanceSignature = appearanceSignature
            textView.applyEditorAppearance(polarity)
            scrollView.appearance = textView.appearance
            scrollView.backgroundColor = textView.backgroundColor
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditorView
        weak var textView: HighlightingTextView?
        var isUpdatingFromTextView = false
        var lastAppearanceSignature: String?

        init(_ parent: MarkdownEditorView) {
            self.parent = parent
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? HighlightingTextView,
                  !textView.hasMarkedText() else {
                return
            }
            let updatedText = textView.string
            if parent.text != updatedText {
                isUpdatingFromTextView = true
                parent.text = updatedText
                isUpdatingFromTextView = false
            }
        }

        @objc func contentViewBoundsDidChange(_ notification: Notification) {
            textView?.notifyVisibleLineChanged()
        }
    }
}
