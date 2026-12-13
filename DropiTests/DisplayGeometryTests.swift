import CoreGraphics
import Foundation
import Testing
@testable import Droptop

// MARK: - Quartz <-> Cocoa Coordinate Conversion

@Suite("Quartz to Cocoa Coordinate Conversion")
nonisolated struct QuartzToCocoaConversionTests {
    nonisolated struct PointConversionCase: Sendable, CustomTestStringConvertible {
        let label: String
        let displays: [DisplayDescriptor]
        let quartzPoint: CGPoint
        let expectedCocoaPoint: CGPoint
        let expectedDisplayID: Int

        var testDescription: String { label }
    }

    nonisolated struct RectRoundTripCase: Sendable, CustomTestStringConvertible {
        let label: String
        let primaryMaxY: CGFloat
        let quartzRect: CGRect
        let expectedCocoaRect: CGRect

        var testDescription: String { label }
    }

    @Test(
        "Converts Quartz points to Cocoa coordinates using primary display maxY across monitor layouts",
        arguments: [
            PointConversionCase(
                label: "Single display (1440x900) near right edge",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), isPrimary: true)
                ],
                quartzPoint: CGPoint(x: 1430, y: 300),
                expectedCocoaPoint: CGPoint(x: 1430, y: 600),
                expectedDisplayID: 1
            ),
            PointConversionCase(
                label: "Display 2 on right (taller 2560x1440 top-aligned with 1920x1080 primary)",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
                    DisplayDescriptor(id: 2, frame: CGRect(x: 1920, y: -360, width: 2560, height: 1440))
                ],
                quartzPoint: CGPoint(x: 2200, y: 1300),
                expectedCocoaPoint: CGPoint(x: 2200, y: -220),
                expectedDisplayID: 2
            ),
            PointConversionCase(
                label: "Display 2 on left (negative X) near left outer edge",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
                    DisplayDescriptor(id: 2, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
                ],
                quartzPoint: CGPoint(x: -1435, y: 600),
                expectedCocoaPoint: CGPoint(x: -1435, y: 480),
                expectedDisplayID: 2
            ),
            PointConversionCase(
                label: "Display 2 on left (negative X) near right shared edge",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
                    DisplayDescriptor(id: 2, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
                ],
                quartzPoint: CGPoint(x: -10, y: 600),
                expectedCocoaPoint: CGPoint(x: -10, y: 480),
                expectedDisplayID: 2
            ),
            PointConversionCase(
                label: "Vertically offset Display 2 stacked directly above primary",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
                    DisplayDescriptor(id: 2, frame: CGRect(x: 0, y: 1080, width: 1920, height: 1080))
                ],
                quartzPoint: CGPoint(x: 960, y: -540),
                expectedCocoaPoint: CGPoint(x: 960, y: 1620),
                expectedDisplayID: 2
            ),
            PointConversionCase(
                label: "Vertically offset Display 2 to the right and shifted upward (+300pt)",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
                    DisplayDescriptor(id: 2, frame: CGRect(x: 1920, y: 300, width: 1440, height: 900))
                ],
                quartzPoint: CGPoint(x: 2000, y: -50),
                expectedCocoaPoint: CGPoint(x: 2000, y: 1130),
                expectedDisplayID: 2
            )
        ]
    )
    func convertsQuartzPointToCocoa(_ scenario: PointConversionCase) throws {
        let converted = try #require(
            DisplayGeometry.cocoaPoint(fromQuartz: scenario.quartzPoint, in: scenario.displays)
        )
        #expect(converted == scenario.expectedCocoaPoint)

        let primaryMaxY = try #require(DisplayGeometry.primaryDisplayMaxY(in: scenario.displays))
        let roundTripped = DisplayGeometry.quartzPoint(fromCocoa: converted, primaryScreenMaxY: primaryMaxY)
        #expect(roundTripped == scenario.quartzPoint)

        let matchedDisplay = try #require(
            DisplayGeometry.display(containing: converted, in: scenario.displays)
        )
        #expect(matchedDisplay.id == scenario.expectedDisplayID)
    }

    @Test(
        "Converts and round-trips Quartz and Cocoa rects across multi-monitor geometries",
        arguments: [
            RectRoundTripCase(
                label: "Single display full frame",
                primaryMaxY: 900,
                quartzRect: CGRect(x: 0, y: 0, width: 1440, height: 900),
                expectedCocoaRect: CGRect(x: 0, y: 0, width: 1440, height: 900)
            ),
            RectRoundTripCase(
                label: "Taller Display 2 on right",
                primaryMaxY: 1080,
                quartzRect: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
                expectedCocoaRect: CGRect(x: 1920, y: -360, width: 2560, height: 1440)
            ),
            RectRoundTripCase(
                label: "Display 2 on left with negative X",
                primaryMaxY: 1080,
                quartzRect: CGRect(x: -1440, y: 180, width: 1440, height: 900),
                expectedCocoaRect: CGRect(x: -1440, y: 0, width: 1440, height: 900)
            ),
            RectRoundTripCase(
                label: "Vertically offset Display 2 above primary",
                primaryMaxY: 1080,
                quartzRect: CGRect(x: 0, y: -1080, width: 1920, height: 1080),
                expectedCocoaRect: CGRect(x: 0, y: 1080, width: 1920, height: 1080)
            )
        ]
    )
    func convertsAndRoundTripsRects(_ scenario: RectRoundTripCase) {
        let cocoaRect = DisplayGeometry.cocoaRect(
            fromQuartz: scenario.quartzRect,
            primaryScreenMaxY: scenario.primaryMaxY
        )
        #expect(cocoaRect == scenario.expectedCocoaRect)

        let backToQuartz = DisplayGeometry.quartzRect(
            fromCocoa: cocoaRect,
            primaryScreenMaxY: scenario.primaryMaxY
        )
        #expect(backToQuartz == scenario.quartzRect)
    }

    @Test("Empty display array yields nil for Quartz-to-Cocoa conversion")
    func emptyDisplayListReturnsNil() {
        #expect(DisplayGeometry.cocoaPoint(fromQuartz: CGPoint(x: 100, y: 100), in: []) == nil)
        #expect(DisplayGeometry.display(containing: CGPoint(x: 100, y: 100), in: []) == nil)
    }
}

// MARK: - Shared / Inner Edge Detection & Dwell Logic

@Suite("Shared and Inner Display Edge Detection")
nonisolated struct SharedEdgeDetectionTests {
    private static let dualSideBySideDisplays: [DisplayDescriptor] = [
        DisplayDescriptor(
            id: 1,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 70, width: 1920, height: 985),
            isPrimary: true
        ),
        DisplayDescriptor(
            id: 2,
            frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055)
        )
    ]

    nonisolated struct IndependentEdgeCase: Sendable, CustomTestStringConvertible {
        let label: String
        let displays: [DisplayDescriptor]
        let point: CGPoint
        let expectedDisplayID: Int
        let expectedEdge: DisplayEdge
        let expectedIsShared: Bool

        var testDescription: String { label }
    }

    @Test("Pausing at Display 1 right shared edge for at least the dwell threshold triggers on Display 1")
    func sharedEdgeDwellTriggersOnDisplay1() throws {
        var detector = EdgeDwellDetector()
        let config = EdgeTriggerConfiguration(
            allowInnerEdges: true,
            sharedEdgeBandWidth: 14.0,
            sharedEdgeDwellDuration: 0.20,
            sharedEdgeMaxSpeed: 140.0
        )

        let enterAction = detector.update(
            point: CGPoint(x: 1910, y: 540),
            timestamp: 1.00,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        guard case .pending(let enterHit, let initialRemaining) = enterAction else {
            Issue.record("Expected pending dwell on initial shared-edge entry, got \(enterAction)")
            return
        }
        #expect(enterHit.displayID == 1)
        #expect(enterHit.edge == .right)
        #expect(enterHit.isSharedEdge == true)
        #expect(initialRemaining == 0.20)

        let midAction = detector.update(
            point: CGPoint(x: 1912, y: 540),
            timestamp: 1.10,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        guard case .pending(let midHit, let midRemaining) = midAction else {
            Issue.record("Expected pending dwell before threshold elapses, got \(midAction)")
            return
        }
        #expect(midHit.displayID == 1)
        #expect(midRemaining > 0.05)

        let triggerAction = detector.update(
            point: CGPoint(x: 1912, y: 541),
            timestamp: 1.20,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let triggeredHit: EdgeHit? = {
            if case .triggered(let hit) = triggerAction { return hit }
            return nil
        }()
        let unwrappedHit = try #require(triggeredHit)
        #expect(unwrappedHit.displayID == 1)
        #expect(unwrappedHit.edge == .right)
        #expect(unwrappedHit.isSharedEdge == true)
    }

    @Test("Fast pass-through drag from Display 1 straight into Display 2 does not misfire")
    func fastPassThroughAcrossSharedEdgeDoesNotMisfire() {
        var detector = EdgeDwellDetector()
        let config = EdgeTriggerConfiguration(
            allowInnerEdges: true,
            sharedEdgeBandWidth: 14.0,
            sharedEdgeDwellDuration: 0.20,
            sharedEdgeMaxSpeed: 140.0
        )

        let samples: [(CGPoint, TimeInterval)] = [
            (CGPoint(x: 1800, y: 540), 0.00),
            (CGPoint(x: 1908, y: 540), 0.02),
            (CGPoint(x: 1918, y: 540), 0.03),
            (CGPoint(x: 1928, y: 540), 0.04),
            (CGPoint(x: 2060, y: 540), 0.06)
        ]

        var didTrigger = false
        for (point, time) in samples {
            let action = detector.update(
                point: point,
                timestamp: time,
                displays: Self.dualSideBySideDisplays,
                config: config
            )
            if case .triggered = action {
                didTrigger = true
            }
        }

        #expect(didTrigger == false)
        #expect(detector.pendingDwell == nil)
        #expect(detector.triggeredVisit == nil)
    }

    @Test("Fast vertical sweep along shared edge resets dwell clock until pointer slows down")
    func fastSweepAlongSharedEdgeResetsDwell() {
        var detector = EdgeDwellDetector()
        let config = EdgeTriggerConfiguration(
            allowInnerEdges: true,
            sharedEdgeBandWidth: 14.0,
            sharedEdgeDwellDuration: 0.20,
            sharedEdgeMaxSpeed: 140.0
        )

        let fastSweep: [(CGPoint, TimeInterval)] = [
            (CGPoint(x: 1912, y: 300), 1.00),
            (CGPoint(x: 1912, y: 340), 1.08),
            (CGPoint(x: 1912, y: 380), 1.16),
            (CGPoint(x: 1912, y: 420), 1.24)
        ]

        for (point, time) in fastSweep {
            let action = detector.update(
                point: point,
                timestamp: time,
                displays: Self.dualSideBySideDisplays,
                config: config
            )
            if case .triggered = action {
                Issue.record("Fast sweep along shared seam should not trigger")
            }
        }

        // After stopping at (1912, 420) for 200ms, the dwell completes cleanly.
        let restedAction = detector.update(
            point: CGPoint(x: 1912, y: 420),
            timestamp: 1.44,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        #expect(restedAction == .triggered(
            EdgeHit(
                displayID: 1,
                edge: .right,
                isSharedEdge: true,
                distanceFromEdge: 8.0,
                requiredDwell: 0.20
            )
        ))
    }

    @Test("Disabling inner edges ignores shared edges while keeping outer edges active")
    func disabledInnerEdgesIgnoresSharedEdge() throws {
        var detector = EdgeDwellDetector()
        let config = EdgeTriggerConfiguration(
            allowInnerEdges: false,
            sharedEdgeBandWidth: 14.0,
            sharedEdgeDwellDuration: 0.20
        )

        // Dwelling on Display 1's right inner edge produces no hit.
        let innerEntry = detector.update(
            point: CGPoint(x: 1912, y: 540),
            timestamp: 1.00,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let innerAfterDwell = detector.update(
            point: CGPoint(x: 1912, y: 540),
            timestamp: 1.50,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        #expect(innerEntry == .none)
        #expect(innerAfterDwell == .none)

        // Dwelling on Display 2's left inner edge also produces no hit.
        let oppositeInner = detector.update(
            point: CGPoint(x: 1926, y: 540),
            timestamp: 2.00,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        #expect(oppositeInner == .none)

        // Display 2's right outer edge still triggers cleanly.
        _ = detector.update(
            point: CGPoint(x: 3832, y: 540),
            timestamp: 3.00,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let outerTrigger = detector.update(
            point: CGPoint(x: 3832, y: 540),
            timestamp: 3.20,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let triggeredHit: EdgeHit? = {
            if case .triggered(let hit) = outerTrigger { return hit }
            return nil
        }()
        let hit = try #require(triggeredHit)
        #expect(hit.displayID == 2)
        #expect(hit.edge == .right)
        #expect(hit.isSharedEdge == false)
    }

    @Test("Approach-side shared-edge lock tolerates minor overshoot into Display 2 and prevents dual-display spawn")
    func sharedEdgeApproachLockToleratesMinorOvershootAndPreventsDualSpawn() throws {
        var detector = EdgeDwellDetector()
        let config = EdgeTriggerConfiguration(sensitivity: .low, allowInnerEdges: true)

        // Start inside Display 1 interior, then approach Display 1's shared right edge.
        #expect(detector.update(
            point: CGPoint(x: 1800, y: 540),
            timestamp: 1.00,
            displays: Self.dualSideBySideDisplays,
            config: config
        ) == .none)

        let enterAction = detector.update(
            point: CGPoint(x: 1910, y: 540),
            timestamp: 1.05,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        guard case .pending(let enterHit, _) = enterAction else {
            Issue.record("Expected pending dwell on Display 1 right shared edge, got \(enterAction)")
            return
        }
        #expect(enterHit.displayID == 1)
        #expect(enterHit.edge == .right)

        // Gently overshoot 6 pt across the seam onto Display 2 (160 pt/s < Low 220 pt/s,
        // within Low overshoot tolerance 16 pt). Must remain locked to Display 1 right
        // without resetting dwell or flipping to Display 2 left.
        let overshootAction = detector.update(
            point: CGPoint(x: 1926, y: 540),
            timestamp: 1.15,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        guard case .pending(let lockedHit, let remaining) = overshootAction else {
            Issue.record("Expected pending dwell locked to Display 1 during minor overshoot, got \(overshootAction)")
            return
        }
        #expect(lockedHit.displayID == 1)
        #expect(lockedHit.edge == .right)
        #expect(lockedHit.isSharedEdge == true)
        #expect(remaining < config.sharedEdgeDwellDuration)

        // Dwell completes while slightly overshot -> triggers Display 1 right, never Display 2.
        let triggerAction = detector.update(
            point: CGPoint(x: 1926, y: 540),
            timestamp: 1.26,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let triggeredHit: EdgeHit? = {
            if case .triggered(let hit) = triggerAction { return hit }
            return nil
        }()
        let hit = try #require(triggeredHit)
        #expect(hit.displayID == 1)
        #expect(hit.edge == .right)
        #expect(hit.isSharedEdge == true)

        // Hovering or drifting further across the seam on Display 2 must NEVER trigger a second shelf.
        for sample in [(CGPoint(x: 1928, y: 540), 1.50), (CGPoint(x: 1938, y: 540), 1.80), (CGPoint(x: 1940, y: 540), 2.10)] {
            let followUp = detector.update(
                point: sample.0,
                timestamp: sample.1,
                displays: Self.dualSideBySideDisplays,
                config: config
            )
            #expect(followUp == .none)
        }
    }

    @Test("Reverse shared-edge approach from Display 2 stays locked across minor leftward overshoot into Display 1")
    func reverseSharedEdgeApproachLockFromDisplay2ToleratesLeftwardOvershoot() throws {
        var detector = EdgeDwellDetector()
        let config = EdgeTriggerConfiguration(sensitivity: .medium, allowInnerEdges: true)

        #expect(detector.update(
            point: CGPoint(x: 2150, y: 540),
            timestamp: 1.00,
            displays: Self.dualSideBySideDisplays,
            config: config
        ) == .none)

        _ = detector.update(
            point: CGPoint(x: 1932, y: 540),
            timestamp: 1.05,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        // Overshoot 10 pt leftward onto Display 1 (within medium overshoot tolerance 22 pt).
        let locked = detector.update(
            point: CGPoint(x: 1910, y: 540),
            timestamp: 1.12,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        guard case .pending(let pendingHit, _) = locked else {
            Issue.record("Expected pending dwell locked to Display 2 left, got \(locked)")
            return
        }
        #expect(pendingHit.displayID == 2)
        #expect(pendingHit.edge == .left)

        let triggered = detector.update(
            point: CGPoint(x: 1910, y: 540),
            timestamp: 1.20,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let unwrapped: EdgeHit? = {
            if case .triggered(let hit) = triggered { return hit }
            return nil
        }()
        let hit = try #require(unwrapped)
        #expect(hit.displayID == 2)
        #expect(hit.edge == .left)
        #expect(hit.isSharedEdge == true)
    }

    @Test("Decisive cross past overshoot tolerance suppresses Display 2 entry seam until cursor reaches Display 2 interior")
    func decisiveCrossIntoDisplay2ReleasesLockWithoutMisfiringOppositeSeam() throws {
        var detector = EdgeDwellDetector()
        let config = EdgeTriggerConfiguration(sensitivity: .high, allowInnerEdges: true)

        // Start in Display 1 interior, enter Display 1 right band, then cross decisively past
        // High's 28 pt overshoot tolerance to x = 1952 (32 pt into Display 2, still inside
        // Display 2's 36 pt left shared band).
        #expect(detector.update(
            point: CGPoint(x: 1800, y: 540),
            timestamp: 0.00,
            displays: Self.dualSideBySideDisplays,
            config: config
        ) == .none)

        _ = detector.update(
            point: CGPoint(x: 1906, y: 540),
            timestamp: 0.02,
            displays: Self.dualSideBySideDisplays,
            config: config
        )

        let exitedSeam = detector.update(
            point: CGPoint(x: 1952, y: 540),
            timestamp: 0.04,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let pausedOnEntrySide = detector.update(
            point: CGPoint(x: 1952, y: 540),
            timestamp: 0.30,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        #expect(exitedSeam == .none)
        #expect(pausedOnEntrySide == .none)
        #expect(detector.pendingDwell == nil)

        // Moving into Display 2's interior arms Display 2 as the new approach side.
        #expect(detector.update(
            point: CGPoint(x: 2040, y: 540),
            timestamp: 0.35,
            displays: Self.dualSideBySideDisplays,
            config: config
        ) == .none)

        // Approaching Display 2's left shared edge from Display 2 now triggers cleanly.
        _ = detector.update(
            point: CGPoint(x: 1932, y: 540),
            timestamp: 0.40,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let triggered = detector.update(
            point: CGPoint(x: 1932, y: 540),
            timestamp: 0.49,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let unwrapped: EdgeHit? = {
            if case .triggered(let hit) = triggered { return hit }
            return nil
        }()
        let hit = try #require(unwrapped)
        #expect(hit.displayID == 2)
        #expect(hit.edge == .left)
        #expect(hit.isSharedEdge == true)
    }

    @Test("High-frequency 120 Hz trackpad micro-jitter on a shared edge does not reset dwell")
    func highFrequencyMicroJitterDoesNotResetSharedEdgeDwell() throws {
        var detector = EdgeDwellDetector()
        let config = EdgeTriggerConfiguration(sensitivity: .low, allowInnerEdges: true)

        #expect(detector.update(
            point: CGPoint(x: 1800, y: 540),
            timestamp: 0.00,
            displays: Self.dualSideBySideDisplays,
            config: config
        ) == .none)

        var triggeredHit: EdgeHit?
        // 30 frames at 8 ms (125 Hz) oscillating by 2 pt (instantaneous speed 250 pt/s > Low 220 pt/s).
        for step in 0..<30 {
            let x: CGFloat = (step % 2 == 0) ? 1912 : 1914
            let y: CGFloat = (step % 3 == 0) ? 540 : 541
            let time = 1.00 + Double(step) * 0.008
            let action = detector.update(
                point: CGPoint(x: x, y: y),
                timestamp: time,
                displays: Self.dualSideBySideDisplays,
                config: config
            )
            if case .triggered(let hit) = action {
                triggeredHit = hit
                break
            }
        }

        let hit = try #require(triggeredHit)
        #expect(hit.displayID == 1)
        #expect(hit.edge == .right)
        #expect(hit.isSharedEdge == true)
    }

    @Test(
        "Sensitivity-scaled shared edges trigger reliably on intentional pause while ignoring fast cross-monitor drags",
        arguments: EdgeCreationSensitivity.allCases
    )
    func sensitivityScaledSharedEdgeTriggersIntentionallyAndIgnoresFastPass(
        _ sensitivity: EdgeCreationSensitivity
    ) throws {
        let config = EdgeTriggerConfiguration(sensitivity: sensitivity, allowInnerEdges: true)

        // 1. Fast straight-through cross-monitor drag (~1000+ pt/s) must never misfire.
        var fastDetector = EdgeDwellDetector()
        let fastSamples: [(CGPoint, TimeInterval)] = [
            (CGPoint(x: 1760, y: 540), 0.00),
            (CGPoint(x: 1892, y: 540), 0.02),
            (CGPoint(x: 1916, y: 540), 0.04),
            (CGPoint(x: 1940, y: 540), 0.06),
            (CGPoint(x: 2140, y: 540), 0.09)
        ]
        for (point, time) in fastSamples {
            let action = fastDetector.update(
                point: point,
                timestamp: time,
                displays: Self.dualSideBySideDisplays,
                config: config
            )
            if case .triggered = action {
                Issue.record("Fast pass-through should not trigger on \(sensitivity.displayName) sensitivity")
            }
        }
        #expect(fastDetector.pendingDwell == nil)

        // 2. Intentional approach to Display 1 right shared edge with slight overshoot triggers cleanly.
        var intentionalDetector = EdgeDwellDetector()
        _ = intentionalDetector.update(
            point: CGPoint(x: 1800, y: 540),
            timestamp: 1.00,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        _ = intentionalDetector.update(
            point: CGPoint(x: 1920 - sensitivity.sharedEdgeZone + 4, y: 540),
            timestamp: 1.05,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let slightOvershoot = min(10.0, sensitivity.sharedEdgeOvershootTolerance - 2.0)
        _ = intentionalDetector.update(
            point: CGPoint(x: 1920 + slightOvershoot, y: 540),
            timestamp: 1.12,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let finalAction = intentionalDetector.update(
            point: CGPoint(x: 1920 + slightOvershoot, y: 540),
            timestamp: 1.12 + sensitivity.sharedEdgeDwell + 0.01,
            displays: Self.dualSideBySideDisplays,
            config: config
        )
        let unwrapped: EdgeHit? = {
            if case .triggered(let hit) = finalAction { return hit }
            return nil
        }()
        let hit = try #require(unwrapped)
        #expect(hit.displayID == 1)
        #expect(hit.edge == .right)
        #expect(hit.isSharedEdge == true)
    }

    @Test(
        "Evaluates every display edge independently across negative-X and vertically offset displays",
        arguments: [
            IndependentEdgeCase(
                label: "Display 1 right shared edge next to Display 2",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
                    DisplayDescriptor(id: 2, frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080))
                ],
                point: CGPoint(x: 1910, y: 500),
                expectedDisplayID: 1,
                expectedEdge: .right,
                expectedIsShared: true
            ),
            IndependentEdgeCase(
                label: "Display 2 left outer edge on negative-X display",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
                    DisplayDescriptor(id: 2, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
                ],
                point: CGPoint(x: -1432, y: 450),
                expectedDisplayID: 2,
                expectedEdge: .left,
                expectedIsShared: false
            ),
            IndependentEdgeCase(
                label: "Display 2 right shared edge on negative-X display",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
                    DisplayDescriptor(id: 2, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
                ],
                point: CGPoint(x: -8, y: 450),
                expectedDisplayID: 2,
                expectedEdge: .right,
                expectedIsShared: true
            ),
            IndependentEdgeCase(
                label: "Vertically offset Display 2: overlapping Y span on Display 1 right edge is shared",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
                    DisplayDescriptor(id: 2, frame: CGRect(x: 1920, y: 300, width: 1440, height: 900))
                ],
                point: CGPoint(x: 1912, y: 500),
                expectedDisplayID: 1,
                expectedEdge: .right,
                expectedIsShared: true
            ),
            IndependentEdgeCase(
                label: "Vertically offset Display 2: non-overlapping lower Y span on Display 1 right edge is outer",
                displays: [
                    DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
                    DisplayDescriptor(id: 2, frame: CGRect(x: 1920, y: 300, width: 1440, height: 900))
                ],
                point: CGPoint(x: 1912, y: 150),
                expectedDisplayID: 1,
                expectedEdge: .right,
                expectedIsShared: false
            )
        ]
    )
    func evaluatesEachDisplayEdgeIndependently(_ scenario: IndependentEdgeCase) throws {
        let config = EdgeTriggerConfiguration(allowInnerEdges: true, sharedEdgeBandWidth: 14.0)
        let hit = try #require(
            EdgeDwellDetector.evaluateEdgeHit(at: scenario.point, in: scenario.displays, config: config)
        )
        #expect(hit.displayID == scenario.expectedDisplayID)
        #expect(hit.edge == scenario.expectedEdge)
        #expect(hit.isSharedEdge == scenario.expectedIsShared)
    }
}

// MARK: - Shelf Frame Clamping Inside Triggering Display visibleFrame

@Suite("Shelf Frame Visible-Frame Clamping")
nonisolated struct ShelfFrameClampingTests {
    nonisolated struct ClampCase: Sendable, CustomTestStringConvertible {
        let label: String
        let candidate: CGRect
        let visibleFrame: CGRect
        let margin: CGFloat
        let expectedFrame: CGRect

        var testDescription: String { label }
    }

    @Test(
        "Clamps shelf frames strictly inside triggering display visibleFrame without bleed",
        arguments: [
            ClampCase(
                label: "Prevents bleed across Display 1 right shared edge into Display 2",
                candidate: CGRect(x: 1780, y: 400, width: 282, height: 204),
                visibleFrame: CGRect(x: 0, y: 70, width: 1920, height: 985),
                margin: 8,
                expectedFrame: CGRect(x: 1630, y: 400, width: 282, height: 204)
            ),
            ClampCase(
                label: "Clamps upward out of bottom Dock inset",
                candidate: CGRect(x: 8, y: 12, width: 282, height: 204),
                visibleFrame: CGRect(x: 0, y: 70, width: 1920, height: 985),
                margin: 8,
                expectedFrame: CGRect(x: 8, y: 78, width: 282, height: 204)
            ),
            ClampCase(
                label: "Clamps downward below top menu bar inset",
                candidate: CGRect(x: 1630, y: 940, width: 282, height: 204),
                visibleFrame: CGRect(x: 0, y: 70, width: 1920, height: 985),
                margin: 8,
                expectedFrame: CGRect(x: 1630, y: 843, width: 282, height: 204)
            ),
            ClampCase(
                label: "Negative-X Display 2 right shared edge never crosses x=0 onto primary display",
                candidate: CGRect(x: -120, y: 300, width: 282, height: 204),
                visibleFrame: CGRect(x: -1440, y: 0, width: 1440, height: 875),
                margin: 8,
                expectedFrame: CGRect(x: -290, y: 300, width: 282, height: 204)
            ),
            ClampCase(
                label: "Negative-X Display 2 left outer edge stays inside minX + margin",
                candidate: CGRect(x: -1460, y: 300, width: 282, height: 204),
                visibleFrame: CGRect(x: -1440, y: 0, width: 1440, height: 875),
                margin: 8,
                expectedFrame: CGRect(x: -1432, y: 300, width: 282, height: 204)
            ),
            ClampCase(
                label: "Vertically offset Display 2 clamps both X and Y inside visibleFrame",
                candidate: CGRect(x: 3200, y: 1100, width: 282, height: 204),
                visibleFrame: CGRect(x: 1920, y: 300, width: 1440, height: 875),
                margin: 8,
                expectedFrame: CGRect(x: 3070, y: 963, width: 282, height: 204)
            ),
            ClampCase(
                label: "Oversized candidate shrinks to fit compact visibleFrame strictly",
                candidate: CGRect(x: -50, y: -50, width: 282, height: 204),
                visibleFrame: CGRect(x: 0, y: 0, width: 260, height: 180),
                margin: 8,
                expectedFrame: CGRect(x: 0, y: 0, width: 260, height: 180)
            )
        ]
    )
    func clampsShelfFrameStrictlyInsideVisibleFrame(_ scenario: ClampCase) {
        let clamped = DisplayGeometry.clampShelfFrame(
            scenario.candidate,
            toVisibleFrame: scenario.visibleFrame,
            margin: scenario.margin
        )

        #expect(clamped == scenario.expectedFrame)
        #expect(clamped.minX >= scenario.visibleFrame.minX)
        #expect(clamped.maxX <= scenario.visibleFrame.maxX)
        #expect(clamped.minY >= scenario.visibleFrame.minY)
        #expect(clamped.maxY <= scenario.visibleFrame.maxY)
    }

    @Test("Docked shelf frame on Display 1 right shared edge never bleeds into adjacent Display 2")
    func dockedFrameAtSharedEdgeNeverBleedsIntoNeighborDisplay() {
        let display1 = DisplayDescriptor(
            id: 1,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 70, width: 1920, height: 985),
            isPrimary: true
        )
        let display2 = DisplayDescriptor(
            id: 2,
            frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055)
        )

        let shelfFrame = DisplayGeometry.dockedShelfFrame(
            size: CGSize(width: 282, height: 204),
            edge: .right,
            preferredCenterY: 1060,
            in: display1,
            margin: 8
        )

        #expect(shelfFrame == CGRect(x: 1630, y: 843, width: 282, height: 204))
        #expect(shelfFrame.minX >= display1.visibleFrame.minX)
        #expect(shelfFrame.maxX <= display1.visibleFrame.maxX)
        #expect(shelfFrame.minY >= display1.visibleFrame.minY)
        #expect(shelfFrame.maxY <= display1.visibleFrame.maxY)
        #expect(shelfFrame.intersects(display2.frame) == false)
    }
}

// MARK: - Rescaled Edge Creation Sensitivity

@Suite("Rescaled Edge Creation Sensitivity")
nonisolated struct EdgeCreationSensitivityTests {
    nonisolated struct SensitivityOrderCase: Sendable, CustomTestStringConvertible {
        let label: String
        let lower: EdgeCreationSensitivity
        let higher: EdgeCreationSensitivity

        var testDescription: String { label }
    }

    @Test("New Low sensitivity adopts former High responsiveness and preserves UserDefaults raw values")
    func newLowAdoptsFormerHighResponsiveness() {
        #expect(EdgeCreationSensitivity.low.rawValue == "low")
        #expect(EdgeCreationSensitivity.medium.rawValue == "medium")
        #expect(EdgeCreationSensitivity.high.rawValue == "high")

        #expect(EdgeCreationSensitivity.low.outerEdgeZone == 56.0)
        #expect(EdgeCreationSensitivity.low.outerImmediateZone == 4.0)
        #expect(EdgeCreationSensitivity.low.outerImmediateDwell == 0.06)
        #expect(EdgeCreationSensitivity.low.outerNormalDwell == 0.14)
        #expect(EdgeCreationSensitivity.low.sharedEdgeZone == 18.0)
        #expect(EdgeCreationSensitivity.low.sharedEdgeDwell == 0.20)
        #expect(EdgeCreationSensitivity.low.rearmDistance == 106.0)

        let suiteName = "com.local.Droptop.SensitivityTest.\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: suiteName) {
            defer { defaults.removePersistentDomain(forName: suiteName) }
            #expect(AppSettings.resolveEdgeCreationSensitivity(in: defaults) == .low)
            for tier in EdgeCreationSensitivity.allCases {
                defaults.set(tier.rawValue, forKey: "edgeCreationSensitivity")
                #expect(AppSettings.resolveEdgeCreationSensitivity(in: defaults) == tier)
            }
            defaults.set("invalidTier", forKey: "edgeCreationSensitivity")
            #expect(AppSettings.resolveEdgeCreationSensitivity(in: defaults) == .low)
        }
    }

    @Test(
        "Sensitivity tiers scale monotonically from Low to Medium to High across all trigger parameters",
        arguments: [
            SensitivityOrderCase(label: "Low -> Medium", lower: .low, higher: .medium),
            SensitivityOrderCase(label: "Medium -> High", lower: .medium, higher: .high)
        ]
    )
    func sensitivityScalesMonotonically(_ pair: SensitivityOrderCase) {
        let lowConfig = EdgeTriggerConfiguration(sensitivity: pair.lower)
        let highConfig = EdgeTriggerConfiguration(sensitivity: pair.higher)

        #expect(pair.higher.outerEdgeZone > pair.lower.outerEdgeZone)
        #expect(pair.higher.outerImmediateZone > pair.lower.outerImmediateZone)
        #expect(pair.higher.sharedEdgeZone > pair.lower.sharedEdgeZone)
        #expect(pair.higher.sharedEdgeOvershootTolerance > pair.lower.sharedEdgeOvershootTolerance)
        #expect(pair.higher.outerImmediateDwell < pair.lower.outerImmediateDwell)
        #expect(pair.higher.outerNormalDwell < pair.lower.outerNormalDwell)
        #expect(pair.higher.sharedEdgeDwell < pair.lower.sharedEdgeDwell)
        #expect(pair.higher.sharedEdgeMaxSpeed > pair.lower.sharedEdgeMaxSpeed)
        #expect(pair.lower.rearmDistance > pair.lower.outerEdgeZone)
        #expect(pair.higher.rearmDistance > pair.higher.outerEdgeZone)

        #expect(lowConfig.sharedEdgeBandWidth == EdgeTriggerConfiguration.sharedEdgeBandWidth(for: pair.lower))
        #expect(highConfig.sharedEdgeBandWidth == EdgeTriggerConfiguration.sharedEdgeBandWidth(for: pair.higher))
        #expect(highConfig.outerEdgeBandWidth > lowConfig.outerEdgeBandWidth)
        #expect(highConfig.sharedEdgeDwellDuration < lowConfig.sharedEdgeDwellDuration)
        #expect(highConfig.sharedEdgeMaxSpeed > lowConfig.sharedEdgeMaxSpeed)
    }
}

// MARK: - Single-Side Outermost-20% Edge Glow Resolution

@Suite("Single-Side 20% Edge Glow Resolution")
nonisolated struct SingleSideEdgeGlowTests {
    static let singleDisplay: [DisplayDescriptor] = [
        DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true)
    ]

    static let dualSideBySideDisplays: [DisplayDescriptor] = [
        DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
        DisplayDescriptor(id: 2, frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080))
    ]

    static let negativeXDualDisplays: [DisplayDescriptor] = [
        DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
        DisplayDescriptor(id: 2, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
    ]

    static let verticallyOffsetDisplays: [DisplayDescriptor] = [
        DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isPrimary: true),
        DisplayDescriptor(id: 2, frame: CGRect(x: 1920, y: 300, width: 1440, height: 900))
    ]

    nonisolated struct GlowCase: Sendable, CustomTestStringConvertible {
        let label: String
        let displays: [DisplayDescriptor]
        let point: CGPoint
        let isDragActive: Bool
        let leftEdgeEnabled: Bool
        let rightEdgeEnabled: Bool
        let allowInnerEdges: Bool
        let expectedDisplayID: Int?
        let expectedEdge: DisplayEdge?
        let expectedProximity: CGFloat?

        var testDescription: String { label }
    }

    @Test(
        "Resolves at most one edge glow strictly within the leftmost or rightmost 20% band",
        arguments: [
            GlowCase(
                label: "Left border (0%) -> Display 1 left at full proximity",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 0, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: 1,
                expectedEdge: .left,
                expectedProximity: 1.0
            ),
            GlowCase(
                label: "Left 10% midpoint -> Display 1 left at 0.5 proximity",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 192, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: 1,
                expectedEdge: .left,
                expectedProximity: 0.5
            ),
            GlowCase(
                label: "Exact 20% left boundary (384 pt) -> Display 1 left at 0.0 proximity",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 384, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: 1,
                expectedEdge: .left,
                expectedProximity: 0.0
            ),
            GlowCase(
                label: "Just inside middle 60% (385 pt) -> nil",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 385, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: nil,
                expectedEdge: nil,
                expectedProximity: nil
            ),
            GlowCase(
                label: "Display center (50%) -> nil",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 960, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: nil,
                expectedEdge: nil,
                expectedProximity: nil
            ),
            GlowCase(
                label: "Just before rightmost 20% (1535 pt) -> nil",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 1535, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: nil,
                expectedEdge: nil,
                expectedProximity: nil
            ),
            GlowCase(
                label: "Exact rightmost 20% boundary (1536 pt) -> Display 1 right at 0.0 proximity",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 1536, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: 1,
                expectedEdge: .right,
                expectedProximity: 0.0
            ),
            GlowCase(
                label: "Rightmost 10% midpoint (1728 pt) -> Display 1 right at 0.5 proximity",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 1728, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: 1,
                expectedEdge: .right,
                expectedProximity: 0.5
            ),
            GlowCase(
                label: "Inactive drag at screen border -> nil",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 0, y: 540),
                isDragActive: false,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: nil,
                expectedEdge: nil,
                expectedProximity: nil
            ),
            GlowCase(
                label: "Left edge disabled -> nil in leftmost 20%",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 100, y: 540),
                isDragActive: true,
                leftEdgeEnabled: false,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: nil,
                expectedEdge: nil,
                expectedProximity: nil
            ),
            GlowCase(
                label: "Right edge disabled -> nil in rightmost 20%",
                displays: SingleSideEdgeGlowTests.singleDisplay,
                point: CGPoint(x: 1820, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: false,
                allowInnerEdges: true,
                expectedDisplayID: nil,
                expectedEdge: nil,
                expectedProximity: nil
            ),
            GlowCase(
                label: "Shared edge disabled -> nil in Display 1 right inner 20%",
                displays: SingleSideEdgeGlowTests.dualSideBySideDisplays,
                point: CGPoint(x: 1820, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: false,
                expectedDisplayID: nil,
                expectedEdge: nil,
                expectedProximity: nil
            ),
            GlowCase(
                label: "Shared edge disabled -> nil in Display 2 left inner 20%",
                displays: SingleSideEdgeGlowTests.dualSideBySideDisplays,
                point: CGPoint(x: 2020, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: false,
                expectedDisplayID: nil,
                expectedEdge: nil,
                expectedProximity: nil
            ),
            GlowCase(
                label: "Shared edge enabled -> Display 2 left inner 20% glows on Display 2 only",
                displays: SingleSideEdgeGlowTests.dualSideBySideDisplays,
                point: CGPoint(x: 2112, y: 540),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: 2,
                expectedEdge: .left,
                expectedProximity: 0.5
            ),
            GlowCase(
                label: "Shared edge disabled -> Display 1 non-overlapping vertical overhang still glows",
                displays: SingleSideEdgeGlowTests.verticallyOffsetDisplays,
                point: CGPoint(x: 1728, y: 150),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: false,
                expectedDisplayID: 1,
                expectedEdge: .right,
                expectedProximity: 0.5
            ),
            GlowCase(
                label: "Negative-X Display 2 leftmost 20% -> Display 2 left only",
                displays: SingleSideEdgeGlowTests.negativeXDualDisplays,
                point: CGPoint(x: -1296, y: 450),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: 2,
                expectedEdge: .left,
                expectedProximity: 0.5
            ),
            GlowCase(
                label: "Negative-X Display 2 middle 60% -> nil",
                displays: SingleSideEdgeGlowTests.negativeXDualDisplays,
                point: CGPoint(x: -720, y: 450),
                isDragActive: true,
                leftEdgeEnabled: true,
                rightEdgeEnabled: true,
                allowInnerEdges: true,
                expectedDisplayID: nil,
                expectedEdge: nil,
                expectedProximity: nil
            )
        ]
    )
    func resolvesSingleActiveEdgeGlow(_ scenario: GlowCase) throws {
        let glow = DisplayGeometry.activeEdgeGlow(
            at: scenario.point,
            in: scenario.displays,
            isDragActive: scenario.isDragActive,
            leftEdgeEnabled: scenario.leftEdgeEnabled,
            rightEdgeEnabled: scenario.rightEdgeEnabled,
            allowInnerEdges: scenario.allowInnerEdges
        )

        if let expectedDisplayID = scenario.expectedDisplayID,
           let expectedEdge = scenario.expectedEdge {
            let unwrapped = try #require(glow)
            #expect(unwrapped.displayID == expectedDisplayID)
            #expect(unwrapped.edge == expectedEdge)
            if let expectedProximity = scenario.expectedProximity {
                #expect(abs(unwrapped.proximity - expectedProximity) < 0.001)
            }
        } else {
            #expect(glow == nil)
        }
    }
}

// MARK: - Single Temporary Empty Shelf Invariant & Pull-Away Retraction Policy

@Suite("Temporary Empty Shelf Invariant and Pull-Away Policy")
nonisolated struct TemporaryEmptyShelfPolicyTests {
    static let displayFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    static let rightShelfFrame = CGRect(x: 1630, y: 438, width: 282, height: 204)

    nonisolated struct PullAwayCase: Sendable, CustomTestStringConvertible {
        let label: String
        let shelf: TemporaryShelfSnapshot
        let cursor: CGPoint
        let expectedRetract: Bool

        var testDescription: String { label }
    }

    nonisolated struct DragEndDismissCase: Sendable, CustomTestStringConvertible {
        let label: String
        let shelf: TemporaryShelfSnapshot
        let droppedOnShelf: Bool
        let cursor: CGPoint
        let expectedImmediateDismiss: Bool

        var testDescription: String { label }
    }

    @Test("Enforces at most one temporary empty shelf while leaving pinned, manual, and populated shelves untouched")
    func enforcesSingleTemporaryEmptyShelfInvariant() {
        let priorTempEmpty = TemporaryShelfSnapshot(
            id: UUID(),
            itemCount: 0,
            isPinned: false,
            openedTemporarilyForDrag: true,
            frame: CGRect(x: 8, y: 438, width: 282, height: 204),
            dockedEdge: .left,
            displayFrame: Self.displayFrame
        )
        let keptTempEmpty = TemporaryShelfSnapshot(
            id: UUID(),
            itemCount: 0,
            isPinned: false,
            openedTemporarilyForDrag: true,
            frame: Self.rightShelfFrame,
            dockedEdge: .right,
            displayFrame: Self.displayFrame
        )
        let manualEmpty = TemporaryShelfSnapshot(
            id: UUID(),
            itemCount: 0,
            isPinned: false,
            openedTemporarilyForDrag: false,
            frame: CGRect(x: 8, y: 120, width: 282, height: 204),
            dockedEdge: .left,
            displayFrame: Self.displayFrame
        )
        let pinnedEmpty = TemporaryShelfSnapshot(
            id: UUID(),
            itemCount: 0,
            isPinned: true,
            openedTemporarilyForDrag: true,
            frame: CGRect(x: 1630, y: 120, width: 282, height: 204),
            dockedEdge: .right,
            displayFrame: Self.displayFrame
        )
        let populatedTemp = TemporaryShelfSnapshot(
            id: UUID(),
            itemCount: 2,
            isPinned: false,
            openedTemporarilyForDrag: true,
            frame: CGRect(x: 1630, y: 700, width: 282, height: 260),
            dockedEdge: .right,
            displayFrame: Self.displayFrame
        )

        let allShelves = [priorTempEmpty, keptTempEmpty, manualEmpty, pinnedEmpty, populatedTemp]

        // Spawning a brand-new temporary empty shelf dismisses all prior temporary empty shelves only.
        let toDismissOnNewSpawn = Set(
            TemporaryEmptyShelfPolicy.temporaryEmptyShelfIDsToDismiss(in: allShelves, keepingID: nil)
        )
        #expect(toDismissOnNewSpawn == Set([priorTempEmpty.id, keptTempEmpty.id]))
        #expect(!toDismissOnNewSpawn.contains(manualEmpty.id))
        #expect(!toDismissOnNewSpawn.contains(pinnedEmpty.id))
        #expect(!toDismissOnNewSpawn.contains(populatedTemp.id))

        // Reusing an existing temporary empty shelf keeps it while dismissing any other temporary empty shelf.
        let toDismissWhenReusing = TemporaryEmptyShelfPolicy.temporaryEmptyShelfIDsToDismiss(
            in: allShelves,
            keepingID: keptTempEmpty.id
        )
        #expect(toDismissWhenReusing == [priorTempEmpty.id])
    }

    @Test(
        "Retracts temporary empty shelf during active drag once cursor pulls outside shelf and hysteresis zone",
        arguments: [
            PullAwayCase(
                label: "Cursor inside temporary empty shelf stays open",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame,
                    triggerAnchor: CGPoint(x: 1910, y: 540)
                ),
                cursor: CGPoint(x: 1770, y: 540),
                expectedRetract: false
            ),
            PullAwayCase(
                label: "Cursor inside 72 pt pull-away hysteresis stays open",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame,
                    triggerAnchor: CGPoint(x: 1910, y: 540)
                ),
                cursor: CGPoint(x: 1580, y: 540),
                expectedRetract: false
            ),
            PullAwayCase(
                label: "Minor overshoot across shared seam right after opening stays open",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame,
                    triggerAnchor: CGPoint(x: 1924, y: 540)
                ),
                cursor: CGPoint(x: 1945, y: 540),
                expectedRetract: false
            ),
            PullAwayCase(
                label: "Cursor pulled horizontally into display interior retracts empty shelf",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame,
                    triggerAnchor: CGPoint(x: 1910, y: 540)
                ),
                cursor: CGPoint(x: 1520, y: 540),
                expectedRetract: true
            ),
            PullAwayCase(
                label: "Cursor pulled decisively across shared seam into Display 2 retracts Display 1 empty shelf",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame,
                    triggerAnchor: CGPoint(x: 1910, y: 540)
                ),
                cursor: CGPoint(x: 2020, y: 540),
                expectedRetract: true
            ),
            PullAwayCase(
                label: "Cursor pulled vertically past hysteresis retracts empty shelf",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame,
                    triggerAnchor: CGPoint(x: 1910, y: 540)
                ),
                cursor: CGPoint(x: 1770, y: 310),
                expectedRetract: true
            ),
            PullAwayCase(
                label: "Vertically stacked temporary shelf stays open while sliding from trigger anchor up to shelf",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    hasEnteredShelf: false,
                    frame: CGRect(x: 1630, y: 654, width: 282, height: 204),
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame,
                    triggerAnchor: CGPoint(x: 1910, y: 420)
                ),
                cursor: CGPoint(x: 1850, y: 500),
                expectedRetract: false
            ),
            PullAwayCase(
                label: "Vertically stacked temporary shelf retracts after entering and pulling back down",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    hasEnteredShelf: true,
                    frame: CGRect(x: 1630, y: 654, width: 282, height: 204),
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame,
                    triggerAnchor: CGPoint(x: 1910, y: 420)
                ),
                cursor: CGPoint(x: 1850, y: 500),
                expectedRetract: true
            ),
            PullAwayCase(
                label: "Non-empty shelf never retracts on pull-away",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    itemCount: 1,
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame
                ),
                cursor: CGPoint(x: 800, y: 540),
                expectedRetract: false
            ),
            PullAwayCase(
                label: "Pinned empty shelf never retracts on pull-away",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    isPinned: true,
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame
                ),
                cursor: CGPoint(x: 800, y: 540),
                expectedRetract: false
            ),
            PullAwayCase(
                label: "Manually created empty shelf never retracts on pull-away",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    openedTemporarilyForDrag: false,
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame
                ),
                cursor: CGPoint(x: 800, y: 540),
                expectedRetract: false
            ),
            PullAwayCase(
                label: "Drop-targeted shelf never retracts during drag",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    isDropTargeted: true,
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame
                ),
                cursor: CGPoint(x: 800, y: 540),
                expectedRetract: false
            )
        ]
    )
    func evaluatesPullAwayRetractionDuringActiveDrag(_ scenario: PullAwayCase) {
        let shouldRetract = TemporaryEmptyShelfPolicy.shouldRetractDuringDrag(
            shelf: scenario.shelf,
            cursorLocation: scenario.cursor
        )
        #expect(shouldRetract == scenario.expectedRetract)
    }

    @Test(
        "Immediately dismisses temporary empty shelf when drag ends outside it without blocking valid drops",
        arguments: [
            DragEndDismissCase(
                label: "Drag ended outside temporary empty shelf dismisses immediately",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame
                ),
                droppedOnShelf: false,
                cursor: CGPoint(x: 900, y: 540),
                expectedImmediateDismiss: true
            ),
            DragEndDismissCase(
                label: "Drag ended directly over temporary empty shelf waits for drop delivery",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame
                ),
                droppedOnShelf: false,
                cursor: CGPoint(x: 1770, y: 540),
                expectedImmediateDismiss: false
            ),
            DragEndDismissCase(
                label: "Drag ended with droppedOnShelf == true does not immediately dismiss",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame
                ),
                droppedOnShelf: true,
                cursor: CGPoint(x: 900, y: 540),
                expectedImmediateDismiss: false
            ),
            DragEndDismissCase(
                label: "Manually created empty shelf never dismisses on drag end",
                shelf: TemporaryShelfSnapshot(
                    id: UUID(),
                    openedTemporarilyForDrag: false,
                    frame: TemporaryEmptyShelfPolicyTests.rightShelfFrame,
                    dockedEdge: .right,
                    displayFrame: TemporaryEmptyShelfPolicyTests.displayFrame
                ),
                droppedOnShelf: false,
                cursor: CGPoint(x: 900, y: 540),
                expectedImmediateDismiss: false
            )
        ]
    )
    func evaluatesImmediateDismissalOnDragEnd(_ scenario: DragEndDismissCase) {
        let shouldDismissImmediately = TemporaryEmptyShelfPolicy.shouldDismissImmediatelyOnDragEnd(
            shelf: scenario.shelf,
            droppedOnShelf: scenario.droppedOnShelf,
            cursorLocation: scenario.cursor
        )
        #expect(shouldDismissImmediately == scenario.expectedImmediateDismiss)
    }
}
