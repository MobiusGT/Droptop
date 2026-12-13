import CoreGraphics
import Foundation

/// Pure configuration controlling outer and shared/inner display edge trigger bands and dwell behavior.
nonisolated struct EdgeTriggerConfiguration: Equatable, Sendable {
    var leftEdgeEnabled: Bool
    var rightEdgeEnabled: Bool
    var allowInnerEdges: Bool
    var outerImmediateBandWidth: CGFloat
    var outerEdgeBandWidth: CGFloat
    var sharedEdgeBandWidth: CGFloat
    var outerImmediateDwellDuration: TimeInterval
    var outerNormalDwellDuration: TimeInterval
    var sharedEdgeDwellDuration: TimeInterval
    /// Maximum pointer speed (pts/sec) tolerated while accumulating shared/inner edge dwell.
    /// Faster drags straight across a shared display seam reset the dwell clock so they do not misfire.
    var sharedEdgeMaxSpeed: CGFloat
    var rearmDistance: CGFloat

    init(
        leftEdgeEnabled: Bool = true,
        rightEdgeEnabled: Bool = true,
        allowInnerEdges: Bool = true,
        outerImmediateBandWidth: CGFloat = 4.0,
        outerEdgeBandWidth: CGFloat = 20.0,
        sharedEdgeBandWidth: CGFloat = 14.0,
        outerImmediateDwellDuration: TimeInterval = 0.06,
        outerNormalDwellDuration: TimeInterval = 0.14,
        sharedEdgeDwellDuration: TimeInterval = 0.20,
        sharedEdgeMaxSpeed: CGFloat = 140.0,
        rearmDistance: CGFloat = 70.0
    ) {
        self.leftEdgeEnabled = leftEdgeEnabled
        self.rightEdgeEnabled = rightEdgeEnabled
        self.allowInnerEdges = allowInnerEdges
        self.outerImmediateBandWidth = outerImmediateBandWidth
        self.outerEdgeBandWidth = outerEdgeBandWidth
        self.sharedEdgeBandWidth = sharedEdgeBandWidth
        self.outerImmediateDwellDuration = outerImmediateDwellDuration
        self.outerNormalDwellDuration = outerNormalDwellDuration
        self.sharedEdgeDwellDuration = sharedEdgeDwellDuration
        self.sharedEdgeMaxSpeed = sharedEdgeMaxSpeed
        self.rearmDistance = rearmDistance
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

/// Pure, deterministic value-type state machine for per-display edge matching and
/// shared/inner-edge dwell + slow-down detection.
nonisolated struct EdgeDwellDetector: Equatable, Sendable {
    nonisolated struct PendingDwell: Equatable, Sendable {
        let displayID: Int
        let edge: DisplayEdge
        let isSharedEdge: Bool
        let requiredDwell: TimeInterval
        var dwellStartTime: TimeInterval
        var lastSamplePoint: CGPoint
        var lastSampleTime: TimeInterval
    }

    nonisolated struct TriggeredVisit: Equatable, Sendable {
        let displayID: Int
        let edge: DisplayEdge
    }

    private static let dwellEpsilon: TimeInterval = 1e-9

    private(set) var pendingDwell: PendingDwell?
    private(set) var triggeredVisit: TriggeredVisit?

    init() {}

    mutating func reset() {
        pendingDwell = nil
        triggeredVisit = nil
    }

    mutating func cancelPendingDwell() {
        pendingDwell = nil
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

        if let triggered = triggeredVisit {
            if triggered.displayID == display.id {
                let awayDistance = triggered.edge == .left
                    ? max(0, point.x - display.frame.minX)
                    : max(0, display.frame.maxX - point.x)
                if awayDistance > config.rearmDistance {
                    triggeredVisit = nil
                } else {
                    pendingDwell = nil
                    return .none
                }
            } else {
                // Moving onto a different display clears the previous display's edge visit lock.
                triggeredVisit = nil
            }
        }

        guard let hit = Self.evaluateEdgeHit(at: point, in: displays, config: config) else {
            pendingDwell = nil
            return .none
        }

        if var existing = pendingDwell,
           existing.displayID == hit.displayID,
           existing.edge == hit.edge {
            let dt = timestamp - existing.lastSampleTime
            let dx = point.x - existing.lastSamplePoint.x
            let dy = point.y - existing.lastSamplePoint.y
            let distanceMoved = (dx * dx + dy * dy).squareRoot()

            existing.lastSamplePoint = point
            existing.lastSampleTime = timestamp

            if hit.isSharedEdge, dt > 0 {
                let speed = distanceMoved / CGFloat(dt)
                if speed > config.sharedEdgeMaxSpeed {
                    // Pointer is still moving quickly across/along the shared seam; restart dwell
                    // until the user actually slows down or pauses at the edge.
                    existing.dwellStartTime = timestamp
                    pendingDwell = existing
                    return .pending(hit, remainingDwell: hit.requiredDwell)
                }
            }

            let elapsed = timestamp - existing.dwellStartTime
            if elapsed + Self.dwellEpsilon >= hit.requiredDwell {
                pendingDwell = nil
                triggeredVisit = TriggeredVisit(displayID: hit.displayID, edge: hit.edge)
                return .triggered(hit)
            }

            pendingDwell = existing
            return .pending(hit, remainingDwell: max(0, hit.requiredDwell - elapsed))
        }

        if hit.requiredDwell <= 0 {
            pendingDwell = nil
            triggeredVisit = TriggeredVisit(displayID: hit.displayID, edge: hit.edge)
            return .triggered(hit)
        }

        pendingDwell = PendingDwell(
            displayID: hit.displayID,
            edge: hit.edge,
            isSharedEdge: hit.isSharedEdge,
            requiredDwell: hit.requiredDwell,
            dwellStartTime: timestamp,
            lastSamplePoint: point,
            lastSampleTime: timestamp
        )
        return .pending(hit, remainingDwell: hit.requiredDwell)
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
    /// Inside-edge shared display trigger band mapped cleanly to ~10–16 pt across sensitivities.
    @MainActor
    static func sharedEdgeBandWidth(for sensitivity: EdgeCreationSensitivity) -> CGFloat {
        switch sensitivity {
        case .low: return 12.0
        case .medium: return 14.0
        case .high: return 16.0
        }
    }

    @MainActor
    init(settings: AppSettings) {
        let sensitivity = settings.edgeCreationSensitivity
        self.init(
            leftEdgeEnabled: settings.isEdgeAllowed(.left),
            rightEdgeEnabled: settings.isEdgeAllowed(.right),
            allowInnerEdges: settings.allowInnerDisplayEdges,
            outerImmediateBandWidth: Constants.Trigger.outerEdgeImmediateZone,
            outerEdgeBandWidth: sensitivity.outerEdgeZone,
            sharedEdgeBandWidth: Self.sharedEdgeBandWidth(for: sensitivity),
            outerImmediateDwellDuration: Constants.Trigger.outerImmediateDwell,
            outerNormalDwellDuration: Constants.Trigger.outerNormalDwell,
            sharedEdgeDwellDuration: 0.20,
            sharedEdgeMaxSpeed: 140.0,
            rearmDistance: sensitivity.rearmDistance
        )
    }
}
