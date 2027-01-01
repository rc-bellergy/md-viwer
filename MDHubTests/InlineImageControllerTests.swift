import XCTest
import AppKit
import SwiftUI
@testable import MDHub

final class InlineImageControllerTests: XCTestCase {
    private func createTinyPNG(at url: URL) throws {
        let image = NSImage(size: NSSize(width: 40, height: 20))
        image.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 40, height: 20).fill()
        image.unlockFocus()
        let tiff = image.tiffRepresentation!
        let rep = NSBitmapImageRep(data: tiff)!
        let png = rep.representation(using: .png, properties: [:])!
        try png.write(to: url)
    }

    func testResolvesAuthorizedImageWithoutMutatingTextStorageAndBlocksTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("docs")
        let secretDir = root.appendingPathComponent("secret")
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secretDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try createTinyPNG(at: docDir.appendingPathComponent("diagram.png"))
        try createTinyPNG(at: secretDir.appendingPathComponent("private.png"))

        let md = "![ok](diagram.png)\n![bad](../secret/private.png)\n![remote](https://example.com/a.png)"
        let controller = InlineImageController()
        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [docDir], mode: .showInEditor)

        let matches = controller.matches()
        XCTAssertEqual(matches.count, 2) // local images only; remote URL skipped
        XCTAssertNotNil(matches[0].resolvedURL)
        XCTAssertNil(matches[1].resolvedURL) // traversal blocked

        let line0Range = (md as NSString).lineRange(for: NSRange(location: 0, length: 0))
        XCTAssertGreaterThan(controller.extraHeight(forLineRange: line0Range, containerWidth: 500), 0)

        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [docDir], mode: .hideImages)
        XCTAssertEqual(controller.extraHeight(forLineRange: line0Range, containerWidth: 500), 0)
    }

    func testTextStorageRemainsPureMarkdownWhenInlineImageDisplayed() throws {
        let docDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: docDir) }
        try createTinyPNG(at: docDir.appendingPathComponent("pic.png"))

        let md = "Hello\n![alt](pic.png)\nWorld"
        let storage = NSTextStorage(string: md)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)

        let controller = InlineImageController()
        layoutManager.delegate = controller
        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [docDir], mode: .showInEditor)

        XCTAssertEqual(storage.string, md)
        XCTAssertFalse(storage.string.contains("\u{FFFC}"))
    }

    func testLayoutManagerReservesExtraLineFragmentHeightAndCollapsesWhenHidden() throws {
        let docDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: docDir) }
        try createTinyPNG(at: docDir.appendingPathComponent("pic.png"))

        let md = "Hello\n![alt](pic.png)\nWorld"
        let storage = NSTextStorage(string: md)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)

        let controller = InlineImageController()
        layoutManager.delegate = controller

        let fullRange = NSRange(location: 0, length: (md as NSString).length)
        let imageLineRange = (md as NSString).lineRange(for: NSRange(location: 6, length: 0))
        let worldRange = (md as NSString).range(of: "World")

        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [docDir], mode: .hideImages)
        layoutManager.invalidateLayout(forCharacterRange: fullRange, actualCharacterRange: nil)
        layoutManager.ensureLayout(for: container)

        let imageGlyphRange = layoutManager.glyphRange(forCharacterRange: imageLineRange, actualCharacterRange: nil)
        let hiddenImageRect = layoutManager.lineFragmentRect(forGlyphAt: imageGlyphRange.location, effectiveRange: nil)
        let worldGlyph = layoutManager.glyphIndexForCharacter(at: worldRange.location)
        let hiddenWorldRect = layoutManager.lineFragmentRect(forGlyphAt: worldGlyph, effectiveRange: nil)

        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [docDir], mode: .showInEditor)
        layoutManager.invalidateLayout(forCharacterRange: fullRange, actualCharacterRange: nil)
        layoutManager.ensureLayout(for: container)

        let shownImageRect = layoutManager.lineFragmentRect(forGlyphAt: imageGlyphRange.location, effectiveRange: nil)
        let shownWorldRect = layoutManager.lineFragmentRect(forGlyphAt: worldGlyph, effectiveRange: nil)

        let expectedExtra = controller.extraHeight(forLineRange: imageLineRange, containerWidth: 500)
        XCTAssertGreaterThan(expectedExtra, 0)
        XCTAssertEqual(shownImageRect.height - hiddenImageRect.height, expectedExtra, accuracy: 0.5)
        XCTAssertEqual(shownWorldRect.minY - hiddenWorldRect.minY, expectedExtra, accuracy: 0.5)
    }

    func testBlocksSymlinkAndPrefixBoundaryTraversalWhileAllowingAuthorizedFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docDir = root.appendingPathComponent("docs")
        let siblingSecret = root.appendingPathComponent("docs-secret")
        let sharedDir = root.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingSecret, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let secretFile = siblingSecret.appendingPathComponent("private.png")
        let sharedFile = sharedDir.appendingPathComponent("logo.png")
        try createTinyPNG(at: secretFile)
        try createTinyPNG(at: sharedFile)
        try FileManager.default.createSymbolicLink(
            at: docDir.appendingPathComponent("escape.png"),
            withDestinationURL: secretFile
        )

        let md = "![sym](escape.png)\n![prefix](../docs-secret/private.png)\n![shared](../shared/logo.png)"
        let controller = InlineImageController()
        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [sharedDir], mode: .showInEditor)

        let matches = controller.matches()
        XCTAssertEqual(matches.count, 3)
        XCTAssertNil(matches[0].resolvedURL)
        XCTAssertNil(matches[1].resolvedURL)
        XCTAssertEqual(matches[2].resolvedURL?.lastPathComponent, "logo.png")
    }

    func testHighlightingTextViewDrawsInlineImageWithoutMutatingText() throws {
        let docDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: docDir) }
        try createTinyPNG(at: docDir.appendingPathComponent("pic.png"))

        let md = "![alt](pic.png)"
        let storage = NSTextStorage(string: md)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)

        let controller = InlineImageController()
        layoutManager.delegate = controller
        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [docDir], mode: .showInEditor)

        let textView = HighlightingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200), textContainer: container)
        textView.inlineImageController = controller
        textView.displayIfNeeded()

        XCTAssertEqual(textView.string, md)
        XCTAssertFalse(textView.string.contains("\u{FFFC}"))
    }

    func testCoordinatorRefreshesLayoutWhenEditingAboveImageAndTogglingMode() throws {
        let docDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: docDir) }
        try createTinyPNG(at: docDir.appendingPathComponent("pic.png"))

        let suiteName = "InlineImageCoordinatorTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        settings.editorImageMode = .showInEditor

        var text = "Top\n![alt](pic.png)\nBottom"
        let docURL = docDir.appendingPathComponent("note.md")
        let editorView = MarkdownEditorView(
            text: Binding(get: { text }, set: { text = $0 }),
            documentURL: docURL,
            settings: settings
        )
        let coordinator = editorView.makeCoordinator()
        let scrollView = editorView.makeConfiguredScrollView(coordinator: coordinator)
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        scrollView.layoutSubtreeIfNeeded()

        guard let textView = scrollView.documentView as? HighlightingTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return XCTFail("Expected configured HighlightingTextView with layoutManager and textContainer")
        }

        XCTAssertTrue(layoutManager.delegate === coordinator.inlineImageController)
        XCTAssertTrue(textView.inlineImageController === coordinator.inlineImageController)

        let baselineText = textView.string as NSString
        let topLineRange = baselineText.lineRange(for: NSRange(location: 0, length: 0))
        let topGlyph = layoutManager.glyphRange(forCharacterRange: topLineRange, actualCharacterRange: nil).location
        let baselineNormalHeight = layoutManager.lineFragmentRect(forGlyphAt: topGlyph, effectiveRange: nil).height

        let initialImageLineRange = baselineText.lineRange(for: baselineText.range(of: "![alt](pic.png)"))
        let initialImageGlyph = layoutManager.glyphRange(forCharacterRange: initialImageLineRange, actualCharacterRange: nil).location
        let initialExtra = coordinator.inlineImageController.extraHeight(
            forLineRange: initialImageLineRange,
            containerWidth: textContainer.size.width
        )
        XCTAssertGreaterThan(initialExtra, 0)
        XCTAssertEqual(
            layoutManager.lineFragmentRect(forGlyphAt: initialImageGlyph, effectiveRange: nil).height - baselineNormalHeight,
            initialExtra,
            accuracy: 0.5
        )

        // Insert a new line above the existing image line; location shifts while rawPath and length stay unchanged
        textView.insertText("Inserted line\n", replacementRange: NSRange(location: 0, length: 0))
        layoutManager.ensureLayout(for: textContainer)

        let shiftedNSString = textView.string as NSString
        let shiftedImageLineRange = shiftedNSString.lineRange(for: shiftedNSString.range(of: "![alt](pic.png)"))
        XCTAssertNotEqual(shiftedImageLineRange.location, initialImageLineRange.location)
        XCTAssertEqual(shiftedImageLineRange.length, initialImageLineRange.length)

        let shiftedImageGlyph = layoutManager.glyphRange(forCharacterRange: shiftedImageLineRange, actualCharacterRange: nil).location
        let shiftedImageRect = layoutManager.lineFragmentRect(forGlyphAt: shiftedImageGlyph, effectiveRange: nil)
        let shiftedExtra = coordinator.inlineImageController.extraHeight(
            forLineRange: shiftedImageLineRange,
            containerWidth: textContainer.size.width
        )
        XCTAssertEqual(shiftedExtra, initialExtra, accuracy: 0.5)
        XCTAssertEqual(shiftedImageRect.height - baselineNormalHeight, shiftedExtra, accuracy: 0.5)

        // Old line location should no longer reserve extra height
        let secondLineRange = shiftedNSString.lineRange(for: shiftedNSString.range(of: "Top"))
        let secondLineGlyph = layoutManager.glyphRange(forCharacterRange: secondLineRange, actualCharacterRange: nil).location
        XCTAssertEqual(
            layoutManager.lineFragmentRect(forGlyphAt: secondLineGlyph, effectiveRange: nil).height,
            baselineNormalHeight,
            accuracy: 0.5
        )

        // Toggling editorImageMode to .hideImages via updateConfiguredScrollView collapses extra height
        settings.editorImageMode = .hideImages
        editorView.updateConfiguredScrollView(scrollView, coordinator: coordinator)
        layoutManager.ensureLayout(for: textContainer)

        XCTAssertEqual(
            coordinator.inlineImageController.extraHeight(
                forLineRange: shiftedImageLineRange,
                containerWidth: textContainer.size.width
            ),
            0
        )
        XCTAssertEqual(
            layoutManager.lineFragmentRect(forGlyphAt: shiftedImageGlyph, effectiveRange: nil).height,
            baselineNormalHeight,
            accuracy: 0.5
        )

        // Toggling back to .showInEditor restores extra height
        settings.editorImageMode = .showInEditor
        editorView.updateConfiguredScrollView(scrollView, coordinator: coordinator)
        layoutManager.ensureLayout(for: textContainer)

        XCTAssertEqual(
            coordinator.inlineImageController.extraHeight(
                forLineRange: shiftedImageLineRange,
                containerWidth: textContainer.size.width
            ),
            shiftedExtra,
            accuracy: 0.5
        )
        XCTAssertEqual(
            layoutManager.lineFragmentRect(forGlyphAt: shiftedImageGlyph, effectiveRange: nil).height - baselineNormalHeight,
            shiftedExtra,
            accuracy: 0.5
        )
    }

    func testInlineImageControllerResolvesSubfolderPrefixAndDetectsUnresolvedLocalImages() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let assetsDir = root.appendingPathComponent("assets")
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try createTinyPNG(at: assetsDir.appendingPathComponent("shot.png"))

        let md = "![ok](assets/shot.png)\n![missing](assets/missing.png)"
        let controller = InlineImageController()
        controller.update(text: md, documentDirectory: nil, authorizedFolders: [assetsDir], mode: .showInEditor)

        let matches = controller.matches()
        XCTAssertEqual(matches.count, 2)
        XCTAssertNotNil(matches[0].resolvedURL)
        XCTAssertNil(matches[1].resolvedURL)
        XCTAssertTrue(InlineImageController.hasUnresolvedLocalImages(in: md, documentDirectory: nil, authorizedFolders: [assetsDir]))
        XCTAssertFalse(InlineImageController.hasUnresolvedLocalImages(in: "![ok](assets/shot.png)", documentDirectory: nil, authorizedFolders: [assetsDir]))
    }

    func testInlineImageControllerBlocksNonImageFilesAndOversizedImages() throws {
        let docDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: docDir) }

        try Data("secret text".utf8).write(to: docDir.appendingPathComponent("secret.txt"))
        let pngURL = docDir.appendingPathComponent("pic.png")
        try createTinyPNG(at: pngURL)

        let md = "![notimg](secret.txt)\n![pic](pic.png)"
        let controller = InlineImageController()
        controller.maxImageFileSizeBytes = 16 // smaller than tiny PNG
        controller.update(text: md, documentDirectory: docDir, authorizedFolders: [docDir], mode: .showInEditor)

        let matches = controller.matches()
        XCTAssertEqual(matches.count, 2)
        // Non-image file is never resolved
        XCTAssertNil(matches[0].resolvedURL)
        // Valid PNG resolves, but oversized image is skipped when computing layout height
        XCTAssertNotNil(matches[1].resolvedURL)
        XCTAssertEqual(controller.extraHeight(forLineRange: matches[1].lineRange, containerWidth: 500), 0)
    }
}
