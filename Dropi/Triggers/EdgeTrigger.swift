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
    var onTrigger: ((TriggerEvent) -> Void)?
    var onDragEnded: ((Bool) -> Void)?

    private var observerID: UUID?
    private var screenParamsObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    private var dwellDetector = EdgeDwellDetector()
    private var dwellTimer: Timer?
    private var pendingTimerDisplayID: Int?
    private var pendingTimerEdge: DisplayEdge?
    private var scheduledDwellFireTime: TimeInterval = 0

    // Pooled indicator windows reused across drags (released on stop()).
    private var leftIndicator: EdgeIndicatorWindow?
    private var rightIndicator: EdgeIndicatorWindow?
    private var indicatorScreen: NSScreen?
    private var indicatorsVisible = false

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
        cancelDwellTimer()
        hideIndicators()
        leftIndicator?.orderOut(nil)
        leftIndicator?.close()
        leftIndicator = nil
        rightIndicator?.orderOut(nil)
        rightIndicator?.close()
        rightIndicator = nil
        invalidateScreenCache()
        dwellDetector.reset()
    }

    func cancelActiveEdgeSession() {
        cancelDwellTimer()
        hideIndicators()
        dwellDetector.reset()
    }

    /// Recalculates per-display edge geometry cleanly and clears any stale pending dwell state.
    func refreshDisplayGeometry() {
        cancelDwellTimer()
        hideIndicators()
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
        refreshScreenCache()

        guard isEnabled, AppSettings.shared.edgeEnabled else { return }
        if AppSettings.shared.showEdgeIndicators,
           let metrics = cachedMetrics(containing: location) {
            showIndicators(on: metrics, at: location)
        }
        evaluateEdge(at: location)
    }

    private func handleDragMoved(at location: NSPoint) {
        guard isEnabled, AppSettings.shared.edgeEnabled else {
            cancelDwellTimer()
            dwellDetector.cancelPendingDwell()
            hideIndicators()
            return
        }
        evaluateEdge(at: location)
    }

    private func handleDragEnded(droppedOnShelf: Bool) {
        cancelDwellTimer()
        hideIndicators()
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

    private func cachedMetrics(containing point: NSPoint) -> CachedScreenMetrics? {
        if cachedScreens.isEmpty {
            refreshScreenCache()
        }
        guard !cachedScreens.isEmpty else { return nil }

        if let lastIndex = lastMatchedScreenIndex,
           cachedScreens.indices.contains(lastIndex),
           NSMouseInRect(point, cachedScreens[lastIndex].frame, false) {
            return cachedScreens[lastIndex]
        }

        guard let matchedIndex = DisplayGeometry.displayIndex(containing: point, in: cachedDescriptors),
              cachedScreens.indices.contains(matchedIndex) else {
            return nil
        }
        lastMatchedScreenIndex = matchedIndex
        return cachedScreens[matchedIndex]
    }

    // MARK: - Edge Detection

    private func evaluateEdge(at location: NSPoint) {
        guard let metrics = cachedMetrics(containing: location) else {
            cancelDwellTimer()
            dwellDetector.cancelPendingDwell()
            return
        }

        if AppSettings.shared.showEdgeIndicators && dwellDetector.triggeredVisit == nil {
            if !indicatorsVisible || indicatorScreen != metrics.screen {
                showIndicators(on: metrics, at: location)
            } else {
                updateIndicatorProximity(location: location, metrics: metrics)
            }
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
        case .pending(let hit, let remainingDwell):
            scheduleDwellTimer(for: hit, remainingDwell: remainingDwell, now: now)
        case .triggered(let hit):
            cancelDwellTimer()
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
        let outerZone = sensitivity.outerEdgeZone
        let sharedZone = sensitivity.sharedEdgeZone

        if leftAllowed {
            if hasLeftAdjacent {
                if allowInnerEdges && distToLeft <= sharedZone {
                    return (.left, Constants.Trigger.sharedEdgeDwell)
                }
            } else if distToLeft <= Constants.Trigger.outerEdgeImmediateZone {
                return (.left, Constants.Trigger.outerImmediateDwell)
            } else if distToLeft <= outerZone {
                return (.left, Constants.Trigger.outerNormalDwell)
            }
        }

        if rightAllowed {
            if hasRightAdjacent {
                if allowInnerEdges && distToRight <= sharedZone {
                    return (.right, Constants.Trigger.sharedEdgeDwell)
                }
            } else if distToRight <= Constants.Trigger.outerEdgeImmediateZone {
                return (.right, Constants.Trigger.outerImmediateDwell)
            } else if distToRight <= outerZone {
                return (.right, Constants.Trigger.outerNormalDwell)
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
            return
        }

        if cachedDescriptors.isEmpty {
            refreshScreenCache()
        }
        guard !cachedDescriptors.isEmpty else { return }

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
            fireTrigger(for: hit, at: currentLocation)
        case .pending(let hit, let remainingDwell):
            scheduleDwellTimer(for: hit, remainingDwell: remainingDwell, now: fireTime)
        case .none:
            break
        }
    }

    private func fireTrigger(for hit: EdgeHit, at location: NSPoint) {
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

        hideIndicators()
        onTrigger?(.edge(edge: hit.edge.screenEdge, location: location, screen: targetScreen))
    }

    private func cancelDwellTimer() {
        dwellTimer?.invalidate()
        dwellTimer = nil
        pendingTimerDisplayID = nil
        pendingTimerEdge = nil
        scheduledDwellFireTime = 0
    }

    // MARK: - Pooled Edge Glow Indicators

    private func isEdgeIndicatorAllowed(
        _ edge: ScreenEdge,
        on metrics: CachedScreenMetrics,
        atY y: CGFloat
    ) -> Bool {
        let settings = AppSettings.shared
        guard settings.isEdgeAllowed(edge) else { return false }
        if !settings.allowInnerDisplayEdges {
            let isShared = DisplayGeometry.isSharedEdge(
                of: metrics.descriptor,
                edge: edge.displayEdge,
                atY: y,
                in: cachedDescriptors
            )
            if isShared {
                return false
            }
        }
        return true
    }

    private func showIndicators(on metrics: CachedScreenMetrics, at location: NSPoint) {
        let settings = AppSettings.shared
        guard settings.showEdgeIndicators else {
            hideIndicators()
            return
        }

        indicatorScreen = metrics.screen
        indicatorsVisible = true

        let zone = Constants.Trigger.indicatorProximityZone
        let distToLeft = max(0, location.x - metrics.frame.minX)
        let distToRight = max(0, metrics.frame.maxX - location.x)

        if isEdgeIndicatorAllowed(.left, on: metrics, atY: location.y) {
            let left: EdgeIndicatorWindow
            if let existing = leftIndicator {
                left = existing
            } else {
                left = EdgeIndicatorWindow(edge: .left, screen: metrics.screen, centerY: location.y)
                leftIndicator = left
            }
            left.repositionVertically(
                around: location.y,
                screenFrame: metrics.frame,
                visibleFrame: metrics.visibleFrame,
                force: true
            )
            let proximity = distToLeft < zone ? (1.0 - distToLeft / zone) : 0
            left.fadeIn(initialProximity: proximity)
        } else {
            leftIndicator?.fadeOut()
        }

        if isEdgeIndicatorAllowed(.right, on: metrics, atY: location.y) {
            let right: EdgeIndicatorWindow
            if let existing = rightIndicator {
                right = existing
            } else {
                right = EdgeIndicatorWindow(edge: .right, screen: metrics.screen, centerY: location.y)
                rightIndicator = right
            }
            right.repositionVertically(
                around: location.y,
                screenFrame: metrics.frame,
                visibleFrame: metrics.visibleFrame,
                force: true
            )
            let proximity = distToRight < zone ? (1.0 - distToRight / zone) : 0
            right.fadeIn(initialProximity: proximity)
        } else {
            rightIndicator?.fadeOut()
        }
    }

    private func hideIndicators() {
        indicatorsVisible = false
        indicatorScreen = nil
        leftIndicator?.fadeOut()
        rightIndicator?.fadeOut()
    }

    private func updateIndicatorProximity(location: NSPoint, metrics: CachedScreenMetrics) {
        let zone = Constants.Trigger.indicatorProximityZone
        let distToLeft = max(0, location.x - metrics.frame.minX)
        let distToRight = max(0, metrics.frame.maxX - location.x)

        if isEdgeIndicatorAllowed(.left, on: metrics, atY: location.y) {
            let left: EdgeIndicatorWindow
            if let existing = leftIndicator {
                left = existing
            } else {
                left = EdgeIndicatorWindow(edge: .left, screen: metrics.screen, centerY: location.y)
                leftIndicator = left
            }
            left.repositionVertically(
                around: location.y,
                screenFrame: metrics.frame,
                visibleFrame: metrics.visibleFrame,
                force: !left.isVisible
            )
            let proximity = distToLeft < zone ? (1.0 - distToLeft / zone) : 0
            if !left.isVisible {
                left.fadeIn(initialProximity: proximity)
            } else {
                left.updateProximity(proximity)
            }
        } else {
            leftIndicator?.fadeOut()
        }

        if isEdgeIndicatorAllowed(.right, on: metrics, atY: location.y) {
            let right: EdgeIndicatorWindow
            if let existing = rightIndicator {
                right = existing
            } else {
                right = EdgeIndicatorWindow(edge: .right, screen: metrics.screen, centerY: location.y)
                rightIndicator = right
            }
            right.repositionVertically(
                around: location.y,
                screenFrame: metrics.frame,
                visibleFrame: metrics.visibleFrame,
                force: !right.isVisible
            )
            let proximity = distToRight < zone ? (1.0 - distToRight / zone) : 0
            if !right.isVisible {
                right.fadeIn(initialProximity: proximity)
            } else {
                right.updateProximity(proximity)
            }
        } else {
            rightIndicator?.fadeOut()
        }
    }
}
