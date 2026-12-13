import CoreGraphics
import Foundation

/// Pure, actor-independent auto-close evaluation result for a shelf.
nonisolated enum ShelfAutoCloseDecision: Equatable, Hashable, Sendable {
    case keepOpen
    case dismissShelf
}

/// Pure, deterministic state machine governing per-shelf auto-close-when-empty and Pin behavior.
nonisolated struct ShelfAutoCloseStateMachine: Equatable, Sendable {
    private(set) var itemCount: Int
    private(set) var isPinned: Bool
    private(set) var autoCloseWhenEmptyEnabled: Bool
    private(set) var isTemporaryForDrag: Bool

    init(
        itemCount: Int = 0,
        isPinned: Bool = false,
        autoCloseWhenEmptyEnabled: Bool = true,
        isTemporaryForDrag: Bool = false
    ) {
        self.itemCount = max(0, itemCount)
        self.isPinned = isPinned
        self.autoCloseWhenEmptyEnabled = autoCloseWhenEmptyEnabled
        self.isTemporaryForDrag = isTemporaryForDrag
    }

    var decision: ShelfAutoCloseDecision {
        Self.evaluate(
            itemCount: itemCount,
            isPinned: isPinned,
            autoCloseWhenEmptyEnabled: autoCloseWhenEmptyEnabled,
            isTemporaryForDrag: isTemporaryForDrag
        )
    }

    /// Evaluates whether a shelf should dismiss or stay open.
    /// Dismisses only when the shelf is empty (`itemCount <= 0`), unpinned (`isPinned == false`),
    /// `autoCloseWhenEmptyEnabled == true`, and not waiting on an active drag drop.
    static func evaluate(
        itemCount: Int,
        isPinned: Bool,
        autoCloseWhenEmptyEnabled: Bool = true,
        isTemporaryForDrag: Bool = false
    ) -> ShelfAutoCloseDecision {
        guard itemCount <= 0,
              autoCloseWhenEmptyEnabled,
              !isPinned,
              !isTemporaryForDrag else {
            return .keepOpen
        }
        return .dismissShelf
    }

    /// Updates the shelf's item count and returns the resulting auto-close decision.
    @discardableResult
    mutating func updateItemCount(_ newCount: Int) -> ShelfAutoCloseDecision {
        itemCount = max(0, newCount)
        if itemCount > 0 {
            isTemporaryForDrag = false
        }
        return decision
    }

    /// Removes `removedCount` items (clamped at zero) and returns the resulting auto-close decision.
    @discardableResult
    mutating func removeItems(count removedCount: Int) -> ShelfAutoCloseDecision {
        guard removedCount > 0 else { return decision }
        return updateItemCount(max(0, itemCount - removedCount))
    }

    /// Sets the per-shelf Pin state and returns the resulting auto-close decision.
    @discardableResult
    mutating func setPinned(_ pinned: Bool) -> ShelfAutoCloseDecision {
        isPinned = pinned
        if pinned {
            isTemporaryForDrag = false
        }
        return decision
    }

    /// Toggles the per-shelf Pin state and returns the resulting auto-close decision.
    @discardableResult
    mutating func togglePinned() -> ShelfAutoCloseDecision {
        setPinned(!isPinned)
    }

    /// Ends the temporary drag-summoned grace window and evaluates whether the shelf should dismiss.
    @discardableResult
    mutating func endTemporaryDragSession() -> ShelfAutoCloseDecision {
        isTemporaryForDrag = false
        return decision
    }
}

/// Pure, actor-independent snapshot of a shelf used to enforce the single-temporary-empty-shelf
/// invariant and pull-away retraction policy without touching AppKit windows.
nonisolated struct TemporaryShelfSnapshot: Equatable, Hashable, Sendable {
    let id: UUID
    let isVisible: Bool
    let itemCount: Int
    let isPinned: Bool
    let openedTemporarilyForDrag: Bool
    let isDropTargeted: Bool
    let isDragHovered: Bool
    let hasEnteredShelf: Bool
    let frame: CGRect
    let dockedEdge: DisplayEdge
    let displayFrame: CGRect
    let triggerAnchor: CGPoint?

    init(
        id: UUID,
        isVisible: Bool = true,
        itemCount: Int = 0,
        isPinned: Bool = false,
        openedTemporarilyForDrag: Bool = true,
        isDropTargeted: Bool = false,
        isDragHovered: Bool = false,
        hasEnteredShelf: Bool = false,
        frame: CGRect,
        dockedEdge: DisplayEdge,
        displayFrame: CGRect,
        triggerAnchor: CGPoint? = nil
    ) {
        self.id = id
        self.isVisible = isVisible
        self.itemCount = max(0, itemCount)
        self.isPinned = isPinned
        self.openedTemporarilyForDrag = openedTemporarilyForDrag
        self.isDropTargeted = isDropTargeted
        self.isDragHovered = isDragHovered
        self.hasEnteredShelf = hasEnteredShelf
        self.frame = frame
        self.dockedEdge = dockedEdge
        self.displayFrame = displayFrame
        self.triggerAnchor = triggerAnchor
    }

    /// `true` only for unpinned, empty shelves that were opened temporarily for an active drag.
    var isTemporaryEmptyShelf: Bool {
        openedTemporarilyForDrag && itemCount <= 0 && !isPinned
    }
}

/// Pure, deterministic policy enforcing:
/// 1. At most ONE temporary empty edge-triggered shelf across all displays and edges at any time.
/// 2. Automatic pull-away retraction during an active drag once the cursor leaves the shelf +
///    pull-away hysteresis zone, plus immediate dismissal on drag end outside the shelf.
nonisolated enum TemporaryEmptyShelfPolicy {
    /// Default pull-away hysteresis padding (in points) around an open temporary empty shelf.
    static let defaultPullAwayHysteresis: CGFloat = 72.0
    /// Minimum overshoot allowance past the docked display edge (in points) so slight shared-seam
    /// overshoot right after opening does not instantaneously retract the newly summoned shelf.
    static let defaultSeamOvershootGrace: CGFloat = 36.0

    /// Returns the IDs of existing temporary empty shelves that must be dismissed before creating
    /// or presenting another shelf (excluding `keepingID` when reusing a specific shelf).
    /// Pinned shelves, manually created shelves, and non-empty shelves are NEVER included.
    static func temporaryEmptyShelfIDsToDismiss(
        in shelves: [TemporaryShelfSnapshot],
        keepingID: UUID? = nil
    ) -> [UUID] {
        shelves.compactMap { shelf in
            guard shelf.id != keepingID, shelf.isTemporaryEmptyShelf else {
                return nil
            }
            return shelf.id
        }
    }

    /// Computes the keep-open safe zone around a temporary empty shelf during an active drag.
    static func pullAwayKeepOpenRect(
        for shelf: TemporaryShelfSnapshot,
        hysteresis: CGFloat = defaultPullAwayHysteresis,
        seamOvershootGrace: CGFloat = defaultSeamOvershootGrace
    ) -> CGRect {
        let pad = max(0, hysteresis)
        let overshoot = max(0, seamOvershootGrace)

        let minX: CGFloat
        let maxX: CGFloat
        switch shelf.dockedEdge {
        case .left:
            minX = min(shelf.frame.minX - pad, shelf.displayFrame.minX - overshoot)
            maxX = shelf.frame.maxX + pad
        case .right:
            minX = shelf.frame.minX - pad
            maxX = max(shelf.frame.maxX + pad, shelf.displayFrame.maxX + overshoot)
        }

        var minY = shelf.frame.minY - pad
        var maxY = shelf.frame.maxY + pad
        if !shelf.hasEnteredShelf, let anchor = shelf.triggerAnchor {
            minY = min(minY, anchor.y - pad)
            maxY = max(maxY, anchor.y + pad)
        }

        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    /// Returns `true` when an active drag has pulled away outside the temporary empty shelf's
    /// keep-open zone and the shelf should cleanly retract.
    static func shouldRetractDuringDrag(
        shelf: TemporaryShelfSnapshot,
        cursorLocation: CGPoint,
        hysteresis: CGFloat = defaultPullAwayHysteresis,
        seamOvershootGrace: CGFloat = defaultSeamOvershootGrace
    ) -> Bool {
        guard shelf.isVisible,
              shelf.isTemporaryEmptyShelf,
              !shelf.isDropTargeted,
              !shelf.isDragHovered else {
            return false
        }

        let keepOpenRect = pullAwayKeepOpenRect(
            for: shelf,
            hysteresis: hysteresis,
            seamOvershootGrace: seamOvershootGrace
        )
        return !keepOpenRect.contains(cursorLocation)
    }

    /// Returns `true` when a temporary empty shelf can be dismissed immediately at drag end
    /// because the drag ended outside the shelf without targeting it for a drop.
    static func shouldDismissImmediatelyOnDragEnd(
        shelf: TemporaryShelfSnapshot,
        droppedOnShelf: Bool,
        cursorLocation: CGPoint
    ) -> Bool {
        guard shelf.isTemporaryEmptyShelf,
              !droppedOnShelf,
              !shelf.isDropTargeted,
              !shelf.isDragHovered else {
            return false
        }
        return !shelf.frame.insetBy(dx: -16, dy: -16).contains(cursorLocation)
    }
}
