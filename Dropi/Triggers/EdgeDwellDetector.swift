import CoreGraphics
import Foundation

/// Pure configuration controlling outer and shared/inner display edge trigger bands,
/// seam overshoot tolerance, and dwell kinematics.
nonisolated struct EdgeTriggerConfiguration: Equatable, Sendable {
    var leftEdgeEnabled: Bool
    var rightEdgeEnabled: Bool
    var allowInnerEdges: Bool
    var outerImmediateBandWidth: CGFloat
    var outerEdgeBandWidth: CGFloat
    var sharedEdgeBandWidth: CGFloat
    /// Maximum distance (in points) past a shared seam onto the neighboring display tolerated
    /// while remaining locked to the approach display's shared edge.
    var sharedEdgeOvershootTolerance: CGFloat
    var outerImmediateDwellDuration: TimeInterval
    var outerNormalDwellDuration: TimeInterval
    var sharedEdgeDwellDuration: TimeInterval
    /// Maximum sustained pointer speed (pts/sec) tolerated while accumulating shared/inner edge dwell.
    /// Faster straight-through drags across a shared display seam reset the dwell clock so they do not misfire.
    var sharedEdgeMaxSpeed: CGFloat
    var rearmDistance: CGFloat

    init(
        leftEdgeEnabled: Bool = true,
        rightEdgeEnabled: Bool = true,
        allowInnerEdges: Bool = true,
        outerImmediateBandWidth: CGFloat = Constants.Trigger.outerEdgeImmediateZone,
        outerEdgeBandWidth: CGFloat = Constants.Trigger.outerEdgeZone,
        sharedEdgeBandWidth: CGFloat = Constants.Trigger.sharedEdgeZone,
        sharedEdgeOvershootTolerance: CGFloat = Constants.Trigger.sharedEdgeOvershootTolerance,
        outerImmediateDwellDuration: TimeInterval = Constants.Trigger.outerImmediateDwell,
        outerNormalDwellDuration: TimeInterval = Constants.Trigger.outerNormalDwell,
        sharedEdgeDwellDuration: TimeInterval = Constants.Trigger.sharedEdgeDwell,
        sharedEdgeMaxSpeed: CGFloat = Constants.Trigger.sharedEdgeMaxSpeed,
        rearmDistance: CGFloat = Constants.Trigger.rearmDistance
    ) {
        self.leftEdgeEnabled = leftEdgeEnabled
        self.rightEdgeEnabled = rightEdgeEnabled
        self.allowInnerEdges = allowInnerEdges
        self.outerImmediateBandWidth = outerImmediateBandWidth
        self.outerEdgeBandWidth = outerEdgeBandWidth
        self.sharedEdgeBandWidth = sharedEdgeBandWidth
        self.sharedEdgeOvershootTolerance = sharedEdgeOvershootTolerance
        self.outerImmediateDwellDuration = outerImmediateDwellDuration
        self.outerNormalDwellDuration = outerNormalDwellDuration
        self.sharedEdgeDwellDuration = sharedEdgeDwellDuration
        self.sharedEdgeMaxSpeed = sharedEdgeMaxSpeed
        self.rearmDistance = rearmDistance
    }

    /// Sensitivity-scaled trigger configuration for unit tests and live runtime use.
    init(
        sensitivity: EdgeCreationSensitivity,
        leftEdgeEnabled: Bool = true,
        rightEdgeEnabled: Bool = true,
        allowInnerEdges: Bool = true
    ) {
        self.init(
            leftEdgeEnabled: leftEdgeEnabled,
            rightEdgeEnabled: rightEdgeEnabled,
            allowInnerEdges: allowInnerEdges,
            outerImmediateBandWidth: sensitivity.outerImmediateZone,
            outerEdgeBandWidth: sensitivity.outerEdgeZone,
            sharedEdgeBandWidth: sensitivity.sharedEdgeZone,
            sharedEdgeOvershootTolerance: sensitivity.sharedEdgeOvershootTolerance,
            outerImmediateDwellDuration: sensitivity.outerImmediateDwell,
            outerNormalDwellDuration: sensitivity.outerNormalDwell,
            sharedEdgeDwellDuration: sensitivity.sharedEdgeDwell,
            sharedEdgeMaxSpeed: sensitivity.sharedEdgeMaxSpeed,
            rearmDistance: sensitivity.rearmDistance
        )
    }

    /// Shared display trigger band width for a given `EdgeCreationSensitivity`.
    static func sharedEdgeBandWidth(for sensitivity: EdgeCreationSensitivity) -> CGFloat {
        sensitivity.sharedEdgeZone
    }
}

/// Describes a matched edge band on a specific display.
nonisolated struct EdgeHit: Equatable, Hashable, Sendable {
    let displayID: Int
    let edge: DisplayEdge
    let isSharedEdge: Bool
    let distanceFromEdge: CGFloat
    let requiredDwell: TimeInterval
}

/// Output produced by `EdgeDwellDetector` on each pointer movement or dwell-timer evaluation.
nonisolated enum EdgeDwellAction: Equatable, Sendable {
    case none
    case pending(EdgeHit, remainingDwell: TimeInterval)
    case triggered(EdgeHit)
}

/// Pure, deterministic value-type state machine for per-display edge matching,
/// approach-side shared-seam locking with overshoot tolerance, and micro-jitter-safe
/// shared/inner-edge dwell + slow-down detection.
nonisolated struct EdgeDwellDetector: Equatable, Sendable {
    nonisolated struct PendingDwell: Equatable, Sendable {
        let displayID: Int
        let edge: DisplayEdge
        let isSharedEdge: Bool
        var requiredDwell: TimeInterval
        var dwellStartTime: TimeInterval
        var lastSamplePoint: CGPoint
        var lastSampleTime: TimeInterval
        var velocityAnchorPoint: CGPoint
        var velocityAnchorTime: TimeInterval
    }

    nonisolated struct TriggeredVisit: Equatable, Sendable {
        let displayID: Int
        let edge: DisplayEdge
        let isSharedEdge: Bool
    }

    private static let dwellEpsilon: TimeInterval = 1e-9
    /// Tiny per-sample movements (e.g. 1–3 pt trackpad tremor at 120 Hz) do not trigger
    /// instantaneous speed resets unless net movement exceeds `microJitterAnchorRadius`.
    private static let microJitterStepThreshold: CGFloat = 3.0
    private static let microJitterAnchorRadius: CGFloat = 6.0

    private(set) var pendingDwell: PendingDwell?
    private(set) var triggeredVisit: TriggeredVisit?
    /// Tracks the display whose interior (or valid approach edge) the cursor most recently
    /// occupied so crossing a shared seam never flips onto the destination display's entry edge.
    private(set) var lastInteriorDisplayID: Int?

    init() {}

    mutating func reset() {
        pendingDwell = nil
        triggeredVisit = nil
        lastInteriorDisplayID = nil
    }

    mutating func cancelPendingDwell() {
        pendingDwell = nil
    }

    /// Signed distance from `edge` of `display` inward into `display`.
    /// Positive inside `display`, `0` directly on the border, negative when overshooting past `edge`.
    static func signedDistanceIntoDisplay(
        from edge: DisplayEdge,
        of display: DisplayDescriptor,
        point: CGPoint
    ) -> CGFloat {
        switch edge {
        case .left:
            return point.x - display.frame.minX
        case .right:
            return display.frame.maxX - point.x
        }
    }

    /// Evaluates whether `point` lies inside an enabled edge trigger band on its containing display.
    /// Every display in `displays` is evaluated independently rather than via combined union bounds.
    static func evaluateEdgeHit(
        at point: CGPoint,
        in displays: [DisplayDescriptor],
        config: EdgeTriggerConfiguration
    ) -> EdgeHit? {
        guard let display = DisplayGeometry.display(containing: point, in: displays) else {
            return nil
        }

        let distToLeft = max(0, point.x - display.frame.minX)
        let distToRight = max(0, display.frame.maxX - point.x)

        let leftIsShared = DisplayGeometry.isSharedEdge(of: display, edge: .left, atY: point.y, in: displays)
        let rightIsShared = DisplayGeometry.isSharedEdge(of: display, edge: .right, atY: point.y, in: displays)

        var bestHit: EdgeHit?

        if config.leftEdgeEnabled {
            if let leftHit = matchEdge(
                displayID: display.id,
                edge: .left,
                distance: distToLeft,
                isShared: leftIsShared,
                config: config
            ) {
                bestHit = leftHit
            }
        }

        if config.rightEdgeEnabled {
            if let rightHit = matchEdge(
                displayID: display.id,
                edge: .right,
                distance: distToRight,
                isShared: rightIsShared,
                config: config
            ) {
                if let existing = bestHit {
                    if rightHit.distanceFromEdge < existing.distanceFromEdge {
                        bestHit = rightHit
                    }
                } else {
                    bestHit = rightHit
                }
            }
        }

        return bestHit
    }

    /// Advances the dwell/slow-down state machine for a pointer sample at `point` and `timestamp`.
    mutating func update(
        point: CGPoint,
        timestamp: TimeInterval,
        displays: [DisplayDescriptor],
        config: EdgeTriggerConfiguration
    ) -> EdgeDwellAction {
        guard let display = DisplayGeometry.display(containing: point, in: displays) else {
            pendingDwell = nil
            return .none
        }

        // 1. Maintain visit lock after triggering so hovering or drifting across a shared seam
        //    can NEVER double-trigger or spawn a second shelf on the neighboring display.
        if let triggered = triggeredVisit {
            if let triggeredDisplay = displays.first(where: { $0.id == triggered.displayID }) {
                let signedDist = Self.signedDistanceIntoDisplay(
                    from: triggered.edge,
                    of: triggeredDisplay,
                    point: point
                )
                if triggered.isSharedEdge {
                    let sharedRearmDistance = max(
                        config.rearmDistance,
                        config.sharedEdgeBandWidth + config.sharedEdgeOvershootTolerance
                    )
                    let withinVerticalSpan = point.y >= triggeredDisplay.frame.minY - config.rearmDistance
                        && point.y <= triggeredDisplay.frame.maxY + config.rearmDistance
                    if abs(signedDist) > sharedRearmDistance || !withinVerticalSpan {
                        triggeredVisit = nil
                    } else {
                        pendingDwell = nil
                        return .none
                    }
                } else if triggered.displayID == display.id {
                    if signedDist > config.rearmDistance {
                        triggeredVisit = nil
                    } else {
                        pendingDwell = nil
                        return .none
                    }
                } else {
                    triggeredVisit = nil
                }
            } else {
                triggeredVisit = nil
            }
        }

        // 2. Approach-side seam lock: once a drag enters a shared edge band on Display A,
        //    tolerate slight seam jitter or minor overshoot onto Display B without resetting
        //    the dwell timer or flipping to Display B's opposite edge.
        if var existing = pendingDwell, existing.isSharedEdge {
            if let lockedHit = Self.lockedSharedEdgeHit(
                for: existing,
                at: point,
                in: displays,
                config: config
            ) {
                return advancePendingDwell(
                    &existing,
                    hit: lockedHit,
                    point: point,
                    timestamp: timestamp,
                    config: config
                )
            } else {
                pendingDwell = nil
            }
        }

        // 3. Evaluate the containing display's edge bands.
        guard let hit = Self.evaluateEdgeHit(at: point, in: displays, config: config) else {
            pendingDwell = nil
            lastInteriorDisplayID = display.id
            return .none
        }

        // Approach-side entry guard: if the cursor crossed from an adjacent display directly
        // into this display's shared entry edge, ignore this entry edge until the cursor moves
        // past the shared band into this display's interior.
        if hit.isSharedEdge,
           let approachDisplayID = lastInteriorDisplayID,
           approachDisplayID != display.id,
           let adjacent = DisplayGeometry.adjacentDisplay(
               to: display,
               edge: hit.edge,
               atY: point.y,
               in: displays
           ),
           adjacent.id == approachDisplayID {
            pendingDwell = nil
            return .none
        }

        lastInteriorDisplayID = display.id

        if var existing = pendingDwell,
           existing.displayID == hit.displayID,
           existing.edge == hit.edge,
           existing.isSharedEdge == hit.isSharedEdge {
            return advancePendingDwell(
                &existing,
                hit: hit,
                point: point,
                timestamp: timestamp,
                config: config
            )
        }

        if hit.requiredDwell <= 0 {
            pendingDwell = nil
            triggeredVisit = TriggeredVisit(
                displayID: hit.displayID,
                edge: hit.edge,
                isSharedEdge: hit.isSharedEdge
            )
            return .triggered(hit)
        }

        pendingDwell = PendingDwell(
            displayID: hit.displayID,
            edge: hit.edge,
            isSharedEdge: hit.isSharedEdge,
            requiredDwell: hit.requiredDwell,
            dwellStartTime: timestamp,
            lastSamplePoint: point,
            lastSampleTime: timestamp,
            velocityAnchorPoint: point,
            velocityAnchorTime: timestamp
        )
        return .pending(hit, remainingDwell: hit.requiredDwell)
    }

    private mutating func advancePendingDwell(
        _ existing: inout PendingDwell,
        hit: EdgeHit,
        point: CGPoint,
        timestamp: TimeInterval,
        config: EdgeTriggerConfiguration
    ) -> EdgeDwellAction {
        let dt = timestamp - existing.lastSampleTime
        let dx = point.x - existing.lastSamplePoint.x
        let dy = point.y - existing.lastSamplePoint.y
        let stepDistance = (dx * dx + dy * dy).squareRoot()

        existing.requiredDwell = hit.requiredDwell
        existing.lastSamplePoint = point
        existing.lastSampleTime = timestamp

        if hit.isSharedEdge, dt > 0 {
            let adx = point.x - existing.velocityAnchorPoint.x
            let ady = point.y - existing.velocityAnchorPoint.y
            let anchorDistance = (adx * adx + ady * ady).squareRoot()

            var exceededMaxSpeed = false
            if stepDistance > Self.microJitterStepThreshold {
                let stepSpeed = stepDistance / CGFloat(dt)
                if stepSpeed > config.sharedEdgeMaxSpeed {
                    exceededMaxSpeed = true
                }
                existing.velocityAnchorPoint = point
                existing.velocityAnchorTime = timestamp
            } else if anchorDistance > Self.microJitterAnchorRadius {
                let windowDt = timestamp - existing.velocityAnchorTime
                if windowDt > 0 {
                    let windowSpeed = anchorDistance / CGFloat(windowDt)
                    if windowSpeed > config.sharedEdgeMaxSpeed {
                        exceededMaxSpeed = true
                    }
                }
                existing.velocityAnchorPoint = point
                existing.velocityAnchorTime = timestamp
            }

            if exceededMaxSpeed {
                existing.dwellStartTime = timestamp
                pendingDwell = existing
                return .pending(hit, remainingDwell: hit.requiredDwell)
            }
        }

        let elapsed = timestamp - existing.dwellStartTime
        if elapsed + Self.dwellEpsilon >= hit.requiredDwell {
            pendingDwell = nil
            triggeredVisit = TriggeredVisit(
                displayID: hit.displayID,
                edge: hit.edge,
                isSharedEdge: hit.isSharedEdge
            )
            return .triggered(hit)
        }

        pendingDwell = existing
        return .pending(hit, remainingDwell: max(0, hit.requiredDwell - elapsed))
    }

    private static func lockedSharedEdgeHit(
        for pending: PendingDwell,
        at point: CGPoint,
        in displays: [DisplayDescriptor],
        config: EdgeTriggerConfiguration
    ) -> EdgeHit? {
        guard config.allowInnerEdges else { return nil }
        switch pending.edge {
        case .left:
            guard config.leftEdgeEnabled else { return nil }
        case .right:
            guard config.rightEdgeEnabled else { return nil }
        }

        guard let lockedDisplay = displays.first(where: { $0.id == pending.displayID }),
              point.y >= lockedDisplay.frame.minY,
              point.y <= lockedDisplay.frame.maxY,
              DisplayGeometry.isSharedEdge(
                  of: lockedDisplay,
                  edge: pending.edge,
                  atY: point.y,
                  in: displays
              ) else {
            return nil
        }

        let signedDist = signedDistanceIntoDisplay(from: pending.edge, of: lockedDisplay, point: point)
        guard signedDist <= config.sharedEdgeBandWidth,
              signedDist >= -config.sharedEdgeOvershootTolerance else {
            return nil
        }

        return EdgeHit(
            displayID: pending.displayID,
            edge: pending.edge,
            isSharedEdge: true,
            distanceFromEdge: max(0, signedDist),
            requiredDwell: config.sharedEdgeDwellDuration
        )
    }

    private static func matchEdge(
        displayID: Int,
        edge: DisplayEdge,
        distance: CGFloat,
        isShared: Bool,
        config: EdgeTriggerConfiguration
    ) -> EdgeHit? {
        if isShared {
            guard config.allowInnerEdges, distance <= config.sharedEdgeBandWidth else {
                return nil
            }
            return EdgeHit(
                displayID: displayID,
                edge: edge,
                isSharedEdge: true,
                distanceFromEdge: distance,
                requiredDwell: config.sharedEdgeDwellDuration
            )
        }

        if distance <= config.outerImmediateBandWidth {
            return EdgeHit(
                displayID: displayID,
                edge: edge,
                isSharedEdge: false,
                distanceFromEdge: distance,
                requiredDwell: config.outerImmediateDwellDuration
            )
        }

        if distance <= config.outerEdgeBandWidth {
            return EdgeHit(
                displayID: displayID,
                edge: edge,
                isSharedEdge: false,
                distanceFromEdge: distance,
                requiredDwell: config.outerNormalDwellDuration
            )
        }

        return nil
    }
}

// MARK: - AppSettings Bridge (@MainActor)

extension EdgeTriggerConfiguration {
    @MainActor
    init(settings: AppSettings) {
        self.init(
            sensitivity: settings.edgeCreationSensitivity,
            leftEdgeEnabled: settings.isEdgeAllowed(.left),
            rightEdgeEnabled: settings.isEdgeAllowed(.right),
            allowInnerEdges: settings.allowInnerDisplayEdges
        )
    }
}
