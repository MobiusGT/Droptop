import CoreGraphics
import Foundation
import Testing
@testable import Droptop

// MARK: - Per-Display Full-Screen App Blacklist Detection

@Suite("Per-Display Full-Screen Blacklist Detection")
nonisolated struct FullscreenBlacklistDetectionTests {
    private static let display1 = DisplayScreenMetrics(
        descriptor: DisplayDescriptor(
            id: 101,
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 70, width: 1512, height: 875),
            isPrimary: true
        ),
        safeAreaTopInset: 37
    )

    private static let display2 = DisplayScreenMetrics(
        descriptor: DisplayDescriptor(
            id: 202,
            frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415),
            isPrimary: false
        ),
        safeAreaTopInset: 0
    )

    private static let dualDisplays = [display1, display2]

    @Test("Blacklisted full-screen app on Display 2 suppresses only Display 2 and leaves Display 1 active")
    func suppressesOnlyDisplayWithBlacklistedFullscreenApp() {
        let primaryMaxY = Self.display1.frame.maxY
        let display2FullScreenQuartz = DisplayGeometry.quartzRect(
            fromCocoa: Self.display2.frame,
            primaryScreenMaxY: primaryMaxY
        )

        let suppressed = FullscreenAppBlacklistPolicy.suppressedDisplayIDs(
            windows: [
                OnScreenWindowSnapshot(
                    bundleIdentifier: "com.valvesoftware.steam",
                    layer: 0,
                    quartzBounds: display2FullScreenQuartz,
                    alpha: 1.0
                )
            ],
            displays: Self.dualDisplays,
            blacklistedBundleIDs: ["COM.VALVESOFTWARE.STEAM"]
        )

        #expect(suppressed == [Self.display2.id])
        #expect(!suppressed.contains(Self.display1.id))
    }

    @Test("Non-fullscreen windowed blacklisted app does not suppress its display")
    func ignoresWindowedBlacklistedApp() {
        let primaryMaxY = Self.display1.frame.maxY
        let regularWindowCocoa = CGRect(x: 1600, y: 120, width: 1400, height: 900)
        let maximizedVisibleFrameCocoa = Self.display2.visibleFrame

        let regularQuartz = DisplayGeometry.quartzRect(
            fromCocoa: regularWindowCocoa,
            primaryScreenMaxY: primaryMaxY
        )
        let maximizedQuartz = DisplayGeometry.quartzRect(
            fromCocoa: maximizedVisibleFrameCocoa,
            primaryScreenMaxY: primaryMaxY
        )

        let suppressed = FullscreenAppBlacklistPolicy.suppressedDisplayIDs(
            windows: [
                OnScreenWindowSnapshot(
                    bundleIdentifier: "com.apple.Safari",
                    layer: 0,
                    quartzBounds: regularQuartz
                ),
                OnScreenWindowSnapshot(
                    bundleIdentifier: "com.apple.Safari",
                    layer: 0,
                    quartzBounds: maximizedQuartz
                )
            ],
            displays: Self.dualDisplays,
            blacklistedBundleIDs: ["com.apple.Safari"]
        )

        #expect(suppressed.isEmpty)
    }

    @Test("Ignores non-layer-0 overlays and zero-alpha windows even at full-screen bounds")
    func ignoresNonStandardLayersAndInvisibleWindows() {
        let primaryMaxY = Self.display1.frame.maxY
        let display2Quartz = DisplayGeometry.quartzRect(
            fromCocoa: Self.display2.frame,
            primaryScreenMaxY: primaryMaxY
        )

        let suppressed = FullscreenAppBlacklistPolicy.suppressedDisplayIDs(
            windows: [
                OnScreenWindowSnapshot(
                    bundleIdentifier: "com.example.Game",
                    layer: 25,
                    quartzBounds: display2Quartz,
                    alpha: 1.0
                ),
                OnScreenWindowSnapshot(
                    bundleIdentifier: "com.example.Game",
                    layer: 0,
                    quartzBounds: display2Quartz,
                    alpha: 0.0
                )
            ],
            displays: Self.dualDisplays,
            blacklistedBundleIDs: ["com.example.Game"]
        )

        #expect(suppressed.isEmpty)
    }

    @Test("Matches notched MacBook full-screen window below camera housing inset on Display 1 only")
    func matchesNotchedDisplayFullscreenWindow() {
        let primaryMaxY = Self.display1.frame.maxY
        let notchedFullscreenCocoa = CGRect(
            x: Self.display1.frame.minX,
            y: Self.display1.frame.minY,
            width: Self.display1.frame.width,
            height: Self.display1.frame.height - Self.display1.safeAreaTopInset
        )
        let quartz = DisplayGeometry.quartzRect(
            fromCocoa: notchedFullscreenCocoa,
            primaryScreenMaxY: primaryMaxY
        )

        let suppressed = FullscreenAppBlacklistPolicy.suppressedDisplayIDs(
            windows: [
                OnScreenWindowSnapshot(
                    bundleIdentifier: "com.colliderli.iina",
                    layer: 0,
                    quartzBounds: quartz
                )
            ],
            displays: Self.dualDisplays,
            blacklistedBundleIDs: ["com.colliderli.iina"]
        )

        #expect(suppressed == [Self.display1.id])
        #expect(!suppressed.contains(Self.display2.id))
    }

    @Test("Leaving a blacklisted full-screen Space clears suppression for Display 2")
    func leavingBlacklistedFullscreenSpaceRestoresDisplay() {
        let primaryMaxY = Self.display1.frame.maxY
        let display2Quartz = DisplayGeometry.quartzRect(
            fromCocoa: Self.display2.frame,
            primaryScreenMaxY: primaryMaxY
        )

        let activeBlacklist = FullscreenAppBlacklistPolicy.suppressedDisplayIDs(
            windows: [
                OnScreenWindowSnapshot(
                    bundleIdentifier: "com.example.Cinema",
                    layer: 0,
                    quartzBounds: display2Quartz
                )
            ],
            displays: Self.dualDisplays,
            blacklistedBundleIDs: ["com.example.Cinema"]
        )
        #expect(activeBlacklist == [Self.display2.id])

        // Display 2 switches to a Space running a non-blacklisted full-screen app.
        let afterSwitch = FullscreenAppBlacklistPolicy.suppressedDisplayIDs(
            windows: [
                OnScreenWindowSnapshot(
                    bundleIdentifier: "com.apple.dt.Xcode",
                    layer: 0,
                    quartzBounds: display2Quartz
                )
            ],
            displays: Self.dualDisplays,
            blacklistedBundleIDs: ["com.example.Cinema"]
        )
        #expect(afterSwitch.isEmpty)
    }

    @Test("Normalizes, deduplicates, adds, and removes blacklist bundle IDs cleanly")
    func normalizesAndDeduplicatesBundleIDs() {
        let normalized = FullscreenAppBlacklistPolicy.normalizeBundleIDs([
            "  com.apple.Safari ",
            "",
            "   ",
            "COM.APPLE.SAFARI",
            "com.colliderli.iina",
            "com.colliderli.IINA"
        ])
        #expect(normalized == ["com.apple.Safari", "com.colliderli.iina"])

        let added = FullscreenAppBlacklistPolicy.adding("  com.apple.TV  ", to: normalized)
        #expect(added == ["com.apple.Safari", "com.colliderli.iina", "com.apple.TV"])

        let duplicateAdd = FullscreenAppBlacklistPolicy.adding("COM.APPLE.TV", to: added)
        #expect(duplicateAdd == added)

        let removed = FullscreenAppBlacklistPolicy.removing("com.apple.safari", from: added)
        #expect(removed == ["com.colliderli.iina", "com.apple.TV"])
    }

    @Test("AppSettings blacklist and hide-behavior persistence normalize values and skip writes in demo mode")
    func appSettingsPersistenceAndDemoModeGuard() throws {
        let suiteName = "com.laplacesbox.tests.visibility.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default values before any write
        #expect(AppSettings.resolveFullscreenBlacklistBundleIDs(in: defaults).isEmpty)
        #expect(AppSettings.resolveShelfHideBehaviorMode(in: defaults) == .untilSpaceChangeOrUnhide)

        // Demo mode must never write to UserDefaults
        _ = AppSettings.saveFullscreenBlacklistBundleIDs(
            ["com.apple.Safari"],
            to: defaults,
            isDemoMode: true
        )
        AppSettings.saveShelfHideBehaviorMode(
            .manualUnhideOnly,
            to: defaults,
            isDemoMode: true
        )
        #expect(AppSettings.resolveFullscreenBlacklistBundleIDs(in: defaults).isEmpty)
        #expect(AppSettings.resolveShelfHideBehaviorMode(in: defaults) == .untilSpaceChangeOrUnhide)

        // Normal mode normalizes/deduplicates and persists
        let saved = AppSettings.saveFullscreenBlacklistBundleIDs(
            ["  com.apple.Safari ", "COM.APPLE.SAFARI", "com.colliderli.iina"],
            to: defaults,
            isDemoMode: false
        )
        AppSettings.saveShelfHideBehaviorMode(
            .manualUnhideOnly,
            to: defaults,
            isDemoMode: false
        )
        #expect(saved == ["com.apple.Safari", "com.colliderli.iina"])
        #expect(AppSettings.resolveFullscreenBlacklistBundleIDs(in: defaults) == ["com.apple.Safari", "com.colliderli.iina"])
        #expect(AppSettings.resolveShelfHideBehaviorMode(in: defaults) == .manualUnhideOnly)
    }
}

// MARK: - Independent Manual Hide vs. Full-Screen Blacklist State Machine

@Suite("Independent Shelf Visibility State Machine")
nonisolated struct ShelfVisibilityStateMachineTests {
    @Test("Mode 1 (untilSpaceChangeOrUnhide) clears manual hide on Space change to a normal Space")
    func mode1ClearsManualHideOnNormalSpaceChange() {
        let initial = ShelfVisibilityState()
        let hidden = ShelfVisibilityTransition.manualHide(from: initial)
        #expect(hidden.nextState == ShelfVisibilityState(isManuallyHidden: true, isSuppressedByFullscreenBlacklist: false))
        #expect(hidden.action == .slideOutAndHide)
        #expect(hidden.nextState.isEligibleForMenuBarUnhide)

        let afterSpace = ShelfVisibilityTransition.spaceChanged(
            from: hidden.nextState,
            mode: .untilSpaceChangeOrUnhide,
            isDisplaySuppressed: false
        )
        #expect(afterSpace.nextState == ShelfVisibilityState(isManuallyHidden: false, isSuppressedByFullscreenBlacklist: false))
        #expect(afterSpace.action == .slideInFromEdge)
        #expect(afterSpace.nextState.shouldBeVisible)
    }

    @Test("Mode 1 switching onto a blacklisted Space clears manual hide while staying suppressed, then restores on a normal Space")
    func mode1SpaceChangeOntoBlacklistedThenNormalSpace() {
        let manuallyHidden = ShelfVisibilityState(
            isManuallyHidden: true,
            isSuppressedByFullscreenBlacklist: false
        )

        // Step 1: Switch onto a Space hosting a blacklisted full-screen app on this display.
        let onBlacklisted = ShelfVisibilityTransition.spaceChanged(
            from: manuallyHidden,
            mode: .untilSpaceChangeOrUnhide,
            isDisplaySuppressed: true
        )
        #expect(onBlacklisted.nextState.isManuallyHidden == false)
        #expect(onBlacklisted.nextState.isSuppressedByFullscreenBlacklist == true)
        #expect(onBlacklisted.nextState.shouldBeVisible == false)
        #expect(onBlacklisted.nextState.isEligibleForMenuBarUnhide == false)
        #expect(onBlacklisted.action == .noChange)

        // Step 2: Switch away onto a regular Space -> shelf slides cleanly back in.
        let backToNormal = ShelfVisibilityTransition.spaceChanged(
            from: onBlacklisted.nextState,
            mode: .untilSpaceChangeOrUnhide,
            isDisplaySuppressed: false
        )
        #expect(backToNormal.nextState.isManuallyHidden == false)
        #expect(backToNormal.nextState.isSuppressedByFullscreenBlacklist == false)
        #expect(backToNormal.nextState.shouldBeVisible == true)
        #expect(backToNormal.action == .slideInFromEdge)
    }

    @Test("Mode 2 (manualUnhideOnly) preserves manual hide across normal and blacklisted Space changes until explicit Unhide")
    func mode2PreservesManualHideAcrossSpacesUntilExplicitUnhide() {
        let manuallyHidden = ShelfVisibilityState(
            isManuallyHidden: true,
            isSuppressedByFullscreenBlacklist: false
        )

        // Switch to another regular Space -> stays manually hidden.
        let afterNormalSpace = ShelfVisibilityTransition.spaceChanged(
            from: manuallyHidden,
            mode: .manualUnhideOnly,
            isDisplaySuppressed: false
        )
        #expect(afterNormalSpace.nextState.isManuallyHidden == true)
        #expect(afterNormalSpace.nextState.isSuppressedByFullscreenBlacklist == false)
        #expect(afterNormalSpace.action == .noChange)

        // Switch onto a blacklisted Space -> both flags tracked independently.
        let onBlacklisted = ShelfVisibilityTransition.spaceChanged(
            from: afterNormalSpace.nextState,
            mode: .manualUnhideOnly,
            isDisplaySuppressed: true
        )
        #expect(onBlacklisted.nextState.isManuallyHidden == true)
        #expect(onBlacklisted.nextState.isSuppressedByFullscreenBlacklist == true)
        #expect(onBlacklisted.action == .noChange)

        // Leave blacklisted Space -> suppression clears, manual hide remains intact.
        let leftBlacklisted = ShelfVisibilityTransition.spaceChanged(
            from: onBlacklisted.nextState,
            mode: .manualUnhideOnly,
            isDisplaySuppressed: false
        )
        #expect(leftBlacklisted.nextState.isManuallyHidden == true)
        #expect(leftBlacklisted.nextState.isSuppressedByFullscreenBlacklist == false)
        #expect(leftBlacklisted.nextState.shouldBeVisible == false)
        #expect(leftBlacklisted.action == .noChange)

        // Explicit Unhide -> shelf slides back in.
        let unhidden = ShelfVisibilityTransition.manualUnhide(
            from: leftBlacklisted.nextState,
            isDisplaySuppressed: false
        )
        #expect(unhidden.nextState == ShelfVisibilityState(isManuallyHidden: false, isSuppressedByFullscreenBlacklist: false))
        #expect(unhidden.action == .slideInFromEdge)
    }

    @Test("Visible shelf replays smooth edge slide-in on normal Space switches and slides out on blacklisted Space switches")
    func visibleShelfSpaceSwitchActions() {
        let visible = ShelfVisibilityState()

        let normalSpace = ShelfVisibilityTransition.spaceChanged(
            from: visible,
            mode: .untilSpaceChangeOrUnhide,
            isDisplaySuppressed: false
        )
        #expect(normalSpace.nextState == visible)
        #expect(normalSpace.action == .replaySpaceSlideIn)

        let blacklistedSpace = ShelfVisibilityTransition.spaceChanged(
            from: visible,
            mode: .untilSpaceChangeOrUnhide,
            isDisplaySuppressed: true
        )
        #expect(blacklistedSpace.nextState == ShelfVisibilityState(isManuallyHidden: false, isSuppressedByFullscreenBlacklist: true))
        #expect(blacklistedSpace.action == .slideOutAndHide)
    }

    @Test("Blacklist re-evaluation never mutates isManuallyHidden")
    func blacklistEvaluationPreservesManualHide() {
        let manuallyHidden = ShelfVisibilityState(
            isManuallyHidden: true,
            isSuppressedByFullscreenBlacklist: false
        )

        let suppressed = ShelfVisibilityTransition.blacklistEvaluated(
            from: manuallyHidden,
            isDisplaySuppressed: true
        )
        #expect(suppressed.nextState.isManuallyHidden == true)
        #expect(suppressed.nextState.isSuppressedByFullscreenBlacklist == true)
        #expect(suppressed.action == .noChange)

        let unsuppressed = ShelfVisibilityTransition.blacklistEvaluated(
            from: suppressed.nextState,
            isDisplaySuppressed: false
        )
        #expect(unsuppressed.nextState.isManuallyHidden == true)
        #expect(unsuppressed.nextState.isSuppressedByFullscreenBlacklist == false)
        #expect(unsuppressed.action == .noChange)
    }
}

// MARK: - Conditional Status Bar Unhide Menu

@Suite("Conditional Menu Bar Unhide Planning")
nonisolated struct MenuBarUnhidePlanTests {
    @Test("Shows no Unhide menu items when zero shelves are manually hidden or only blacklist-suppressed")
    func hidesUnhideItemsWhenNoneManuallyHidden() {
        let visibleShelf = ShelfMenuBarSummary(
            id: UUID(),
            shelfNumber: 1,
            customTitle: "Inbox",
            visibility: ShelfVisibilityState(isManuallyHidden: false, isSuppressedByFullscreenBlacklist: false)
        )
        let blacklistSuppressedShelf = ShelfMenuBarSummary(
            id: UUID(),
            shelfNumber: 2,
            customTitle: "Media",
            visibility: ShelfVisibilityState(isManuallyHidden: false, isSuppressedByFullscreenBlacklist: true)
        )

        let plan = ShelfMenuBarUnhidePlanner.plan(for: [visibleShelf, blacklistSuppressedShelf])
        #expect(plan.isEmpty)
        #expect(plan.shelfEntries.isEmpty)
        #expect(plan.showUnhideAll == false)
    }

    @Test("Shows a single Unhide <customTitle> item without Unhide All when exactly 1 shelf is manually hidden")
    func singleManuallyHiddenShelfShowsPerShelfUnhideOnly() {
        let hiddenID = UUID()
        let hiddenShelf = ShelfMenuBarSummary(
            id: hiddenID,
            shelfNumber: 1,
            customTitle: "  Design Assets  ",
            visibility: ShelfVisibilityState(isManuallyHidden: true, isSuppressedByFullscreenBlacklist: false)
        )
        let suppressedShelf = ShelfMenuBarSummary(
            id: UUID(),
            shelfNumber: 2,
            customTitle: nil,
            visibility: ShelfVisibilityState(isManuallyHidden: false, isSuppressedByFullscreenBlacklist: true)
        )

        let plan = ShelfMenuBarUnhidePlanner.plan(for: [hiddenShelf, suppressedShelf])
        #expect(!plan.isEmpty)
        #expect(plan.shelfEntries == [
            ShelfMenuBarUnhideEntry(shelfID: hiddenID, title: "Unhide Design Assets")
        ])
        #expect(plan.showUnhideAll == false)
    }

    @Test("Shows per-shelf Unhide items plus Unhide All Shelves when 2 or more shelves are manually hidden")
    func multipleManuallyHiddenShelvesShowUnhideAll() {
        let firstID = UUID()
        let secondID = UUID()
        let shelves = [
            ShelfMenuBarSummary(
                id: firstID,
                shelfNumber: 1,
                customTitle: "Client Deck",
                visibility: ShelfVisibilityState(isManuallyHidden: true, isSuppressedByFullscreenBlacklist: false)
            ),
            ShelfMenuBarSummary(
                id: UUID(),
                shelfNumber: 2,
                customTitle: "Visible Shelf",
                visibility: ShelfVisibilityState(isManuallyHidden: false, isSuppressedByFullscreenBlacklist: false)
            ),
            ShelfMenuBarSummary(
                id: secondID,
                shelfNumber: 3,
                customTitle: "   ",
                visibility: ShelfVisibilityState(isManuallyHidden: true, isSuppressedByFullscreenBlacklist: false)
            ),
            ShelfMenuBarSummary(
                id: UUID(),
                shelfNumber: 4,
                customTitle: "Suppressed Only",
                visibility: ShelfVisibilityState(isManuallyHidden: false, isSuppressedByFullscreenBlacklist: true)
            )
        ]

        let plan = ShelfMenuBarUnhidePlanner.plan(for: shelves)
        #expect(plan.shelfEntries == [
            ShelfMenuBarUnhideEntry(shelfID: firstID, title: "Unhide Client Deck"),
            ShelfMenuBarUnhideEntry(shelfID: secondID, title: "Unhide Shelf 3")
        ])
        #expect(plan.showUnhideAll == true)
    }
}

// MARK: - Off-Edge Slide-In / Slide-Out Geometry

@Suite("Shelf Edge Slide-In and Multi-Display Clamping Geometry")
nonisolated struct ShelfEdgeSlideGeometryTests {
    nonisolated struct OuterEdgeSlideCase: Sendable, CustomTestStringConvertible {
        let label: String
        let edge: DisplayEdge
        let restingFrame: CGRect
        let expectedX: CGFloat
        let expectedWidth: CGFloat

        var testDescription: String { label }
    }

    private static let leftDisplay = DisplayDescriptor(
        id: 1,
        frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
        isPrimary: true
    )

    private static let rightDisplay = DisplayDescriptor(
        id: 2,
        frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1440, y: 0, width: 2560, height: 1415),
        isPrimary: false
    )

    @Test(
        "Computes exact off-edge start frames for outer left/right expanded shelves and auto-hide tabs",
        arguments: [
            OuterEdgeSlideCase(
                label: "Left outer expanded shelf (282pt)",
                edge: .left,
                restingFrame: CGRect(x: 8, y: 260, width: 282, height: 320),
                expectedX: -282,
                expectedWidth: 282
            ),
            OuterEdgeSlideCase(
                label: "Right outer expanded shelf (282pt)",
                edge: .right,
                restingFrame: CGRect(x: 1150, y: 260, width: 282, height: 320),
                expectedX: 1440,
                expectedWidth: 282
            ),
            OuterEdgeSlideCase(
                label: "Left outer auto-hide Handle Bar tab (26pt)",
                edge: .left,
                restingFrame: CGRect(x: 0, y: 300, width: 26, height: 220),
                expectedX: -26,
                expectedWidth: 26
            ),
            OuterEdgeSlideCase(
                label: "Right outer auto-hide Icons tab (54pt)",
                edge: .right,
                restingFrame: CGRect(x: 1386, y: 300, width: 54, height: 220),
                expectedX: 1440,
                expectedWidth: 54
            )
        ]
    )
    func outerEdgeOffscreenStartFrames(_ scenario: OuterEdgeSlideCase) {
        let result = ShelfEdgeSlideGeometry.offEdgeFrame(
            for: scenario.restingFrame,
            edge: scenario.edge,
            on: Self.leftDisplay,
            in: [Self.leftDisplay]
        )

        #expect(result.isSharedEdge == false)
        #expect(result.frame.origin.x == scenario.expectedX)
        #expect(result.frame.origin.y == scenario.restingFrame.origin.y)
        #expect(result.frame.width == scenario.expectedWidth)
        #expect(result.frame.height == scenario.restingFrame.height)
    }

    @Test("Clamps shared inner display edge slides strictly inside the shelf's own display to prevent neighbor monitor bleed")
    func sharedEdgeSlidesNeverBleedOntoAdjacentMonitor() {
        let dual = [Self.leftDisplay, Self.rightDisplay]

        // Shelf docked to Display 1's shared right edge (x = 1440 seam)
        let leftDisplaySharedRight = CGRect(x: 1150, y: 300, width: 282, height: 280)
        let leftResult = ShelfEdgeSlideGeometry.offEdgeFrame(
            for: leftDisplaySharedRight,
            edge: .right,
            on: Self.leftDisplay,
            in: dual
        )
        #expect(leftResult.isSharedEdge == true)
        #expect(leftResult.frame.minX >= Self.leftDisplay.frame.minX)
        #expect(leftResult.frame.maxX <= Self.leftDisplay.frame.maxX)
        #expect(leftResult.frame.maxX == Self.leftDisplay.frame.maxX)
        #expect(!leftResult.frame.intersects(Self.rightDisplay.frame))

        // Minimized auto-hide tab docked to Display 2's shared left edge (x = 1440 seam)
        let rightDisplaySharedLeftTab = CGRect(x: 1440, y: 320, width: 54, height: 220)
        let rightResult = ShelfEdgeSlideGeometry.offEdgeFrame(
            for: rightDisplaySharedLeftTab,
            edge: .left,
            on: Self.rightDisplay,
            in: dual
        )
        #expect(rightResult.isSharedEdge == true)
        #expect(rightResult.frame.minX >= Self.rightDisplay.frame.minX)
        #expect(rightResult.frame.maxX <= Self.rightDisplay.frame.maxX)
        #expect(rightResult.frame.minX == Self.rightDisplay.frame.minX)
        #expect(!rightResult.frame.intersects(Self.leftDisplay.frame))
    }

    @Test("A shelf straddling the top of a shorter neighbor stays on its own display")
    func partiallySharedEdgeClampsEntireSlide() {
        let result = ShelfEdgeSlideGeometry.offEdgeFrame(
            for: CGRect(x: 1448, y: 850, width: 282, height: 240),
            edge: .left,
            on: Self.rightDisplay,
            in: [Self.leftDisplay, Self.rightDisplay]
        )
        #expect(result.isSharedEdge)
        #expect(Self.rightDisplay.frame.contains(result.frame))
        #expect(!Self.leftDisplay.frame.intersects(result.frame))
    }

    @Test("Overhanging portion of a taller monitor above an adjacent display slides as an outer edge")
    func overhangingVerticalRegionSlidesAsOuterEdge() {
        let dual = [Self.leftDisplay, Self.rightDisplay]
        // Display 2 spans y: 0...1440 while Display 1 only spans y: 0...900, so y = 1050 has no left neighbor.
        let overhangingShelf = CGRect(x: 1448, y: 1050, width: 282, height: 240)
        let result = ShelfEdgeSlideGeometry.offEdgeFrame(
            for: overhangingShelf,
            edge: .left,
            on: Self.rightDisplay,
            in: dual
        )

        #expect(result.isSharedEdge == false)
        #expect(result.frame.origin.x == Self.rightDisplay.frame.minX - overhangingShelf.width)
        #expect(result.frame.width == overhangingShelf.width)
    }
}
