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
