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
