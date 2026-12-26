import CoreGraphics
import Foundation

// MARK: - Shelf Hide Button Behavior Mode

/// Controls how long a shelf stays hidden after clicking its header Hide button.
nonisolated enum ShelfHideBehaviorMode: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    /// Hides the shelf completely until the user switches Spaces / full-screen Spaces
    /// or clicks Unhide in the status bar menu.
    case untilSpaceChangeOrUnhide
    /// Keeps the shelf hidden across all Space changes until the user explicitly clicks
    /// Unhide in the status bar menu.
    case manualUnhideOnly

    static let defaultMode: ShelfHideBehaviorMode = .untilSpaceChangeOrUnhide

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .untilSpaceChangeOrUnhide:
            return "Until Space Change"
        case .manualUnhideOnly:
            return "Manual Unhide Only"
        }
    }

    var helpDescription: String {
        switch self {
        case .untilSpaceChangeOrUnhide:
            return "Hides the shelf until you switch Spaces or click Unhide in the menu bar"
        case .manualUnhideOnly:
            return "Keeps the shelf hidden across all Spaces until you click Unhide in the menu bar"
        }
    }

    static func resolved(from rawValue: String?) -> ShelfHideBehaviorMode {
        guard let rawValue, let parsed = ShelfHideBehaviorMode(rawValue: rawValue) else {
            return defaultMode
        }
        return parsed
    }
}

// MARK: - Per-Display Full-Screen App Blacklist Detection (Zero Screen Recording Permission)

/// Pure snapshot of a connected display with its camera-housing top safe-area inset.
nonisolated struct DisplayScreenMetrics: Equatable, Hashable, Sendable {
    let descriptor: DisplayDescriptor
    let safeAreaTopInset: CGFloat

    init(descriptor: DisplayDescriptor, safeAreaTopInset: CGFloat = 0) {
        self.descriptor = descriptor
        self.safeAreaTopInset = max(0, safeAreaTopInset)
    }

    var id: Int { descriptor.id }
    var frame: CGRect { descriptor.frame }
    var visibleFrame: CGRect { descriptor.visibleFrame }
}

/// Pure snapshot of an on-screen window obtained from `CGWindowListCopyWindowInfo`
/// using only `kCGWindowOwnerPID` → `NSRunningApplication.bundleIdentifier`,
/// `kCGWindowLayer`, `kCGWindowBounds`, and `kCGWindowAlpha` (never window titles).
nonisolated struct OnScreenWindowSnapshot: Equatable, Hashable, Sendable {
    let bundleIdentifier: String
    let layer: Int
    let quartzBounds: CGRect
    let alpha: Double

    init(
        bundleIdentifier: String,
        layer: Int = 0,
        quartzBounds: CGRect,
        alpha: Double = 1.0
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.layer = layer
        self.quartzBounds = quartzBounds
        self.alpha = alpha
    }
}

/// Pure, actor-independent bundle ID normalization and per-display full-screen blacklist matcher.
nonisolated enum FullscreenAppBlacklistPolicy {
    static let defaultFrameTolerance: CGFloat = 2.0

    /// Trims surrounding whitespace and returns `nil` when empty.
    static func normalizeBundleID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Normalizes and deduplicates bundle identifiers case-insensitively while preserving
    /// the first-seen canonical casing and order.
    static func normalizeBundleIDs(_ rawIDs: [String]) -> [String] {
        var seenKeys = Set<String>()
        var normalized: [String] = []
        normalized.reserveCapacity(rawIDs.count)

        for raw in rawIDs {
            guard let clean = normalizeBundleID(raw) else { continue }
            let key = clean.lowercased()
            if seenKeys.insert(key).inserted {
                normalized.append(clean)
            }
        }
        return normalized
    }

    static func adding(_ bundleID: String, to list: [String]) -> [String] {
        normalizeBundleIDs(list + [bundleID])
    }

    static func removing(_ bundleID: String, from list: [String]) -> [String] {
        guard let target = normalizeBundleID(bundleID)?.lowercased() else {
            return normalizeBundleIDs(list)
        }
        return normalizeBundleIDs(list).filter { $0.lowercased() != target }
    }

    static func normalizedLookupSet(from bundleIDs: [String]) -> Set<String> {
        Set(normalizeBundleIDs(bundleIDs).map { $0.lowercased() })
    }

    static func contains(bundleID: String?, in blacklist: [String]) -> Bool {
        guard let clean = bundleID.flatMap(normalizeBundleID) else { return false }
        return normalizedLookupSet(from: blacklist).contains(clean.lowercased())
    }

    /// Returns the set of display IDs currently occupied by a full-screen window belonging to
    /// any bundle identifier in `blacklistedBundleIDs`.
    /// - Evaluates every display independently so a blacklisted full-screen app on Display B
    ///   suppresses only Display B while leaving Display A active.
    /// - Ignores non-layer-0 windows, invisible windows (`alpha <= 0.01`), and regular
    ///   non-fullscreen windowed apps.
    static func suppressedDisplayIDs(
        windows: [OnScreenWindowSnapshot],
        displays: [DisplayScreenMetrics],
        blacklistedBundleIDs: [String],
        tolerance: CGFloat = defaultFrameTolerance
    ) -> Set<Int> {
        let lookupSet = normalizedLookupSet(from: blacklistedBundleIDs)
        guard !lookupSet.isEmpty, !displays.isEmpty else { return [] }
        guard let primaryMaxY = DisplayGeometry.primaryDisplayMaxY(in: displays.map(\.descriptor)) else {
            return []
        }

        var suppressed = Set<Int>()
        for window in windows {
            guard window.layer == 0,
                  window.alpha > 0.01,
                  window.quartzBounds.width > 0,
                  window.quartzBounds.height > 0,
                  let normalizedBundle = normalizeBundleID(window.bundleIdentifier),
                  lookupSet.contains(normalizedBundle.lowercased()) else {
                continue
            }

            let cocoaBounds = DisplayGeometry.cocoaRect(
                fromQuartz: window.quartzBounds,
                primaryScreenMaxY: primaryMaxY
            )

            for display in displays where !suppressed.contains(display.id) {
                if DisplayGeometry.isFullScreenWindowFrame(
                    cocoaBounds,
                    on: display.descriptor,
                    safeAreaTopInset: display.safeAreaTopInset,
                    tolerance: tolerance
                ) {
                    suppressed.insert(display.id)
                }
            }
        }
        return suppressed
    }
}

// MARK: - Independent Shelf Visibility State Machine

/// Tracks manual hide and per-display full-screen blacklist suppression independently per shelf.
/// Never conflates either flag with auto-hide (which remains a visible docked edge tab).
nonisolated struct ShelfVisibilityState: Equatable, Hashable, Sendable {
    var isManuallyHidden: Bool
    var isSuppressedByFullscreenBlacklist: Bool

    init(
        isManuallyHidden: Bool = false,
        isSuppressedByFullscreenBlacklist: Bool = false
    ) {
        self.isManuallyHidden = isManuallyHidden
        self.isSuppressedByFullscreenBlacklist = isSuppressedByFullscreenBlacklist
    }

    var shouldBeVisible: Bool {
        !isManuallyHidden && !isSuppressedByFullscreenBlacklist
    }

    var isHiddenForAnyReason: Bool {
        !shouldBeVisible
    }

    /// Only manually hidden shelves appear in the status bar Unhide menu; shelves that are
    /// solely suppressed by the full-screen blacklist never show Unhide items.
    var isEligibleForMenuBarUnhide: Bool {
        isManuallyHidden
    }
}

/// Presentation action produced by `ShelfVisibilityTransition`.
nonisolated enum ShelfVisibilityAction: Equatable, Hashable, Sendable {
    /// Slide the shelf smoothly off its docked edge and order it out.
    case slideOutAndHide
    /// Slide the shelf smoothly in from its docked edge into its resting frame.
    case slideInFromEdge
    /// Shelf was already visible and remains eligible on the newly active Space; replay
    /// the smooth edge slide-in so it never pops in abruptly across Space switches.
    case replaySpaceSlideIn
    /// No window visibility transition is needed.
    case noChange
}

nonisolated struct ShelfVisibilityTransitionResult: Equatable, Hashable, Sendable {
    let nextState: ShelfVisibilityState
    let action: ShelfVisibilityAction
}

/// Pure state transitions for manual hide/unhide, Space changes, and full-screen blacklist updates.
nonisolated enum ShelfVisibilityTransition {
    static func manualHide(from current: ShelfVisibilityState) -> ShelfVisibilityTransitionResult {
        var next = current
        next.isManuallyHidden = true
        let action: ShelfVisibilityAction = (current.shouldBeVisible && !next.shouldBeVisible)
            ? .slideOutAndHide
            : .noChange
        return ShelfVisibilityTransitionResult(nextState: next, action: action)
    }

    static func manualUnhide(
        from current: ShelfVisibilityState,
        isDisplaySuppressed: Bool? = nil
    ) -> ShelfVisibilityTransitionResult {
        var next = current
        next.isManuallyHidden = false
        if let isDisplaySuppressed {
            next.isSuppressedByFullscreenBlacklist = isDisplaySuppressed
        }
        let action: ShelfVisibilityAction = (!current.shouldBeVisible && next.shouldBeVisible)
            ? .slideInFromEdge
            : .noChange
        return ShelfVisibilityTransitionResult(nextState: next, action: action)
    }

    static func blacklistEvaluated(
        from current: ShelfVisibilityState,
        isDisplaySuppressed: Bool
    ) -> ShelfVisibilityTransitionResult {
        var next = current
        next.isSuppressedByFullscreenBlacklist = isDisplaySuppressed
        let action: ShelfVisibilityAction
        if current.shouldBeVisible && !next.shouldBeVisible {
            action = .slideOutAndHide
        } else if !current.shouldBeVisible && next.shouldBeVisible {
            action = .slideInFromEdge
        } else {
            action = .noChange
        }
        return ShelfVisibilityTransitionResult(nextState: next, action: action)
    }

    static func spaceChanged(
        from current: ShelfVisibilityState,
        mode: ShelfHideBehaviorMode,
        isDisplaySuppressed: Bool
    ) -> ShelfVisibilityTransitionResult {
        var next = current
        next.isSuppressedByFullscreenBlacklist = isDisplaySuppressed

        switch mode {
        case .untilSpaceChangeOrUnhide:
            // Mode 1: Space switches always clear `isManuallyHidden`. If the new Space hosts a
            // blacklisted full-screen app on this shelf's display, the shelf stays hidden via
            // `isSuppressedByFullscreenBlacklist` until leaving that blacklisted Space.
            next.isManuallyHidden = false
        case .manualUnhideOnly:
            // Mode 2: preserve `isManuallyHidden` across all Space changes until explicit Unhide.
            break
        }

        let action: ShelfVisibilityAction
        if current.shouldBeVisible && !next.shouldBeVisible {
            action = .slideOutAndHide
        } else if !current.shouldBeVisible && next.shouldBeVisible {
            action = .slideInFromEdge
        } else if current.shouldBeVisible && next.shouldBeVisible {
            action = .replaySpaceSlideIn
        } else {
            action = .noChange
        }
        return ShelfVisibilityTransitionResult(nextState: next, action: action)
    }
}

// MARK: - Conditional Status Bar Unhide Menu Planning

nonisolated struct ShelfMenuBarSummary: Equatable, Hashable, Sendable {
    let id: UUID
    let shelfNumber: Int
    let customTitle: String?
    let visibility: ShelfVisibilityState

    var displayTitle: String {
        ShelfTitleFormatter.displayTitle(customTitle: customTitle, shelfNumber: shelfNumber)
    }
}

nonisolated struct ShelfMenuBarUnhideEntry: Equatable, Hashable, Sendable {
    let shelfID: UUID
    let title: String
}

nonisolated struct ShelfMenuBarUnhidePlan: Equatable, Hashable, Sendable {
    let shelfEntries: [ShelfMenuBarUnhideEntry]
    let showUnhideAll: Bool

    var isEmpty: Bool { shelfEntries.isEmpty }
}

nonisolated enum ShelfMenuBarUnhidePlanner {
    /// Produces the conditional menu bar Unhide items:
    /// - Empty when zero shelves are manually hidden (never includes shelves that are only
    ///   suppressed by the full-screen blacklist).
    /// - `Unhide <displayTitle>` for each manually hidden shelf.
    /// - `Unhide All Shelves` when 2 or more shelves are manually hidden.
    static func plan(for shelves: [ShelfMenuBarSummary]) -> ShelfMenuBarUnhidePlan {
        let entries = shelves
            .filter { $0.visibility.isEligibleForMenuBarUnhide }
            .map { shelf in
                ShelfMenuBarUnhideEntry(
                    shelfID: shelf.id,
                    title: "Unhide \(shelf.displayTitle)"
                )
            }
        return ShelfMenuBarUnhidePlan(
            shelfEntries: entries,
            showUnhideAll: entries.count >= 2
        )
    }
}

// MARK: - Smooth Edge Slide-In / Slide-Out Geometry

/// Pure off-edge slide geometry for Space switches, manual hide/unhide, and blacklist transitions.
/// - Outer screen edges slide directly from/to `screenFrame.minX - width` (left) or
///   `screenFrame.maxX` (right) at full resting width (supporting both expanded shelves and
///   minimized auto-hide edge tabs).
/// - Shared edges bordering an adjacent display clamp cleanly to a thin in-display sliver flush
///   against the seam so the shelf never bleeds onto the neighboring monitor during the slide.
nonisolated enum ShelfEdgeSlideGeometry {
    /// Critically damped (`bounce: 0.0`) perceptual duration for Space & visibility slide-in.
    static let slideInDuration: TimeInterval = 0.30
    /// Critically damped (`bounce: 0.0`) perceptual duration for hide & suppression slide-out.
    static let slideOutDuration: TimeInterval = 0.28
    /// Minimum edge-sliver width used on shared multi-display seams (matches `ShelfWindow.minSize.width`).
    static let sharedEdgeSliverWidth: CGFloat = 10.0

    static func offEdgeFrame(
        for restingFrame: CGRect,
        edge: DisplayEdge,
        on display: DisplayDescriptor,
        hasAdjacentDisplayOnEdge: Bool
    ) -> CGRect {
        let screenFrame = display.frame
        let height = min(max(0, restingFrame.height), max(0, screenFrame.height))
        let minY = screenFrame.minY
        let maxY = max(minY, screenFrame.maxY - height)
        let clampedY = min(max(restingFrame.origin.y, minY), maxY)

        if hasAdjacentDisplayOnEdge {
            let sliverWidth = min(max(1.0, sharedEdgeSliverWidth), max(1.0, restingFrame.width))
            let x: CGFloat
            switch edge {
            case .left:
                x = screenFrame.minX
            case .right:
                x = screenFrame.maxX - sliverWidth
            }
            return CGRect(x: x, y: clampedY, width: sliverWidth, height: height)
        }

        let width = max(0, restingFrame.width)
        let x: CGFloat
        switch edge {
        case .left:
            x = screenFrame.minX - width
        case .right:
            x = screenFrame.maxX
        }
        return CGRect(x: x, y: clampedY, width: width, height: height)
    }

    static func offEdgeFrame(
        for restingFrame: CGRect,
        edge: DisplayEdge,
        on display: DisplayDescriptor,
        in allDisplays: [DisplayDescriptor]
    ) -> (frame: CGRect, isSharedEdge: Bool) {
        // A vertically offset neighbor can overlap only the top or bottom of the shelf.
        let outerFrame = offEdgeFrame(
            for: restingFrame, edge: edge, on: display, hasAdjacentDisplayOnEdge: false
        )
        let isShared = allDisplays.contains { $0.id != display.id && $0.frame.intersects(outerFrame) }
        guard isShared else { return (outerFrame, false) }
        let frame = offEdgeFrame(
            for: restingFrame,
            edge: edge,
            on: display,
            hasAdjacentDisplayOnEdge: true
        )
        return (frame, true)
    }
}
