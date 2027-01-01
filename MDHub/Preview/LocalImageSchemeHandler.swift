import Foundation
import WebKit

final class LocalImageSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "mdhub-local"
    static let maxImageFileSizeBytes = 32 * 1024 * 1024

    private let documentDirectoryProvider: () -> URL?
    private let authorizedFoldersProvider: () -> [URL]
    private let maxImageFileSizeBytes: Int
    private let lock = NSLock()
    private var stoppedTaskIDs = Set<ObjectIdentifier>()

    private static let placeholderSVGData: Data = {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="320" height="84" viewBox="0 0 320 84">
          <rect x="1" y="1" width="318" height="82" rx="8" fill="#f3f4f6" stroke="#d1d5db" stroke-width="1.5"/>
          <path d="M26 56l12-14 10 11 8-9 14 12H26z" fill="#9ca3af"/>
          <circle cx="36" cy="30" r="4.5" fill="#9ca3af"/>
          <text x="84" y="39" font-family="-apple-system, BlinkMacSystemFont, sans-serif" font-size="13" font-weight="600" fill="#4b5563">Image unavailable</text>
          <text x="84" y="57" font-family="-apple-system, BlinkMacSystemFont, sans-serif" font-size="11" fill="#6b7280">Missing or folder not authorized</text>
        </svg>
        """
        return Data(svg.utf8)
    }()

    init(
        documentDirectoryProvider: @escaping () -> URL?,
        authorizedFoldersProvider: @escaping () -> [URL],
        maxImageFileSizeBytes: Int = LocalImageSchemeHandler.maxImageFileSizeBytes
    ) {
        self.documentDirectoryProvider = documentDirectoryProvider
        self.authorizedFoldersProvider = authorizedFoldersProvider
        self.maxImageFileSizeBytes = maxImageFileSizeBytes
        super.init()
    }

    func resolveURL(for requestURL: URL) -> URL? {
        guard requestURL.scheme?.lowercased() == Self.scheme else {
            return nil
        }

        let documentDirectory = documentDirectoryProvider()
        let authorizedFolders = authorizedFoldersProvider()
        let allowedRoots = canonicalRoots(
            documentDirectory: documentDirectory,
            authorizedFolders: authorizedFolders
        )
        guard !allowedRoots.isEmpty else {
            return nil
        }

        let candidates = candidateFileURLs(
            for: requestURL,
            documentDirectory: documentDirectory,
            authorizedFolders: authorizedFolders
        )

        for candidate in candidates {
            let standardizedCandidate = candidate.standardizedFileURL
            guard Self.supportedImageMIMEType(for: standardizedCandidate) != nil else {
                continue
            }
            let canonicalURL = standardizedCandidate.resolvingSymlinksInPath()
            let canonicalPath = canonicalURL.path
            guard isCanonicalPathAllowed(canonicalPath, allowedRoots: allowedRoots),
                  Self.supportedImageMIMEType(for: canonicalURL) != nil else {
                continue
            }

            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: canonicalPath, isDirectory: &isDirectory),
                  !isDirectory.boolValue else {
                continue
            }
            return standardizedCandidate
        }

        return nil
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        if isTaskStopped(taskID) {
            clearStoppedState(taskID)
            return
        }

        let requestURL = urlSchemeTask.request.url
        if let requestURL,
           let fileURL = resolveURL(for: requestURL) {
            let canonicalFileURL = fileURL.resolvingSymlinksInPath()
            let fileSize = (try? canonicalFileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            if let mime = Self.supportedImageMIMEType(for: canonicalFileURL),
               (fileSize ?? 0) <= maxImageFileSizeBytes,
               let data = try? Data(contentsOf: canonicalFileURL),
               data.count <= maxImageFileSizeBytes {
                deliverResponse(data: data, mimeType: mime, requestURL: requestURL, to: urlSchemeTask, taskID: taskID)
                return
            }
        }

        let fallbackURL = requestURL ?? URL(string: "\(Self.scheme)://doc/unavailable.svg")!
        deliverResponse(
            data: Self.placeholderSVGData,
            mimeType: "image/svg+xml",
            requestURL: fallbackURL,
            to: urlSchemeTask,
            taskID: taskID
        )
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        lock.lock()
        stoppedTaskIDs.insert(taskID)
        lock.unlock()
    }

    // MARK: - Helpers

    private func deliverResponse(
        data: Data,
        mimeType: String,
        requestURL: URL,
        to task: WKURLSchemeTask,
        taskID: ObjectIdentifier
    ) {
        guard !isTaskStopped(taskID) else {
            clearStoppedState(taskID)
            return
        }

        let headers = [
            "Content-Type": mimeType,
            "Content-Length": "\(data.count)",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
            "Content-Security-Policy": "sandbox; default-src 'none'; style-src 'unsafe-inline'; img-src data:; frame-ancestors 'none'"
        ]
        let response = HTTPURLResponse(
            url: requestURL,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) ?? URLResponse(
            url: requestURL,
            mimeType: mimeType,
            expectedContentLength: data.count,
            textEncodingName: nil
        )

        task.didReceive(response)
        guard !isTaskStopped(taskID) else {
            clearStoppedState(taskID)
            return
        }
        task.didReceive(data)
        guard !isTaskStopped(taskID) else {
            clearStoppedState(taskID)
            return
        }
        task.didFinish()
        clearStoppedState(taskID)
    }

    private func isTaskStopped(_ taskID: ObjectIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stoppedTaskIDs.contains(taskID)
    }

    private func clearStoppedState(_ taskID: ObjectIdentifier) {
        lock.lock()
        stoppedTaskIDs.remove(taskID)
        lock.unlock()
    }

    private func candidateFileURLs(
        for requestURL: URL,
        documentDirectory: URL?,
        authorizedFolders: [URL]
    ) -> [URL] {
        guard let host = requestURL.host?.lowercased() else {
            return []
        }

        let queryPath = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "path" })?
            .value

        switch host {
        case "doc":
            let rawInput = queryPath ?? requestURL.path
            let pathVariants = decodedPathVariants(for: rawInput, includePercentDecoded: queryPath != nil)
            var candidates: [URL] = []

            for variant in pathVariants {
                var relativePath = variant
                while relativePath.hasPrefix("/") {
                    relativePath.removeFirst()
                }
                guard !relativePath.isEmpty else { continue }

                if let documentDirectory {
                    candidates.append(documentDirectory.appendingPathComponent(relativePath))
                }
                for folder in authorizedFolders {
                    candidates.append(folder.appendingPathComponent(relativePath))
                    let folderPrefix = folder.lastPathComponent + "/"
                    if relativePath.hasPrefix(folderPrefix) {
                        let stripped = String(relativePath.dropFirst(folderPrefix.count))
                        if !stripped.isEmpty {
                            candidates.append(folder.appendingPathComponent(stripped))
                        }
                    }
                }
            }
            return candidates

        case "abs":
            let rawInput = queryPath ?? requestURL.path
            let pathVariants = decodedPathVariants(for: rawInput, includePercentDecoded: queryPath != nil)
            var candidates: [URL] = []

            for variant in pathVariants {
                guard variant.hasPrefix("/"), variant.count > 1 else { continue }
                candidates.append(URL(fileURLWithPath: variant))
            }
            return candidates

        default:
            return []
        }
    }

    private func decodedPathVariants(for rawPath: String, includePercentDecoded: Bool) -> [String] {
        guard includePercentDecoded,
              let decoded = rawPath.removingPercentEncoding,
              decoded != rawPath else {
            return [rawPath]
        }
        return [rawPath, decoded]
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
            let canonical = root.standardizedFileURL.resolvingSymlinksInPath().path
            if seen.insert(canonical).inserted {
                result.append(canonical)
            }
        }
        return result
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

    static func supportedImageMIMEType(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "png":
            return "image/png"
        case "jpg", "jpeg":
            return "image/jpeg"
        case "gif":
            return "image/gif"
        case "webp":
            return "image/webp"
        case "svg":
            return "image/svg+xml"
        case "bmp":
            return "image/bmp"
        case "tif", "tiff":
            return "image/tiff"
        case "ico":
            return "image/x-icon"
        case "heic", "heif":
            return "image/heic"
        case "avif":
            return "image/avif"
        default:
            return nil
        }
    }
}
