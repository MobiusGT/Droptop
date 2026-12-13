import AppKit
import CoreGraphics
import Foundation

/// Pure, actor-independent horizontal edge identifier for display geometry and dwell math.
nonisolated enum DisplayEdge: String, CaseIterable, Hashable, Sendable {
    case left
    case right
}

/// Pure, actor-independent resolution for the single active edge glow indicator.
nonisolated struct ActiveEdgeGlow: Equatable, Hashable, Sendable {
    let displayID: Int
    let edge: DisplayEdge
    /// Normalized proximity in `0.0 ... 1.0`, where `0.0` is at the inner 20% boundary
    /// and `1.0` is directly against the display border.
    let proximity: CGFloat
}

/// Pure value-type snapshot of a macOS display in Cocoa global coordinates (bottom-left primary origin).
nonisolated struct DisplayDescriptor: Equatable, Hashable, Sendable {
    let id: Int
    let frame: CGRect
    let visibleFrame: CGRect
    let isPrimary: Bool

    init(
        id: Int,
        frame: CGRect,
        visibleFrame: CGRect? = nil,
        isPrimary: Bool = false
    ) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame ?? frame
        self.isPrimary = isPrimary
    }
}

/// Pure, value-type multi-display coordinate conversion, per-display hit-testing,
/// shared/inner edge detection, and strict `visibleFrame` shelf clamping helpers.
nonisolated enum DisplayGeometry {
    /// Default horizontal tolerance (in points) when checking whether two displays share an edge.
    static let defaultAdjacencyTolerance: CGFloat = 4.0

    /// Fraction of a display's width on each outer horizontal side (leftmost 20% and rightmost 20%)
    /// eligible to show the edge glow indicator during an active drag.
    static let edgeGlowBandFraction: CGFloat = 0.20

    /// Returns the primary display's Cocoa `maxY` (the height of the menu-bar display,
    /// matching `NSScreen.screens.first!.frame.maxY`). Never depends on `NSScreen.main`.
    static func primaryDisplayMaxY(in displays: [DisplayDescriptor]) -> CGFloat? {
        if let primary = displays.first(where: \.isPrimary) {
            return primary.frame.maxY
        }
        return displays.first?.frame.maxY
    }

    // MARK: - Quartz (CGEvent / CGDisplay) <-> Cocoa (NSScreen / NSEvent) Conversion

    /// Converts a Quartz global point (top-left primary origin, +Y down) into Cocoa global
    /// coordinates (bottom-left primary origin, +Y up) using the primary display's `maxY`.
    static func cocoaPoint(fromQuartz quartzPoint: CGPoint, primaryScreenMaxY: CGFloat) -> CGPoint {
        CGPoint(x: quartzPoint.x, y: primaryScreenMaxY - quartzPoint.y)
    }

    /// Converts a Cocoa global point into Quartz global coordinates using the primary display's `maxY`.
    static func quartzPoint(fromCocoa cocoaPoint: CGPoint, primaryScreenMaxY: CGFloat) -> CGPoint {
        CGPoint(x: cocoaPoint.x, y: primaryScreenMaxY - cocoaPoint.y)
    }

    /// Converts a Quartz global point into Cocoa coordinates using the primary display in `displays`.
    static func cocoaPoint(fromQuartz quartzPoint: CGPoint, in displays: [DisplayDescriptor]) -> CGPoint? {
        guard let primaryMaxY = primaryDisplayMaxY(in: displays) else { return nil }
        return cocoaPoint(fromQuartz: quartzPoint, primaryScreenMaxY: primaryMaxY)
    }

    /// Converts a Quartz global rectangle into Cocoa global coordinates using the primary display's `maxY`.
    static func cocoaRect(fromQuartz quartzRect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: quartzRect.origin.x,
            y: primaryScreenMaxY - quartzRect.maxY,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }

    /// Converts a Cocoa global rectangle into Quartz global coordinates using the primary display's `maxY`.
    static func quartzRect(fromCocoa cocoaRect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: cocoaRect.origin.x,
            y: primaryScreenMaxY - cocoaRect.maxY,
            width: cocoaRect.width,
            height: cocoaRect.height
        )
    }

    // MARK: - Per-Display Resolution & Shared/Inner Edge Classification

    /// Resolves the index of the display containing `point` by evaluating every display
    /// independently (half-open `[minX, maxX) x [minY, maxY)` matching `NSMouseInRect` so
    /// shared seams never double-match, falling back to the nearest display at outer boundaries).
    static func displayIndex(containing point: CGPoint, in displays: [DisplayDescriptor]) -> Int? {
        guard !displays.isEmpty else { return nil }

        if let exactIndex = displays.firstIndex(where: { display in
            let rect = display.frame
            return point.x >= rect.minX
                && point.x < rect.maxX
                && point.y >= rect.minY
                && point.y < rect.maxY
        }) {
            return exactIndex
        }

        var bestIndex = 0
        var bestDistanceSq = CGFloat.greatestFiniteMagnitude
        for (index, display) in displays.enumerated() {
            let distSq = distanceSquared(from: point, to: display.frame)
            if distSq < bestDistanceSq {
                bestDistanceSq = distSq
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// Resolves the display containing `point`, evaluating every display independently.
    static func display(containing point: CGPoint, in displays: [DisplayDescriptor]) -> DisplayDescriptor? {
        guard let index = displayIndex(containing: point, in: displays) else { return nil }
        return displays[index]
    }

    /// Returns the neighboring display directly abutting `display` along `edge`, if any.
    /// When `atY` is provided, checks that the neighboring display spans `atY` so overhanging
    /// portions of a vertically offset monitor remain outer edges.
    static func adjacentDisplay(
        to display: DisplayDescriptor,
        edge: DisplayEdge,
        atY y: CGFloat? = nil,
        in displays: [DisplayDescriptor],
        adjacencyTolerance: CGFloat = defaultAdjacencyTolerance
    ) -> DisplayDescriptor? {
        let frame = display.frame
        for other in displays where other.id != display.id {
            let touchesHorizontally: Bool
            switch edge {
            case .left:
                touchesHorizontally = abs(other.frame.maxX - frame.minX) <= adjacencyTolerance
            case .right:
                touchesHorizontally = abs(other.frame.minX - frame.maxX) <= adjacencyTolerance
            }
            guard touchesHorizontally else { continue }

            if let y {
                if y >= other.frame.minY && y <= other.frame.maxY {
                    return other
                }
            } else {
                let verticalOverlap = min(frame.maxY, other.frame.maxY) - max(frame.minY, other.frame.minY)
                if verticalOverlap > 10 {
                    return other
                }
            }
        }
        return nil
    }

    /// Returns `true` if another display directly abuts `display` along `edge`.
    /// When `atY` is provided, checks that the neighboring display spans `atY` so overhanging
    /// portions of a vertically offset monitor remain outer edges.
    static func isSharedEdge(
        of display: DisplayDescriptor,
        edge: DisplayEdge,
        atY y: CGFloat? = nil,
        in displays: [DisplayDescriptor],
        adjacencyTolerance: CGFloat = defaultAdjacencyTolerance
    ) -> Bool {
        adjacentDisplay(
            to: display,
            edge: edge,
            atY: y,
            in: displays,
            adjacencyTolerance: adjacencyTolerance
        ) != nil
    }

    // MARK: - Single-Side Outermost-20% Edge Glow Resolution

    /// Resolves at most ONE active edge glow on ONE side of ONE display for `point`.
    /// - Returns `nil` unless `isDragActive` is `true` AND `point` falls inside the leftmost
    ///   20% (`x <= frame.minX + frame.width * 0.20`) or rightmost 20%
    ///   (`x >= frame.maxX - frame.width * 0.20`) of its containing display, while honoring
    ///   left/right edge settings and `allowInnerEdges` for shared display seams.
    static func activeEdgeGlow(
        at point: CGPoint,
        in displays: [DisplayDescriptor],
        isDragActive: Bool,
        leftEdgeEnabled: Bool = true,
        rightEdgeEnabled: Bool = true,
        allowInnerEdges: Bool = true,
        bandFraction: CGFloat = edgeGlowBandFraction
    ) -> ActiveEdgeGlow? {
        guard isDragActive,
              bandFraction > 0,
              bandFraction <= 0.5,
              let display = display(containing: point, in: displays),
              display.frame.width > 0 else {
            return nil
        }

        let frame = display.frame
        let bandWidth = frame.width * bandFraction
        let leftThreshold = frame.minX + bandWidth
        let rightThreshold = frame.maxX - bandWidth

        let inLeftBand = point.x <= leftThreshold
        let inRightBand = point.x >= rightThreshold

        let candidateEdge: DisplayEdge
        if inLeftBand && !inRightBand {
            candidateEdge = .left
        } else if inRightBand && !inLeftBand {
            candidateEdge = .right
        } else if inLeftBand && inRightBand {
            let distToLeft = max(0, point.x - frame.minX)
            let distToRight = max(0, frame.maxX - point.x)
            candidateEdge = distToLeft <= distToRight ? .left : .right
        } else {
            return nil
        }

        switch candidateEdge {
        case .left:
            guard leftEdgeEnabled else { return nil }
        case .right:
            guard rightEdgeEnabled else { return nil }
        }

        if !allowInnerEdges && isSharedEdge(of: display, edge: candidateEdge, atY: point.y, in: displays) {
            return nil
        }

        let distance = candidateEdge == .left
            ? max(0, point.x - frame.minX)
            : max(0, frame.maxX - point.x)
        let proximity = max(0, min(1, 1.0 - (distance / bandWidth)))
        return ActiveEdgeGlow(displayID: display.id, edge: candidateEdge, proximity: proximity)
    }

    // MARK: - Strict Visible-Frame Clamping

    /// Clamps `frame` strictly inside `visibleFrame` (honoring `margin` whenever space permits)
    /// so spawned, resized, or dragged shelves never clip into the menu bar/Dock or bleed onto
    /// an adjacent display.
    static func clampShelfFrame(
        _ frame: CGRect,
        toVisibleFrame visibleFrame: CGRect,
        margin: CGFloat = 8.0
    ) -> CGRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return frame }

        let clampedWidth = min(max(0, frame.width), visibleFrame.width)
        let clampedHeight = min(max(0, frame.height), visibleFrame.height)

        let horizontalMargin = min(max(0, margin), max(0, (visibleFrame.width - clampedWidth) / 2))
        let verticalMargin = min(max(0, margin), max(0, (visibleFrame.height - clampedHeight) / 2))

        let minX = visibleFrame.minX + horizontalMargin
        let maxX = visibleFrame.maxX - clampedWidth - horizontalMargin
        let minY = visibleFrame.minY + verticalMargin
        let maxY = visibleFrame.maxY - clampedHeight - verticalMargin

        let clampedX = min(max(frame.origin.x, minX), maxX)
        let clampedY = min(max(frame.origin.y, minY), maxY)

        return CGRect(x: clampedX, y: clampedY, width: clampedWidth, height: clampedHeight)
    }

    /// Computes a shelf frame docked against `edge` of `display` around `preferredCenterY`,
    /// guaranteed to lie strictly inside `display.visibleFrame`.
    static func dockedShelfFrame(
        size: CGSize,
        edge: DisplayEdge,
        preferredCenterY: CGFloat,
        in display: DisplayDescriptor,
        margin: CGFloat = 8.0
    ) -> CGRect {
        let visible = display.visibleFrame
        let rawX: CGFloat = (edge == .left)
            ? (visible.minX + margin)
            : (visible.maxX - size.width - margin)
        let rawY = preferredCenterY - size.height / 2
        let candidate = CGRect(x: rawX, y: rawY, width: size.width, height: size.height)
        return clampShelfFrame(candidate, toVisibleFrame: visible, margin: margin)
    }

    /// Returns `true` when `windowFrame` (in Cocoa coordinates) spans the full display area of
    /// `display`, accounting for notched MacBook camera housing insets (`safeAreaTopInset`).
    static func isFullScreenWindowFrame(
        _ windowFrame: CGRect,
        on display: DisplayDescriptor,
        safeAreaTopInset: CGFloat = 0,
        tolerance: CGFloat = 2.0
    ) -> Bool {
        let frame = display.frame
        guard abs(windowFrame.minX - frame.minX) <= tolerance,
              abs(windowFrame.maxX - frame.maxX) <= tolerance,
              abs(windowFrame.minY - frame.minY) <= tolerance else {
            return false
        }
        let matchesFullHeight = abs(windowFrame.maxY - frame.maxY) <= tolerance
        let matchesBelowCameraHousing = safeAreaTopInset > 0
            && abs(windowFrame.maxY - (frame.maxY - safeAreaTopInset)) <= tolerance
        return matchesFullHeight || matchesBelowCameraHousing
    }

    private static func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let clampedX = min(max(point.x, rect.minX), rect.maxX)
        let clampedY = min(max(point.y, rect.minY), rect.maxY)
        let dx = point.x - clampedX
        let dy = point.y - clampedY
        return dx * dx + dy * dy
    }
}

// MARK: - AppKit / NSScreen Bridges (@MainActor)

extension ScreenEdge {
    @MainActor
    var displayEdge: DisplayEdge {
        switch self {
        case .left: return .left
        case .right: return .right
        }
    }
}

extension DisplayEdge {
    @MainActor
    var screenEdge: ScreenEdge {
        switch self {
        case .left: return .left
        case .right: return .right
        }
    }
}

extension DisplayGeometry {
    /// Returns the primary display's Cocoa `maxY` (`NSScreen.screens.first?.frame.maxY`),
    /// never consulting `NSScreen.main`.
    @MainActor
    static func primaryScreenMaxY(from screens: [NSScreen] = NSScreen.screens) -> CGFloat? {
        screens.first?.frame.maxY
    }

    /// Converts a Quartz `CGEvent.location` into Cocoa coordinates using `screens.first?.frame.maxY`.
    @MainActor
    static func cocoaPoint(fromQuartz quartzPoint: CGPoint, screens: [NSScreen] = NSScreen.screens) -> NSPoint? {
        guard let primaryMaxY = primaryScreenMaxY(from: screens) else { return nil }
        return cocoaPoint(fromQuartz: quartzPoint, primaryScreenMaxY: primaryMaxY)
    }

    /// Snapshots all connected `NSScreen`s into pure `DisplayDescriptor` values.
    @MainActor
    static func descriptors(from screens: [NSScreen] = NSScreen.screens) -> [DisplayDescriptor] {
        screens.enumerated().map { index, screen in
            let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue
                ?? (-1 - index)
            return DisplayDescriptor(
                id: displayID,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                isPrimary: index == 0
            )
        }
    }

    /// Resolves the `NSScreen` containing `point` by evaluating every screen independently,
    /// falling back to the nearest connected screen (never `NSScreen.main`).
    @MainActor
    static func screen(containing point: NSPoint, in screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        guard !screens.isEmpty else { return nil }
        let snapshots = descriptors(from: screens)
        guard let index = displayIndex(containing: point, in: snapshots),
              screens.indices.contains(index) else {
            return screens.first
        }
        return screens[index]
    }
}
