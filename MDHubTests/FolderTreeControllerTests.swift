import XCTest
import Combine
@testable import MDHub

@MainActor
final class FolderTreeControllerTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MDHubFolderTreeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
        try super.tearDownWithError()
    }

    func testFiltersHiddenFilesSortsFoldersFirstNaturallyAndTreatsPackagesAsLeaves() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: tempRoot.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try Data("ds".utf8).write(to: tempRoot.appendingPathComponent(".DS_Store"))
        try fm.createDirectory(at: tempRoot.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tempRoot.appendingPathComponent("Demo.xcodeproj"), withIntermediateDirectories: true)
        try Data("z".utf8).write(to: tempRoot.appendingPathComponent("zeta.md"))
        try Data("10".utf8).write(to: tempRoot.appendingPathComponent("Note 10.md"))
        try Data("2".utf8).write(to: tempRoot.appendingPathComponent("Note 2.md"))
        try Data("enc".utf8).write(to: tempRoot.appendingPathComponent("secret.mdenc"))

        let controller = FolderTreeController()
        controller.setRootFolder(tempRoot)

        XCTAssertEqual(controller.rootURL, tempRoot.standardizedFileURL)
        let names = controller.rootNodes.map(\.name)
        XCTAssertEqual(
            names,
            ["docs", "Demo.xcodeproj", "Note 2.md", "Note 10.md", "secret.mdenc", "zeta.md"]
        )

        let docsNode = controller.rootNodes[0]
        XCTAssertTrue(docsNode.isDirectory)
        XCTAssertFalse(docsNode.isExpanded)
        XCTAssertNil(docsNode.children)
        XCTAssertEqual(docsNode.fileKind, .other)

        let packageNode = controller.rootNodes[1]
        XCTAssertFalse(packageNode.isDirectory)
        XCTAssertNil(packageNode.children)

        XCTAssertEqual(controller.rootNodes[2].fileKind, .markdownOrText)
        XCTAssertEqual(controller.rootNodes[4].fileKind, .encryptedNote)
    }

    func testLazyExpansionAndSymlinkCycleSafety() throws {
        let fm = FileManager.default
        let dirA = tempRoot.appendingPathComponent("a", isDirectory: true)
        let dirB = dirA.appendingPathComponent("b", isDirectory: true)
        let deepFile = dirB.appendingPathComponent("deep.md")
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("# Deep".utf8).write(to: deepFile)

        let loopLink = dirA.appendingPathComponent("loop")
        try fm.createSymbolicLink(at: loopLink, withDestinationURL: tempRoot)

        let controller = FolderTreeController()
        controller.setRootFolder(tempRoot)

        let initialA = try XCTUnwrap(controller.rootNodes.first { $0.name == "a" })
        XCTAssertTrue(initialA.isDirectory)
        XCTAssertFalse(initialA.isExpanded)
        XCTAssertNil(initialA.children)

        controller.toggleExpansion(for: dirA)
        XCTAssertTrue(controller.isExpanded(dirA))

        let expandedA = try XCTUnwrap(controller.rootNodes.first { $0.name == "a" })
        XCTAssertTrue(expandedA.isExpanded)
        let childrenA = try XCTUnwrap(expandedA.children)
        let nodeB = try XCTUnwrap(childrenA.first { $0.name == "b" })
        XCTAssertFalse(nodeB.isExpanded)
        XCTAssertNil(nodeB.children)

        // Attempting to expand a symlink pointing back to root must not recurse infinitely.
        controller.toggleExpansion(for: loopLink)
        let expandedAAgain = try XCTUnwrap(controller.rootNodes.first { $0.name == "a" })
        let loopNode = try XCTUnwrap(expandedAAgain.children?.first { $0.name == "loop" })
        XCTAssertTrue(loopNode.children?.isEmpty ?? true)

        // Collapse a and reveal deep.md: full ancestor chain should expand.
        controller.toggleExpansion(for: dirA)
        XCTAssertFalse(controller.isExpanded(dirA))

        controller.expandToReveal(fileURL: deepFile)
        XCTAssertTrue(controller.isExpanded(dirA))
        XCTAssertTrue(controller.isExpanded(dirB))

        let revealedA = try XCTUnwrap(controller.rootNodes.first { $0.name == "a" })
        let revealedB = try XCTUnwrap(revealedA.children?.first { $0.name == "b" })
        XCTAssertEqual(revealedB.children?.map(\.name), ["deep.md"])
    }

    func testCreateNoteSubfolderRenameCollisionValidationAndTrash() throws {
        let controller = FolderTreeController()
        controller.setRootFolder(tempRoot)

        let noteURL = try controller.createPlainNote(named: "meeting", in: tempRoot, initialText: "# Meeting")
        XCTAssertEqual(noteURL.lastPathComponent, "meeting.md")
        XCTAssertEqual(try String(contentsOf: noteURL, encoding: .utf8), "# Meeting")
        XCTAssertTrue(controller.rootNodes.contains { $0.name == "meeting.md" })

        XCTAssertThrowsError(try controller.createPlainNote(named: "meeting", in: tempRoot)) { error in
            XCTAssertEqual(error as? FolderTreeError, .itemAlreadyExists("meeting.md"))
        }

        let projectsURL = try controller.createSubfolder(named: "projects", in: tempRoot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectsURL.path))
        XCTAssertThrowsError(try controller.createSubfolder(named: "projects", in: tempRoot)) { error in
            XCTAssertEqual(error as? FolderTreeError, .itemAlreadyExists("projects"))
        }

        let nestedURL = try controller.createSubfolder(named: "nested", in: projectsURL)
        controller.expandToReveal(fileURL: nestedURL.appendingPathComponent("placeholder.md"))
        XCTAssertTrue(controller.isExpanded(projectsURL))
        XCTAssertTrue(controller.isExpanded(nestedURL))

        for badName in ["", "   ", ".", "..", "a/b", "../escape", "bad\0name"] {
            XCTAssertThrowsError(try controller.createPlainNote(named: badName, in: tempRoot), "Expected invalidName for \(badName.debugDescription)") { error in
                XCTAssertEqual(error as? FolderTreeError, .invalidName)
            }
            XCTAssertThrowsError(try controller.createSubfolder(named: badName, in: tempRoot), "Expected invalidName for \(badName.debugDescription)") { error in
                XCTAssertEqual(error as? FolderTreeError, .invalidName)
            }
            XCTAssertThrowsError(try controller.renameItem(at: noteURL, to: badName), "Expected invalidName for \(badName.debugDescription)") { error in
                XCTAssertEqual(error as? FolderTreeError, .invalidName)
            }
        }

        let outsideDir = tempRoot.deletingLastPathComponent()
        XCTAssertThrowsError(try controller.createPlainNote(named: "x", in: outsideDir)) { error in
            XCTAssertEqual(error as? FolderTreeError, .outsideWorkspace)
        }
        XCTAssertThrowsError(try controller.createSubfolder(named: "x", in: outsideDir)) { error in
            XCTAssertEqual(error as? FolderTreeError, .outsideWorkspace)
        }
        XCTAssertThrowsError(try controller.renameItem(at: outsideDir, to: "y")) { error in
            XCTAssertEqual(error as? FolderTreeError, .outsideWorkspace)
        }
        XCTAssertThrowsError(try controller.moveItemToTrash(at: outsideDir)) { error in
            XCTAssertEqual(error as? FolderTreeError, .outsideWorkspace)
        }

        // Rename collision check.
        let otherNoteURL = try controller.createPlainNote(named: "other", in: tempRoot)
        XCTAssertThrowsError(try controller.renameItem(at: otherNoteURL, to: "meeting.md")) { error in
            XCTAssertEqual(error as? FolderTreeError, .itemAlreadyExists("meeting.md"))
        }

        // Renaming an expanded folder moves it on disk and migrates expandedDirectories.
        let renamedProjectsURL = try controller.renameItem(at: projectsURL, to: "archive")
        XCTAssertEqual(renamedProjectsURL.lastPathComponent, "archive")
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedProjectsURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: projectsURL.path))
        XCTAssertFalse(controller.isExpanded(projectsURL))
        XCTAssertFalse(controller.isExpanded(nestedURL))
        XCTAssertTrue(controller.isExpanded(renamedProjectsURL))
        XCTAssertTrue(controller.isExpanded(renamedProjectsURL.appendingPathComponent("nested")))

        // Trashing removes item from directory and tree.
        try controller.moveItemToTrash(at: noteURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: noteURL.path))
        XCTAssertFalse(controller.rootNodes.contains { $0.name == "meeting.md" })
    }

    func testLiveFileSystemWatcherRefreshesOnExternalWriteAndDelete() throws {
        let notesDir = tempRoot.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)

        let controller = FolderTreeController()
        controller.setRootFolder(tempRoot)
        controller.toggleExpansion(for: notesDir)
        XCTAssertTrue(controller.isExpanded(notesDir))

        var cancellables = Set<AnyCancellable>()
        let addedExpectation = expectation(description: "External file appears via live watcher")
        var didFulfillAdded = false
        let externalFile = tempRoot.appendingPathComponent("external.md")

        controller.$rootNodes
            .sink { nodes in
                if !didFulfillAdded && nodes.contains(where: { $0.name == "external.md" }) {
                    didFulfillAdded = true
                    addedExpectation.fulfill()
                }
            }
            .store(in: &cancellables)

        try Data("# External".utf8).write(to: externalFile)
        wait(for: [addedExpectation], timeout: 2.0)
        XCTAssertTrue(controller.isExpanded(notesDir))

        let deletedExpectation = expectation(description: "External file deletion reflected via live watcher")
        var didFulfillDeleted = false

        controller.$rootNodes
            .sink { nodes in
                if !didFulfillDeleted && !nodes.contains(where: { $0.name == "external.md" }) {
                    didFulfillDeleted = true
                    deletedExpectation.fulfill()
                }
            }
            .store(in: &cancellables)

        try FileManager.default.removeItem(at: externalFile)
        wait(for: [deletedExpectation], timeout: 2.0)
        XCTAssertTrue(controller.isExpanded(notesDir))
    }
}
