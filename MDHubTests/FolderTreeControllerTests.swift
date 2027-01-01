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

        // Case-only rename on case-insensitive APFS updates both disk name and tree node.
        let caseRenamedNoteURL = try controller.renameItem(at: noteURL, to: "Meeting.md")
        XCTAssertEqual(caseRenamedNoteURL.lastPathComponent, "Meeting.md")
        XCTAssertTrue(controller.rootNodes.contains { $0.name == "Meeting.md" })
        let diskNames = try FileManager.default.contentsOfDirectory(atPath: tempRoot.path)
        XCTAssertTrue(diskNames.contains("Meeting.md"))

        // Renaming an expanded folder moves it on disk and migrates expandedDirectories.
        let renamedProjectsURL = try controller.renameItem(at: projectsURL, to: "archive")
        XCTAssertEqual(renamedProjectsURL.lastPathComponent, "archive")
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedProjectsURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: projectsURL.path))
        XCTAssertFalse(controller.isExpanded(projectsURL))
        XCTAssertFalse(controller.isExpanded(nestedURL))
        XCTAssertTrue(controller.isExpanded(renamedProjectsURL))
        XCTAssertTrue(controller.isExpanded(renamedProjectsURL.appendingPathComponent("nested")))

        // Case-only rename of an expanded folder migrates expandedDirectories cleanly.
        let caseRenamedFolderURL = try controller.renameItem(at: renamedProjectsURL, to: "Archive")
        XCTAssertEqual(caseRenamedFolderURL.lastPathComponent, "Archive")
        XCTAssertFalse(controller.isExpanded(renamedProjectsURL))
        XCTAssertTrue(controller.isExpanded(caseRenamedFolderURL))
        XCTAssertTrue(controller.isExpanded(caseRenamedFolderURL.appendingPathComponent("nested")))
        let rootEntryNamesAfterFolderRename = try FileManager.default.contentsOfDirectory(atPath: tempRoot.path)
        XCTAssertTrue(rootEntryNamesAfterFolderRename.contains("Archive"))

        // Trashing removes item from directory and tree.
        try controller.moveItemToTrash(at: caseRenamedNoteURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: caseRenamedNoteURL.path))
        XCTAssertFalse(controller.rootNodes.contains { $0.name == "Meeting.md" })
    }

    func testCanonicalAndNonCanonicalPathsShareConsistentState() throws {
        let fm = FileManager.default
        let realRoot = tempRoot.appendingPathComponent("real-workspace", isDirectory: true)
        let aliasRoot = tempRoot.appendingPathComponent("alias-workspace", isDirectory: true)
        let nestedDir = realRoot.appendingPathComponent("docs", isDirectory: true)
        let deepFile = nestedDir.appendingPathComponent("guide.md")
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try Data("# Guide".utf8).write(to: deepFile)
        try fm.createSymbolicLink(at: aliasRoot, withDestinationURL: realRoot)

        let controller = FolderTreeController()
        controller.setRootFolder(aliasRoot)

        let canonicalDocs = realRoot.resolvingSymlinksInPath().appendingPathComponent("docs")
        let aliasDocs = aliasRoot.appendingPathComponent("docs")
        XCTAssertNotEqual(canonicalDocs.path, aliasDocs.path)

        controller.toggleExpansion(for: canonicalDocs)
        XCTAssertTrue(controller.isExpanded(aliasDocs))
        XCTAssertTrue(controller.isExpanded(canonicalDocs))
        let docsNode = try XCTUnwrap(controller.rootNodes.first { $0.name == "docs" })
        XCTAssertTrue(docsNode.isExpanded)
        XCTAssertEqual(docsNode.children?.map(\.name), ["guide.md"])

        let renamedDocs = try controller.renameItem(at: canonicalDocs, to: "guides")
        XCTAssertEqual(renamedDocs.path, aliasRoot.appendingPathComponent("guides").standardizedFileURL.path)
        XCTAssertFalse(controller.isExpanded(aliasDocs))
        XCTAssertTrue(controller.isExpanded(renamedDocs))
        XCTAssertTrue(controller.isExpanded(realRoot.resolvingSymlinksInPath().appendingPathComponent("guides")))

        let canonicalGuide = realRoot.resolvingSymlinksInPath().appendingPathComponent("guides/guide.md")
        try controller.moveItemToTrash(at: canonicalGuide)
        XCTAssertFalse(fm.fileExists(atPath: canonicalGuide.path))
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

    func testLiveFileSystemWatcherReopensAfterDirectoryReplacement() throws {
        let fm = FileManager.default
        let workspaceRoot = tempRoot.appendingPathComponent("replaceable-root", isDirectory: true)
        let movedAsideRoot = tempRoot.appendingPathComponent("moved-aside-root", isDirectory: true)
        try fm.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)

        let controller = FolderTreeController()
        controller.setRootFolder(workspaceRoot)

        var cancellables = Set<AnyCancellable>()
        let replacedExpectation = expectation(description: "Watcher reopens after root directory replacement")
        var didFulfillReplaced = false

        controller.$rootNodes
            .sink { nodes in
                if !didFulfillReplaced && nodes.contains(where: { $0.name == "reborn.md" }) {
                    didFulfillReplaced = true
                    replacedExpectation.fulfill()
                }
            }
            .store(in: &cancellables)

        // Atomically move original root aside and recreate a new directory (new inode) at the same path.
        try fm.moveItem(at: workspaceRoot, to: movedAsideRoot)
        try fm.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)

        // Wait briefly for the .rename event's debounced refresh to re-attach the watcher to the new inode.
        let settleExpectation = expectation(description: "Allow watcher to re-attach to new inode")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            settleExpectation.fulfill()
        }
        wait(for: [settleExpectation], timeout: 1.0)

        try Data("# Reborn".utf8).write(to: workspaceRoot.appendingPathComponent("reborn.md"))
        wait(for: [replacedExpectation], timeout: 2.0)
    }

    func testRenameHardLinkToDistinctExistingFilenameThrowsWithoutDeletingTarget() throws {
        let fm = FileManager.default
        let linkA = tempRoot.appendingPathComponent("linkA.md")
        let linkB = tempRoot.appendingPathComponent("linkB.md")
        try Data("# Shared Inode".utf8).write(to: linkA)
        try fm.linkItem(at: linkA, to: linkB)

        let controller = FolderTreeController()
        controller.setRootFolder(tempRoot)

        XCTAssertThrowsError(try controller.renameItem(at: linkA, to: "linkB.md")) { error in
            XCTAssertEqual(error as? FolderTreeError, .itemAlreadyExists("linkB.md"))
        }

        XCTAssertTrue(fm.fileExists(atPath: linkA.path))
        XCTAssertTrue(fm.fileExists(atPath: linkB.path))
        XCTAssertEqual(try String(contentsOf: linkB, encoding: .utf8), "# Shared Inode")
    }
}
