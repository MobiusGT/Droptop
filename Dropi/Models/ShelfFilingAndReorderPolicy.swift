import CoreGraphics
import Foundation

// MARK: - Recent Filing Folders (MRU, Deduplicated, Capped at 8)

/// Display model for a recent destination folder shown inside the `Copy to…` / `Move to…` submenus.
nonisolated struct RecentFolderDisplayEntry: Equatable, Hashable, Sendable {
    let path: String
    let url: URL
    let folderName: String
    /// Non-nil only when two or more displayed recent folders share the same `folderName`.
    let disambiguatedParentPath: String?

    var menuTitle: String {
        if let disambiguatedParentPath, !disambiguatedParentPath.isEmpty {
            return "\(folderName) — \(disambiguatedParentPath)"
        }
        return folderName
    }
}

/// Pure, actor-independent MRU normalization and basename disambiguation for recent filing folders.
nonisolated enum ShelfRecentFoldersPolicy {
    static let maxRecentFolders: Int = 8

    /// Standardizes a raw filesystem folder path (trimming whitespace, expanding leading `~`,
    /// resolving `.` / `..`, and stripping trailing slashes except `"/"`). Returns `nil` if blank.
    static func normalizePath(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let expanded = (trimmed as NSString).expandingTildeInPath
        var standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
        while standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized.isEmpty ? nil : standardized
    }

    /// Deduplicates `rawPaths` in MRU order (keeping the first occurrence of each path) and caps at `maxCount`.
    static func normalize(_ rawPaths: [String], maxCount: Int = maxRecentFolders) -> [String] {
        let cap = max(0, maxCount)
        guard cap > 0 else { return [] }

        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(rawPaths.count, cap))

        for raw in rawPaths {
            guard let normalized = normalizePath(raw) else { continue }
            guard seen.insert(normalized).inserted else { continue }
            result.append(normalized)
            if result.count == cap {
                break
            }
        }
        return result
    }

    /// Inserts or promotes `folderPath` to index `0` (most recent), deduplicating and enforcing `maxCount`.
    static func recording(
        _ folderPath: String,
        into existingPaths: [String],
        maxCount: Int = maxRecentFolders
    ) -> [String] {
        guard let normalized = normalizePath(folderPath) else {
            return normalize(existingPaths, maxCount: maxCount)
        }
        return normalize([normalized] + existingPaths, maxCount: maxCount)
    }

    /// Inserts or promotes a file URL folder to index `0` (most recent), deduplicating and enforcing `maxCount`.
    static func recording(
        _ folderURL: URL,
        into existingPaths: [String],
        maxCount: Int = maxRecentFolders
    ) -> [String] {
        guard folderURL.isFileURL else {
            return normalize(existingPaths, maxCount: maxCount)
        }
        return recording(folderURL.standardizedFileURL.path, into: existingPaths, maxCount: maxCount)
    }

    /// Abbreviates `path` relative to `homeDirectoryPath` using `~` when inside the home directory.
    static func abbreviatePath(_ path: String, homeDirectoryPath: String) -> String {
        guard let normalizedPath = normalizePath(path) else { return path }
        guard let normalizedHome = normalizePath(homeDirectoryPath), normalizedHome != "/" else {
            return normalizedPath
        }
        if normalizedPath == normalizedHome {
            return "~"
        }
        let homePrefix = normalizedHome + "/"
        if normalizedPath.hasPrefix(homePrefix) {
            return "~/" + String(normalizedPath.dropFirst(homePrefix.count))
        }
        return normalizedPath
    }

    /// Builds ordered display entries for existing recent folders, appending an abbreviated parent path
    /// ONLY when two or more folders in the displayed list share the same folder name.
    static func displayEntries(
        for rawPaths: [String],
        homeDirectoryPath: String = NSHomeDirectory(),
        directoryExists: (String) -> Bool = { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
    ) -> [RecentFolderDisplayEntry] {
        let normalizedPaths = normalize(rawPaths)
        let existingPaths = normalizedPaths.filter(directoryExists)
        guard !existingPaths.isEmpty else { return [] }

        var nameCounts: [String: Int] = [:]
        let rawNames: [String] = existingPaths.map { path in
            let name = folderDisplayName(forPath: path)
            nameCounts[name.lowercased(), default: 0] += 1
            return name
        }

        return zip(existingPaths, rawNames).map { path, folderName in
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let isDuplicateName = (nameCounts[folderName.lowercased()] ?? 0) > 1
            let disambiguatedParent: String?
            if isDuplicateName {
                let parentPath = url.deletingLastPathComponent().path
                disambiguatedParent = abbreviatePath(parentPath, homeDirectoryPath: homeDirectoryPath)
            } else {
                disambiguatedParent = nil
            }
            return RecentFolderDisplayEntry(
                path: path,
                url: url,
                folderName: folderName,
                disambiguatedParentPath: disambiguatedParent
            )
        }
    }

    private static func folderDisplayName(forPath path: String) -> String {
        if path == "/" {
            return "/"
        }
        let name = URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
        return name.isEmpty ? path : name
    }
}

// MARK: - Right-Click Filing Policy (Copy to… / Move to…)

nonisolated enum ShelfFilingOperation: String, Equatable, Hashable, Sendable {
    case copy
    case move
}

nonisolated struct ShelfFilingItemDescriptor: Equatable, Hashable, Sendable {
    let id: UUID
    let fileURL: URL
    let isDirectory: Bool
    let isTemporaryCopy: Bool
}

nonisolated struct ShelfFilingOutcome: Equatable, Hashable, Sendable {
    let operation: ShelfFilingOperation
    let destinationDirectory: URL
    let filedItemIDs: [UUID]
    let destinationURLs: [URL]
    let skippedItemIDs: [UUID]
    let failedItemIDs: [UUID]

    /// Shelf item IDs that should be removed from `ShelfStore` after filing succeeds.
    /// `Copy to…` always preserves shelf items; `Move to…` removes only successfully filed items.
    var shouldRemoveFromShelfIDs: Set<UUID> {
        switch operation {
        case .copy:
            return []
        case .move:
            return Set(filedItemIDs)
        }
    }
}

/// Pure, actor-independent filing rules: collision-safe destination naming, multi-selection
/// target resolution, folder containment guards, and safe `StagedFileOwnership` copy/move execution.
nonisolated enum ShelfFilingPolicy {
    /// Resolves which item IDs a right-click action targets:
    /// - If `clickedItemID` belongs to an active multi-selection (`selectedIDs.count > 1`),
    ///   targets all selected items in shelf order.
    /// - Otherwise, targets only `[clickedItemID]`.
    static func targetItemIDsForContextAction<ID: Hashable>(
        clickedItemID: ID,
        orderedItemIDs: [ID],
        selectedIDs: Set<ID>
    ) -> [ID] {
        if selectedIDs.contains(clickedItemID) && selectedIDs.count > 1 {
            return orderedItemIDs.filter { selectedIDs.contains($0) }
        }
        return orderedItemIDs.contains(clickedItemID) ? [clickedItemID] : []
    }

    /// Generates a collision-safe destination URL inside `destinationDirectory` without ever
    /// overwriting an existing entry (`Report.pdf` → `Report 2.pdf` → `Report 3.pdf`).
    /// For regular folders (`isDirectory == true`), appends the numeric suffix to the full folder
    /// name without splitting dotted version/release names.
    static func collisionSafeDestinationURL(
        forSourceName sourceName: String,
        isDirectory: Bool,
        in destinationDirectory: URL,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        let trimmed = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = (trimmed.isEmpty || trimmed == "/" || trimmed == "." || trimmed == "..")
            ? "Item"
            : trimmed

        let firstCandidate = destinationDirectory.appendingPathComponent(
            cleanName,
            isDirectory: isDirectory
        )
        if !fileExists(firstCandidate) {
            return firstCandidate
        }

        let (stem, ext) = splitNameForCollisionSuffix(cleanName, isDirectory: isDirectory)
        for suffix in 2...9999 {
            let candidateName = ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)"
            let candidate = destinationDirectory.appendingPathComponent(
                candidateName,
                isDirectory: isDirectory
            )
            if !fileExists(candidate) {
                return candidate
            }
        }

        let uniqueToken = String(UUID().uuidString.prefix(8))
        let fallbackName = ext.isEmpty ? "\(stem) \(uniqueToken)" : "\(stem) \(uniqueToken).\(ext)"
        return destinationDirectory.appendingPathComponent(fallbackName, isDirectory: isDirectory)
    }

    /// Returns `true` when `candidateDirectory` is equal to `sourceDirectory` or nested inside it
    /// (preventing impossible folder-into-self / folder-into-descendant copies or moves).
    static func isSameOrDescendantDirectory(
        _ candidateDirectory: URL,
        of sourceDirectory: URL
    ) -> Bool {
        let canonicalCandidate = canonicalURL(candidateDirectory)
        let canonicalSource = canonicalURL(sourceDirectory)
        if canonicalCandidate.path == canonicalSource.path {
            return true
        }
        let sourcePrefix = canonicalSource.path.hasSuffix("/")
            ? canonicalSource.path
            : canonicalSource.path + "/"
        return canonicalCandidate.path.hasPrefix(sourcePrefix)
    }

    /// Executes `Copy to…` or `Move to…` for `items` into `destinationDirectory` with strict
    /// collision-safe naming and `StagedFileOwnership` safety:
    /// - `.copy`: copies every item to a collision-safe destination and leaves source + shelf intact.
    /// - `.move` on user-owned original (`!isTemporaryCopy`):
    ///   - If already directly inside `destinationDirectory`, leaves the file untouched in place.
    ///   - Otherwise moves atomically (`moveItem`), falling back to copy → verify → remove source
    ///     (with destination rollback on source-remove failure) across volume boundaries.
    /// - `.move` on temporary staged copy (`isTemporaryCopy`):
    ///   - Copies to a collision-safe destination and verifies existence; leaves deletion of the
    ///     temporary staging file to `ShelfStore`'s retention-aware cleanup upon item removal.
    static func execute(
        operation: ShelfFilingOperation,
        items: [ShelfFilingItemDescriptor],
        to destinationDirectory: URL,
        skippedItemIDs: [UUID] = [],
        fileManager: FileManager = .default
    ) -> ShelfFilingOutcome {
        let canonicalDestDir = canonicalURL(destinationDirectory)
        var isDestDir: ObjCBool = false
        guard fileManager.fileExists(atPath: canonicalDestDir.path, isDirectory: &isDestDir),
              isDestDir.boolValue else {
            return ShelfFilingOutcome(
                operation: operation,
                destinationDirectory: canonicalDestDir,
                filedItemIDs: [],
                destinationURLs: [],
                skippedItemIDs: skippedItemIDs,
                failedItemIDs: items.map(\.id)
            )
        }

        var filedIDs: [UUID] = []
        var destinationURLs: [URL] = []
        var failedIDs: [UUID] = []

        for item in items {
            // File the selected directory entry, never the target of a symbolic link.
            let source = item.fileURL.standardizedFileURL
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
                failedIDs.append(item.id)
                continue
            }

            if isDirectory.boolValue && isSameOrDescendantDirectory(canonicalDestDir, of: source) {
                failedIDs.append(item.id)
                continue
            }

            if operation == .move && !item.isTemporaryCopy {
                let sourceParent = canonicalURL(source.deletingLastPathComponent())
                if sourceParent.path == canonicalDestDir.path {
                    filedIDs.append(item.id)
                    destinationURLs.append(source)
                    continue
                }
            }

            let targetURL = collisionSafeDestinationURL(
                forSourceName: source.lastPathComponent,
                isDirectory: item.isDirectory,
                in: canonicalDestDir,
                fileExists: { (try? fileManager.attributesOfItem(atPath: $0.path)) != nil }
            )

            do {
                switch operation {
                case .copy:
                    try fileManager.copyItem(at: source, to: targetURL)
                case .move:
                    if item.isTemporaryCopy {
                        // Copy out of staging without moving directly so active clipboard/drag
                        // retention cannot be broken; `ShelfStore` removes & safely cleans up
                        // unretained temporary copies immediately after this returns.
                        try fileManager.copyItem(at: source, to: targetURL)
                        guard fileManager.fileExists(atPath: targetURL.path) else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                    } else {
                        try moveUserOwnedItem(
                            from: source,
                            to: targetURL,
                            fileManager: fileManager
                        )
                    }
                }
                filedIDs.append(item.id)
                destinationURLs.append(targetURL)
            } catch {
                failedIDs.append(item.id)
            }
        }

        return ShelfFilingOutcome(
            operation: operation,
            destinationDirectory: canonicalDestDir,
            filedItemIDs: filedIDs,
            destinationURLs: destinationURLs,
            skippedItemIDs: skippedItemIDs,
            failedItemIDs: failedIDs
        )
    }

    private static func moveUserOwnedItem(
        from sourceURL: URL,
        to destinationURL: URL,
        fileManager: FileManager
    ) throws {
        do {
            try fileManager.moveItem(at: sourceURL, to: destinationURL)
        } catch let moveError {
            // Never overwrite a file that appeared concurrently at `destinationURL`.
            guard !fileManager.fileExists(atPath: destinationURL.path) else {
                throw moveError
            }
            // Cross-volume fallback: copy first, verify destination, then remove original.
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
            guard fileManager.fileExists(atPath: destinationURL.path) else {
                throw CocoaError(.fileWriteUnknown)
            }
            do {
                try fileManager.removeItem(at: sourceURL)
            } catch {
                // Roll back the destination copy so we never leave silent duplicates on failure.
                try? fileManager.removeItem(at: destinationURL)
                throw error
            }
        }
    }

    private static func splitNameForCollisionSuffix(
        _ filename: String,
        isDirectory: Bool
    ) -> (stem: String, ext: String) {
        if isDirectory {
            return (filename, "")
        }
        let nsName = filename as NSString
        let ext = nsName.pathExtension
        let stem = nsName.deletingPathExtension
        if !ext.isEmpty && !stem.isEmpty && stem != "." {
            return (stem, ext)
        }
        return (filename, "")
    }

    private static func canonicalURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }
}

// MARK: - Open With Application Ordering Policy

nonisolated struct OpenWithApplicationEntry: Equatable, Hashable, Sendable {
    let applicationURL: URL
    let displayName: String
    let isDefault: Bool

    var menuTitle: String {
        isDefault ? "\(displayName) (Default)" : displayName
    }
}

/// Pure, actor-independent ordering for the `Open With` submenu: pins the default app first
/// as `<App Name> (Default)`, deduplicates by canonical path, and sorts remaining apps alphabetically.
nonisolated enum ShelfOpenWithPolicy {
    static func appDisplayName(for applicationURL: URL) -> String {
        let lastComponent = applicationURL.lastPathComponent
        if lastComponent.lowercased().hasSuffix(".app") {
            let trimmed = String(lastComponent.dropLast(4))
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return lastComponent.isEmpty ? applicationURL.path : lastComponent
    }

    static func orderedApplications(
        compatibleAppURLs: [URL],
        defaultAppURL: URL?,
        displayNameProvider: (URL) -> String = appDisplayName(for:)
    ) -> [OpenWithApplicationEntry] {
        func canonicalKey(_ url: URL) -> String {
            url.standardizedFileURL.resolvingSymlinksInPath().path
        }

        var seenKeys = Set<String>()
        var defaultEntry: OpenWithApplicationEntry?

        if let defaultAppURL {
            let key = canonicalKey(defaultAppURL)
            seenKeys.insert(key)
            let name = cleanedDisplayName(displayNameProvider(defaultAppURL), fallbackURL: defaultAppURL)
            defaultEntry = OpenWithApplicationEntry(
                applicationURL: defaultAppURL.standardizedFileURL,
                displayName: name,
                isDefault: true
            )
        }

        var otherEntries: [OpenWithApplicationEntry] = []
        otherEntries.reserveCapacity(compatibleAppURLs.count)

        for appURL in compatibleAppURLs {
            let key = canonicalKey(appURL)
            guard seenKeys.insert(key).inserted else { continue }
            let name = cleanedDisplayName(displayNameProvider(appURL), fallbackURL: appURL)
            otherEntries.append(
                OpenWithApplicationEntry(
                    applicationURL: appURL.standardizedFileURL,
                    displayName: name,
                    isDefault: false
                )
            )
        }

        otherEntries.sort { lhs, rhs in
            let comparison = lhs.displayName.localizedStandardCompare(rhs.displayName)
            if comparison != .orderedSame {
                return comparison == .orderedAscending
            }
            return lhs.applicationURL.path < rhs.applicationURL.path
        }

        if let defaultEntry {
            return [defaultEntry] + otherEntries
        }
        return otherEntries
    }

    private static func cleanedDisplayName(_ rawName: String, fallbackURL: URL) -> String {
        var cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasSuffix(".app") {
            cleaned = String(cleaned.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.isEmpty ? appDisplayName(for: fallbackURL) : cleaned
    }
}

// MARK: - In-Shelf Reorder Index Math

nonisolated enum ShelfItemMoveDirection: Equatable, Hashable, Sendable {
    case up
    case down
}

/// Pure, actor-independent reorder index math shared by drag-and-drop reordering and
/// accessible VoiceOver `Move Up` / `Move Down` actions.
nonisolated enum ShelfReorderPolicy {
    /// Reorders `orderedIDs` by moving all IDs present in `movingIDs` (preserving their
    /// relative shelf order) to insertion gap `insertionIndex` in `0...orderedIDs.count`.
    ///
    /// Gap index semantics:
    /// - `0`: before the first item
    /// - `k`: immediately before the item currently at index `k`
    /// - `orderedIDs.count`: after the last item
    static func reorderedIDs<ID: Hashable>(
        _ orderedIDs: [ID],
        movingIDs: Set<ID>,
        toInsertionIndex insertionIndex: Int
    ) -> [ID] {
        guard !orderedIDs.isEmpty, !movingIDs.isEmpty else { return orderedIDs }

        let clampedTarget = min(max(insertionIndex, 0), orderedIDs.count)
        let moving = orderedIDs.filter { movingIDs.contains($0) }
        guard !moving.isEmpty, moving.count < orderedIDs.count else { return orderedIDs }

        var removedBeforeTarget = 0
        for index in 0..<clampedTarget where movingIDs.contains(orderedIDs[index]) {
            removedBeforeTarget += 1
        }

        var remaining = orderedIDs.filter { !movingIDs.contains($0) }
        let adjustedIndex = min(max(clampedTarget - removedBeforeTarget, 0), remaining.count)
        remaining.insert(contentsOf: moving, at: adjustedIndex)
        return remaining
    }

    /// Returns `true` when moving `movingIDs` to `insertionIndex` produces a distinct order.
    static func wouldChangeOrder<ID: Hashable>(
        _ orderedIDs: [ID],
        movingIDs: Set<ID>,
        toInsertionIndex insertionIndex: Int
    ) -> Bool {
        reorderedIDs(orderedIDs, movingIDs: movingIDs, toInsertionIndex: insertionIndex) != orderedIDs
    }

    /// Steps a single item one slot `.up` or `.down`, returning `orderedIDs` unchanged at bounds.
    static func steppedIDs<ID: Hashable>(
        _ orderedIDs: [ID],
        id: ID,
        direction: ShelfItemMoveDirection
    ) -> [ID] {
        guard let index = orderedIDs.firstIndex(of: id) else { return orderedIDs }
        switch direction {
        case .up:
            guard index > 0 else { return orderedIDs }
            return reorderedIDs(orderedIDs, movingIDs: [id], toInsertionIndex: index - 1)
        case .down:
            guard index < orderedIDs.count - 1 else { return orderedIDs }
            return reorderedIDs(orderedIDs, movingIDs: [id], toInsertionIndex: index + 2)
        }
    }

    /// Returns whether an item at `itemIndex` inside a list of `itemCount` items can move in `direction`.
    static func canMove(itemIndex: Int, itemCount: Int, direction: ShelfItemMoveDirection) -> Bool {
        guard itemIndex >= 0, itemIndex < itemCount, itemCount > 1 else { return false }
        switch direction {
        case .up:
            return itemIndex > 0
        case .down:
            return itemIndex < itemCount - 1
        }
    }

    /// Resolves a pointer Y coordinate into an insertion gap index in `0...rowMidYs.count`
    /// given top-to-bottom ordered row midpoints.
    /// - When `isYIncreasingDownward == false` (AppKit window/NSView coordinates), row 0 has the
    ///   largest `midY` and the last row has the smallest `midY`.
    /// - When `isYIncreasingDownward == true` (SwiftUI/flipped coordinates), row 0 has the
    ///   smallest `midY` and the last row has the largest `midY`.
    static func insertionIndex(
        forPointerY pointerY: CGFloat,
        rowMidYs: [CGFloat],
        isYIncreasingDownward: Bool
    ) -> Int {
        guard !rowMidYs.isEmpty else { return 0 }
        if isYIncreasingDownward {
            for (index, midY) in rowMidYs.enumerated() where pointerY < midY {
                return index
            }
            return rowMidYs.count
        } else {
            for (index, midY) in rowMidYs.enumerated() where pointerY >= midY {
                return index
            }
            return rowMidYs.count
        }
    }
}

// MARK: - VoiceOver Accessibility Formatting Helpers

/// Pure, actor-independent VoiceOver label and hint formatters for shelf rows, headers,
/// drag pills, and auto-hide edge tabs.
nonisolated enum ShelfAccessibilityFormatter {
    static let shelfHeaderHint = "Double-click to rename shelf, or drag to reposition."
    static let autoHideTabHint = "Hover or activate to expand docked shelf."
    static let dragPillHint = "Drag out of the shelf to move items, or hold Option while dragging to copy."

    static func rowLabel(
        displayName: String,
        subtitle: String,
        kindLabel: String,
        isSelected: Bool
    ) -> String {
        let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKind = kindLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSubtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)

        var parts: [String] = []
        if !cleanName.isEmpty {
            parts.append(cleanName)
        }
        if !cleanKind.isEmpty {
            parts.append(cleanKind)
        }
        if !cleanSubtitle.isEmpty,
           cleanSubtitle.caseInsensitiveCompare(cleanKind) != .orderedSame {
            parts.append(cleanSubtitle)
        }
        if isSelected {
            parts.append("Selected")
        }
        return parts.joined(separator: ", ")
    }

    static func rowHint(canOpen: Bool) -> String {
        if canOpen {
            return "Double-click to open, drag to move or reorder, or use actions to Quick Look, reorder, or remove."
        }
        return "Drag to move or reorder, or use actions to Quick Look, reorder, or remove."
    }

    static func autoHideTabLabel(displayTitle: String, itemCount: Int) -> String {
        let title = displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTitle = title.isEmpty ? "Shelf" : title
        return "\(safeTitle), \(itemCountPhrase(itemCount)), docked"
    }

    static func shelfHeaderLabel(displayTitle: String, itemCount: Int) -> String {
        let title = displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTitle = title.isEmpty ? "Shelf" : title
        return "\(safeTitle), \(itemCountPhrase(itemCount))"
    }

    static func dragPillLabel(itemCount: Int, isPartialSelection: Bool) -> String {
        let safeCount = max(0, itemCount)
        if isPartialSelection {
            return safeCount == 1
                ? "Drag 1 selected item"
                : "Drag \(safeCount) selected items"
        }
        if safeCount == 1 {
            return "Drag 1 item"
        }
        return "Drag all \(safeCount) items"
    }

    private static func itemCountPhrase(_ count: Int) -> String {
        switch count {
        case ...0:
            return "empty"
        case 1:
            return "1 item"
        default:
            return "\(count) items"
        }
    }
}

// MARK: - In-Shelf Reorder Drag Session Coordination (@MainActor)

/// Companion state alongside `SelfDragState` isolating same-shelf row reordering from external
/// drag-out and cross-shelf drags without altering `SelfDragState`'s external drag semantics.
@MainActor
enum ShelfReorderDragState {
    private(set) static var sourceShelfID: UUID?
    private(set) static var draggedItemIDs: Set<UUID> = []
    private(set) static var allowsInShelfReorder: Bool = false
    private(set) static var didCompleteInShelfReorder: Bool = false

    static func begin(
        shelfID: UUID,
        itemIDs: Set<UUID>,
        allowsInShelfReorder: Bool
    ) {
        sourceShelfID = shelfID
        draggedItemIDs = itemIDs
        self.allowsInShelfReorder = allowsInShelfReorder
        didCompleteInShelfReorder = false
    }

    static func markInShelfReorderCompleted() {
        didCompleteInShelfReorder = true
    }

    static func consumeInShelfReorderCompleted() -> Bool {
        let completed = didCompleteInShelfReorder
        didCompleteInShelfReorder = false
        return completed
    }

    static func reset() {
        sourceShelfID = nil
        draggedItemIDs = []
        allowsInShelfReorder = false
        didCompleteInShelfReorder = false
    }
}

// MARK: - ShelfItem Accessibility & Filing Bridges (@MainActor)

extension ShelfItem {
    var accessibilityKindLabel: String {
        switch kind {
        case .file:
            return "File"
        case .folder:
            return "Folder"
        case .image:
            return "Image"
        case .webURL:
            return "Web link"
        case .text:
            return "Text snippet"
        }
    }

    var filingItemDescriptor: ShelfFilingItemDescriptor? {
        switch kind {
        case .file(let url, let isTemp):
            return ShelfFilingItemDescriptor(
                id: id,
                fileURL: url,
                isDirectory: false,
                isTemporaryCopy: isTemp
            )
        case .folder(let url, let isTemp):
            return ShelfFilingItemDescriptor(
                id: id,
                fileURL: url,
                isDirectory: true,
                isTemporaryCopy: isTemp
            )
        case .image, .webURL, .text:
            return nil
        }
    }
}
