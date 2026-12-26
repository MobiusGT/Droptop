import CoreGraphics
import Foundation
import Testing
@testable import Droptop

// MARK: - Recent Filing Folders (MRU, Deduplication, Cap 8, Demo Mode & Disambiguation)

@Suite("Recent Filing Folders Policy and Persistence")
nonisolated struct RecentFilingFoldersTests {
    @Test("Maintains MRU order, deduplicates trailing slashes, and caps at 8 folders")
    func recentFoldersMRUDeduplicationAndCap() {
        var paths: [String] = []
        for idx in 1...10 {
            paths = ShelfRecentFoldersPolicy.recording("/tmp/Folder\(idx)/", into: paths)
        }

        #expect(paths.count == ShelfRecentFoldersPolicy.maxRecentFolders)
        #expect(paths.count == 8)
        #expect(paths.first == "/tmp/Folder10")
        #expect(paths.last == "/tmp/Folder3")
        #expect(!paths.contains("/tmp/Folder1"))
        #expect(!paths.contains("/tmp/Folder2"))

        // Re-recording an existing folder promotes it to MRU index 0 without creating duplicates.
        let promoted = ShelfRecentFoldersPolicy.recording("  /tmp/Folder5///  ", into: paths)
        #expect(promoted.count == 8)
        #expect(promoted.first == "/tmp/Folder5")
        #expect(promoted.filter { $0 == "/tmp/Folder5" }.count == 1)
        #expect(promoted[1] == "/tmp/Folder10")

        // Blank inputs do not corrupt existing entries.
        let unchanged = ShelfRecentFoldersPolicy.recording("   \n\t  ", into: promoted)
        #expect(unchanged == promoted)
    }

    @Test("Disambiguates duplicate folder basenames with abbreviated parent paths while keeping unique names concise")
    func disambiguatesDuplicateBasenames() {
        let home = "/Users/alex"
        let rawPaths = [
            "/Users/alex/Downloads",
            "/Users/alex/Work/Assets",
            "/Users/alex/Personal/Assets",
            "/Volumes/External/assets",
            "/Users/alex/Missing/Assets"
        ]
        let existing: Set<String> = [
            "/Users/alex/Downloads",
            "/Users/alex/Work/Assets",
            "/Users/alex/Personal/Assets",
            "/Volumes/External/assets"
        ]

        let entries = ShelfRecentFoldersPolicy.displayEntries(
            for: rawPaths,
            homeDirectoryPath: home,
            directoryExists: { existing.contains($0) }
        )

        #expect(entries.count == 4)

        #expect(entries[0].folderName == "Downloads")
        #expect(entries[0].disambiguatedParentPath == nil)
        #expect(entries[0].menuTitle == "Downloads")

        #expect(entries[1].folderName == "Assets")
        #expect(entries[1].disambiguatedParentPath == "~/Work")
        #expect(entries[1].menuTitle == "Assets — ~/Work")

        #expect(entries[2].folderName == "Assets")
        #expect(entries[2].disambiguatedParentPath == "~/Personal")
        #expect(entries[2].menuTitle == "Assets — ~/Personal")

        #expect(entries[3].folderName == "assets")
        #expect(entries[3].disambiguatedParentPath == "/Volumes/External")
        #expect(entries[3].menuTitle == "assets — /Volumes/External")
    }

    @Test("Persists normalized recent folders to UserDefaults and suppresses writes in --demo-mode")
    func persistenceAndDemoModeSuppression() throws {
        let suiteName = "LaplacesBox-RecentFolders-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AppSettings.resolveRecentFilingFolderPaths(in: defaults).isEmpty)

        // Demo mode must never mutate UserDefaults.
        let demoNormalized = AppSettings.saveRecentFilingFolderPaths(
            ["/tmp/DemoA/", "/tmp/DemoB"],
            to: defaults,
            isDemoMode: true
        )
        #expect(demoNormalized == ["/tmp/DemoA", "/tmp/DemoB"])
        #expect(AppSettings.resolveRecentFilingFolderPaths(in: defaults).isEmpty)

        // Normal persistence normalizes, deduplicates, and caps at 8.
        let raw = [
            "/tmp/Alpha/",
            "/tmp/Beta",
            "/tmp/Alpha",
            "/tmp/Gamma",
            "/tmp/Delta",
            "/tmp/Epsilon",
            "/tmp/Zeta",
            "/tmp/Eta",
            "/tmp/Theta",
            "/tmp/Iota"
        ]
        let saved = AppSettings.saveRecentFilingFolderPaths(raw, to: defaults, isDemoMode: false)
        #expect(saved.count == 8)
        #expect(saved.first == "/tmp/Alpha")
        #expect(saved.last == "/tmp/Theta")
        #expect(AppSettings.resolveRecentFilingFolderPaths(in: defaults) == saved)

        // Subsequent demo-mode save leaves previously persisted folders untouched.
        _ = AppSettings.saveRecentFilingFolderPaths(["/tmp/OnlyDemo"], to: defaults, isDemoMode: true)
        #expect(AppSettings.resolveRecentFilingFolderPaths(in: defaults) == saved)
    }
}

// MARK: - Collision-Safe Destination Naming & Open With Ordering

@Suite("Collision-Safe Filing URLs and Open With Application Ordering")
nonisolated struct FilingNamingAndOpenWithTests {
    nonisolated struct CollisionCase: Sendable, CustomTestStringConvertible {
        let label: String
        let sourceName: String
        let isDirectory: Bool
        let existingNames: Set<String>
        let expectedName: String

        var testDescription: String { label }
    }

    @Test(
        "Generates collision-safe destination names without overwriting existing entries",
        arguments: [
            CollisionCase(
                label: "Unused filename keeps original name",
                sourceName: "Report.pdf",
                isDirectory: false,
                existingNames: [],
                expectedName: "Report.pdf"
            ),
            CollisionCase(
                label: "First file collision appends 2 before extension",
                sourceName: "Report.pdf",
                isDirectory: false,
                existingNames: ["Report.pdf"],
                expectedName: "Report 2.pdf"
            ),
            CollisionCase(
                label: "Repeated file collisions increment sequentially",
                sourceName: "Report.pdf",
                isDirectory: false,
                existingNames: ["Report.pdf", "Report 2.pdf"],
                expectedName: "Report 3.pdf"
            ),
            CollisionCase(
                label: "Extensionless file appends numeric suffix directly",
                sourceName: "README",
                isDirectory: false,
                existingNames: ["README", "README 2"],
                expectedName: "README 3"
            ),
            CollisionCase(
                label: "Dotfile keeps leading dot and appends numeric suffix",
                sourceName: ".gitignore",
                isDirectory: false,
                existingNames: [".gitignore"],
                expectedName: ".gitignore 2"
            ),
            CollisionCase(
                label: "Folder collision appends numeric suffix",
                sourceName: "Designs",
                isDirectory: true,
                existingNames: ["Designs"],
                expectedName: "Designs 2"
            ),
            CollisionCase(
                label: "Folder with dots in name does not split version suffix",
                sourceName: "Release v1.2",
                isDirectory: true,
                existingNames: ["Release v1.2"],
                expectedName: "Release v1.2 2"
            )
        ]
    )
    func collisionSafeDestinationNaming(_ scenario: CollisionCase) {
        let destDir = URL(fileURLWithPath: "/tmp/DestDir", isDirectory: true)
        let resolved = ShelfFilingPolicy.collisionSafeDestinationURL(
            forSourceName: scenario.sourceName,
            isDirectory: scenario.isDirectory,
            in: destDir,
            fileExists: { scenario.existingNames.contains($0.lastPathComponent) }
        )
        #expect(resolved.lastPathComponent == scenario.expectedName)
    }

    @Test("Pins default app first as '<App Name> (Default)', deduplicates, and sorts remaining apps alphabetically")
    func openWithApplicationOrdering() {
        let preview = URL(fileURLWithPath: "/System/Applications/Preview.app")
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        let acrobat = URL(fileURLWithPath: "/Applications/Adobe Acrobat.app")
        let chrome = URL(fileURLWithPath: "/Applications/Google Chrome.app")

        let ordered = ShelfOpenWithPolicy.orderedApplications(
            compatibleAppURLs: [safari, preview, chrome, acrobat, safari],
            defaultAppURL: preview
        )

        #expect(ordered.map(\.menuTitle) == [
            "Preview (Default)",
            "Adobe Acrobat",
            "Google Chrome",
            "Safari"
        ])
        #expect(ordered.first?.isDefault == true)
        #expect(ordered.dropFirst().allSatisfy { !$0.isDefault })

        let empty = ShelfOpenWithPolicy.orderedApplications(compatibleAppURLs: [], defaultAppURL: nil)
        #expect(empty.isEmpty)
    }
}

// MARK: - Copy to… / Move to… Filesystem Execution & StagedFileOwnership Safety

@Suite("Right-Click Copy to and Move to Execution")
@MainActor
struct ShelfFilingExecutionTests {
    private func makeIsolatedWorkspace() throws -> (baseDir: URL, stagingRoot: URL, sourceDir: URL, destDir: URL) {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LaplacesBox-FilingTests-\(UUID().uuidString)", isDirectory: true)
        let stagingRoot = baseDir
            .appendingPathComponent("Droptop", isDirectory: true)
            .appendingPathComponent("Promises", isDirectory: true)
        let sourceDir = baseDir.appendingPathComponent("Source", isDirectory: true)
        let destDir = baseDir.appendingPathComponent("Destination", isDirectory: true)
        try ShelfStore.ensureStagingRootDirectory(at: stagingRoot)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        return (baseDir, stagingRoot, sourceDir, destDir)
    }

    @Test("Copy to… copies with collision safety and keeps both source file and shelf item intact")
    func copyToPreservesOriginalAndShelfItemWithCollisionSafety() throws {
        let ws = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: ws.baseDir) }

        let store = ShelfStore(shelfNumber: 1, stagingRoot: ws.stagingRoot)
        defer { store.cleanupStagingDirectory(synchronous: true) }

        let sourceFile = ws.sourceDir.appendingPathComponent("Report.pdf")
        try Data("v2-content".utf8).write(to: sourceFile)

        // Pre-populate an existing Report.pdf in destination to verify zero silent overwrite.
        let existingDest = ws.destDir.appendingPathComponent("Report.pdf")
        try Data("existing-v1".utf8).write(to: existingDest)

        let item = ShelfItem.fromFileURL(sourceFile, isTemporaryCopy: false)
        store.add(item)

        let outcome = store.fileItems(
            ids: [item.id],
            to: ws.destDir,
            operation: .copy,
            synchronousCleanup: true
        )

        #expect(outcome.filedItemIDs == [item.id])
        #expect(outcome.failedItemIDs.isEmpty)
        #expect(outcome.shouldRemoveFromShelfIDs.isEmpty)
        #expect(outcome.destinationURLs.map(\.lastPathComponent) == ["Report 2.pdf"])

        // Existing destination file, original source file, and shelf item all remain intact.
        #expect(try Data(contentsOf: existingDest) == Data("existing-v1".utf8))
        #expect(try Data(contentsOf: ws.destDir.appendingPathComponent("Report 2.pdf")) == Data("v2-content".utf8))
        #expect(FileManager.default.fileExists(atPath: sourceFile.path))
        #expect(store.items.map(\.id) == [item.id])
    }

    @Test("Move files the selected link without moving its target or replacing a dangling link")
    func movePreservesLinkTarget() throws {
        let ws = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: ws.baseDir) }
        let original = ws.sourceDir.appendingPathComponent("Original.txt")
        let link = ws.sourceDir.appendingPathComponent("Shortcut.txt")
        let existing = ws.destDir.appendingPathComponent("Shortcut.txt")
        try Data("original".utf8).write(to: original)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        try FileManager.default.createSymbolicLink(atPath: existing.path, withDestinationPath: "missing")
        let item = ShelfItem.fromFileURL(link)
        let outcome = ShelfFilingPolicy.execute(
            operation: .move, items: [try #require(item.filingItemDescriptor)], to: ws.destDir
        )
        let moved = try #require(outcome.destinationURLs.first)
        #expect(moved.lastPathComponent == "Shortcut 2.txt")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: existing.path) == "missing")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: moved.path) == original.path)
        #expect(try Data(contentsOf: original) == Data("original".utf8))
    }

    @Test("Move to… moves user-owned files, handles multi-selection, skips non-files, and removes moved items from shelf")
    func moveToMultiSelectionAndNonFileSkipping() throws {
        let ws = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: ws.baseDir) }

        let store = ShelfStore(shelfNumber: 1, stagingRoot: ws.stagingRoot)
        defer { store.cleanupStagingDirectory(synchronous: true) }

        let subA = ws.sourceDir.appendingPathComponent("A", isDirectory: true)
        let subB = ws.sourceDir.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)

        let fileA = subA.appendingPathComponent("Notes.txt")
        let fileB = subB.appendingPathComponent("Notes.txt")
        let untouchedFile = ws.sourceDir.appendingPathComponent("Stay.txt")
        try Data("from-A".utf8).write(to: fileA)
        try Data("from-B".utf8).write(to: fileB)
        try Data("stay".utf8).write(to: untouchedFile)

        let itemA = ShelfItem.fromFileURL(fileA, isTemporaryCopy: false)
        let snippet = ShelfItem(kind: .text(plain: "Inline snippet", rtfData: nil, title: "Snippet"))
        let itemB = ShelfItem.fromFileURL(fileB, isTemporaryCopy: false)
        let itemStay = ShelfItem.fromFileURL(untouchedFile, isTemporaryCopy: false)
        store.addMany([itemA, snippet, itemB, itemStay])

        // Active multi-selection includes itemA, snippet, and itemB (not itemStay).
        store.selectedIDs = [itemA.id, snippet.id, itemB.id]

        let resolvedTargets = store.filingTargetItems(forClickedItem: itemA)
        #expect(resolvedTargets.map(\.id) == [itemA.id, itemB.id])

        // Clicking an unselected row targets only that single row.
        let singleTargets = store.filingTargetItems(forClickedItem: itemStay)
        #expect(singleTargets.map(\.id) == [itemStay.id])

        let outcome = store.fileItems(
            ids: store.selectedIDs,
            to: ws.destDir,
            operation: .move,
            synchronousCleanup: true
        )

        #expect(outcome.filedItemIDs == [itemA.id, itemB.id])
        #expect(outcome.skippedItemIDs == [snippet.id])
        #expect(outcome.failedItemIDs.isEmpty)
        #expect(outcome.destinationURLs.map(\.lastPathComponent) == ["Notes.txt", "Notes 2.txt"])

        #expect(!FileManager.default.fileExists(atPath: fileA.path))
        #expect(!FileManager.default.fileExists(atPath: fileB.path))
        #expect(FileManager.default.fileExists(atPath: untouchedFile.path))
        #expect(try Data(contentsOf: ws.destDir.appendingPathComponent("Notes.txt")) == Data("from-A".utf8))
        #expect(try Data(contentsOf: ws.destDir.appendingPathComponent("Notes 2.txt")) == Data("from-B".utf8))

        // Successfully moved files are removed from shelf; snippet & unselected file remain.
        #expect(store.items.map(\.id) == [snippet.id, itemStay.id])
        #expect(store.canUndoRemoval == false)
    }

    @Test("Move to… copies temporary staged file safely to destination, removes shelf item, and cleans staging dir")
    func moveToTemporaryStagedCopyCopiesAndCleansSafely() throws {
        let ws = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: ws.baseDir) }

        let store = ShelfStore(shelfNumber: 1, stagingRoot: ws.stagingRoot)
        defer { store.cleanupStagingDirectory(synchronous: true) }

        let batchDir = store.stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try ShelfStore.ensurePrivateDirectory(at: batchDir)
        let stagedFile = batchDir.appendingPathComponent("Shot.png")
        try Data("staged-png-bytes".utf8).write(to: stagedFile)

        let stagedItem = ShelfItem.fromFileURL(stagedFile, isTemporaryCopy: true)
        store.add(stagedItem)

        // First: Copy to… keeps the staged copy and shelf item intact.
        let copyOutcome = store.fileItems(
            ids: [stagedItem.id],
            to: ws.destDir,
            operation: .copy,
            synchronousCleanup: true
        )
        #expect(copyOutcome.filedItemIDs == [stagedItem.id])
        #expect(store.items.map(\.id) == [stagedItem.id])
        #expect(FileManager.default.fileExists(atPath: stagedFile.path))
        #expect(FileManager.default.fileExists(atPath: ws.destDir.appendingPathComponent("Shot.png").path))

        // Second: Move to… writes collision-safe Shot 2.png, removes from shelf, and cleans staging batch.
        let moveOutcome = store.fileItems(
            ids: [stagedItem.id],
            to: ws.destDir,
            operation: .move,
            synchronousCleanup: true
        )
        #expect(moveOutcome.filedItemIDs == [stagedItem.id])
        #expect(moveOutcome.destinationURLs.map(\.lastPathComponent) == ["Shot 2.png"])
        #expect(try Data(contentsOf: ws.destDir.appendingPathComponent("Shot 2.png")) == Data("staged-png-bytes".utf8))
        #expect(store.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: stagedFile.path))
        #expect(!FileManager.default.fileExists(atPath: batchDir.path))
    }

    @Test("Guards against moving a folder into itself or a descendant and moving a file onto its own parent")
    func folderContainmentAndSameParentMoveGuards() throws {
        let ws = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: ws.baseDir) }

        let store = ShelfStore(shelfNumber: 1, stagingRoot: ws.stagingRoot)
        defer { store.cleanupStagingDirectory(synchronous: true) }

        let folder = ws.sourceDir.appendingPathComponent("Project", isDirectory: true)
        let childFolder = folder.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: childFolder, withIntermediateDirectories: true)

        let folderItem = ShelfItem.fromFileURL(folder, isTemporaryCopy: false)
        let sameParentFile = ws.destDir.appendingPathComponent("AlreadyHere.txt")
        try Data("original".utf8).write(to: sameParentFile)
        let sameParentItem = ShelfItem.fromFileURL(sameParentFile, isTemporaryCopy: false)
        store.addMany([folderItem, sameParentItem])

        // Moving folder into its own descendant fails cleanly and leaves folder intact on shelf.
        let badOutcome = store.fileItems(
            ids: [folderItem.id],
            to: childFolder,
            operation: .move,
            synchronousCleanup: true
        )
        #expect(badOutcome.filedItemIDs.isEmpty)
        #expect(badOutcome.failedItemIDs == [folderItem.id])
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(store.items.contains(where: { $0.id == folderItem.id }))

        // Moving a user-owned file into the directory it already inhabits keeps the file untouched without renaming.
        let sameParentOutcome = store.fileItems(
            ids: [sameParentItem.id],
            to: ws.destDir,
            operation: .move,
            synchronousCleanup: true
        )
        #expect(sameParentOutcome.filedItemIDs == [sameParentItem.id])
        #expect(FileManager.default.fileExists(atPath: sameParentFile.path))
        #expect(!FileManager.default.fileExists(atPath: ws.destDir.appendingPathComponent("AlreadyHere 2.txt").path))
        #expect(!store.items.contains(where: { $0.id == sameParentItem.id }))
    }
}

// MARK: - In-Shelf Reorder Policy & ShelfStore Reordering

@Suite("In-Shelf Reorder Index Math and ShelfStore Reordering")
nonisolated struct ShelfReorderPolicyTests {
    nonisolated struct ReorderCase: Sendable, CustomTestStringConvertible {
        let label: String
        let initial: [String]
        let moving: Set<String>
        let insertionIndex: Int
        let expected: [String]
        let shouldChange: Bool

        var testDescription: String { label }
    }

    @Test(
        "Computes exact reordered arrays for single-item, multi-item, boundary, and no-op moves",
        arguments: [
            ReorderCase(
                label: "Single item move down by one slot",
                initial: ["A", "B", "C", "D"],
                moving: ["A"],
                insertionIndex: 2,
                expected: ["B", "A", "C", "D"],
                shouldChange: true
            ),
            ReorderCase(
                label: "Single item move down to end",
                initial: ["A", "B", "C", "D"],
                moving: ["A"],
                insertionIndex: 4,
                expected: ["B", "C", "D", "A"],
                shouldChange: true
            ),
            ReorderCase(
                label: "Single item move up to start",
                initial: ["A", "B", "C", "D"],
                moving: ["C"],
                insertionIndex: 0,
                expected: ["C", "A", "B", "D"],
                shouldChange: true
            ),
            ReorderCase(
                label: "Contiguous multi-item move down preserves relative order",
                initial: ["A", "B", "C", "D"],
                moving: ["A", "B"],
                insertionIndex: 3,
                expected: ["C", "A", "B", "D"],
                shouldChange: true
            ),
            ReorderCase(
                label: "Non-contiguous multi-item move into middle preserves relative order",
                initial: ["A", "B", "C", "D", "E"],
                moving: ["A", "D"],
                insertionIndex: 2,
                expected: ["B", "A", "D", "C", "E"],
                shouldChange: true
            ),
            ReorderCase(
                label: "Non-contiguous multi-item move right before second moving item",
                initial: ["A", "B", "C", "D", "E"],
                moving: ["A", "D"],
                insertionIndex: 3,
                expected: ["B", "C", "A", "D", "E"],
                shouldChange: true
            ),
            ReorderCase(
                label: "Negative insertion index clamps to 0",
                initial: ["A", "B", "C"],
                moving: ["C"],
                insertionIndex: -10,
                expected: ["C", "A", "B"],
                shouldChange: true
            ),
            ReorderCase(
                label: "Out-of-bounds insertion index clamps to count",
                initial: ["A", "B", "C"],
                moving: ["A"],
                insertionIndex: 99,
                expected: ["B", "C", "A"],
                shouldChange: true
            ),
            ReorderCase(
                label: "Dropping before own slot is a no-op",
                initial: ["A", "B", "C"],
                moving: ["B"],
                insertionIndex: 1,
                expected: ["A", "B", "C"],
                shouldChange: false
            ),
            ReorderCase(
                label: "Dropping immediately after own slot is a no-op",
                initial: ["A", "B", "C"],
                moving: ["B"],
                insertionIndex: 2,
                expected: ["A", "B", "C"],
                shouldChange: false
            ),
            ReorderCase(
                label: "Moving all items is always a no-op",
                initial: ["A", "B", "C"],
                moving: ["A", "B", "C"],
                insertionIndex: 0,
                expected: ["A", "B", "C"],
                shouldChange: false
            )
        ]
    )
    func pureReorderIndexMath(_ scenario: ReorderCase) {
        let actual = ShelfReorderPolicy.reorderedIDs(
            scenario.initial,
            movingIDs: scenario.moving,
            toInsertionIndex: scenario.insertionIndex
        )
        #expect(actual == scenario.expected)
        #expect(
            ShelfReorderPolicy.wouldChangeOrder(
                scenario.initial,
                movingIDs: scenario.moving,
                toInsertionIndex: scenario.insertionIndex
            ) == scenario.shouldChange
        )
    }

    @Test("Computes pointer insertion gap index accurately for AppKit bottom-up and SwiftUI top-down coordinates")
    func pointerYInsertionIndexMapping() {
        // AppKit window coordinates: row 0 is at top (largest Y), row 2 at bottom (smallest Y).
        let appKitMidYs: [CGFloat] = [200, 150, 100]
        #expect(ShelfReorderPolicy.insertionIndex(forPointerY: 220, rowMidYs: appKitMidYs, isYIncreasingDownward: false) == 0)
        #expect(ShelfReorderPolicy.insertionIndex(forPointerY: 175, rowMidYs: appKitMidYs, isYIncreasingDownward: false) == 1)
        #expect(ShelfReorderPolicy.insertionIndex(forPointerY: 125, rowMidYs: appKitMidYs, isYIncreasingDownward: false) == 2)
        #expect(ShelfReorderPolicy.insertionIndex(forPointerY: 80, rowMidYs: appKitMidYs, isYIncreasingDownward: false) == 3)

        // SwiftUI top-down coordinates: row 0 is at top (smallest Y), row 2 at bottom (largest Y).
        let topDownMidYs: [CGFloat] = [25, 75, 125]
        #expect(ShelfReorderPolicy.insertionIndex(forPointerY: 10, rowMidYs: topDownMidYs, isYIncreasingDownward: true) == 0)
        #expect(ShelfReorderPolicy.insertionIndex(forPointerY: 50, rowMidYs: topDownMidYs, isYIncreasingDownward: true) == 1)
        #expect(ShelfReorderPolicy.insertionIndex(forPointerY: 100, rowMidYs: topDownMidYs, isYIncreasingDownward: true) == 2)
        #expect(ShelfReorderPolicy.insertionIndex(forPointerY: 140, rowMidYs: topDownMidYs, isYIncreasingDownward: true) == 3)
    }

    @Test("ShelfStore reorderItems and moveItem update order while preserving selection and custom title")
    @MainActor
    func shelfStoreReorderAndStepMovesPreserveState() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LaplacesBox-ReorderStore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ShelfStore(shelfNumber: 2, customTitle: "Release Kit", stagingRoot: tempDir)
        defer { store.cleanupStagingDirectory(synchronous: true) }

        let a = ShelfItem(kind: .text(plain: "Alpha", rtfData: nil, title: "Alpha"))
        let b = ShelfItem(kind: .text(plain: "Beta", rtfData: nil, title: "Beta"))
        let c = ShelfItem(kind: .text(plain: "Gamma", rtfData: nil, title: "Gamma"))
        let d = ShelfItem(kind: .text(plain: "Delta", rtfData: nil, title: "Delta"))
        store.addMany([a, b, c, d])
        store.selectedIDs = [a.id, c.id]

        // Multi-item drag reorder preserves custom title and selection set.
        let didReorder = store.reorderItems(ids: [a.id, c.id], toIndex: 4)
        #expect(didReorder == true)
        #expect(store.items.map(\.id) == [b.id, d.id, a.id, c.id])
        #expect(store.selectedIDs == [a.id, c.id])
        #expect(store.customTitle == "Release Kit")
        #expect(store.displayTitle == "Release Kit")

        // No-op drag returns false.
        #expect(store.reorderItems(ids: [b.id], toIndex: 0) == false)

        // Accessible step moves obey upper/lower boundaries.
        #expect(store.moveItem(id: b.id, direction: .up) == false)
        #expect(store.moveItem(id: c.id, direction: .down) == false)
        #expect(store.moveItem(id: c.id, direction: .up) == true)
        #expect(store.items.map(\.id) == [b.id, d.id, c.id, a.id])
        #expect(store.moveItem(id: b.id, direction: .down) == true)
        #expect(store.items.map(\.id) == [d.id, b.id, c.id, a.id])
        #expect(store.selectedIDs == [a.id, c.id])
        #expect(store.customTitle == "Release Kit")

        // Bounded move capability checks match indices.
        #expect(ShelfReorderPolicy.canMove(itemIndex: 0, itemCount: 4, direction: .up) == false)
        #expect(ShelfReorderPolicy.canMove(itemIndex: 0, itemCount: 4, direction: .down) == true)
        #expect(ShelfReorderPolicy.canMove(itemIndex: 3, itemCount: 4, direction: .up) == true)
        #expect(ShelfReorderPolicy.canMove(itemIndex: 3, itemCount: 4, direction: .down) == false)
        #expect(ShelfReorderPolicy.canMove(itemIndex: 0, itemCount: 1, direction: .down) == false)
    }
}

// MARK: - VoiceOver Accessibility Formatting

@Suite("VoiceOver Label and Description Formatting")
nonisolated struct ShelfAccessibilityFormattingTests {
    nonisolated struct RowLabelCase: Sendable, CustomTestStringConvertible {
        let label: String
        let displayName: String
        let subtitle: String
        let kindLabel: String
        let isSelected: Bool
        let expected: String

        var testDescription: String { label }
    }

    @Test(
        "Formats concise VoiceOver row labels with kind, size/detail, and selection state",
        arguments: [
            RowLabelCase(
                label: "Unselected file with byte size",
                displayName: "Q4-Report.pdf",
                subtitle: "2.4 MB",
                kindLabel: "File",
                isSelected: false,
                expected: "Q4-Report.pdf, File, 2.4 MB"
            ),
            RowLabelCase(
                label: "Selected file includes Selected state",
                displayName: "Q4-Report.pdf",
                subtitle: "2.4 MB",
                kindLabel: "File",
                isSelected: true,
                expected: "Q4-Report.pdf, File, 2.4 MB, Selected"
            ),
            RowLabelCase(
                label: "Folder avoids redundant 'Folder, Folder' repetition",
                displayName: "Assets",
                subtitle: "Folder",
                kindLabel: "Folder",
                isSelected: false,
                expected: "Assets, Folder"
            ),
            RowLabelCase(
                label: "Folder with item count keeps count and Selected state",
                displayName: "Assets",
                subtitle: "4 items",
                kindLabel: "Folder",
                isSelected: true,
                expected: "Assets, Folder, 4 items, Selected"
            ),
            RowLabelCase(
                label: "Web link announces host subtitle",
                displayName: "Apple",
                subtitle: "apple.com",
                kindLabel: "Web link",
                isSelected: false,
                expected: "Apple, Web link, apple.com"
            )
        ]
    )
    func formatsVoiceOverRowLabel(_ scenario: RowLabelCase) {
        let actual = ShelfAccessibilityFormatter.rowLabel(
            displayName: scenario.displayName,
            subtitle: scenario.subtitle,
            kindLabel: scenario.kindLabel,
            isSelected: scenario.isSelected
        )
        #expect(actual == scenario.expected)
    }

    @Test("Formats AutoHideTabView, header, and drag pill VoiceOver descriptions accurately")
    func formatsAutoHideTabHeaderAndDragPillDescriptions() {
        #expect(
            ShelfAccessibilityFormatter.autoHideTabLabel(displayTitle: "Design Assets", itemCount: 0)
                == "Design Assets, empty, docked"
        )
        #expect(
            ShelfAccessibilityFormatter.autoHideTabLabel(displayTitle: "Shelf 1", itemCount: 1)
                == "Shelf 1, 1 item, docked"
        )
        #expect(
            ShelfAccessibilityFormatter.autoHideTabLabel(displayTitle: "Release Kit", itemCount: 5)
                == "Release Kit, 5 items, docked"
        )

        #expect(
            ShelfAccessibilityFormatter.shelfHeaderLabel(displayTitle: "Shelf 2", itemCount: 3)
                == "Shelf 2, 3 items"
        )
        #expect(
            ShelfAccessibilityFormatter.dragPillLabel(itemCount: 1, isPartialSelection: false)
                == "Drag 1 item"
        )
        #expect(
            ShelfAccessibilityFormatter.dragPillLabel(itemCount: 4, isPartialSelection: false)
                == "Drag all 4 items"
        )
        #expect(
            ShelfAccessibilityFormatter.dragPillLabel(itemCount: 2, isPartialSelection: true)
                == "Drag 2 selected items"
        )
        #expect(!ShelfAccessibilityFormatter.rowHint(canOpen: true).isEmpty)
        #expect(!ShelfAccessibilityFormatter.rowHint(canOpen: false).isEmpty)
        #expect(!ShelfAccessibilityFormatter.autoHideTabHint.isEmpty)
    }
}
