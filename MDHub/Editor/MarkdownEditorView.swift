import AppKit
import SwiftUI

final class EditorActionBridge {
    var performFind: ((NSTextFinder.Action) -> Void)?
    var scrollToLine: ((Int) -> Void)?
    var resetConfidentialState: (() -> Void)?
}

struct MarkdownEditorView: NSViewRepresentable {
    @Binding var text: String
    let documentURL: URL?
    var workspaceRootURL: URL? = nil
    var isCollapsed: Bool = false
    @ObservedObject var settings: AppSettings
    var actionBridge: EditorActionBridge?
    var onVisibleLineChange: ((Int, Double) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        makeConfiguredScrollView(coordinator: context.coordinator)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        updateConfiguredScrollView(scrollView, coordinator: context.coordinator)
    }

    func makeConfiguredScrollView(coordinator: Coordinator) -> NSScrollView {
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
        layoutManager.delegate = coordinator.inlineImageController

        let textView = HighlightingTextView(frame: .zero, textContainer: textContainer)
        textView.inlineImageController = coordinator.inlineImageController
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
        textView.delegate = coordinator

        scrollView.documentView = textView

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            coordinator,
            selector: #selector(Coordinator.contentViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        coordinator.textView = textView
        actionBridge?.performFind = { [weak textView] action in
            textView?.triggerFindPanelAction(action)
        }
        actionBridge?.scrollToLine = { [weak textView] line in
            textView?.scrollToLine(line)
        }
        actionBridge?.resetConfidentialState = { [weak textView, weak coordinator] in
            textView?.resetConfidentialState()
            coordinator?.resetConfidentialImageState()
        }
        applySettingsAndText(to: textView, in: scrollView, coordinator: coordinator, forceHighlight: true)
        return scrollView
    }

    func updateConfiguredScrollView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.parent = self
        guard let textView = scrollView.documentView as? HighlightingTextView else { return }
        actionBridge?.performFind = { [weak textView] action in
            textView?.triggerFindPanelAction(action)
        }
        actionBridge?.scrollToLine = { [weak textView] line in
            textView?.scrollToLine(line)
        }
        actionBridge?.resetConfidentialState = { [weak textView, weak coordinator] in
            textView?.resetConfidentialState()
            coordinator?.resetConfidentialImageState()
        }
        applySettingsAndText(to: textView, in: scrollView, coordinator: coordinator, forceHighlight: false)
    }

    private func applySettingsAndText(
        to textView: HighlightingTextView,
        in scrollView: NSScrollView,
        coordinator: Coordinator,
        forceHighlight: Bool
    ) {
        textView.isCollapsed = isCollapsed
        textView.isEditable = !isCollapsed
        textView.isSelectable = !isCollapsed
        if isCollapsed, textView.window?.firstResponder === textView {
            textView.window?.makeFirstResponder(nil)
        }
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

        coordinator.refreshInlineImages(in: textView, forceInvalidation: forceHighlight)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditorView
        weak var textView: HighlightingTextView?
        let inlineImageController = InlineImageController()
        var isUpdatingFromTextView = false
        var lastAppearanceSignature: String?

        private var lastImageText: String?
        private var lastDocumentDirectory: URL?
        private var lastAuthorizedFolders: [URL] = []
        private var lastEditorImageMode: EditorImageMode?

        init(_ parent: MarkdownEditorView) {
            self.parent = parent
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? HighlightingTextView,
                  !textView.isResettingConfidentialState,
                  !textView.hasMarkedText() else {
                return
            }
            let updatedText = textView.string
            if parent.text != updatedText {
                isUpdatingFromTextView = true
                parent.text = updatedText
                isUpdatingFromTextView = false
            }
            refreshInlineImages(in: textView, forceInvalidation: false)
        }

        func resetConfidentialImageState() {
            lastImageText = nil
            lastDocumentDirectory = nil
            lastAuthorizedFolders = []
            lastEditorImageMode = nil
        }

        func refreshInlineImages(in textView: HighlightingTextView, forceInvalidation: Bool) {
            let documentDirectory = parent.documentURL?.deletingLastPathComponent().standardizedFileURL
            let authorizedFolders = parent.settings.effectiveAuthorizedFolders(including: parent.workspaceRootURL)
            let mode = parent.settings.editorImageMode
            let currentText = textView.string

            let rootsChanged = documentDirectory != lastDocumentDirectory || authorizedFolders != lastAuthorizedFolders
            let modeChanged = mode != lastEditorImageMode
            let textChanged = currentText != lastImageText

            if textView.hasMarkedText() && !rootsChanged && !modeChanged && !forceInvalidation {
                return
            }

            guard forceInvalidation || rootsChanged || modeChanged || textChanged else {
                return
            }

            let previousMatches = inlineImageController.matches()
            inlineImageController.update(
                text: currentText,
                documentDirectory: documentDirectory,
                authorizedFolders: authorizedFolders,
                mode: mode
            )
            let updatedMatches = inlineImageController.matches()

            lastImageText = currentText
            lastDocumentDirectory = documentDirectory
            lastAuthorizedFolders = authorizedFolders
            lastEditorImageMode = mode

            let matchesChanged = previousMatches != updatedMatches

            if (forceInvalidation || rootsChanged || modeChanged || matchesChanged),
               let layoutManager = textView.layoutManager {
                let fullLength = (currentText as NSString).length
                if fullLength > 0 {
                    layoutManager.invalidateLayout(
                        forCharacterRange: NSRange(location: 0, length: fullLength),
                        actualCharacterRange: nil
                    )
                    if let textContainer = textView.textContainer {
                        layoutManager.ensureLayout(for: textContainer)
                    }
                }
                textView.needsDisplay = true
            }
        }

        @objc func contentViewBoundsDidChange(_ notification: Notification) {
            textView?.notifyVisibleLineChanged()
        }
    }
}
