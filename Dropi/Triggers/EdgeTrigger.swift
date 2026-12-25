import AppKit
import CoreGraphics
import Foundation
import QuartzCore

@MainActor
final class EdgeTrigger: ShelfTrigger {
    private struct CachedScreenMetrics {
        let screen: NSScreen
        let descriptor: DisplayDescriptor

        var frame: NSRect { descriptor.frame }
        var visibleFrame: NSRect { descriptor.visibleFrame }
    }

    var isEnabled: Bool = true
    var isDisplaySuppressed: ((Int) -> Bool)?
    var onTrigger: ((TriggerEvent) -> Void)?
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragEnded: ((Bool) -> Void)?

    private var observerID: UUID?
    private var screenParamsObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    private var dwellDetector = EdgeDwellDetector()
    private var dwellTimer: Timer?
    private var pendingTimerDisplayID: Int?
    private var pendingTimerEdge: DisplayEdge?
    private var scheduledDwellFireTime: TimeInterval = 0
    private var isDragActive = false

    // Single pooled indicator window reused across all edges and displays so at most ONE
    // edge glow on ONE side of ONE display can ever be visible at a time.
    private var activeIndicator: EdgeIndicatorWindow?
    private var activeIndicatorDisplayID: Int?
    private var activeIndicatorEdge: DisplayEdge?

    // Per-drag display geometry cache (evaluated independently per NSScreen, invalidated
    // on drag end, display-parameter changes, and wake).
    private var cachedScreens: [CachedScreenMetrics] = []
    private var cachedDescriptors: [DisplayDescriptor] = []
    private var lastMatchedScreenIndex: Int?

    func start() {
        guard observerID == nil else { return }
        observerID = GlobalDragMonitor.shared.addObserver(
            onDragBegan: { [weak self] location in
                self?.handleDragBegan(at: location)
            },
            onDragMoved: { [weak self] location, _, _ in
                self?.handleDragMoved(at: location)
            },
            onDragEnded: { [weak self] droppedOnShelf in
                self?.handleDragEnded(droppedOnShelf: droppedOnShelf)
            }
        )
        installSystemObserversIfNeeded()
        refreshScreenCache()
    }

    func stop() {
        if let observerID {
            GlobalDragMonitor.shared.removeObserver(id: observerID)
            self.observerID = nil
        }
        removeSystemObservers()
        isDragActive = false
        cancelDwellTimer()
        hideIndicators(immediate: true)
        activeIndicator?.orderOut(nil)
        activeIndicator?.close()
        activeIndicator = nil
        invalidateScreenCache()
        dwellDetector.reset()
    }

    func cancelActiveEdgeSession() {
        isDragActive = false
        cancelDwellTimer()
        hideIndicators(immediate: true)
        dwellDetector.reset()
    }

    /// Immediately clears any active edge glow or pending dwell timer on displays that just
    /// became suppressed by a blacklisted full-screen app, leaving other displays untouched.
    func handleSuppressedDisplaysChanged(_ suppressedDisplayIDs: Set<Int>) {
        if let activeID = activeIndicatorDisplayID, suppressedDisplayIDs.contains(activeID) {
            hideIndicators(immediate: true)
        }
        if let pendingID = pendingTimerDisplayID, suppressedDisplayIDs.contains(pendingID) {
            cancelDwellTimer()
            dwellDetector.cancelPendingDwell()
        }
    }

    private func displayIsSuppressed(_ displayID: Int) -> Bool {
        isDisplaySuppressed?(displayID) ?? false
    }

    /// Recalculates per-display edge geometry cleanly and clears any stale pending dwell state.
    func refreshDisplayGeometry() {
        isDragActive = false
        cancelDwellTimer()
        hideIndicators(immediate: true)
        dwellDetector.reset()
        refreshScreenCache()
    }

    // MARK: - System Observers

    private func installSystemObserversIfNeeded() {
        if screenParamsObserver == nil {
            screenParamsObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshDisplayGeometry()
                }
            }
        }

        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshDisplayGeometry()
                }
            }
        }
    }

    private func removeSystemObservers() {
        if let screenParamsObserver {
            NotificationCenter.default.removeObserver(screenParamsObserver)
            self.screenParamsObserver = nil
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    // MARK: - Drag Lifecycle

    private func handleDragBegan(at location: NSPoint) {
        dwellDetector.reset()
        cancelDwellTimer()
        hideIndicators(immediate: true)
        refreshScreenCache()

        guard isEnabled, AppSettings.shared.edgeEnabled else {
            isDragActive = false
            return
        }
        isDragActive = true
        evaluateEdge(at: location)
    }

    private func handleDragMoved(at location: NSPoint) {
        onDragMoved?(location)
        guard isEnabled, AppSettings.shared.edgeEnabled else {
            isDragActive = false
            cancelDwellTimer()
            dwellDetector.cancelPendingDwell()
            hideIndicators(immediate: true)
            return
        }
        isDragActive = true
        evaluateEdge(at: location)
    }

    private func handleDragEnded(droppedOnShelf: Bool) {
        isDragActive = false
        cancelDwellTimer()
        hideIndicators(immediate: true)
        invalidateScreenCache()
        dwellDetector.reset()
        onDragEnded?(droppedOnShelf)
    }

    // MARK: - Per-Drag Screen Geometry Cache

    private func refreshScreenCache() {
        let screens = NSScreen.screens
        let descriptors = DisplayGeometry.descriptors(from: screens)
        cachedDescriptors = descriptors
        cachedScreens = zip(screens, descriptors).map { screen, descriptor in
            CachedScreenMetrics(screen: screen, descriptor: descriptor)
        }
        lastMatchedScreenIndex = nil
    }

    private func invalidateScreenCache() {
        cachedScreens.removeAll()
        cachedDescriptors.removeAll()
        lastMatchedScreenIndex = nil
    }

    private func ensureScreenCachePopulated() -> Bool {
        if cachedScreens.isEmpty {
            refreshScreenCache()
        }
        return !cachedScreens.isEmpty
    }

    private func cachedMetrics(forDisplayID displayID: Int) -> CachedScreenMetrics? {
        if let lastIndex = lastMatchedScreenIndex,
           cachedScreens.indices.contains(lastIndex),
           cachedScreens[lastIndex].descriptor.id == displayID {
            return cachedScreens[lastIndex]
        }
        guard let index = cachedScreens.firstIndex(where: { $0.descriptor.id == displayID }) else {
            return nil
        }
        lastMatchedScreenIndex = index
        return cachedScreens[index]
    }

    // MARK: - Edge Detection

    private func evaluateEdge(at location: NSPoint) {
        guard ensureScreenCachePopulated() else {
            cancelDwellTimer()
            dwellDetector.cancelPendingDwell()
            hideIndicators(immediate: true)
            return
        }

        let now = CACurrentMediaTime()
        let config = EdgeTriggerConfiguration(settings: AppSettings.shared)
        let action = dwellDetector.update(
            point: location,
            timestamp: now,
            displays: cachedDescriptors,
            config: config
        )

        switch action {
        case .none:
            cancelDwellTimer()
            updateEdgeIndicator(at: location, pendingHit: nil)
        case .pending(let hit, let remainingDwell):
            if displayIsSuppressed(hit.displayID) {
                cancelDwellTimer()
                dwellDetector.cancelPendingDwell()
                hideIndicators(immediate: true)
                return
            }
            scheduleDwellTimer(for: hit, remainingDwell: remainingDwell, now: now)
            updateEdgeIndicator(at: location, pendingHit: hit)
        case .triggered(let hit):
            cancelDwellTimer()
            if displayIsSuppressed(hit.displayID) {
                hideIndicators(immediate: true)
                return
            }
            fireTrigger(for: hit, at: location)
        }
    }

    static func evaluateMatchedEdge(
        distToLeft: CGFloat,
        distToRight: CGFloat,
        hasLeftAdjacent: Bool,
        hasRightAdjacent: Bool,
        leftAllowed: Bool,
        rightAllowed: Bool,
        sensitivity: EdgeCreationSensitivity,
        allowInnerEdges: Bool = true
    ) -> (ScreenEdge, TimeInterval)? {
        let outerImmediateZone = sensitivity.outerImmediateZone
        let outerZone = sensitivity.outerEdgeZone
        let sharedZone = sensitivity.sharedEdgeZone

        if leftAllowed {
            if hasLeftAdjacent {
                if allowInnerEdges && distToLeft <= sharedZone {
                    return (.left, sensitivity.sharedEdgeDwell)
                }
            } else if distToLeft <= outerImmediateZone {
                return (.left, sensitivity.outerImmediateDwell)
            } else if distToLeft <= outerZone {
                return (.left, sensitivity.outerNormalDwell)
            }
        }

        if rightAllowed {
            if hasRightAdjacent {
                if allowInnerEdges && distToRight <= sharedZone {
                    return (.right, sensitivity.sharedEdgeDwell)
                }
            } else if distToRight <= outerImmediateZone {
                return (.right, sensitivity.outerImmediateDwell)
            } else if distToRight <= outerZone {
                return (.right, sensitivity.outerNormalDwell)
            }
        }

        return nil
    }

    private func scheduleDwellTimer(for hit: EdgeHit, remainingDwell: TimeInterval, now: TimeInterval) {
        let targetFireTime = now + remainingDwell
        if dwellTimer != nil,
           pendingTimerDisplayID == hit.displayID,
           pendingTimerEdge == hit.edge,
           abs(scheduledDwellFireTime - targetFireTime) < 0.015 {
            return
        }

        cancelDwellTimer()
        pendingTimerDisplayID = hit.displayID
        pendingTimerEdge = hit.edge
        scheduledDwellFireTime = targetFireTime

        let timer = Timer(timeInterval: max(0.005, remainingDwell), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleDwellTimerFired()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dwellTimer = timer
    }

    private func handleDwellTimerFired() {
        dwellTimer = nil
        pendingTimerDisplayID = nil
        pendingTimerEdge = nil
        scheduledDwellFireTime = 0

        guard isEnabled,
              AppSettings.shared.edgeEnabled,
              (NSEvent.pressedMouseButtons & 1) != 0 else {
            hideIndicators(immediate: true)
            return
        }

        guard ensureScreenCachePopulated() else { return }

        let currentLocation = NSEvent.mouseLocation
        let fireTime = CACurrentMediaTime()
        let config = EdgeTriggerConfiguration(settings: AppSettings.shared)
        let action = dwellDetector.update(
            point: currentLocation,
            timestamp: fireTime,
            displays: cachedDescriptors,
            config: config
        )

        switch action {
        case .triggered(let hit):
            if displayIsSuppressed(hit.displayID) {
                hideIndicators(immediate: true)
                return
            }
            fireTrigger(for: hit, at: currentLocation)
        case .pending(let hit, let remainingDwell):
            if displayIsSuppressed(hit.displayID) {
                dwellDetector.cancelPendingDwell()
                hideIndicators(immediate: true)
                return
            }
            scheduleDwellTimer(for: hit, remainingDwell: remainingDwell, now: fireTime)
            updateEdgeIndicator(at: currentLocation, pendingHit: hit)
        case .none:
            updateEdgeIndicator(at: currentLocation, pendingHit: nil)
        }
    }

    private func fireTrigger(for hit: EdgeHit, at location: NSPoint) {
        guard !displayIsSuppressed(hit.displayID) else {
            hideIndicators(immediate: true)
            return
        }
        let liveScreens = NSScreen.screens
        let matchedScreen = cachedScreens
            .first(where: { $0.descriptor.id == hit.displayID })?
            .screen
        let resolvedScreen: NSScreen?
        if let matchedScreen, liveScreens.contains(matchedScreen) {
            resolvedScreen = matchedScreen
        } else {
            resolvedScreen = DisplayGeometry.screen(containing: location, in: liveScreens)
        }
        guard let targetScreen = resolvedScreen else { return }

        hideIndicators(immediate: true)
        onTrigger?(.edge(edge: hit.edge.screenEdge, location: location, screen: targetScreen))
    }

    private func cancelDwellTimer() {
        dwellTimer?.invalidate()
        dwellTimer = nil
        pendingTimerDisplayID = nil
        pendingTimerEdge = nil
        scheduledDwellFireTime = 0
    }

    // MARK: - Single-Side Outermost-20% Edge Glow Indicator

    private func updateEdgeIndicator(at location: NSPoint, pendingHit: EdgeHit?) {
        let settings = AppSettings.shared
        guard isDragActive,
              isEnabled,
              settings.edgeEnabled,
              settings.showEdgeIndicators,
              dwellDetector.triggeredVisit == nil else {
            hideIndicators(immediate: true)
            return
        }

        let resolvedGlow: ActiveEdgeGlow?
        if let pendingHit, pendingHit.isSharedEdge {
            // Preserve the approach-side seam glow across minor overshoot onto the neighbor display.
            resolvedGlow = ActiveEdgeGlow(
                displayID: pendingHit.displayID,
                edge: pendingHit.edge,
                proximity: 1.0
            )
        } else {
            resolvedGlow = DisplayGeometry.activeEdgeGlow(
                at: location,
                in: cachedDescriptors,
                isDragActive: isDragActive,
                leftEdgeEnabled: settings.isEdgeAllowed(.left),
                rightEdgeEnabled: settings.isEdgeAllowed(.right),
                allowInnerEdges: settings.allowInnerDisplayEdges
            )
        }

        guard let glow = resolvedGlow,
              !displayIsSuppressed(glow.displayID),
              let metrics = cachedMetrics(forDisplayID: glow.displayID) else {
            hideIndicators(immediate: resolvedGlow.map { displayIsSuppressed($0.displayID) } ?? false)
            return
        }

        let targetEdge = glow.edge.screenEdge
        let switchedSideOrDisplay = activeIndicatorDisplayID != glow.displayID
            || activeIndicatorEdge != glow.edge

        let indicator: EdgeIndicatorWindow
        if let existing = activeIndicator {
            indicator = existing
        } else {
            let created = EdgeIndicatorWindow(edge: targetEdge, screen: metrics.screen, centerY: location.y)
            activeIndicator = created
            indicator = created
        }

        if switchedSideOrDisplay {
            // Immediately clear any glow on the prior side/display before showing the new side.
            indicator.hideImmediately()
            activeIndicatorDisplayID = glow.displayID
            activeIndicatorEdge = glow.edge
            indicator.configure(
                edge: targetEdge,
                centerY: location.y,
                screenFrame: metrics.frame,
                visibleFrame: metrics.visibleFrame,
                force: true
            )
            indicator.fadeIn(initialProximity: glow.proximity)
            return
        }

        indicator.configure(
            edge: targetEdge,
            centerY: location.y,
            screenFrame: metrics.frame,
            visibleFrame: metrics.visibleFrame,
            force: !indicator.isShowing
        )
        if !indicator.isShowing {
            indicator.fadeIn(initialProximity: glow.proximity)
        } else {
            indicator.updateProximity(glow.proximity)
        }
    }

    private func hideIndicators(immediate: Bool) {
        activeIndicatorDisplayID = nil
        activeIndicatorEdge = nil
        if immediate {
            activeIndicator?.hideImmediately()
        } else {
            activeIndicator?.fadeOut()
        }
    }
}
