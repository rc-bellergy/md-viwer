import XCTest
import AppKit
@testable import OneMarkdownClone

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
}
