import AppIntents
import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Droptop

// MARK: - Finder Selection Parsing & AppleEvents Error Mapping

@Suite("Finder Selection Parsing and AppleEvents Error Mapping")
nonisolated struct FinderSelectionPolicyTests {
    nonisolated struct AppleScriptErrorCase: Sendable, CustomTestStringConvertible {
        let label: String
        let errorCode: Int?
        let errorMessage: String?
        let expected: FinderSelectionError

        var testDescription: String { label }
    }

    @Test("Parses POSIX paths and file URLs, filters missing or unreadable paths, and deduplicates preserving order")
    func parsesDeduplicatesAndFiltersFinderPaths() {
        let existingPaths: Set<String> = [
            "/tmp/laplace/Alpha Report.pdf",
            "/tmp/laplace/Beta.png",
            "/tmp/laplace/Locked.txt"
        ]
        let readablePaths: Set<String> = [
            "/tmp/laplace/Alpha Report.pdf",
            "/tmp/laplace/Beta.png"
        ]

        let rawEntries = [
            "  /tmp/laplace/Alpha Report.pdf  ",
            "file:///tmp/laplace/Alpha%20Report.pdf",
            "/tmp/laplace/Missing.docx",
            "/tmp/laplace/Locked.txt",
            "https://example.com/not-a-file",
            "relative/path.txt",
            "",
            "\n  \t",
            "/tmp/laplace/./Beta.png",
            "/tmp/laplace/Beta.png"
        ]

        let parsed = FinderSelectionPolicy.parseRawPaths(
            rawEntries,
            fileExists: { existingPaths.contains($0.path) },
            isReadable: { readablePaths.contains($0.path) }
        )

        #expect(parsed.map(\.path) == [
            "/tmp/laplace/Alpha Report.pdf",
            "/tmp/laplace/Beta.png"
        ])
    }

    @Test("Classifies empty or all-missing raw selection paths as emptySelection without failing")
    func classifiesEmptySelectionCleanly() {
        let empty = FinderSelectionPolicy.classifyOutcome(
            rawPaths: [],
            fileExists: { _ in true },
            isReadable: { _ in true }
        )
        #expect(empty == .emptySelection)

        let missingOnly = FinderSelectionPolicy.classifyOutcome(
            rawPaths: ["/tmp/does-not-exist-1.txt", "/tmp/does-not-exist-2.txt"],
            fileExists: { _ in false },
            isReadable: { _ in true }
        )
        #expect(missingOnly == .emptySelection)
    }

    @Test(
        "Maps AppleEvents error dictionaries accurately including -1743 Automation permission denied",
        arguments: [
            AppleScriptErrorCase(
                label: "Error -1743 maps to automationPermissionDenied",
                errorCode: -1743,
                errorMessage: "Not authorized to send Apple events to Finder.",
                expected: .automationPermissionDenied(
                    code: -1743,
                    message: "Not authorized to send Apple events to Finder."
                )
            ),
            AppleScriptErrorCase(
                label: "Missing code with authorization message still maps to automationPermissionDenied",
                errorCode: nil,
                errorMessage: "Application is not authorized to send Apple events to Finder.",
                expected: .automationPermissionDenied(
                    code: -1743,
                    message: "Application is not authorized to send Apple events to Finder."
                )
            ),
            AppleScriptErrorCase(
                label: "Error -600 (procNotFound) maps to finderNotRunning",
                errorCode: -600,
                errorMessage: "Application isn't running.",
                expected: .finderNotRunning
            ),
            AppleScriptErrorCase(
                label: "Error -10810 maps to finderNotRunning",
                errorCode: -10810,
                errorMessage: nil,
                expected: .finderNotRunning
            ),
            AppleScriptErrorCase(
                label: "Generic AppleScript error maps to scriptExecutionFailed",
                errorCode: -1728,
                errorMessage: "  Finder got an error  ",
                expected: .scriptExecutionFailed(code: -1728, message: "Finder got an error")
            )
        ]
    )
    func mapsAppleScriptErrors(_ scenario: AppleScriptErrorCase) {
        let actual = FinderSelectionPolicy.classifyAppleScriptError(
            errorCode: scenario.errorCode,
            errorMessage: scenario.errorMessage
        )
        #expect(actual == scenario.expected)
        #expect(actual.isPermissionDenied == (scenario.expected.isPermissionDenied))
    }

    @Test("Extracts POSIX paths from in-memory NSAppleEventDescriptor lists and scalars")
    func extractsRawPathsFromAppleEventDescriptors() {
        let list = NSAppleEventDescriptor.list()
        list.insert(NSAppleEventDescriptor(string: "/tmp/one.txt"), at: 1)
        list.insert(NSAppleEventDescriptor(string: "/tmp/two.txt"), at: 2)
        #expect(FinderSelectionReader.extractRawPaths(from: list) == ["/tmp/one.txt", "/tmp/two.txt"])

        let scalar = NSAppleEventDescriptor(string: "/tmp/solo.pdf")
        #expect(FinderSelectionReader.extractRawPaths(from: scalar) == ["/tmp/solo.pdf"])

        let emptyList = NSAppleEventDescriptor.list()
        #expect(FinderSelectionReader.extractRawPaths(from: emptyList).isEmpty)
    }

    @Test("Automation permission alert points directly to System Settings Privacy Automation pane")
    func automationDeniedAlertMetadataIsValid() {
        let alert = FinderSelectionPolicy.automationDeniedAlertContent()
        #expect(!alert.title.isEmpty)
        #expect(alert.message.contains("Automation"))
        #expect(!alert.openSettingsButtonTitle.isEmpty)
        #expect(
            FinderSelectionPolicy.automationPrivacySettingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        )
    }
}

// MARK: - Hotkey Conflict Detection & Demo-Mode Persistence

@Suite("Global Hotkey Conflict Detection and Finder Hotkey Persistence")
nonisolated struct HotkeyConflictAndPersistenceTests {
    @Test("Default Finder selection hotkey is Option+Shift+F and does not collide with Option+Shift+D")
    func defaultFinderSelectionShortcutIsNonColliding() {
        let finder = HotkeyShortcut.defaultFinderSelectionShortcut
        let primary = HotkeyShortcut.defaultShortcut

        #expect(finder.keyCode == 3)
        #expect(finder.modifierFlags == [.option, .shift])
        #expect(finder.displayString == "⌥⇧F")
        #expect(finder.accessibilityLabel == "Option+Shift+F")
        #expect(finder.carbonModifiers == UInt32(optionKey | shiftKey))
        #expect(finder.isValid == true)
        #expect(finder.isFinderSelectionDefault == true)
        #expect(finder != primary)
    }

    @Test("Rejects colliding and invalid shortcuts while accepting distinct valid shortcuts")
    func validatesHotkeyConflicts() {
        let toggleShortcut = HotkeyShortcut.defaultShortcut // ⌥⇧D
        let finderShortcut = HotkeyShortcut.defaultFinderSelectionShortcut // ⌥⇧F

        // Identical shortcuts rejected in both directions.
        let collisionOnFinder = HotkeyConflictPolicy.validate(
            candidate: toggleShortcut,
            against: toggleShortcut,
            otherLabel: "Summon Shelf"
        )
        #expect(
            collisionOnFinder
                == .conflictsWithOtherShortcut(otherLabel: "Summon Shelf", shortcutDisplay: "⌥⇧D")
        )
        let conflictMessage = HotkeyConflictPolicy.conflictMessage(for: collisionOnFinder)
        #expect(conflictMessage?.contains("⌥⇧D") == true)
        #expect(conflictMessage?.contains("Summon Shelf") == true)

        let collisionOnPrimary = HotkeyConflictPolicy.validate(
            candidate: finderShortcut,
            against: finderShortcut,
            otherLabel: "Send Finder Selection"
        )
        #expect(
            collisionOnPrimary
                == .conflictsWithOtherShortcut(otherLabel: "Send Finder Selection", shortcutDisplay: "⌥⇧F")
        )

        // Modifier-less shortcut rejected.
        let invalid = HotkeyConflictPolicy.validate(
            candidate: HotkeyShortcut(keyCode: 3, modifiers: []),
            against: toggleShortcut,
            otherLabel: "Summon Shelf"
        )
        #expect(invalid == .invalidShortcut)
        #expect(HotkeyConflictPolicy.conflictMessage(for: invalid) != nil)

        // Distinct valid shortcut accepted.
        let valid = HotkeyConflictPolicy.validate(
            candidate: finderShortcut,
            against: toggleShortcut,
            otherLabel: "Summon Shelf"
        )
        #expect(valid == .valid(finderShortcut))
        #expect(HotkeyConflictPolicy.conflictMessage(for: valid) == nil)
    }

    @Test("Resolves non-colliding Finder shortcut even when primary shortcut was changed to Option+Shift+F")
    func resolvesNonCollidingFallbackWhenPrimaryTakesOptionShiftF() {
        let customPrimary = HotkeyShortcut.defaultFinderSelectionShortcut // ⌥⇧F
        let resolved = HotkeyConflictPolicy.resolveNonCollidingFinderShortcut(
            loaded: customPrimary,
            primaryShortcut: customPrimary
        )
        #expect(resolved != customPrimary)
        #expect(resolved.isValid)
        #expect(resolved == HotkeyConflictPolicy.fallbackFinderSelectionShortcut)
        #expect(resolved.displayString == "⌃⌥F")
    }

    @Test("Persists Finder hotkey settings in isolated UserDefaults and suppresses writes in demo mode")
    func persistsFinderHotkeyAndRespectsDemoModeSuppression() throws {
        let suiteName = "com.local.Droptop.FinderHotkeyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default values on empty suite.
        #expect(AppSettings.resolveFinderSelectionHotkeyEnabled(in: defaults) == true)
        #expect(
            AppSettings.resolveFinderSelectionHotkeyShortcut(
                in: defaults,
                avoiding: .defaultShortcut
            ) == .defaultFinderSelectionShortcut
        )

        // Demo-mode writes must NOT mutate UserDefaults.
        let demoShortcut = HotkeyShortcut(keyCode: 12, modifiers: [.command, .option]) // ⌥⌘Q
        AppSettings.saveFinderSelectionHotkeyEnabled(false, to: defaults, isDemoMode: true)
        AppSettings.saveFinderSelectionHotkeyShortcut(demoShortcut, to: defaults, isDemoMode: true)
        #expect(AppSettings.resolveFinderSelectionHotkeyEnabled(in: defaults) == true)
        #expect(
            AppSettings.resolveFinderSelectionHotkeyShortcut(
                in: defaults,
                avoiding: .defaultShortcut
            ) == .defaultFinderSelectionShortcut
        )

        // Non-demo writes persist and round-trip cleanly.
        let customShortcut = HotkeyShortcut(keyCode: 1, modifiers: [.control, .option]) // ⌃⌥S
        AppSettings.saveFinderSelectionHotkeyEnabled(false, to: defaults, isDemoMode: false)
        AppSettings.saveFinderSelectionHotkeyShortcut(customShortcut, to: defaults, isDemoMode: false)
        #expect(AppSettings.resolveFinderSelectionHotkeyEnabled(in: defaults) == false)
        #expect(
            AppSettings.resolveFinderSelectionHotkeyShortcut(
                in: defaults,
                avoiding: .defaultShortcut
            ) == customShortcut
        )

        // Loaded Finder shortcut colliding with primary hotkey falls back automatically.
        AppSettings.saveFinderSelectionHotkeyShortcut(.defaultShortcut, to: defaults, isDemoMode: false)
        #expect(
            AppSettings.resolveFinderSelectionHotkeyShortcut(
                in: defaults,
                avoiding: .defaultShortcut
            ) == .defaultFinderSelectionShortcut
        )
    }
}

// MARK: - macOS Services Pasteboard Extraction

@Suite("macOS Services Pasteboard Extraction")
nonisolated struct ServicesPasteboardTests {
    @Test("Resolves file URLs, web URLs, plain text, single-URL text promotion, and empty pasteboard errors")
    func resolvesPureServicesPayloads() throws {
        let existingFile = "/tmp/services-test/Quarterly.pdf"
        let fileResult = ServicesPasteboardPolicy.resolve(
            fileURLStrings: ["file:///tmp/services-test/Quarterly.pdf", existingFile],
            urlStrings: ["https://example.com/ignored-because-files-win"],
            plainText: "ignored",
            fileExists: { $0.path == existingFile },
            isReadable: { $0.path == existingFile }
        )
        #expect(fileResult == .resolved([.fileURLs([URL(fileURLWithPath: existingFile)])]))

        // Web URL ignores smuggled file:// URLs in public.url.
        let webResult = ServicesPasteboardPolicy.resolve(
            fileURLStrings: [],
            urlStrings: ["file:///etc/passwd", "https://example.com/laplaces-box"],
            urlTitle: "Laplace's Box",
            plainText: nil,
            fileExists: { _ in true },
            isReadable: { _ in true }
        )
        let expectedWebURL = try #require(URL(string: "https://example.com/laplaces-box"))
        #expect(webResult == .resolved([.webURL(url: expectedWebURL, title: nil)]))

        let titledWebResult = ServicesPasteboardPolicy.resolve(
            fileURLStrings: [],
            urlStrings: ["https://example.com/docs"],
            urlTitle: "Docs"
        )
        let docsURL = try #require(URL(string: "https://example.com/docs"))
        #expect(titledWebResult == .resolved([.webURL(url: docsURL, title: "Docs")]))

        // Plain text snippet.
        let textResult = ServicesPasteboardPolicy.resolve(
            fileURLStrings: [],
            urlStrings: [],
            plainText: "Release checklist notes"
        )
        #expect(textResult == .resolved([.text(plain: "Release checklist notes", rtfData: nil)]))

        // Single HTTPS URL in plain text promotes to webURL.
        let promotedResult = ServicesPasteboardPolicy.resolve(
            fileURLStrings: [],
            urlStrings: [],
            plainText: "  https://example.com/release  "
        )
        let releaseURL = try #require(URL(string: "https://example.com/release"))
        #expect(promotedResult == .resolved([.webURL(url: releaseURL, title: nil)]))

        // Empty / whitespace pasteboard yields clear Services error message.
        let emptyResult = ServicesPasteboardPolicy.resolve(
            fileURLStrings: [],
            urlStrings: [],
            plainText: "   \n\t  "
        )
        #expect(
            emptyResult
                == .unsupportedOrEmpty(errorMessage: ServicesPasteboardPolicy.emptyPasteboardErrorMessage)
        )
    }

    @Test("Extracts file URLs, web URLs, plain text, and empty errors from isolated NSPasteboard instances")
    @MainActor
    func extractsFromIsolatedNSPasteboards() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Droptop-ServicesPB-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempFile = tempDir.appendingPathComponent("Brief.txt")
        try Data("Laplace's Box".utf8).write(to: tempFile)

        // 1. File URL pasteboard.
        let filePB = NSPasteboard.withUniqueName()
        defer { filePB.releaseGlobally() }
        filePB.clearContents()
        filePB.writeObjects([tempFile as NSURL])
        let fileOutcome = ServicesPasteboardExtractor.extractPayloads(from: filePB)
        #expect(fileOutcome == .resolved([.fileURLs([tempFile.standardizedFileURL])]))

        // 2. Web URL pasteboard.
        let webPB = NSPasteboard.withUniqueName()
        defer { webPB.releaseGlobally() }
        webPB.clearContents()
        let webURL = try #require(URL(string: "https://example.com/guide"))
        webPB.setString(webURL.absoluteString, forType: .URL)
        webPB.setString("User Guide", forType: NSPasteboard.PasteboardType("public.url-name"))
        let webOutcome = ServicesPasteboardExtractor.extractPayloads(from: webPB)
        #expect(webOutcome == .resolved([.webURL(url: webURL, title: "User Guide")]))

        // 3. Plain text pasteboard.
        let textPB = NSPasteboard.withUniqueName()
        defer { textPB.releaseGlobally() }
        textPB.clearContents()
        textPB.setString("Quick snippet for shelf", forType: .string)
        let textOutcome = ServicesPasteboardExtractor.extractPayloads(from: textPB)
        #expect(textOutcome == .resolved([.text(plain: "Quick snippet for shelf", rtfData: nil)]))

        // 4. Empty pasteboard returns descriptive error.
        let emptyPB = NSPasteboard.withUniqueName()
        defer { emptyPB.releaseGlobally() }
        emptyPB.clearContents()
        let emptyOutcome = ServicesPasteboardExtractor.extractPayloads(from: emptyPB)
        #expect(
            emptyOutcome
                == .unsupportedOrEmpty(errorMessage: ServicesPasteboardPolicy.emptyPasteboardErrorMessage)
        )
    }
}

// MARK: - AppIntents Shelf Matching, Filtering, Staging & Dialog Formatting

@Suite("AppIntents Shelf Matching, File Filtering, Staging and Dialogs")
nonisolated struct AppIntentsPolicyTests {
    nonisolated struct AddDialogCase: Sendable, CustomTestStringConvertible {
        let label: String
        let added: Int
        let duplicates: Int
        let shelfTitle: String
        let createdNew: Bool
        let expected: String

        var testDescription: String { label }
    }

    nonisolated struct GetDialogCase: Sendable, CustomTestStringConvertible {
        let label: String
        let fileCount: Int
        let requestedName: String?
        let matchedTitle: String?
        let openShelfCount: Int
        let expected: String

        var testDescription: String { label }
    }

    @Test("Matches shelves by exact or case-insensitive trimmed name and falls back cleanly on missing shelf")
    func resolvesExternalIngestionTargets() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let hiddenDesignID = UUID()
        let olderVisibleID = UUID()
        let newestVisibleID = UUID()
        let dismissingID = UUID()

        let shelves = [
            ShelfLookupDescriptor(
                id: hiddenDesignID,
                displayTitle: "Design Assets",
                isVisible: false,
                isManuallyHidden: true,
                isSuppressedByFullscreenBlacklist: false,
                isDismissing: false,
                isAutoHidden: false,
                lastActiveAt: now.addingTimeInterval(-300),
                itemCount: 2
            ),
            ShelfLookupDescriptor(
                id: olderVisibleID,
                displayTitle: "Shelf 1",
                isVisible: true,
                isManuallyHidden: false,
                isSuppressedByFullscreenBlacklist: false,
                isDismissing: false,
                isAutoHidden: true,
                lastActiveAt: now.addingTimeInterval(-100),
                itemCount: 1
            ),
            ShelfLookupDescriptor(
                id: newestVisibleID,
                displayTitle: "Invoices",
                isVisible: true,
                isManuallyHidden: false,
                isSuppressedByFullscreenBlacklist: false,
                isDismissing: false,
                isAutoHidden: false,
                lastActiveAt: now,
                itemCount: 3
            ),
            ShelfLookupDescriptor(
                id: dismissingID,
                displayTitle: "Closing Shelf",
                isVisible: true,
                isManuallyHidden: false,
                isSuppressedByFullscreenBlacklist: false,
                isDismissing: true,
                isAutoHidden: false,
                lastActiveAt: now.addingTimeInterval(10),
                itemCount: 0
            )
        ]

        // Exact match.
        #expect(
            ExternalShelfTargetPolicy.resolveIngestionTarget(
                preferredShelfName: "Invoices",
                shelves: shelves
            ) == .existingShelf(id: newestVisibleID, matchedByName: true)
        )

        // Case-insensitive + trimmed match finds even manually hidden shelves so they unhide.
        #expect(
            ExternalShelfTargetPolicy.resolveIngestionTarget(
                preferredShelfName: "  design assets \n",
                shelves: shelves
            ) == .existingShelf(id: hiddenDesignID, matchedByName: true)
        )

        // Missing named shelf falls back to most recently active visible non-hidden shelf (ignores dismissing).
        #expect(
            ExternalShelfTargetPolicy.resolveIngestionTarget(
                preferredShelfName: "Nonexistent Shelf",
                shelves: shelves
            ) == .existingShelf(id: newestVisibleID, matchedByName: false)
        )

        // No visible shelves available -> creates a new shelf preserving requested custom name.
        let hiddenOnly = [shelves[0], shelves[3]]
        #expect(
            ExternalShelfTargetPolicy.resolveIngestionTarget(
                preferredShelfName: "  Tax Prep  ",
                shelves: hiddenOnly
            ) == .createNewShelf(requestedCustomTitle: "Tax Prep")
        )

        // Always-create mode bypasses existing shelves.
        #expect(
            ExternalShelfTargetPolicy.resolveIngestionTarget(
                preferredShelfName: "Invoices",
                targetMode: .alwaysCreateNewShelf,
                shelves: shelves
            ) == .createNewShelf(requestedCustomTitle: "Invoices")
        )
    }

    @Test("Resolves GetShelfItems query IDs for named match, missing shelf, and all-shelves aggregation")
    func resolvesQueryShelfIDs() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let shelfA = UUID()
        let shelfB = UUID()
        let dismissing = UUID()
        let descriptors = [
            ShelfLookupDescriptor(
                id: shelfA,
                displayTitle: "Receipts",
                isVisible: true,
                isManuallyHidden: false,
                isSuppressedByFullscreenBlacklist: false,
                isDismissing: false,
                isAutoHidden: false,
                lastActiveAt: now,
                itemCount: 2
            ),
            ShelfLookupDescriptor(
                id: shelfB,
                displayTitle: "Shelf 2",
                isVisible: false,
                isManuallyHidden: true,
                isSuppressedByFullscreenBlacklist: false,
                isDismissing: false,
                isAutoHidden: false,
                lastActiveAt: now.addingTimeInterval(-10),
                itemCount: 1
            ),
            ShelfLookupDescriptor(
                id: dismissing,
                displayTitle: "Receipts",
                isVisible: true,
                isManuallyHidden: false,
                isSuppressedByFullscreenBlacklist: false,
                isDismissing: true,
                isAutoHidden: false,
                lastActiveAt: now.addingTimeInterval(5),
                itemCount: 0
            )
        ]

        // All-shelves aggregation omits dismissing shelves.
        #expect(ExternalShelfTargetPolicy.resolveQueryShelfIDs(shelfName: nil, in: descriptors) == [shelfA, shelfB])
        #expect(ExternalShelfTargetPolicy.resolveQueryShelfIDs(shelfName: "   ", in: descriptors) == [shelfA, shelfB])

        // Case-insensitive trimmed match returns matching non-dismissing shelf only.
        #expect(ExternalShelfTargetPolicy.resolveQueryShelfIDs(shelfName: " receipts ", in: descriptors) == [shelfA])

        // Unknown shelf name returns empty array.
        #expect(ExternalShelfTargetPolicy.resolveQueryShelfIDs(shelfName: "Unknown", in: descriptors).isEmpty)
    }

    @Test("Filters non-file items and missing paths when exporting shelf items for Shortcuts")
    func filtersNonFileAndMissingCandidates() {
        let existing: Set<String> = ["/tmp/a.pdf", "/tmp/b.png"]
        let candidates = [
            ShelfFileExportCandidate(fileURL: URL(fileURLWithPath: "/tmp/a.pdf"), displayName: "a.pdf"),
            ShelfFileExportCandidate(fileURL: nil, displayName: "Web Bookmark"),
            ShelfFileExportCandidate(fileURL: URL(fileURLWithPath: "/tmp/missing.txt"), displayName: "missing.txt"),
            ShelfFileExportCandidate(fileURL: URL(fileURLWithPath: "/tmp/a.pdf"), displayName: "a.pdf duplicate"),
            ShelfFileExportCandidate(fileURL: nil, displayName: "Text Snippet"),
            ShelfFileExportCandidate(fileURL: URL(fileURLWithPath: "/tmp/b.png"), displayName: "b.png")
        ]

        let urls = AppIntentsPolicy.filterExistingFileURLs(
            from: candidates,
            fileExists: { existing.contains($0.path) }
        )
        #expect(urls.map(\.path) == ["/tmp/a.pdf", "/tmp/b.png"])
    }

    @Test("Ephemeral Shortcuts files survive transfer cleanup and expire with their shelf")
    @MainActor
    func ephemeralFileAdoption() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("Staging")
        let store = ShelfStore(shelfNumber: 1, stagingRoot: staging)
        defer { store.cleanupStagingDirectory(synchronous: true) }
        let source = root.appendingPathComponent("Input.txt")
        try Data("shortcut".utf8).write(to: source)
        var input = IntentFile(fileURL: source)
        input.removedOnCompletion = true
        let batch = IntentFileStagingHelper.resolveIncomingFiles([input], stagingRoot: staging)
        let entry = try #require(batch.entries.first)
        #expect(entry.isTemporaryCopy)
        let adopted = PasteboardHandler.adoptStagedFileIfNeeded(
            entry.url, into: store.stagingDirectory, stagingRoot: staging
        )
        #expect(adopted.isTemporaryCopy)
        let item = ShelfItem.fromFileURL(adopted.url, isTemporaryCopy: adopted.isTemporaryCopy)
        #expect(store.add(item))
        batch.cleanupTransferDirectory()
        #expect(!FileManager.default.fileExists(atPath: entry.url.path))
        try FileManager.default.removeItem(at: source)
        #expect(try Data(contentsOf: adopted.url) == Data("shortcut".utf8))
        store.remove(item)
        store.purgeUndoHistory(synchronous: true)
        #expect(!FileManager.default.fileExists(atPath: adopted.url.path))
        #expect(IntentFileStagingHelper.resolveIncomingFiles([input], stagingRoot: staging).entries.isEmpty)
    }

    @Test("Resolves file-backed and data-backed IntentFiles safely in isolated staging directory")
    func resolvesIntentFilesAndCleansUpTransferDirectory() throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("Droptop-IntentStaging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let stagingRoot = sandbox.appendingPathComponent("StagingRoot", isDirectory: true)
        let realFile = sandbox.appendingPathComponent("Deck.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: realFile)

        let fileBacked = IntentFile(fileURL: realFile, filename: "Deck.pdf", type: .pdf)
        let dataBacked = IntentFile(data: Data("hello shortcuts".utf8), filename: "Draft:Notes", type: .plainText)
        let duplicateNameData = IntentFile(data: Data("second copy".utf8), filename: "Draft:Notes", type: .plainText)

        let batch = IntentFileStagingHelper.resolveIncomingFiles(
            [fileBacked, dataBacked, duplicateNameData],
            stagingRoot: stagingRoot
        )
        #expect(batch.entries.count == 3)
        #expect(batch.entries[0].url.standardizedFileURL == realFile.standardizedFileURL)
        #expect(batch.entries[0].isTemporaryCopy == false)
        #expect(batch.entries[1].isTemporaryCopy == true)
        #expect(batch.entries[1].url.lastPathComponent == "Draft Notes.txt")
        #expect(batch.entries[2].isTemporaryCopy == true)
        #expect(batch.entries[2].url.lastPathComponent == "Draft Notes 2.txt")

        let transferDir = try #require(batch.transferDirectory)
        #expect(FileManager.default.fileExists(atPath: batch.entries[1].url.path))
        batch.cleanupTransferDirectory()
        #expect(!FileManager.default.fileExists(atPath: transferDir.path))
        #expect(FileManager.default.fileExists(atPath: realFile.path))
    }

    @Test(
        "Formats AddFilesToShelfIntent dialogs accurately",
        arguments: [
            AddDialogCase(
                label: "Single file added to existing shelf",
                added: 1,
                duplicates: 0,
                shelfTitle: "Invoices",
                createdNew: false,
                expected: "Added 1 file to Invoices."
            ),
            AddDialogCase(
                label: "Multiple files added to new shelf",
                added: 3,
                duplicates: 0,
                shelfTitle: "Shelf 1",
                createdNew: true,
                expected: "Added 3 files to new shelf Shelf 1."
            ),
            AddDialogCase(
                label: "Single duplicate already on shelf",
                added: 0,
                duplicates: 1,
                shelfTitle: "Design",
                createdNew: false,
                expected: "That file is already on Design."
            ),
            AddDialogCase(
                label: "Multiple duplicates already on shelf",
                added: 0,
                duplicates: 2,
                shelfTitle: "Design",
                createdNew: false,
                expected: "Those files are already on Design."
            ),
            AddDialogCase(
                label: "Zero readable files",
                added: 0,
                duplicates: 0,
                shelfTitle: "Laplace's Box",
                createdNew: false,
                expected: "No readable files were added to Laplace's Box."
            )
        ]
    )
    func formatsAddFilesDialogs(_ scenario: AddDialogCase) {
        let actual = AppIntentsPolicy.addFilesDialog(
            addedCount: scenario.added,
            duplicateCount: scenario.duplicates,
            shelfTitle: scenario.shelfTitle,
            createdNewShelf: scenario.createdNew
        )
        #expect(actual == scenario.expected)
    }

    @Test(
        "Formats GetShelfItemsIntent dialogs accurately",
        arguments: [
            GetDialogCase(
                label: "Missing named shelf",
                fileCount: 0,
                requestedName: "Taxes",
                matchedTitle: nil,
                openShelfCount: 2,
                expected: "No open shelf named \"Taxes\" was found."
            ),
            GetDialogCase(
                label: "Matched named shelf with 1 file",
                fileCount: 1,
                requestedName: "Taxes",
                matchedTitle: "Taxes",
                openShelfCount: 2,
                expected: "Found 1 file on Taxes."
            ),
            GetDialogCase(
                label: "Matched named shelf with no files",
                fileCount: 0,
                requestedName: "Taxes",
                matchedTitle: "Taxes",
                openShelfCount: 1,
                expected: "No files on Taxes."
            ),
            GetDialogCase(
                label: "All shelves aggregated with multiple open shelves",
                fileCount: 4,
                requestedName: nil,
                matchedTitle: nil,
                openShelfCount: 2,
                expected: "Found 4 files across 2 open shelves."
            ),
            GetDialogCase(
                label: "No open shelves",
                fileCount: 0,
                requestedName: nil,
                matchedTitle: nil,
                openShelfCount: 0,
                expected: "No shelves are currently open in Laplace's Box."
            )
        ]
    )
    func formatsGetItemsDialogs(_ scenario: GetDialogCase) {
        let actual = AppIntentsPolicy.getItemsDialog(
            fileCount: scenario.fileCount,
            requestedShelfName: scenario.requestedName,
            matchedShelfTitle: scenario.matchedTitle,
            openShelfCount: scenario.openShelfCount
        )
        #expect(actual == scenario.expected)
    }
}
