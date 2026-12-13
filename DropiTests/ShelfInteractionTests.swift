import AppKit
import Foundation
import Testing
@testable import Droptop

// MARK: - Auto-Hide UserDefaults Migration & Fallback

@Suite("Auto-Hide Tab Style Migration and Fallback")
nonisolated struct AutoHideMigrationTests {
    nonisolated struct RawStyleResolutionCase: Sendable, CustomTestStringConvertible {
        let label: String
        let rawValue: String?
        let expected: AutoHideTabStyle

        var testDescription: String { label }
    }

    nonisolated struct DefaultsMigrationCase: Sendable, CustomTestStringConvertible {
        let label: String
        let storedStyle: String?
        let storedLegacyPretty: Bool?
        let expected: AutoHideTabStyle

        var testDescription: String { label }
    }

    @Test(
        "Resolves persisted auto-hide raw strings including legacy Standard and unknown fallbacks",
        arguments: [
            RawStyleResolutionCase(label: "nil defaults to Handle Bar", rawValue: nil, expected: .minimalColor),
            RawStyleResolutionCase(label: "Legacy capitalized Standard falls back", rawValue: "Standard", expected: .minimalColor),
            RawStyleResolutionCase(label: "Legacy lowercase standard falls back", rawValue: "standard", expected: .minimalColor),
            RawStyleResolutionCase(label: "Empty string falls back", rawValue: "", expected: .minimalColor),
            RawStyleResolutionCase(label: "Unknown legacy string falls back", rawValue: "pillCompact", expected: .minimalColor),
            RawStyleResolutionCase(label: "Valid fileIcons style", rawValue: "fileIcons", expected: .fileIcons),
            RawStyleResolutionCase(label: "Valid shelfNumber style", rawValue: "shelfNumber", expected: .shelfNumber),
            RawStyleResolutionCase(label: "Valid minimalColor style", rawValue: "minimalColor", expected: .minimalColor)
        ]
    )
    func resolvesRawAutoHideTabStyle(_ scenario: RawStyleResolutionCase) {
        let resolved = AutoHideTabStyle.resolved(from: scenario.rawValue)
        #expect(resolved == scenario.expected)
    }

    @Test(
        "Migrates auto-hide UserDefaults preferences in isolated ephemeral suites",
        arguments: [
            DefaultsMigrationCase(
                label: "Fresh defaults resolves to Handle Bar (.minimalColor)",
                storedStyle: nil,
                storedLegacyPretty: nil,
                expected: .minimalColor
            ),
            DefaultsMigrationCase(
                label: "Legacy capitalized Standard migrates to Handle Bar",
                storedStyle: "Standard",
                storedLegacyPretty: nil,
                expected: .minimalColor
            ),
            DefaultsMigrationCase(
                label: "Legacy lowercase standard migrates to Handle Bar",
                storedStyle: "standard",
                storedLegacyPretty: nil,
                expected: .minimalColor
            ),
            DefaultsMigrationCase(
                label: "Unknown stored style falls back to Handle Bar",
                storedStyle: "floatingPill",
                storedLegacyPretty: nil,
                expected: .minimalColor
            ),
            DefaultsMigrationCase(
                label: "Legacy prettyAutoHideTab=false overrides fileIcons to Handle Bar",
                storedStyle: "fileIcons",
                storedLegacyPretty: false,
                expected: .minimalColor
            ),
            DefaultsMigrationCase(
                label: "Legacy prettyAutoHideTab=false overrides shelfNumber to Handle Bar",
                storedStyle: "shelfNumber",
                storedLegacyPretty: false,
                expected: .minimalColor
            ),
            DefaultsMigrationCase(
                label: "Legacy prettyAutoHideTab=true preserves fileIcons",
                storedStyle: "fileIcons",
                storedLegacyPretty: true,
                expected: .fileIcons
            ),
            DefaultsMigrationCase(
                label: "Legacy prettyAutoHideTab=true preserves shelfNumber",
                storedStyle: "shelfNumber",
                storedLegacyPretty: true,
                expected: .shelfNumber
            ),
            DefaultsMigrationCase(
                label: "Direct fileIcons preference is preserved",
                storedStyle: "fileIcons",
                storedLegacyPretty: nil,
                expected: .fileIcons
            ),
            DefaultsMigrationCase(
                label: "Direct shelfNumber preference is preserved",
                storedStyle: "shelfNumber",
                storedLegacyPretty: nil,
                expected: .shelfNumber
            ),
            DefaultsMigrationCase(
                label: "Direct minimalColor preference is preserved",
                storedStyle: "minimalColor",
                storedLegacyPretty: nil,
                expected: .minimalColor
            )
        ]
    )
    func migratesUserDefaultsAutoHideTabStyle(_ scenario: DefaultsMigrationCase) throws {
        let suiteName = "com.local.Droptop.AutoHideMigration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        if let storedStyle = scenario.storedStyle {
            defaults.set(storedStyle, forKey: "autoHideTabStyle")
        }
        if let storedLegacyPretty = scenario.storedLegacyPretty {
            defaults.set(storedLegacyPretty, forKey: "prettyAutoHideTab")
        }

        let resolved = AppSettings.resolveAutoHideTabStyle(in: defaults)
        #expect(resolved == scenario.expected)
    }
}

// MARK: - Shelf Auto-Close & Pin State Machine

@Suite("Shelf Auto-Close and Pin State Machine")
nonisolated struct ShelfAutoCloseStateMachineTests {
    nonisolated struct EvaluationCase: Sendable, CustomTestStringConvertible {
        let label: String
        let itemCount: Int
        let isPinned: Bool
        let autoCloseEnabled: Bool
        let isTemporaryForDrag: Bool
        let expected: ShelfAutoCloseDecision

        var testDescription: String { label }
    }

    @Test(
        "Evaluates auto-close decision across item count, Pin toggle, setting, and temporary drag state",
        arguments: [
            EvaluationCase(
                label: "Empty unpinned shelf dismisses when auto-close is enabled",
                itemCount: 0,
                isPinned: false,
                autoCloseEnabled: true,
                isTemporaryForDrag: false,
                expected: .dismissShelf
            ),
            EvaluationCase(
                label: "Empty pinned shelf stays open",
                itemCount: 0,
                isPinned: true,
                autoCloseEnabled: true,
                isTemporaryForDrag: false,
                expected: .keepOpen
            ),
            EvaluationCase(
                label: "Empty unpinned shelf stays open when auto-close setting is disabled",
                itemCount: 0,
                isPinned: false,
                autoCloseEnabled: false,
                isTemporaryForDrag: false,
                expected: .keepOpen
            ),
            EvaluationCase(
                label: "Empty unpinned shelf stays open while waiting for temporary drag drop",
                itemCount: 0,
                isPinned: false,
                autoCloseEnabled: true,
                isTemporaryForDrag: true,
                expected: .keepOpen
            ),
            EvaluationCase(
                label: "Non-empty unpinned shelf stays open",
                itemCount: 1,
                isPinned: false,
                autoCloseEnabled: true,
                isTemporaryForDrag: false,
                expected: .keepOpen
            ),
            EvaluationCase(
                label: "Non-empty pinned shelf stays open",
                itemCount: 3,
                isPinned: true,
                autoCloseEnabled: true,
                isTemporaryForDrag: false,
                expected: .keepOpen
            )
        ]
    )
    func evaluatesAutoCloseDecision(_ scenario: EvaluationCase) {
        let decision = ShelfAutoCloseStateMachine.evaluate(
            itemCount: scenario.itemCount,
            isPinned: scenario.isPinned,
            autoCloseWhenEmptyEnabled: scenario.autoCloseEnabled,
            isTemporaryForDrag: scenario.isTemporaryForDrag
        )
        #expect(decision == scenario.expected)
    }

    @Test("Removing the last item dismisses an unpinned shelf and keeps a pinned shelf open until unpinned")
    func removingLastItemTransitionsCleanly() {
        var unpinned = ShelfAutoCloseStateMachine(itemCount: 2, isPinned: false, autoCloseWhenEmptyEnabled: true)
        #expect(unpinned.decision == .keepOpen)
        #expect(unpinned.removeItems(count: 1) == .keepOpen)
        #expect(unpinned.itemCount == 1)
        #expect(unpinned.removeItems(count: 1) == .dismissShelf)
        #expect(unpinned.itemCount == 0)

        var pinned = ShelfAutoCloseStateMachine(itemCount: 2, isPinned: true, autoCloseWhenEmptyEnabled: true)
        #expect(pinned.removeItems(count: 2) == .keepOpen)
        #expect(pinned.itemCount == 0)
        #expect(pinned.isPinned == true)

        // Unpinning an already-empty shelf transitions immediately to dismiss.
        #expect(pinned.togglePinned() == .dismissShelf)
        #expect(pinned.isPinned == false)
    }

    @Test("Ending a temporary drag session dismisses an empty unpinned shelf but keeps a pinned shelf")
    func temporaryDragEndRespectsPin() {
        var unpinnedTemp = ShelfAutoCloseStateMachine(
            itemCount: 0,
            isPinned: false,
            autoCloseWhenEmptyEnabled: true,
            isTemporaryForDrag: true
        )
        #expect(unpinnedTemp.decision == .keepOpen)
        #expect(unpinnedTemp.endTemporaryDragSession() == .dismissShelf)

        var pinnedTemp = ShelfAutoCloseStateMachine(
            itemCount: 0,
            isPinned: false,
            autoCloseWhenEmptyEnabled: true,
            isTemporaryForDrag: true
        )
        #expect(pinnedTemp.setPinned(true) == .keepOpen)
        #expect(pinnedTemp.endTemporaryDragSession() == .keepOpen)
    }
}

// MARK: - Drag-Out Operation Resolution & Multi-Item Stack Payloads

@Suite("Shelf Drag-Out Operations and Stack Payloads")
nonisolated struct ShelfDragLogicTests {
    nonisolated struct DragOperationCase: Sendable, CustomTestStringConvertible {
        let label: String
        let context: ShelfDragContext
        let optionKeyPressed: Bool
        let containsTemporaryCopy: Bool
        let expectedIntent: ShelfDragIntent
        let expectedOperation: NSDragOperation
        let expectedMask: NSDragOperation

        var testDescription: String { label }
    }

    nonisolated struct RemovalDecisionCase: Sendable, CustomTestStringConvertible {
        let label: String
        let completedOperation: NSDragOperation
        let droppedOnSameShelf: Bool
        let optionCopyForced: Bool
        let autoRemoveOnDragOut: Bool
        let expectedRemove: Bool

        var testDescription: String { label }
    }

    @Test(
        "Resolves Option-drag copy override vs default move across contexts",
        arguments: [
            DragOperationCase(
                label: "Default external drag resolves to move with full source mask",
                context: .outsideApplication,
                optionKeyPressed: false,
                containsTemporaryCopy: false,
                expectedIntent: .move,
                expectedOperation: .move,
                expectedMask: [.move, .copy, .link, .generic]
            ),
            DragOperationCase(
                label: "Option-held external drag forces copy exclusively",
                context: .outsideApplication,
                optionKeyPressed: true,
                containsTemporaryCopy: false,
                expectedIntent: .copy,
                expectedOperation: .copy,
                expectedMask: .copy
            ),
            DragOperationCase(
                label: "Option-held external drag of temporary copy forces copy exclusively",
                context: .outsideApplication,
                optionKeyPressed: true,
                containsTemporaryCopy: true,
                expectedIntent: .copy,
                expectedOperation: .copy,
                expectedMask: .copy
            ),
            DragOperationCase(
                label: "Default external drag of temporary copy restricts mask to copy and generic",
                context: .outsideApplication,
                optionKeyPressed: false,
                containsTemporaryCopy: true,
                expectedIntent: .copy,
                expectedOperation: .copy,
                expectedMask: [.copy, .generic]
            ),
            DragOperationCase(
                label: "Default shelf-to-shelf drag resolves to move with move/copy mask",
                context: .withinApplication,
                optionKeyPressed: false,
                containsTemporaryCopy: false,
                expectedIntent: .move,
                expectedOperation: .move,
                expectedMask: [.move, .copy]
            ),
            DragOperationCase(
                label: "Option-held shelf-to-shelf drag forces copy exclusively",
                context: .withinApplication,
                optionKeyPressed: true,
                containsTemporaryCopy: false,
                expectedIntent: .copy,
                expectedOperation: .copy,
                expectedMask: .copy
            )
        ]
    )
    func resolvesDragOperationAndMask(_ scenario: DragOperationCase) {
        let intent = ShelfDragOperationResolver.preferredIntent(
            optionKeyPressed: scenario.optionKeyPressed,
            containsTemporaryCopy: scenario.containsTemporaryCopy,
            context: scenario.context
        )
        let operation = ShelfDragOperationResolver.resolvedOperation(
            optionKeyPressed: scenario.optionKeyPressed,
            containsTemporaryCopy: scenario.containsTemporaryCopy,
            context: scenario.context
        )
        let mask = ShelfDragOperationResolver.sourceOperationMask(
            for: scenario.context,
            optionKeyPressed: scenario.optionKeyPressed,
            containsTemporaryCopy: scenario.containsTemporaryCopy
        )

        #expect(intent == scenario.expectedIntent)
        #expect(operation == scenario.expectedOperation)
        #expect(mask == scenario.expectedMask)
    }

    @Test(
        "Decides whether dragged-out items are removed from source shelf after session completion",
        arguments: [
            RemovalDecisionCase(
                label: "Normal off-shelf move removes items when auto-remove is enabled",
                completedOperation: .move,
                droppedOnSameShelf: false,
                optionCopyForced: false,
                autoRemoveOnDragOut: true,
                expectedRemove: true
            ),
            RemovalDecisionCase(
                label: "Option-drag copy keeps items on the shelf",
                completedOperation: .copy,
                droppedOnSameShelf: false,
                optionCopyForced: true,
                autoRemoveOnDragOut: true,
                expectedRemove: false
            ),
            RemovalDecisionCase(
                label: "Dropping back on the same shelf keeps items",
                completedOperation: .move,
                droppedOnSameShelf: true,
                optionCopyForced: false,
                autoRemoveOnDragOut: true,
                expectedRemove: false
            ),
            RemovalDecisionCase(
                label: "Cancelled drag session keeps items",
                completedOperation: [],
                droppedOnSameShelf: false,
                optionCopyForced: false,
                autoRemoveOnDragOut: true,
                expectedRemove: false
            ),
            RemovalDecisionCase(
                label: "Auto-remove disabled keeps items after move",
                completedOperation: .move,
                droppedOnSameShelf: false,
                optionCopyForced: false,
                autoRemoveOnDragOut: false,
                expectedRemove: false
            )
        ]
    )
    func decidesPostDragRemoval(_ scenario: RemovalDecisionCase) {
        let shouldRemove = ShelfDragOperationResolver.shouldRemoveDraggedItemsFromShelf(
            completedOperation: scenario.completedOperation,
            droppedOnSameShelf: scenario.droppedOnSameShelf,
            optionCopyForced: scenario.optionCopyForced,
            autoRemoveOnDragOut: scenario.autoRemoveOnDragOut
        )
        #expect(shouldRemove == scenario.expectedRemove)
    }

    @Test("Multi-item stack payload preparation preserves order, deduplicates IDs, and skips empty or invalid entries")
    func stackPayloadPreservesOrderAndSkipsInvalidEntries() throws {
        let existingFileURL = URL(fileURLWithPath: "/tmp/Report.pdf")
        let missingFileURL = URL(fileURLWithPath: "/tmp/Missing.pdf")
        let stagedFolderURL = URL(fileURLWithPath: "/tmp/StagedBundle", isDirectory: true)
        let validWebURL = try #require(URL(string: "https://example.com/droptop"))
        let invalidSchemeLessURL = try #require(URL(string: "not-a-scheme-url"))
        let nonFileURL = try #require(URL(string: "https://example.com/remote.pdf"))

        let fileA = ShelfDragPayloadDescriptor(
            id: UUID(),
            kind: .fileURL(existingFileURL, isTemporaryCopy: false),
            suggestedFilename: "Report.pdf"
        )
        let blankText = ShelfDragPayloadDescriptor(
            id: UUID(),
            kind: .text(plain: "   \n\t  ", hasRTF: false),
            suggestedFilename: "Blank.txt"
        )
        let webLink = ShelfDragPayloadDescriptor(
            id: UUID(),
            kind: .webURL(validWebURL),
            suggestedFilename: "Droptop.webloc"
        )
        let zeroByteImage = ShelfDragPayloadDescriptor(
            id: UUID(),
            kind: .imageData(byteCount: 0, fileExtension: "png"),
            suggestedFilename: "Empty.png"
        )
        let missingFile = ShelfDragPayloadDescriptor(
            id: UUID(),
            kind: .fileURL(missingFileURL, isTemporaryCopy: false),
            suggestedFilename: "Missing.pdf"
        )
        let duplicateFileA = ShelfDragPayloadDescriptor(
            id: fileA.id,
            kind: .fileURL(existingFileURL, isTemporaryCopy: false),
            suggestedFilename: "Report.pdf"
        )
        let stagedFolder = ShelfDragPayloadDescriptor(
            id: UUID(),
            kind: .folderURL(stagedFolderURL, isTemporaryCopy: true),
            suggestedFilename: "StagedBundle"
        )
        let invalidWebLink = ShelfDragPayloadDescriptor(
            id: UUID(),
            kind: .webURL(invalidSchemeLessURL),
            suggestedFilename: "Bad.webloc"
        )
        let invalidFileKind = ShelfDragPayloadDescriptor(
            id: UUID(),
            kind: .fileURL(nonFileURL, isTemporaryCopy: false),
            suggestedFilename: "Remote.pdf"
        )
        let validText = ShelfDragPayloadDescriptor(
            id: UUID(),
            kind: .text(plain: "Release notes", hasRTF: false),
            suggestedFilename: "Notes.txt"
        )

        let prepared = ShelfStackPayloadPlanner.prepareStack(
            from: [
                fileA,
                blankText,
                webLink,
                zeroByteImage,
                missingFile,
                duplicateFileA,
                stagedFolder,
                invalidWebLink,
                invalidFileKind,
                validText
            ],
            fileExists: { url in
                url == existingFileURL || url == stagedFolderURL
            }
        )

        #expect(prepared.isEmpty == false)
        #expect(prepared.isMultiItemStack == true)
        #expect(prepared.containsTemporaryCopy == true)
        #expect(prepared.itemIDs == [fileA.id, webLink.id, stagedFolder.id, validText.id])
        #expect(prepared.descriptors.map(\.suggestedFilename) == [
            "Report.pdf",
            "Droptop.webloc",
            "StagedBundle",
            "Notes.txt"
        ])
    }

    @Test("Stack payload preparation with only empty or invalid entries yields an empty payload")
    func stackPayloadSkipsAllInvalidEntries() throws {
        let badWebURL = try #require(URL(string: "relative/path"))
        let candidates = [
            ShelfDragPayloadDescriptor(
                id: UUID(),
                kind: .text(plain: "", hasRTF: false),
                suggestedFilename: "Empty.txt"
            ),
            ShelfDragPayloadDescriptor(
                id: UUID(),
                kind: .imageData(byteCount: 0, fileExtension: "png"),
                suggestedFilename: "Empty.png"
            ),
            ShelfDragPayloadDescriptor(
                id: UUID(),
                kind: .webURL(badWebURL),
                suggestedFilename: "Invalid.webloc"
            )
        ]

        let prepared = ShelfStackPayloadPlanner.prepareStack(from: candidates)
        #expect(prepared.isEmpty == true)
        #expect(prepared.isMultiItemStack == false)
        #expect(prepared.containsTemporaryCopy == false)
        #expect(prepared.itemIDs.isEmpty == true)
    }
}
