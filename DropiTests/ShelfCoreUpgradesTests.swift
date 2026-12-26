import AppKit
import Foundation
import Testing
@testable import Droptop

// MARK: - Named Shelves & Menu Bar Title Formatting

@Suite("Named Shelves and Menu Bar Title Formatting")
nonisolated struct NamedShelvesTests {
    nonisolated struct TitleNormalizationCase: Sendable, CustomTestStringConvertible {
        let label: String
        let rawInput: String?
        let shelfNumber: Int
        let expectedCustomTitle: String?
        let expectedDisplayTitle: String

        var testDescription: String { label }
    }

    nonisolated struct MenuBarTitleCase: Sendable, CustomTestStringConvertible {
        let label: String
        let customTitle: String?
        let shelfNumber: Int
        let summary: String
        let edge: String
        let expected: String

        var testDescription: String { label }
    }

    @Test(
        "Normalizes custom shelf titles by trimming whitespace and falling back to Shelf N when blank",
        arguments: [
            TitleNormalizationCase(
                label: "nil falls back to Shelf 1",
                rawInput: nil,
                shelfNumber: 1,
                expectedCustomTitle: nil,
                expectedDisplayTitle: "Shelf 1"
            ),
            TitleNormalizationCase(
                label: "Empty string clears custom title to nil",
                rawInput: "",
                shelfNumber: 2,
                expectedCustomTitle: nil,
                expectedDisplayTitle: "Shelf 2"
            ),
            TitleNormalizationCase(
                label: "Whitespace and newlines clear custom title to nil",
                rawInput: "  \t \n \r\n ",
                shelfNumber: 3,
                expectedCustomTitle: nil,
                expectedDisplayTitle: "Shelf 3"
            ),
            TitleNormalizationCase(
                label: "Trims leading and trailing whitespace around custom name",
                rawInput: "   Design Assets   ",
                shelfNumber: 4,
                expectedCustomTitle: "Design Assets",
                expectedDisplayTitle: "Design Assets"
            ),
            TitleNormalizationCase(
                label: "Collapses internal newlines to spaces for single-line header",
                rawInput: "  Release\nNotes  ",
                shelfNumber: 2,
                expectedCustomTitle: "Release Notes",
                expectedDisplayTitle: "Release Notes"
            )
        ]
    )
    func normalizesCustomTitleAndDisplayFallback(_ scenario: TitleNormalizationCase) {
        let normalized = ShelfTitleFormatter.normalizedCustomTitle(scenario.rawInput)
        let display = ShelfTitleFormatter.displayTitle(
            customTitle: scenario.rawInput,
            shelfNumber: scenario.shelfNumber
        )
        #expect(normalized == scenario.expectedCustomTitle)
        #expect(display == scenario.expectedDisplayTitle)
    }

    @Test(
        "Formats menu bar shelf entries using custom display title or Shelf N fallback",
        arguments: [
            MenuBarTitleCase(
                label: "Default fallback title with items on Right edge",
                customTitle: nil,
                shelfNumber: 1,
                summary: "3 Files",
                edge: "Right",
                expected: "Shelf 1 — 3 Files (Right)"
            ),
            MenuBarTitleCase(
                label: "Custom shelf name overrides automatic title",
                customTitle: "  Design Assets  ",
                shelfNumber: 2,
                summary: "2 Images",
                edge: "Left",
                expected: "Design Assets — 2 Images (Left)"
            ),
            MenuBarTitleCase(
                label: "Whitespace custom title falls back cleanly in menu bar",
                customTitle: "   ",
                shelfNumber: 3,
                summary: "Empty",
                edge: "Right",
                expected: "Shelf 3 — Empty (Right)"
            )
        ]
    )
    func formatsMenuBarTitle(_ scenario: MenuBarTitleCase) {
        let formatted = ShelfTitleFormatter.menuBarTitle(
            customTitle: scenario.customTitle,
            shelfNumber: scenario.shelfNumber,
            itemSummary: scenario.summary,
            edgeLabel: scenario.edge
        )
        #expect(formatted == scenario.expected)
    }

    @Test("ShelfStore preserves shelfNumber while committing, canceling, and clearing custom titles")
    @MainActor
    func shelfStoreInlineRenameLifecycle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LaplacesBox-NamedShelf-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ShelfStore(shelfNumber: 3, stagingRoot: tempDir)
        defer { store.cleanupStagingDirectory(synchronous: true) }

        #expect(store.shelfNumber == 3)
        #expect(store.customTitle == nil)
        #expect(store.defaultTitle == "Shelf 3")
        #expect(store.displayTitle == "Shelf 3")

        // Inline rename commit trims whitespace and preserves shelfNumber.
        store.beginRenaming()
        #expect(store.isRenaming == true)
        #expect(store.renameDraft == "")
        store.renameDraft = "  Q4 Deck  "
        store.commitRenaming()
        #expect(store.isRenaming == false)
        #expect(store.customTitle == "Q4 Deck")
        #expect(store.displayTitle == "Q4 Deck")
        #expect(store.shelfNumber == 3)

        // Inline rename cancel reverts draft without mutating previous title.
        store.beginRenaming()
        #expect(store.renameDraft == "Q4 Deck")
        store.renameDraft = "Temporary Unsaved Name"
        store.cancelRenaming()
        #expect(store.isRenaming == false)
        #expect(store.customTitle == "Q4 Deck")
        #expect(store.displayTitle == "Q4 Deck")

        // Committing whitespace clears back to nil and restores automatic "Shelf N" fallback.
        store.beginRenaming()
        store.renameDraft = "   \t\n  "
        store.commitRenaming()
        #expect(store.customTitle == nil)
        #expect(store.displayTitle == "Shelf 3")
        #expect(store.shelfNumber == 3)
    }
}

// MARK: - Removal Undo & Safe Deferred Staged-Copy Cleanup

@Suite("Shelf Removal Undo and Deferred Staged-Copy Cleanup")
@MainActor
struct ShelfRemovalUndoTests {
    private func makeIsolatedWorkspace() throws -> (baseDir: URL, stagingRoot: URL, userDir: URL) {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LaplacesBox-UndoTests-\(UUID().uuidString)", isDirectory: true)
        let stagingRoot = baseDir
            .appendingPathComponent("Droptop", isDirectory: true)
            .appendingPathComponent("Promises", isDirectory: true)
        let userDir = baseDir.appendingPathComponent("UserFiles", isDirectory: true)
        try ShelfStore.ensureStagingRootDirectory(at: stagingRoot)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        return (baseDir, stagingRoot, userDir)
    }

    private func stageTempFile(
        named filename: String,
        contents: String,
        in store: ShelfStore
    ) throws -> (batchDir: URL, fileURL: URL, item: ShelfItem) {
        let batchDir = store.stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try ShelfStore.ensurePrivateDirectory(at: batchDir)
        let fileURL = batchDir.appendingPathComponent(filename)
        try Data(contents.utf8).write(to: fileURL)
        let item = ShelfItem.fromFileURL(fileURL, isTemporaryCopy: true)
        return (batchDir, fileURL, item)
    }

    private func makeUserOwnedFile(
        named filename: String,
        contents: String,
        in userDir: URL
    ) throws -> (fileURL: URL, item: ShelfItem) {
        let fileURL = userDir.appendingPathComponent(filename)
        try Data(contents.utf8).write(to: fileURL)
        let item = ShelfItem.fromFileURL(fileURL, isTemporaryCopy: false)
        return (fileURL, item)
    }

    @Test("Multi-item removal restores items at exact original indices and preserves order")
    func multiItemRemovalRestoresAtOriginalIndices() throws {
        let workspace = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.baseDir) }

        let store = ShelfStore(shelfNumber: 1, stagingRoot: workspace.stagingRoot)
        defer { store.cleanupStagingDirectory(synchronous: true) }

        let items = (0..<5).map { idx in
            ShelfItem(kind: .text(plain: "Snippet \(idx)", rtfData: nil, title: "Item \(idx)"))
        }
        store.addMany(items)
        #expect(store.items.map(\.id) == items.map(\.id))

        let removedIDs: Set<UUID> = [items[1].id, items[3].id]
        store.removeByIDs(removedIDs, cleanupTemporaryFiles: true, recordUndo: true, synchronousCleanup: true)

        #expect(store.items.map(\.id) == [items[0].id, items[2].id, items[4].id])
        #expect(store.activeUndoBanner?.removedCount == 2)
        #expect(store.activeUndoBanner?.message == "Removed 2 items")
        #expect(store.canUndoRemoval == true)

        let restored = store.undoLastRemoval(synchronousCleanup: true)
        #expect(restored.map(\.id) == [items[1].id, items[3].id])
        #expect(store.items.map(\.id) == items.map(\.id))
        #expect(store.selectedIDs == removedIDs)
        #expect(store.activeUndoBanner == nil)
        #expect(store.canUndoRemoval == false)
    }

    @Test("Temporary staged copy survives while tombstoned and transfers ownership intact on Undo")
    func stagedCopySurvivesTombstoneAndRestoresIntact() throws {
        let workspace = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.baseDir) }

        let store = ShelfStore(shelfNumber: 1, stagingRoot: workspace.stagingRoot)
        defer { store.cleanupStagingDirectory(synchronous: true) }

        let staged = try stageTempFile(named: "Screenshot.png", contents: "png-payload-v1", in: store)
        #expect(store.add(staged.item) == true)

        let t0 = Date(timeIntervalSince1970: 1_000_000)
        store.remove(staged.item, now: t0, synchronousCleanup: true)

        // File must stay intact on disk while held by the pending undo tombstone.
        #expect(store.items.isEmpty)
        #expect(store.activeUndoBanner?.message == "Removed 1 item")
        #expect(FileManager.default.fileExists(atPath: staged.fileURL.path) == true)
        #expect(ShelfStore.isProtectedTombstoneURL(staged.fileURL) == true)

        // Undo verifies disk existence and transfers ownership back to the live item.
        let restored = store.undoLastRemoval(now: t0.addingTimeInterval(2), synchronousCleanup: true)
        #expect(restored.count == 1)
        #expect(restored.first?.id == staged.item.id)
        #expect(store.items.count == 1)
        #expect(FileManager.default.fileExists(atPath: staged.fileURL.path) == true)
        #expect(try Data(contentsOf: staged.fileURL) == Data("png-payload-v1".utf8))
        #expect(ShelfStore.isProtectedTombstoneURL(staged.fileURL) == false)

        // Subsequent removal followed by TTL expiration deletes the staged file and empty batch dir.
        store.remove(staged.item, now: t0.addingTimeInterval(5), synchronousCleanup: true)
        #expect(FileManager.default.fileExists(atPath: staged.fileURL.path) == true)

        let purged = store.purgeExpiredUndoHistory(
            now: t0.addingTimeInterval(5 + ShelfRemovalUndoPolicy.defaultExpirationTTL + 1),
            synchronous: true
        )
        #expect(purged == 1)
        #expect(FileManager.default.fileExists(atPath: staged.fileURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: staged.batchDir.path) == false)
    }

    @Test("Repeated removal releases each staged reference and preserves a pasted-back live copy")
    func sharedStagedReferencesBalance() throws {
        let workspace = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.baseDir) }
        let store = ShelfStore(shelfNumber: 1, stagingRoot: workspace.stagingRoot, undoMaxDepth: 1)
        defer { store.cleanupStagingDirectory(synchronous: true) }
        let staged = try stageTempFile(named: "Shared.txt", contents: "keep", in: store)
        let now = Date()
        for _ in 0..<2 {
            #expect(store.add(staged.item))
            store.remove(staged.item, now: now, synchronousCleanup: true)
        }
        #expect(try Data(contentsOf: staged.fileURL) == Data("keep".utf8))
        store.purgeUndoHistory(synchronous: true)
        #expect(!ShelfStore.isProtectedTombstoneURL(staged.fileURL))
        #expect(!FileManager.default.fileExists(atPath: staged.fileURL.path))

        let pasted = try stageTempFile(named: "Live.txt", contents: "live", in: store)
        #expect(store.add(pasted.item))
        store.remove(pasted.item, now: now)
        #expect(store.add(ShelfItem.fromFileURL(pasted.fileURL, isTemporaryCopy: true)))
        store.purgeExpiredUndoHistory(now: now.addingTimeInterval(60), synchronous: true)
        #expect(!ShelfStore.isProtectedTombstoneURL(pasted.fileURL))
        #expect(try Data(contentsOf: pasted.fileURL) == Data("live".utf8))
    }

    @Test("Eviction, expiration, and termination purge tombstoned temp files while never deleting user-owned originals")
    func evictionExpirationAndShutdownNeverDeleteUserOriginals() throws {
        let workspace = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.baseDir) }

        let store = ShelfStore(
            shelfNumber: 1,
            stagingRoot: workspace.stagingRoot,
            undoMaxDepth: 2,
            undoExpirationTTL: 10.0
        )
        defer { store.cleanupStagingDirectory(synchronous: true) }

        let userA = try makeUserOwnedFile(named: "Report.pdf", contents: "user-pdf", in: workspace.userDir)
        let userB = try makeUserOwnedFile(named: "Notes.md", contents: "user-md", in: workspace.userDir)
        let temp1 = try stageTempFile(named: "Temp1.png", contents: "t1", in: store)
        let temp2 = try stageTempFile(named: "Temp2.png", contents: "t2", in: store)
        let temp3 = try stageTempFile(named: "Temp3.png", contents: "t3", in: store)
        store.addMany([userA.item, temp1.item, temp2.item, temp3.item, userB.item])

        let t0 = Date(timeIntervalSince1970: 2_000_000)

        // Push 1 (contains both user-owned original and staged temp copy).
        store.removeByIDs([userA.item.id, temp1.item.id], now: t0, synchronousCleanup: true)
        // Push 2.
        store.remove(temp2.item, now: t0.addingTimeInterval(2), synchronousCleanup: true)
        #expect(FileManager.default.fileExists(atPath: temp1.fileURL.path) == true)
        #expect(FileManager.default.fileExists(atPath: temp2.fileURL.path) == true)
        #expect(FileManager.default.fileExists(atPath: userA.fileURL.path) == true)

        // Push 3 exceeds maxDepth (2) -> evicts Push 1: temp1 deleted, userA untouched!
        store.remove(temp3.item, now: t0.addingTimeInterval(4), synchronousCleanup: true)
        #expect(FileManager.default.fileExists(atPath: temp1.fileURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: userA.fileURL.path) == true)
        #expect(try Data(contentsOf: userA.fileURL) == Data("user-pdf".utf8))
        #expect(FileManager.default.fileExists(atPath: temp2.fileURL.path) == true)
        #expect(FileManager.default.fileExists(atPath: temp3.fileURL.path) == true)

        // Expire Push 2 (removed at t0+2, TTL=10 -> expired at t0+12.5) while Push 3 (t0+4) stays valid.
        let expiredCount = store.purgeExpiredUndoHistory(now: t0.addingTimeInterval(12.5), synchronous: true)
        #expect(expiredCount == 1)
        #expect(FileManager.default.fileExists(atPath: temp2.fileURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: temp3.fileURL.path) == true)

        // Remove userB and simulate app termination purge -> temp3 deleted, userB untouched!
        store.remove(userB.item, now: t0.addingTimeInterval(13), synchronousCleanup: true)
        store.purgeUndoHistory(synchronous: true)
        #expect(FileManager.default.fileExists(atPath: temp3.fileURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: userB.fileURL.path) == true)
        #expect(try Data(contentsOf: userB.fileURL) == Data("user-md".utf8))
    }

    @Test("Undo skips files deleted externally on disk rather than restoring broken items")
    func undoSkipsExternallyDeletedFiles() throws {
        let workspace = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.baseDir) }

        let store = ShelfStore(shelfNumber: 1, stagingRoot: workspace.stagingRoot)
        defer { store.cleanupStagingDirectory(synchronous: true) }

        let userFile = try makeUserOwnedFile(named: "Vanishing.txt", contents: "bye", in: workspace.userDir)
        let noteItem = ShelfItem(kind: .text(plain: "Still here", rtfData: nil, title: "Note"))
        store.addMany([userFile.item, noteItem])

        store.removeByIDs([userFile.item.id, noteItem.id], synchronousCleanup: true)
        try FileManager.default.removeItem(at: userFile.fileURL)

        let restored = store.undoLastRemoval(synchronousCleanup: true)
        #expect(restored.map(\.id) == [noteItem.id])
        #expect(store.items.map(\.id) == [noteItem.id])
    }

    @Test("ClosedShelvesUndoBuffer captures non-empty shelf metadata, protects staged copies across shelf close, and cleans up on expiration")
    func closedShelvesSnapshotCaptureRestoreAndCleanup() throws {
        let workspace = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.baseDir) }

        let store1 = ShelfStore(
            shelfNumber: 1,
            customTitle: "  Client Exports  ",
            assignedRandomTheme: .midnight,
            isPinned: true,
            stagingRoot: workspace.stagingRoot
        )
        let store2 = ShelfStore(shelfNumber: 2, stagingRoot: workspace.stagingRoot)

        let tempFile = try stageTempFile(named: "Mockup.png", contents: "mockup-bytes", in: store1)
        let userFile = try makeUserOwnedFile(named: "Contract.pdf", contents: "contract-bytes", in: workspace.userDir)
        store1.addMany([tempFile.item, userFile.item])
        // store2 stays intentionally empty to confirm empty shelves are ignored.

        let buffer = ClosedShelvesUndoBuffer(
            maxDepth: 3,
            expirationTTL: 60.0,
            onPurgeTemporaryFiles: { files, synchronous in
                ShelfStore.unregisterProtectedTombstoneFiles(files)
                ShelfStore.deleteTombstonedTemporaryFiles(files, synchronous: synchronous)
            }
        )
        defer { buffer.purgeAll(synchronousCleanup: true) }

        let snapshot1 = ClosedShelfSnapshot(
            id: store1.id,
            shelfNumber: store1.shelfNumber,
            customTitle: store1.customTitle,
            colorVariation: store1.colorVariation,
            assignedRandomTheme: store1.assignedRandomTheme,
            isPinned: store1.isPinned,
            isAutoHidden: true,
            isDockedToEdge: true,
            dockedEdge: .left,
            displayID: 42,
            expandedFrame: NSRect(x: 8, y: 120, width: 282, height: 240),
            items: store1.items,
            sourceStagingDirectory: store1.stagingDirectory
        )
        let emptySnapshot2 = ClosedShelfSnapshot(
            id: store2.id,
            shelfNumber: store2.shelfNumber,
            customTitle: store2.customTitle,
            colorVariation: store2.colorVariation,
            assignedRandomTheme: nil,
            isPinned: false,
            isAutoHidden: false,
            isDockedToEdge: true,
            dockedEdge: .right,
            displayID: 42,
            expandedFrame: NSRect(x: 1150, y: 120, width: 282, height: 204),
            items: store2.items,
            sourceStagingDirectory: store2.stagingDirectory
        )

        let t0 = Date(timeIntervalSince1970: 3_000_000)
        let pushed = try #require(buffer.push(shelves: [snapshot1, emptySnapshot2], now: t0, synchronousCleanup: true))
        ShelfStore.registerProtectedTombstoneFiles(pushed.tombstonedTemporaryFiles)

        #expect(pushed.shelves.count == 1)
        #expect(buffer.hasPendingUndo(now: t0.addingTimeInterval(5)) == true)

        // Closing store1 preserves the tombstoned staged copy while removing store2's empty dir.
        store1.clearAll(recordUndo: false, synchronousCleanup: true)
        store1.cleanupStagingDirectory(synchronous: true)
        store2.cleanupStagingDirectory(synchronous: true)
        #expect(FileManager.default.fileExists(atPath: tempFile.fileURL.path) == true)
        #expect(FileManager.default.fileExists(atPath: userFile.fileURL.path) == true)
        #expect(FileManager.default.fileExists(atPath: store2.stagingDirectory.path) == false)

        // Popping for Undo returns exact metadata and items.
        let popped = try #require(buffer.popLatestForUndo(now: t0.addingTimeInterval(10), synchronousCleanup: true))
        let restoredMeta = try #require(popped.shelves.first)
        #expect(restoredMeta.id == store1.id)
        #expect(restoredMeta.shelfNumber == 1)
        #expect(restoredMeta.customTitle == "Client Exports")
        #expect(restoredMeta.displayTitle == "Client Exports")
        #expect(restoredMeta.assignedRandomTheme == .midnight)
        #expect(restoredMeta.isPinned == true)
        #expect(restoredMeta.isAutoHidden == true)
        #expect(restoredMeta.isDockedToEdge == true)
        #expect(restoredMeta.dockedEdge == .left)
        #expect(restoredMeta.displayID == 42)
        #expect(restoredMeta.items.map(\.id) == [tempFile.item.id, userFile.item.id])
        #expect(buffer.hasPendingUndo(now: t0.addingTimeInterval(10)) == false)
        #expect(FileManager.default.fileExists(atPath: tempFile.fileURL.path) == true)

        // Re-push and verify expiration deletes tempFile + empty staging dir while preserving userFile.
        let pushedAgain = try #require(buffer.push(shelves: [restoredMeta], now: t0.addingTimeInterval(15), synchronousCleanup: true))
        #expect(pushedAgain.shelves.count == 1)
        // Protection was still held from initial push (count == 1), so expiration drops it to 0 and deletes disk file.
        let expired = buffer.purgeExpired(now: t0.addingTimeInterval(15 + 61), synchronousCleanup: true)
        #expect(expired == 1)
        #expect(buffer.hasPendingUndo(now: t0.addingTimeInterval(15 + 61)) == false)
        #expect(FileManager.default.fileExists(atPath: tempFile.fileURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: store1.stagingDirectory.path) == false)
        #expect(FileManager.default.fileExists(atPath: userFile.fileURL.path) == true)
        #expect(try Data(contentsOf: userFile.fileURL) == Data("contract-bytes".utf8))
    }

    @Test("Unmodified Delete command removes selection, falling back to highlighted or sole item")
    func deleteCommandResolutionAndExecution() throws {
        let workspace = try makeIsolatedWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.baseDir) }

        let store = ShelfStore(shelfNumber: 1, stagingRoot: workspace.stagingRoot)
        defer { store.cleanupStagingDirectory(synchronous: true) }

        let first = ShelfItem(kind: .text(plain: "Alpha", rtfData: nil, title: "Alpha"))
        let second = ShelfItem(kind: .text(plain: "Beta", rtfData: nil, title: "Beta"))
        let third = ShelfItem(kind: .text(plain: "Gamma", rtfData: nil, title: "Gamma"))
        store.addMany([first, second, third])

        // No selection and no highlight on multi-item shelf -> no-op.
        #expect(store.itemIDsForDeleteCommand().isEmpty)
        #expect(store.removeSelectionOrFocusedItem(synchronousCleanup: true) == false)

        // Highlighted item without selection -> removes highlighted item and records undo.
        store.highlightedItemID = second.id
        #expect(store.removeSelectionOrFocusedItem(synchronousCleanup: true) == true)
        #expect(store.items.map(\.id) == [first.id, third.id])
        #expect(store.canUndoRemoval == true)

        // Explicit selection takes precedence over highlight.
        store.highlightedItemID = third.id
        store.selectedIDs = [first.id]
        #expect(store.removeSelectionOrFocusedItem(synchronousCleanup: true) == true)
        #expect(store.items.map(\.id) == [third.id])

        // Sole remaining item without selection or highlight -> removes sole item.
        store.highlightedItemID = nil
        store.deselectAll()
        #expect(store.removeSelectionOrFocusedItem(synchronousCleanup: true) == true)
        #expect(store.items.isEmpty)
    }
}

// MARK: - Shelf Keyboard Shortcut Resolution & Inline-Rename Guard

@Suite("Shelf Keyboard Shortcut Resolution")
nonisolated struct ShelfKeyboardShortcutTests {
    nonisolated struct ShortcutCase: Sendable, CustomTestStringConvertible {
        let label: String
        let keyCode: UInt16
        let characters: String?
        let modifiers: ShelfKeyboardModifiers
        let isRepeat: Bool
        let expected: ShelfKeyboardCommand

        var testDescription: String { label }
    }

    @Test(
        "Resolves standard shelf shortcuts and preserves Space, Escape, and arrows when not editing text",
        arguments: [
            ShortcutCase(
                label: "Backspace deletes selection",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeDelete,
                characters: "\u{7F}",
                modifiers: [],
                isRepeat: false,
                expected: .deleteSelection
            ),
            ShortcutCase(
                label: "Forward Delete deletes selection",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeForwardDelete,
                characters: nil,
                modifiers: [],
                isRepeat: false,
                expected: .deleteSelection
            ),
            ShortcutCase(
                label: "Command-A selects all",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeA,
                characters: "a",
                modifiers: .command,
                isRepeat: false,
                expected: .selectAll
            ),
            ShortcutCase(
                label: "Command-C copies selection or all",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeC,
                characters: "c",
                modifiers: .command,
                isRepeat: false,
                expected: .copy
            ),
            ShortcutCase(
                label: "Command-V pastes from clipboard",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeV,
                characters: "v",
                modifiers: .command,
                isRepeat: false,
                expected: .paste
            ),
            ShortcutCase(
                label: "Command-Z triggers shelf undo",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeZ,
                characters: "z",
                modifiers: .command,
                isRepeat: false,
                expected: .undo
            ),
            ShortcutCase(
                label: "Space triggers Quick Look",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeSpace,
                characters: " ",
                modifiers: [],
                isRepeat: false,
                expected: .quickLook
            ),
            ShortcutCase(
                label: "Repeated Space is ignored without flickering Quick Look",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeSpace,
                characters: " ",
                modifiers: [],
                isRepeat: true,
                expected: .ignoreRepeat
            ),
            ShortcutCase(
                label: "Escape resolves to escape command",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeEscape,
                characters: "\u{1B}",
                modifiers: [],
                isRepeat: false,
                expected: .escape
            ),
            ShortcutCase(
                label: "Up arrow navigates backward",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeUpArrow,
                characters: nil,
                modifiers: [],
                isRepeat: false,
                expected: .navigateSelection(delta: -1)
            ),
            ShortcutCase(
                label: "Left arrow navigates backward",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeLeftArrow,
                characters: nil,
                modifiers: [],
                isRepeat: false,
                expected: .navigateSelection(delta: -1)
            ),
            ShortcutCase(
                label: "Down arrow navigates forward",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeDownArrow,
                characters: nil,
                modifiers: [],
                isRepeat: false,
                expected: .navigateSelection(delta: 1)
            ),
            ShortcutCase(
                label: "Right arrow navigates forward",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeRightArrow,
                characters: nil,
                modifiers: [],
                isRepeat: false,
                expected: .navigateSelection(delta: 1)
            ),
            ShortcutCase(
                label: "Shift-Command-Z does not accidentally trigger shelf undo",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeZ,
                characters: "z",
                modifiers: [.command, .shift],
                isRepeat: false,
                expected: .unhandled
            ),
            ShortcutCase(
                label: "Command-Delete does not trigger unmodified delete",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeDelete,
                characters: "\u{7F}",
                modifiers: .command,
                isRepeat: false,
                expected: .unhandled
            )
        ]
    )
    func resolvesActiveShelfShortcuts(_ scenario: ShortcutCase) {
        let resolved = ShelfKeyboardShortcutResolver.resolve(
            keyCode: scenario.keyCode,
            charactersIgnoringModifiers: scenario.characters,
            modifiers: scenario.modifiers,
            isRepeat: scenario.isRepeat,
            isRenamingShelf: false,
            isFieldEditorActive: false
        )
        #expect(resolved == scenario.expected)
    }

    @Test(
        "Passes every shortcut straight through to the text editor while inline renaming or field editor is active",
        arguments: [
            ShortcutCase(
                label: "Backspace during rename",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeDelete,
                characters: "\u{7F}",
                modifiers: [],
                isRepeat: false,
                expected: .passThroughToTextEditor
            ),
            ShortcutCase(
                label: "Forward Delete during rename",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeForwardDelete,
                characters: nil,
                modifiers: [],
                isRepeat: false,
                expected: .passThroughToTextEditor
            ),
            ShortcutCase(
                label: "Command-A during rename",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeA,
                characters: "a",
                modifiers: .command,
                isRepeat: false,
                expected: .passThroughToTextEditor
            ),
            ShortcutCase(
                label: "Command-C during rename",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeC,
                characters: "c",
                modifiers: .command,
                isRepeat: false,
                expected: .passThroughToTextEditor
            ),
            ShortcutCase(
                label: "Command-V during rename",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeV,
                characters: "v",
                modifiers: .command,
                isRepeat: false,
                expected: .passThroughToTextEditor
            ),
            ShortcutCase(
                label: "Command-Z during rename",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeZ,
                characters: "z",
                modifiers: .command,
                isRepeat: false,
                expected: .passThroughToTextEditor
            ),
            ShortcutCase(
                label: "Return during rename",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeReturn,
                characters: "\r",
                modifiers: [],
                isRepeat: false,
                expected: .passThroughToTextEditor
            ),
            ShortcutCase(
                label: "Escape during rename",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeEscape,
                characters: "\u{1B}",
                modifiers: [],
                isRepeat: false,
                expected: .passThroughToTextEditor
            ),
            ShortcutCase(
                label: "Space during rename",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeSpace,
                characters: " ",
                modifiers: [],
                isRepeat: false,
                expected: .passThroughToTextEditor
            ),
            ShortcutCase(
                label: "Arrow key during rename",
                keyCode: ShelfKeyboardShortcutResolver.keyCodeLeftArrow,
                characters: nil,
                modifiers: [],
                isRepeat: false,
                expected: .passThroughToTextEditor
            )
        ]
    )
    func passesAllKeysThroughWhileRenamingOrEditing(_ scenario: ShortcutCase) {
        let whileRenaming = ShelfKeyboardShortcutResolver.resolve(
            keyCode: scenario.keyCode,
            charactersIgnoringModifiers: scenario.characters,
            modifiers: scenario.modifiers,
            isRepeat: scenario.isRepeat,
            isRenamingShelf: true,
            isFieldEditorActive: false
        )
        let whileFieldEditorActive = ShelfKeyboardShortcutResolver.resolve(
            keyCode: scenario.keyCode,
            charactersIgnoringModifiers: scenario.characters,
            modifiers: scenario.modifiers,
            isRepeat: scenario.isRepeat,
            isRenamingShelf: false,
            isFieldEditorActive: true
        )
        #expect(whileRenaming == .passThroughToTextEditor)
        #expect(whileFieldEditorActive == .passThroughToTextEditor)
    }
}
