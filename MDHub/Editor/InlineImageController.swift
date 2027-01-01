import AppKit
import Foundation

struct EditorImageMatch: Equatable {
    let lineRange: NSRange
    let rawPath: String
    let resolvedURL: URL?
}

final class InlineImageController: NSObject, NSLayoutManagerDelegate {
    static let maxImageFileSizeBytes = 32 * 1024 * 1024

    private static let imagePattern = try! NSRegularExpression(
        pattern: #"!\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)"#,
        options: []
    )

    var maxImageFileSizeBytes: Int = InlineImageController.maxImageFileSizeBytes

    private let verticalPaddingTotal: CGFloat = 12
    private let verticalPaddingEachSide: CGFloat = 6
    private let horizontalPadding: CGFloat = 16
    private let maxDisplayWidth: CGFloat = 560
    private let maxDisplayHeight: CGFloat = 260

    private let imageCache = NSCache<NSString, NSImage>()

    private var currentMatches: [EditorImageMatch] = []
    private var matchByLineLocation: [Int: EditorImageMatch] = [:]
    private var matchByLineEnd: [Int: EditorImageMatch] = [:]
    private var mode: EditorImageMode = .showInEditor

    override init() {
        super.init()
        imageCache.countLimit = 128
    }

    func update(
        text: String,
        documentDirectory: URL?,
        authorizedFolders: [URL],
        mode: EditorImageMode
    ) {
        self.mode = mode

        let canonicalAllowedRoots = canonicalRoots(
            documentDirectory: documentDirectory,
            authorizedFolders: authorizedFolders
        )

        let nsText = text as NSString
        var parsedMatches: [EditorImageMatch] = []
        var byLocation: [Int: EditorImageMatch] = [:]
        var byEnd: [Int: EditorImageMatch] = [:]

        var location = 0
        while location < nsText.length {
            let lineRange = nsText.lineRange(for: NSRange(location: location, length: 0))
            let regexMatches = Self.imagePattern.matches(in: text, options: [], range: lineRange)

            for regexMatch in regexMatches {
                guard regexMatch.numberOfRanges > 1 else { continue }
                let pathRange = regexMatch.range(at: 1)
                guard pathRange.location != NSNotFound else { continue }

                var rawPath = nsText.substring(with: pathRange)
                if rawPath.hasPrefix("<"), rawPath.hasSuffix(">"), rawPath.count >= 2 {
                    rawPath = String(rawPath.dropFirst().dropLast())
                }
                guard !rawPath.isEmpty, !isRemoteOrDataURI(rawPath) else {
                    continue
                }

                let resolvedURL = resolveImageURL(
                    rawPath: rawPath,
                    documentDirectory: documentDirectory,
                    authorizedFolders: authorizedFolders,
                    canonicalAllowedRoots: canonicalAllowedRoots
                )
                let match = EditorImageMatch(
                    lineRange: lineRange,
                    rawPath: rawPath,
                    resolvedURL: resolvedURL
                )
                parsedMatches.append(match)
                byLocation[lineRange.location] = match
                byEnd[NSMaxRange(lineRange)] = match
                break
            }

            location = NSMaxRange(lineRange)
        }

        currentMatches = parsedMatches
        matchByLineLocation = byLocation
        matchByLineEnd = byEnd
    }

    func matches() -> [EditorImageMatch] {
        currentMatches
    }

    func clear() {
        imageCache.removeAllObjects()
        currentMatches.removeAll()
        matchByLineLocation.removeAll()
        matchByLineEnd.removeAll()
    }

    static func hasUnresolvedLocalImages(
        in text: String,
        documentDirectory: URL?,
        authorizedFolders: [URL]
    ) -> Bool {
        guard text.contains("![") else { return false }
        let inspector = InlineImageController()
        inspector.update(
            text: text,
            documentDirectory: documentDirectory,
            authorizedFolders: authorizedFolders,
            mode: .showInEditor
        )
        return inspector.matches().contains { $0.resolvedURL == nil }
    }

    func extraHeight(forLineRange range: NSRange, containerWidth: CGFloat) -> CGFloat {
        guard mode == .showInEditor,
              let match = matchByLineLocation[range.location],
              match.lineRange == range,
              let url = match.resolvedURL,
              let image = cachedImage(for: url) else {
            return 0
        }
        let size = thumbnailSize(for: image, containerWidth: containerWidth)
        guard size.height > 0 else { return 0 }
        return size.height + verticalPaddingTotal
    }

    func drawImages(
        in textView: HighlightingTextView,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer,
        dirtyRect: NSRect
    ) {
        guard mode == .showInEditor, !currentMatches.isEmpty else { return }
        let textLength = (textView.string as NSString).length
        guard textLength > 0 else { return }

        layoutManager.ensureLayout(for: textContainer)
        let origin = textView.textContainerOrigin
        let totalGlyphs = layoutManager.numberOfGlyphs
        guard totalGlyphs > 0 else { return }

        for match in currentMatches {
            guard NSMaxRange(match.lineRange) <= textLength,
                  let url = match.resolvedURL,
                  let image = cachedImage(for: url) else {
                continue
            }

            let scaledSize = thumbnailSize(for: image, containerWidth: textContainer.size.width)
            let extra = scaledSize.height + verticalPaddingTotal
            guard scaledSize.width > 0, scaledSize.height > 0, extra > 0 else {
                continue
            }

            let lineGlyphRange = layoutManager.glyphRange(
                forCharacterRange: match.lineRange,
                actualCharacterRange: nil
            )
            guard lineGlyphRange.length > 0 else { continue }
            let lastGlyphIndex = NSMaxRange(lineGlyphRange) - 1
            guard lastGlyphIndex < totalGlyphs else { continue }

            let fragmentRect = layoutManager.lineFragmentRect(
                forGlyphAt: lastGlyphIndex,
                effectiveRange: nil
            )
            guard fragmentRect.height > extra else { continue }

            let reservedMinY = fragmentRect.maxY - extra + origin.y
            let imageRect = NSRect(
                x: origin.x + textContainer.lineFragmentPadding,
                y: reservedMinY + verticalPaddingEachSide,
                width: scaledSize.width,
                height: scaledSize.height
            )

            guard imageRect.intersects(dirtyRect) else { continue }
            drawThumbnail(image, in: imageRect, palette: textView.editorPalette)
        }
    }

    // MARK: - NSLayoutManagerDelegate

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard mode == .showInEditor, !matchByLineEnd.isEmpty else {
            return false
        }

        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard charRange.length > 0 else { return false }

        let charEnd = NSMaxRange(charRange)
        guard let match = matchByLineEnd[charEnd],
              charRange.location >= match.lineRange.location else {
            return false
        }

        let extra = extraHeight(forLineRange: match.lineRange, containerWidth: textContainer.size.width)
        guard extra > 0 else { return false }

        lineFragmentRect.pointee.size.height += extra
        return true
    }

    // MARK: - Helpers

    private func isRemoteOrDataURI(_ rawPath: String) -> Bool {
        let lowercased = rawPath.lowercased()
        return lowercased.hasPrefix("http://")
            || lowercased.hasPrefix("https://")
            || lowercased.hasPrefix("data:")
    }

    private func canonicalRoots(
        documentDirectory: URL?,
        authorizedFolders: [URL]
    ) -> [String] {
        var roots: [URL] = []
        if let documentDirectory {
            roots.append(documentDirectory)
        }
        roots.append(contentsOf: authorizedFolders)

        var seen = Set<String>()
        var result: [String] = []
        for root in roots {
            let path = root.standardizedFileURL.resolvingSymlinksInPath().path
            if seen.insert(path).inserted {
                result.append(path)
            }
        }
        return result
    }

    private func resolveImageURL(
        rawPath: String,
        documentDirectory: URL?,
        authorizedFolders: [URL],
        canonicalAllowedRoots: [String]
    ) -> URL? {
        guard !canonicalAllowedRoots.isEmpty else { return nil }

        let candidates = candidateURLs(
            rawPath: rawPath,
            documentDirectory: documentDirectory,
            authorizedFolders: authorizedFolders
        )

        for candidate in candidates {
            let standardized = candidate.standardizedFileURL
            guard LocalImageSchemeHandler.supportedImageMIMEType(for: standardized) != nil else {
                continue
            }
            let resolved = standardized.resolvingSymlinksInPath()
            let canonicalPath = resolved.path
            guard isCanonicalPathAllowed(canonicalPath, allowedRoots: canonicalAllowedRoots),
                  LocalImageSchemeHandler.supportedImageMIMEType(for: resolved) != nil else {
                continue
            }

            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: canonicalPath, isDirectory: &isDirectory),
                  !isDirectory.boolValue else {
                continue
            }
            return resolved
        }

        return nil
    }

    private func candidateURLs(
        rawPath: String,
        documentDirectory: URL?,
        authorizedFolders: [URL]
    ) -> [URL] {
        let decodedPath = rawPath.removingPercentEncoding
        let pathVariants = decodedPath != nil && decodedPath != rawPath
            ? [rawPath, decodedPath!]
            : [rawPath]

        var candidates: [URL] = []
        for variant in pathVariants {
            if variant.lowercased().hasPrefix("file://") {
                if let url = URL(string: variant), url.isFileURL {
                    candidates.append(url)
                }
            } else if variant.hasPrefix("/") {
                candidates.append(URL(fileURLWithPath: variant))
            } else {
                if let documentDirectory {
                    candidates.append(documentDirectory.appendingPathComponent(variant))
                }
                for folder in authorizedFolders {
                    candidates.append(folder.appendingPathComponent(variant))
                    let folderPrefix = folder.lastPathComponent + "/"
                    if variant.hasPrefix(folderPrefix) {
                        let stripped = String(variant.dropFirst(folderPrefix.count))
                        if !stripped.isEmpty {
                            candidates.append(folder.appendingPathComponent(stripped))
                        }
                    }
                }
            }
        }
        return candidates
    }

    private func isCanonicalPathAllowed(_ path: String, allowedRoots: [String]) -> Bool {
        for root in allowedRoots {
            if path == root {
                return true
            }
            let prefix = root == "/" ? "/" : root + "/"
            if path.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    private func cachedImage(for url: URL) -> NSImage? {
        let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath()
        let resourceValues = try? canonicalURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        if let fileSize = resourceValues?.fileSize, fileSize > maxImageFileSizeBytes {
            return nil
        }
        let modTimestamp = resourceValues?
            .contentModificationDate?
            .timeIntervalSince1970 ?? 0
        let cacheKey = "\(canonicalURL.path)|\(modTimestamp)" as NSString

        if let cached = imageCache.object(forKey: cacheKey) {
            return cached
        }

        guard let image = NSImage(contentsOf: canonicalURL),
              image.size.width > 0,
              image.size.height > 0,
              !image.representations.isEmpty else {
            return nil
        }

        imageCache.setObject(image, forKey: cacheKey)
        return image
    }

    private func thumbnailSize(for image: NSImage, containerWidth: CGFloat) -> NSSize {
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }

        let effectiveWidth = (containerWidth.isFinite && containerWidth > 0) ? containerWidth : 500
        let availableWidth = min(max(effectiveWidth - (horizontalPadding * 2), 40), maxDisplayWidth)

        let widthScale = availableWidth / imageSize.width
        let heightScale = maxDisplayHeight / imageSize.height
        let scale = min(1.0, min(widthScale, heightScale))

        return NSSize(
            width: floor(imageSize.width * scale),
            height: floor(imageSize.height * scale)
        )
    }

    private func drawThumbnail(_ image: NSImage, in rect: NSRect, palette: EditorPalette) {
        NSGraphicsContext.saveGraphicsState()
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        path.addClip()
        image.draw(
            in: rect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: nil
        )
        NSGraphicsContext.restoreGraphicsState()

        palette.muted.withAlphaComponent(0.25).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
