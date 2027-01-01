import Combine
import Foundation
import UniformTypeIdentifiers

struct DocxTemplateDescriptor: Identifiable, Hashable {
    let id: String
    let displayName: String
    let fileURL: URL
    let summary: DocxTemplateSummary
}

enum DocxTemplateManagerError: LocalizedError {
    case unsupportedFileType
    case unreadableFile
    case macroEnabledTemplateNotAllowed
    case invalidTemplate(Error)

    var errorDescription: String? {
        switch self {
        case .unsupportedFileType:
            return "Please select a valid Word template (.docx or .dotx)."
        case .unreadableFile:
            return "Unable to read the selected template file."
        case .macroEnabledTemplateNotAllowed:
            return "Macro-enabled templates containing VBA code are not allowed for security reasons."
        case .invalidTemplate(let underlying):
            return "Invalid Master Template: \(underlying.localizedDescription)"
        }
    }
}

final class DocxTemplateManager: ObservableObject {
    static let shared = DocxTemplateManager()
    static let supportedExtensions: Set<String> = ["docx", "dotx"]

    static var supportedContentTypes: [UTType] {
        [
            UTType(filenameExtension: "docx"),
            UTType(filenameExtension: "dotx")
        ].compactMap { $0 }
    }

    let templatesDirectory: URL
    @Published private(set) var availableTemplates: [DocxTemplateDescriptor] = []

    init(templatesDirectory: URL? = nil) {
        if let templatesDirectory {
            self.templatesDirectory = templatesDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.templatesDirectory = appSupport
                .appendingPathComponent("MDHub", isDirectory: true)
                .appendingPathComponent("DocxTemplates", isDirectory: true)
        }
        self.availableTemplates = loadTemplates(in: self.templatesDirectory)
    }

    func ensureTemplatesDirectoryExists() {
        try? FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)
    }

    func refreshTemplates() {
        availableTemplates = loadTemplates(in: templatesDirectory)
    }

    func template(withID id: String) -> DocxTemplateDescriptor? {
        guard !id.isEmpty else { return nil }
        return availableTemplates.first(where: { $0.id == id })
    }

    @discardableResult
    func importTemplate(from sourceURL: URL) throws -> DocxTemplateDescriptor {
        let ext = sourceURL.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw DocxTemplateManagerError.unsupportedFileType
        }

        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let data: Data
        do {
            data = try Data(contentsOf: sourceURL)
        } catch {
            throw DocxTemplateManagerError.unreadableFile
        }

        let summary: DocxTemplateSummary
        do {
            let archive = try ZipArchive(data: data)
            if DocxTemplateInspector.containsMacroParts(in: archive) {
                throw DocxTemplateManagerError.macroEnabledTemplateNotAllowed
            }
            summary = try DocxTemplateInspector.inspect(archive: archive).summary
        } catch let error as DocxTemplateManagerError {
            throw error
        } catch {
            throw DocxTemplateManagerError.invalidTemplate(error)
        }

        ensureTemplatesDirectoryExists()
        let destinationURL = uniqueDestinationURL(for: sourceURL.lastPathComponent)
        try data.write(to: destinationURL, options: .atomic)
        refreshTemplates()

        return DocxTemplateDescriptor(
            id: destinationURL.lastPathComponent,
            displayName: Self.displayName(for: destinationURL),
            fileURL: destinationURL,
            summary: summary
        )
    }

    func deleteTemplate(id: String) throws {
        guard let target = availableTemplates.first(where: { $0.id == id }) else { return }
        try FileManager.default.removeItem(at: target.fileURL)
        refreshTemplates()
    }

    // MARK: - Helpers

    private func loadTemplates(in directory: URL) -> [DocxTemplateDescriptor] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let templateURLs = urls
            .filter { Self.supportedExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        return templateURLs.compactMap { url in
            guard let summary = try? DocxTemplateInspector.inspectSummary(at: url) else {
                return nil
            }
            return DocxTemplateDescriptor(
                id: url.lastPathComponent,
                displayName: Self.displayName(for: url),
                fileURL: url,
                summary: summary
            )
        }
    }

    private func uniqueDestinationURL(for fileName: String) -> URL {
        let fm = FileManager.default
        var candidate = templatesDirectory.appendingPathComponent(fileName)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        let base = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var index = 2
        while fm.fileExists(atPath: candidate.path) {
            let nextName = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            candidate = templatesDirectory.appendingPathComponent(nextName)
            index += 1
        }
        return candidate
    }

    private static func displayName(for url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }
}
