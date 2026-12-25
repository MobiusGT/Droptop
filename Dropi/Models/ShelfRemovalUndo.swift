import AppKit
import Foundation

// MARK: - Named Shelf Title Formatting

/// Pure, actor-independent title normalization and menu bar formatting for named shelves.
nonisolated enum ShelfTitleFormatter {
    /// Trims leading/trailing whitespace and newlines, collapses internal line breaks to spaces,
    /// and returns `nil` when blank so the shelf falls back to its automatic `"Shelf N"` title.
    static func normalizedCustomTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? nil : collapsed
    }

    static func defaultTitle(forShelfNumber shelfNumber: Int) -> String {
        "Shelf \(shelfNumber)"
    }

    static func displayTitle(customTitle: String?, shelfNumber: Int) -> String {
        normalizedCustomTitle(customTitle) ?? defaultTitle(forShelfNumber: shelfNumber)
    }

    static func menuBarTitle(
        customTitle: String?,
        shelfNumber: Int,
        itemSummary: String,
        edgeLabel: String
    ) -> String {
        let resolvedTitle = displayTitle(customTitle: customTitle, shelfNumber: shelfNumber)
        return "\(resolvedTitle) — \(itemSummary) (\(edgeLabel))"
    }
}

// MARK: - Deterministic Shelf Keyboard Shortcut Resolution

/// Pure, actor-independent modifier mask containing only command/shift/option/control flags.
nonisolated struct ShelfKeyboardModifiers: OptionSet, Hashable, Sendable {
    let rawValue: UInt8

    static let command = ShelfKeyboardModifiers(rawValue: 1 << 0)
    static let shift = ShelfKeyboardModifiers(rawValue: 1 << 1)
    static let option = ShelfKeyboardModifiers(rawValue: 1 << 2)
    static let control = ShelfKeyboardModifiers(rawValue: 1 << 3)

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    init(eventModifierFlags flags: NSEvent.ModifierFlags) {
        var bits: UInt8 = 0
        if flags.contains(.command) { bits |= ShelfKeyboardModifiers.command.rawValue }
        if flags.contains(.shift) { bits |= ShelfKeyboardModifiers.shift.rawValue }
        if flags.contains(.option) { bits |= ShelfKeyboardModifiers.option.rawValue }
        if flags.contains(.control) { bits |= ShelfKeyboardModifiers.control.rawValue }
        self.rawValue = bits
    }
}

/// Deterministic command emitted by `ShelfKeyboardShortcutResolver`.
nonisolated enum ShelfKeyboardCommand: Equatable, Hashable, Sendable {
    /// Forward all keys directly to the active text editor (inline shelf rename or field editor).
    case passThroughToTextEditor
    /// Unmodified Delete (`⌫`) or Forward Delete (`⌦`): remove selected items (or focused/highlighted item).
    case deleteSelection
    /// `⌘A`: select all items in the shelf.
    case selectAll
    /// `⌘C`: copy selected items (or all items if none selected).
    case copy
    /// `⌘V`: paste clipboard contents into the shelf.
    case paste
    /// `⌘Z`: undo the most recent removal on this shelf.
    case undo
    /// Unmodified Spacebar: toggle Quick Look preview.
    case quickLook
    /// Unmodified Escape: close Quick Look if active, otherwise release shelf key focus.
    case escape
    /// Unmodified arrow keys: move selection backward (`-1`) or forward (`+1`).
    case navigateSelection(delta: Int)
    /// Auto-repeat of a non-repeatable shelf shortcut; consume without re-triggering.
    case ignoreRepeat
    /// Not handled by the shelf; forward to `super`.
    case unhandled
}

/// Pure, `nonisolated` resolver for shelf keyboard commands with an unconditional inline-rename guard.
nonisolated enum ShelfKeyboardShortcutResolver {
    static let keyCodeA: UInt16 = 0
    static let keyCodeZ: UInt16 = 6
    static let keyCodeC: UInt16 = 8
    static let keyCodeV: UInt16 = 9
    static let keyCodeReturn: UInt16 = 36
    static let keyCodeSpace: UInt16 = 49
    static let keyCodeDelete: UInt16 = 51
    static let keyCodeEscape: UInt16 = 53
    static let keyCodeEnterKeypad: UInt16 = 76
    static let keyCodeForwardDelete: UInt16 = 117
    static let keyCodeLeftArrow: UInt16 = 123
    static let keyCodeRightArrow: UInt16 = 124
    static let keyCodeDownArrow: UInt16 = 125
    static let keyCodeUpArrow: UInt16 = 126

    static func resolve(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifiers: ShelfKeyboardModifiers,
        isRepeat: Bool = false,
        isRenamingShelf: Bool = false,
        isFieldEditorActive: Bool = false
    ) -> ShelfKeyboardCommand {
        // Inline-rename guard: never hijack any key while typing a shelf name or editing text.
        if isRenamingShelf || isFieldEditorActive {
            return .passThroughToTextEditor
        }

        if modifiers.isEmpty {
            switch keyCode {
            case keyCodeSpace:
                return isRepeat ? .ignoreRepeat : .quickLook
            case keyCodeEscape:
                return .escape
            case keyCodeLeftArrow, keyCodeUpArrow:
                return .navigateSelection(delta: -1)
            case keyCodeRightArrow, keyCodeDownArrow:
                return .navigateSelection(delta: 1)
            case keyCodeDelete, keyCodeForwardDelete:
                return isRepeat ? .ignoreRepeat : .deleteSelection
            default:
                return .unhandled
            }
        }

        if modifiers == .command {
            let normalizedChar = charactersIgnoringModifiers?.lowercased()
            let matched: ShelfKeyboardCommand?
            switch normalizedChar {
            case "a":
                matched = .selectAll
            case "c":
                matched = .copy
            case "v":
                matched = .paste
            case "z":
                matched = .undo
            default:
                if normalizedChar == nil || normalizedChar?.isEmpty == true {
                    switch keyCode {
                    case keyCodeA: matched = .selectAll
                    case keyCodeC: matched = .copy
                    case keyCodeV: matched = .paste
                    case keyCodeZ: matched = .undo
                    default: matched = nil
                    }
                } else {
                    matched = nil
                }
            }

            if let matched {
                return isRepeat ? .ignoreRepeat : matched
            }
        }

        return .unhandled
    }
}

// MARK: - Removal Undo Policy & Tombstoned Temporary-File Ownership

/// Pure bounds and copy helpers governing shelf removal undo and deferred staged-file cleanup.
nonisolated enum ShelfRemovalUndoPolicy {
    /// Maximum undoable item-removal snapshots retained per shelf.
    static let maxItemUndoStackDepth: Int = 10
    /// Maximum closed-shelf undo snapshots retained by `ShelfManager`.
    static let maxClosedShelfUndoStackDepth: Int = 5
    /// Auto-hide duration for the compact inline Undo banner inside a shelf.
    static let bannerDisplayDuration: TimeInterval = 5.0
    /// Bounded TTL for per-shelf tombstoned item removals before automatic disk cleanup.
    static let defaultExpirationTTL: TimeInterval = 30.0
    /// Bounded TTL for `Clear & Close All Shelves` snapshots in the menu bar.
    static let closedShelvesExpirationTTL: TimeInterval = 60.0

    static func bannerMessage(forRemovedCount count: Int) -> String {
        count == 1 ? "Removed 1 item" : "Removed \(count) items"
    }

    static func canonicalFileURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Defense-in-depth containment check ensuring deferred cleanup ONLY ever deletes
    /// temporary staged copies strictly inside their owning shelf staging directory.
    static func isSafelyInsideStagingDirectory(_ fileURL: URL, stagingDirectory: URL) -> Bool {
        let canonicalFile = canonicalFileURL(fileURL)
        let canonicalDir = canonicalFileURL(stagingDirectory)
        let prefix = canonicalDir.path.hasSuffix("/") ? canonicalDir.path : canonicalDir.path + "/"
        return canonicalFile.path.hasPrefix(prefix) && canonicalFile.path != canonicalDir.path
    }
}

/// Ownership token for a staged temporary copy held alive inside a pending undo tombstone.
/// User-owned original files (`isTemporaryCopy == false`) are NEVER represented here.
nonisolated struct TombstonedTemporaryFile: Hashable, Sendable {
    let fileURL: URL
    let shelfStagingDirectory: URL

    init(fileURL: URL, shelfStagingDirectory: URL) {
        self.fileURL = ShelfRemovalUndoPolicy.canonicalFileURL(fileURL)
        self.shelfStagingDirectory = ShelfRemovalUndoPolicy.canonicalFileURL(shelfStagingDirectory)
    }
}

/// Lightweight UI model driving the compact inline Undo banner inside `ShelfContentView`.
nonisolated struct ShelfUndoBannerState: Equatable, Identifiable, Sendable {
    let id: UUID
    let removedCount: Int
    let message: String

    init(id: UUID, removedCount: Int) {
        self.id = id
        self.removedCount = removedCount
        self.message = ShelfRemovalUndoPolicy.bannerMessage(forRemovedCount: removedCount)
    }
}

/// Captures a single removed `ShelfItem` along with its exact pre-removal index.
struct ShelfRemovedItemRecord {
    let item: ShelfItem
    let originalIndex: Int
}

/// Restorable snapshot for one single-item or multi-item removal on a shelf.
struct ShelfRemovalSnapshot: Identifiable {
    let id: UUID
    let removedAt: Date
    /// Sorted ascending by `originalIndex` so restoration re-inserts items at exact indices.
    let entries: [ShelfRemovedItemRecord]
    let tombstonedTemporaryFiles: [TombstonedTemporaryFile]

    init(
        id: UUID = UUID(),
        removedAt: Date = Date(),
        entries: [ShelfRemovedItemRecord],
        tombstonedTemporaryFiles: [TombstonedTemporaryFile]
    ) {
        self.id = id
        self.removedAt = removedAt
        self.entries = entries.sorted { $0.originalIndex < $1.originalIndex }
        self.tombstonedTemporaryFiles = tombstonedTemporaryFiles
    }

    var itemCount: Int { entries.count }

    var bannerState: ShelfUndoBannerState {
        ShelfUndoBannerState(id: id, removedCount: entries.count)
    }
}

/// Bounded LIFO undo buffer for item removals on a single shelf.
/// Transfers staged temporary-file ownership into tombstones on removal, returns ownership intact
/// on Undo, and triggers deferred deletion on stack-depth eviction, TTL expiration, or purge.
@MainActor
final class ShelfRemovalUndoBuffer {
    let maxDepth: Int
    let expirationTTL: TimeInterval
    private(set) var snapshots: [ShelfRemovalSnapshot] = []
    private let onPurgeTemporaryFiles: ([TombstonedTemporaryFile], Bool) -> Void

    init(
        maxDepth: Int = ShelfRemovalUndoPolicy.maxItemUndoStackDepth,
        expirationTTL: TimeInterval = ShelfRemovalUndoPolicy.defaultExpirationTTL,
        onPurgeTemporaryFiles: @escaping ([TombstonedTemporaryFile], Bool) -> Void = { _, _ in }
    ) {
        self.maxDepth = max(1, maxDepth)
        self.expirationTTL = max(0, expirationTTL)
        self.onPurgeTemporaryFiles = onPurgeTemporaryFiles
    }

    var isEmpty: Bool { snapshots.isEmpty }
    var count: Int { snapshots.count }
    var latestSnapshot: ShelfRemovalSnapshot? { snapshots.last }

    var nextExpirationDate: Date? {
        snapshots.first.map { $0.removedAt.addingTimeInterval(expirationTTL) }
    }

    var tombstonedTemporaryFiles: [TombstonedTemporaryFile] {
        snapshots.flatMap(\.tombstonedTemporaryFiles)
    }

    var tombstonedTemporaryFileURLs: Set<URL> {
        Set(tombstonedTemporaryFiles.map(\.fileURL))
    }

    /// Pushes a new removal snapshot after purging expired entries and enforcing `maxDepth`.
    @discardableResult
    func push(
        entries: [ShelfRemovedItemRecord],
        shelfStagingDirectory: URL,
        now: Date = Date(),
        synchronousCleanup: Bool = false
    ) -> ShelfRemovalSnapshot? {
        guard !entries.isEmpty else { return nil }
        _ = purgeExpired(now: now, synchronousCleanup: synchronousCleanup)

        let canonicalStagingDir = ShelfRemovalUndoPolicy.canonicalFileURL(shelfStagingDirectory)
        var seenTempURLs = Set<URL>()
        var tempFiles: [TombstonedTemporaryFile] = []
        for entry in entries {
            guard let tempURL = entry.item.temporaryFileURL else { continue }
            let canonicalTemp = ShelfRemovalUndoPolicy.canonicalFileURL(tempURL)
            if seenTempURLs.insert(canonicalTemp).inserted {
                tempFiles.append(
                    TombstonedTemporaryFile(
                        fileURL: canonicalTemp,
                        shelfStagingDirectory: canonicalStagingDir
                    )
                )
            }
        }

        let snapshot = ShelfRemovalSnapshot(
            removedAt: now,
            entries: entries,
            tombstonedTemporaryFiles: tempFiles
        )
        snapshots.append(snapshot)

        var evictedFiles: [TombstonedTemporaryFile] = []
        while snapshots.count > maxDepth {
            let evicted = snapshots.removeFirst()
            evictedFiles.append(contentsOf: evicted.tombstonedTemporaryFiles)
        }

        if !evictedFiles.isEmpty {
            notifyPurge(evictedFiles, synchronous: synchronousCleanup)
        }

        return snapshot
    }

    /// Pops the newest non-expired snapshot for Undo without deleting its temporary files.
    func popLatestForUndo(
        now: Date = Date(),
        synchronousCleanup: Bool = false
    ) -> ShelfRemovalSnapshot? {
        _ = purgeExpired(now: now, synchronousCleanup: synchronousCleanup)
        guard !snapshots.isEmpty else { return nil }
        return snapshots.removeLast()
    }

    /// Extracts the newest non-expired snapshot when a shelf auto-closes immediately after clearing
    /// so ownership of its tombstoned temporary files can be handed to `ClosedShelvesUndoBuffer`.
    func extractLatestForShelfClose(
        now: Date = Date(),
        synchronousCleanup: Bool = false
    ) -> ShelfRemovalSnapshot? {
        popLatestForUndo(now: now, synchronousCleanup: synchronousCleanup)
    }

    /// Purges all snapshots whose age `>= expirationTTL` and deletes their tombstoned temp files.
    @discardableResult
    func purgeExpired(
        now: Date = Date(),
        synchronousCleanup: Bool = false
    ) -> Int {
        guard !snapshots.isEmpty else { return 0 }
        var kept: [ShelfRemovalSnapshot] = []
        var expiredFiles: [TombstonedTemporaryFile] = []
        var expiredCount = 0

        for snapshot in snapshots {
            if now.timeIntervalSince(snapshot.removedAt) >= expirationTTL {
                expiredCount += 1
                expiredFiles.append(contentsOf: snapshot.tombstonedTemporaryFiles)
            } else {
                kept.append(snapshot)
            }
        }

        guard expiredCount > 0 else { return 0 }
        snapshots = kept
        if !expiredFiles.isEmpty {
            notifyPurge(expiredFiles, synchronous: synchronousCleanup)
        }
        return expiredCount
    }

    /// Purges all pending snapshots and deletes their tombstoned temp files.
    func purgeAll(
        excludingURLs: Set<URL> = [],
        synchronousCleanup: Bool = false
    ) {
        guard !snapshots.isEmpty else { return }
        let normalizedExclusions = Set(excludingURLs.map { ShelfRemovalUndoPolicy.canonicalFileURL($0) })
        let filesToPurge = snapshots
            .flatMap(\.tombstonedTemporaryFiles)
            .filter { !normalizedExclusions.contains($0.fileURL) }
        snapshots.removeAll()
        if !filesToPurge.isEmpty {
            onPurgeTemporaryFiles(filesToPurge, synchronousCleanup)
        }
    }

    private func notifyPurge(_ candidates: [TombstonedTemporaryFile], synchronous: Bool) {
        let stillReferenced = tombstonedTemporaryFileURLs
        let filtered = candidates.filter { !stillReferenced.contains($0.fileURL) }
        guard !filtered.isEmpty else { return }
        onPurgeTemporaryFiles(filtered, synchronous)
    }
}

// MARK: - Closed Shelves Undo Snapshot & Buffer (Clear & Close All Shelves / Clear-Close)

/// Full restorable snapshot of one closed non-empty shelf.
struct ClosedShelfSnapshot: Identifiable {
    let id: UUID
    let shelfNumber: Int
    let customTitle: String?
    let colorVariation: ShelfColorVariation
    let assignedRandomTheme: ShelfTheme?
    let isPinned: Bool
    let isAutoHidden: Bool
    let isDockedToEdge: Bool
    let dockedEdge: ScreenEdge
    let displayID: Int?
    let expandedFrame: NSRect
    let items: [ShelfItem]
    let sourceStagingDirectory: URL
    let tombstonedTemporaryFiles: [TombstonedTemporaryFile]

    init(
        id: UUID,
        shelfNumber: Int,
        customTitle: String?,
        colorVariation: ShelfColorVariation,
        assignedRandomTheme: ShelfTheme?,
        isPinned: Bool,
        isAutoHidden: Bool,
        isDockedToEdge: Bool,
        dockedEdge: ScreenEdge,
        displayID: Int?,
        expandedFrame: NSRect,
        items: [ShelfItem],
        sourceStagingDirectory: URL,
        tombstonedTemporaryFiles: [TombstonedTemporaryFile]? = nil
    ) {
        self.id = id
        self.shelfNumber = shelfNumber
        self.customTitle = ShelfTitleFormatter.normalizedCustomTitle(customTitle)
        self.colorVariation = colorVariation
        self.assignedRandomTheme = assignedRandomTheme
        self.isPinned = isPinned
        self.isAutoHidden = isAutoHidden
        self.isDockedToEdge = isDockedToEdge
        self.dockedEdge = dockedEdge
        self.displayID = displayID
        self.expandedFrame = expandedFrame
        self.items = items
        let canonicalStaging = ShelfRemovalUndoPolicy.canonicalFileURL(sourceStagingDirectory)
        self.sourceStagingDirectory = canonicalStaging
        if let tombstonedTemporaryFiles {
            self.tombstonedTemporaryFiles = tombstonedTemporaryFiles
        } else {
            var seen = Set<URL>()
            var collected: [TombstonedTemporaryFile] = []
            for item in items {
                guard let tempURL = item.temporaryFileURL else { continue }
                let canonical = ShelfRemovalUndoPolicy.canonicalFileURL(tempURL)
                if seen.insert(canonical).inserted {
                    collected.append(
                        TombstonedTemporaryFile(
                            fileURL: canonical,
                            shelfStagingDirectory: canonicalStaging
                        )
                    )
                }
            }
            self.tombstonedTemporaryFiles = collected
        }
    }

    var displayTitle: String {
        ShelfTitleFormatter.displayTitle(customTitle: customTitle, shelfNumber: shelfNumber)
    }
}

/// Atomic group of one or more closed non-empty shelves captured from `Clear & Close All Shelves`
/// or from closing a non-empty shelf via clear.
struct ClosedShelvesUndoSnapshot: Identifiable {
    let id: UUID
    let closedAt: Date
    let shelves: [ClosedShelfSnapshot]

    init(
        id: UUID = UUID(),
        closedAt: Date = Date(),
        shelves: [ClosedShelfSnapshot]
    ) {
        self.id = id
        self.closedAt = closedAt
        self.shelves = shelves
    }

    var totalItemCount: Int {
        shelves.reduce(0) { $0 + $1.items.count }
    }

    var tombstonedTemporaryFiles: [TombstonedTemporaryFile] {
        shelves.flatMap(\.tombstonedTemporaryFiles)
    }

    var tombstonedTemporaryFileURLs: Set<URL> {
        Set(tombstonedTemporaryFiles.map(\.fileURL))
    }
}

/// Bounded LIFO undo buffer for closed non-empty shelves with TTL expiration and deferred temp cleanup.
@MainActor
final class ClosedShelvesUndoBuffer {
    let maxDepth: Int
    let expirationTTL: TimeInterval
    private(set) var snapshots: [ClosedShelvesUndoSnapshot] = []
    private let onPurgeTemporaryFiles: ([TombstonedTemporaryFile], Bool) -> Void

    init(
        maxDepth: Int = ShelfRemovalUndoPolicy.maxClosedShelfUndoStackDepth,
        expirationTTL: TimeInterval = ShelfRemovalUndoPolicy.closedShelvesExpirationTTL,
        onPurgeTemporaryFiles: @escaping ([TombstonedTemporaryFile], Bool) -> Void = { _, _ in }
    ) {
        self.maxDepth = max(1, maxDepth)
        self.expirationTTL = max(0, expirationTTL)
        self.onPurgeTemporaryFiles = onPurgeTemporaryFiles
    }

    var isEmpty: Bool { snapshots.isEmpty }
    var count: Int { snapshots.count }
    var latestSnapshot: ClosedShelvesUndoSnapshot? { snapshots.last }

    var nextExpirationDate: Date? {
        snapshots.first.map { $0.closedAt.addingTimeInterval(expirationTTL) }
    }

    var tombstonedTemporaryFiles: [TombstonedTemporaryFile] {
        snapshots.flatMap(\.tombstonedTemporaryFiles)
    }

    var tombstonedTemporaryFileURLs: Set<URL> {
        Set(tombstonedTemporaryFiles.map(\.fileURL))
    }

    func hasPendingUndo(now: Date = Date(), synchronousCleanup: Bool = false) -> Bool {
        _ = purgeExpired(now: now, synchronousCleanup: synchronousCleanup)
        return !snapshots.isEmpty
    }

    @discardableResult
    func push(
        shelves: [ClosedShelfSnapshot],
        now: Date = Date(),
        synchronousCleanup: Bool = false
    ) -> ClosedShelvesUndoSnapshot? {
        let nonEmpty = shelves.filter { !$0.items.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }
        _ = purgeExpired(now: now, synchronousCleanup: synchronousCleanup)

        let snapshot = ClosedShelvesUndoSnapshot(closedAt: now, shelves: nonEmpty)
        snapshots.append(snapshot)

        var evictedFiles: [TombstonedTemporaryFile] = []
        while snapshots.count > maxDepth {
            let evicted = snapshots.removeFirst()
            evictedFiles.append(contentsOf: evicted.tombstonedTemporaryFiles)
        }

        if !evictedFiles.isEmpty {
            notifyPurge(evictedFiles, synchronous: synchronousCleanup)
        }
        return snapshot
    }

    func popLatestForUndo(
        now: Date = Date(),
        synchronousCleanup: Bool = false
    ) -> ClosedShelvesUndoSnapshot? {
        _ = purgeExpired(now: now, synchronousCleanup: synchronousCleanup)
        guard !snapshots.isEmpty else { return nil }
        return snapshots.removeLast()
    }

    @discardableResult
    func purgeExpired(
        now: Date = Date(),
        synchronousCleanup: Bool = false
    ) -> Int {
        guard !snapshots.isEmpty else { return 0 }
        var kept: [ClosedShelvesUndoSnapshot] = []
        var expiredFiles: [TombstonedTemporaryFile] = []
        var expiredCount = 0

        for snapshot in snapshots {
            if now.timeIntervalSince(snapshot.closedAt) >= expirationTTL {
                expiredCount += 1
                expiredFiles.append(contentsOf: snapshot.tombstonedTemporaryFiles)
            } else {
                kept.append(snapshot)
            }
        }

        guard expiredCount > 0 else { return 0 }
        snapshots = kept
        if !expiredFiles.isEmpty {
            notifyPurge(expiredFiles, synchronous: synchronousCleanup)
        }
        return expiredCount
    }

    func purgeAll(synchronousCleanup: Bool = false) {
        guard !snapshots.isEmpty else { return }
        let filesToPurge = snapshots.flatMap(\.tombstonedTemporaryFiles)
        snapshots.removeAll()
        if !filesToPurge.isEmpty {
            onPurgeTemporaryFiles(filesToPurge, synchronousCleanup)
        }
    }

    private func notifyPurge(_ candidates: [TombstonedTemporaryFile], synchronous: Bool) {
        let stillReferenced = tombstonedTemporaryFileURLs
        let filtered = candidates.filter { !stillReferenced.contains($0.fileURL) }
        guard !filtered.isEmpty else { return }
        onPurgeTemporaryFiles(filtered, synchronous)
    }
}
