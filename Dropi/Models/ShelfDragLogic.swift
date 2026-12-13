import AppKit
import Foundation

/// Distinguishes drags targeting another Droptop shelf from drags targeting external apps (Finder, Mail, etc.).
nonisolated enum ShelfDragContext: Equatable, Hashable, Sendable {
    case withinApplication
    case outsideApplication

    init(appKitContext: NSDraggingContext) {
        switch appKitContext {
        case .withinApplication:
            self = .withinApplication
        case .outsideApplication:
            self = .outsideApplication
        @unknown default:
            self = .outsideApplication
        }
    }
}

/// Semantic drag-out operation intent for shelf items.
nonisolated enum ShelfDragIntent: Equatable, Hashable, Sendable {
    case move
    case copy
}

/// Pure, actor-independent resolver for shelf drag-out operations, Option-drag copy overrides,
/// and post-drag shelf item removal.
nonisolated enum ShelfDragOperationResolver {
    /// Resolves the primary drag intent.
    /// - Holding **Option** always forces `.copy`.
    /// - Staged temporary copies dragged outside Droptop resolve to `.copy` so external apps
    ///   never move/link transient cache files.
    /// - Default drag-out resolves to `.move`.
    static func preferredIntent(
        optionKeyPressed: Bool,
        containsTemporaryCopy: Bool = false,
        context: ShelfDragContext = .outsideApplication
    ) -> ShelfDragIntent {
        if optionKeyPressed {
            return .copy
        }
        if context == .outsideApplication && containsTemporaryCopy {
            return .copy
        }
        return .move
    }

    /// Resolves the single primary `NSDragOperation` (`.copy` when Option is held or when
    /// dragging temporary copies externally; `.move` by default).
    static func resolvedOperation(
        optionKeyPressed: Bool,
        containsTemporaryCopy: Bool = false,
        context: ShelfDragContext = .outsideApplication
    ) -> NSDragOperation {
        switch preferredIntent(
            optionKeyPressed: optionKeyPressed,
            containsTemporaryCopy: containsTemporaryCopy,
            context: context
        ) {
        case .copy:
            return .copy
        case .move:
            return .move
        }
    }

    /// Resolves the `NSDraggingSource` operation mask for `context` and Option modifier state.
    /// - When **Option** is held: restricts the mask strictly to `.copy` so drop targets perform
    ///   a copy rather than a move.
    /// - Otherwise for `.outsideApplication`: offers `[.copy, .generic]` for temporary staged
    ///   copies and `[.move, .copy, .link, .generic]` for regular items (allowing AppKit to switch
    ///   dynamically to `.copy` if Option is pressed mid-drag when `ignoreModifierKeys == false`).
    /// - Otherwise for `.withinApplication`: offers `[.move, .copy]`.
    static func sourceOperationMask(
        for context: ShelfDragContext,
        optionKeyPressed: Bool,
        containsTemporaryCopy: Bool
    ) -> NSDragOperation {
        if optionKeyPressed {
            return .copy
        }
        switch context {
        case .outsideApplication:
            return containsTemporaryCopy ? [.copy, .generic] : [.move, .copy, .link, .generic]
        case .withinApplication:
            return [.move, .copy]
        }
    }

    /// Decides whether dragged-out items should be removed from the source shelf upon session end.
    /// Option-drag copies intentionally preserve the items on the shelf.
    static func shouldRemoveDraggedItemsFromShelf(
        completedOperation: NSDragOperation,
        droppedOnSameShelf: Bool,
        optionCopyForced: Bool,
        autoRemoveOnDragOut: Bool
    ) -> Bool {
        guard !completedOperation.isEmpty,
              !droppedOnSameShelf,
              autoRemoveOnDragOut,
              !optionCopyForced else {
            return false
        }
        return true
    }
}

/// Pure, actor-independent descriptor for validating and ordering a shelf drag payload.
nonisolated struct ShelfDragPayloadDescriptor: Equatable, Hashable, Sendable {
    nonisolated enum PayloadKind: Equatable, Hashable, Sendable {
        case fileURL(URL, isTemporaryCopy: Bool)
        case folderURL(URL, isTemporaryCopy: Bool)
        case imageData(byteCount: Int, fileExtension: String)
        case webURL(URL)
        case text(plain: String, hasRTF: Bool)
    }

    let id: UUID
    let kind: PayloadKind
    let suggestedFilename: String

    /// Returns `true` when the payload has non-empty, structurally valid content to drag.
    var isValidPayload: Bool {
        switch kind {
        case .fileURL(let url, _), .folderURL(let url, _):
            return url.isFileURL
                && !url.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .imageData(let byteCount, _):
            return byteCount > 0
        case .webURL(let url):
            guard let scheme = url.scheme?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !scheme.isEmpty else {
                return false
            }
            return !url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .text(let plain, let hasRTF):
            return hasRTF || !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var isTemporaryCopy: Bool {
        switch kind {
        case .fileURL(_, let isTemp), .folderURL(_, let isTemp):
            return isTemp
        case .imageData, .webURL, .text:
            return false
        }
    }
}

/// Validated, order-preserved drag stack ready to be materialized into an `NSDraggingSession`.
nonisolated struct PreparedStackDragPayload: Equatable, Sendable {
    let descriptors: [ShelfDragPayloadDescriptor]
    let containsTemporaryCopy: Bool

    var itemIDs: [UUID] { descriptors.map(\.id) }
    var isEmpty: Bool { descriptors.isEmpty }
    var isMultiItemStack: Bool { descriptors.count > 1 }
}

/// Pure planner for preparing single-item or multi-item stack drag payloads.
nonisolated enum ShelfStackPayloadPlanner {
    /// Preserves shelf item order, deduplicates repeated IDs, and skips empty/invalid entries
    /// (including missing files when `fileExists` is provided).
    static func prepareStack(
        from candidates: [ShelfDragPayloadDescriptor],
        fileExists: (URL) -> Bool = { _ in true }
    ) -> PreparedStackDragPayload {
        var seenIDs = Set<UUID>()
        var valid: [ShelfDragPayloadDescriptor] = []
        valid.reserveCapacity(candidates.count)

        for candidate in candidates {
            guard seenIDs.insert(candidate.id).inserted else { continue }
            guard candidate.isValidPayload else { continue }

            switch candidate.kind {
            case .fileURL(let url, _), .folderURL(let url, _):
                guard fileExists(url) else { continue }
            case .imageData, .webURL, .text:
                break
            }

            valid.append(candidate)
        }

        return PreparedStackDragPayload(
            descriptors: valid,
            containsTemporaryCopy: valid.contains(where: \.isTemporaryCopy)
        )
    }
}

// MARK: - ShelfItem Bridge (@MainActor)

extension ShelfItem {
    @MainActor
    var dragPayloadDescriptor: ShelfDragPayloadDescriptor {
        let payloadKind: ShelfDragPayloadDescriptor.PayloadKind
        switch kind {
        case .file(let url, let isTemp):
            payloadKind = .fileURL(url, isTemporaryCopy: isTemp)
        case .folder(let url, let isTemp):
            payloadKind = .folderURL(url, isTemporaryCopy: isTemp)
        case .image(let data, let ext, _):
            payloadKind = .imageData(byteCount: data.count, fileExtension: ext)
        case .webURL(let url, _):
            payloadKind = .webURL(url)
        case .text(let plain, let rtfData, _):
            let hasRTF = (rtfData?.isEmpty == false)
            payloadKind = .text(plain: plain, hasRTF: hasRTF)
        }
        return ShelfDragPayloadDescriptor(
            id: id,
            kind: payloadKind,
            suggestedFilename: suggestedExportFilename
        )
    }
}
