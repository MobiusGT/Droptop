import AppKit
import Combine
import CoreGraphics
import Foundation
import QuartzCore

@MainActor
final class ShelfInstance {
    let id: UUID
    let store: ShelfStore
    let panel: ShelfWindow
    let viewController: ShelfViewController

    var dockedEdge: ScreenEdge {
        didSet {
            panel.dropContainerView.highlightState.dockedEdge = dockedEdge
        }
    }
    var dockedScreen: NSScreen?
    var isDockedToEdge: Bool = true
    var expandedFrame: NSRect
    var isAutoHidden: Bool = false {
        didSet {
            panel.dropContainerView.highlightState.isAutoHidden = isAutoHidden
        }
    }
    var isManuallyHidden: Bool = false
    var isSuppressedByFullscreenBlacklist: Bool = false
    var isManuallyMoving: Bool = false
    var isHovered: Bool = false
    var isDragHovered: Bool = false
    var openedTemporarilyForDrag: Bool = false
    var supportsPullAwayRetraction: Bool = false
    var temporaryTriggerAnchor: NSPoint?
    var hasEnteredTemporaryShelf: Bool = false
    var isDismissing: Bool = false
    var pendingDropGraceTask: DispatchWorkItem?
    var pendingAutoHideTask: DispatchWorkItem?
    var visibilityGeneration: UInt64 = 0
    var lastActiveAt: Date = Date()
    var cancellables = Set<AnyCancellable>()

    init(
        store: ShelfStore,
        panel: ShelfWindow,
        viewController: ShelfViewController,
        dockedEdge: ScreenEdge,
        dockedScreen: NSScreen?,
        expandedFrame: NSRect
    ) {
        self.id = store.id
        self.store = store
        self.panel = panel
        self.viewController = viewController
        self.dockedEdge = dockedEdge
        self.dockedScreen = dockedScreen
        self.expandedFrame = expandedFrame
        panel.dropContainerView.highlightState.dockedEdge = dockedEdge
    }

    var isVisible: Bool {
        panel.isVisible
    }

    var visibilityState: ShelfVisibilityState {
        ShelfVisibilityState(
            isManuallyHidden: isManuallyHidden,
            isSuppressedByFullscreenBlacklist: isSuppressedByFullscreenBlacklist
        )
    }

    var isDropTargeted: Bool {
        panel.dropContainerView.highlightState.isDropTargeted
    }

    func markActive(at date: Date = Date()) {
        lastActiveAt = date
    }
}

@MainActor
final class ShelfManager {
    struct ExternalIngestionResult {
        let shelf: ShelfInstance
        let addedCount: Int
        let duplicateCount: Int
        let createdNewShelf: Bool
    }

    static weak var shared: ShelfManager?

    private(set) var shelves: [ShelfInstance] = []
    private let stagingRoot: URL
    private var settingsWindow: SettingsWindow?
    private let triggerEngine = TriggerEngine()
    private let randomThemePicker = ShelfThemeRandomPicker()
    private var cancellables = Set<AnyCancellable>()
    private var lastEdgeUsed: ScreenEdge = .right

    // Live edge-snap preview indicator while user drags a shelf across the screen
    private var snapPreviewIndicator: EdgeIndicatorWindow?
    private var snapPreviewEdge: ScreenEdge?
    private var snapPreviewScreen: NSScreen?

    // Virtual Desktop (Space), app activation, display reconfiguration & hover reconciliation so
    // open shelves stay clamped inside live displays, obey per-display full-screen blacklists,
    // and slide smoothly on Space transitions.
    private var spaceChangeObserver: NSObjectProtocol?
    private var appActivationObserver: NSObjectProtocol?
    private var screenParametersObserver: NSObjectProtocol?
    private var spaceSettleWorkItem: DispatchWorkItem?
    private var blacklistFollowUpWorkItem: DispatchWorkItem?
    private(set) var suppressedDisplayIDs: Set<Int> = []
    private var activeFilingPanelShelfIDs: Set<UUID> = []
    private var autoHideWatchdogTimer: Timer?
    private let closedShelvesUndoBuffer: ClosedShelvesUndoBuffer
    private var closedShelvesUndoExpirationTask: Task<Void, Never>?

    var hasVisibleShelves: Bool {
        shelves.contains { $0.isVisible }
    }

    var menuBarUnhidePlan: ShelfMenuBarUnhidePlan {
        let summaries = shelves
            .filter { !$0.isDismissing }
            .map { shelf in
                ShelfMenuBarSummary(
                    id: shelf.id,
                    shelfNumber: shelf.store.shelfNumber,
                    customTitle: shelf.store.customTitle,
                    visibility: shelf.visibilityState
                )
            }
        return ShelfMenuBarUnhidePlanner.plan(for: summaries)
    }

    var canUndoClearShelves: Bool {
        let hasPending = closedShelvesUndoBuffer.hasPendingUndo()
        rescheduleClosedShelvesUndoExpirationTask()
        return hasPending
    }

    init(
        stagingRoot: URL = ShelfStore.rootStagingDirectory,
        startTriggers: Bool = true
    ) {
        self.stagingRoot = stagingRoot
        self.closedShelvesUndoBuffer = ClosedShelvesUndoBuffer(
            maxDepth: ShelfRemovalUndoPolicy.maxClosedShelfUndoStackDepth,
            expirationTTL: ShelfRemovalUndoPolicy.closedShelvesExpirationTTL,
            onPurgeTemporaryFiles: { files, synchronous in
                ShelfStore.unregisterProtectedTombstoneFiles(files)
                ShelfStore.deleteTombstonedTemporaryFiles(files, synchronous: synchronous)
            }
        )
        Self.shared = self

        triggerEngine.onTrigger = { [weak self] event in
            self?.handleTrigger(event)
        }
        triggerEngine.onExternalDragMoved = { [weak self] location in
            self?.handleExternalDragMoved(at: location)
        }
        triggerEngine.onExternalDragEnded = { [weak self] droppedOnShelf in
            self?.handleExternalDragEnded(droppedOnShelf: droppedOnShelf)
        }
        triggerEngine.isDisplaySuppressed = { [weak self] displayID in
            self?.suppressedDisplayIDs.contains(displayID) ?? false
        }
        if startTriggers {
            triggerEngine.start()
        }

        AppSettings.shared.$autoHideEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                DispatchQueue.main.async { [weak self] in
                    self?.handleAutoHidePreferenceChanged(enabled: enabled)
                }
            }
            .store(in: &cancellables)

        // IMPORTANT: Combine `@Published` emits during `willSet`, BEFORE the property stores
        // the new value — pass the emitted `style` directly so collapsed shelf width
        // resizes IMMEDIATELY when switching Auto Hide styles (no unhide/rehide required!).
        AppSettings.shared.$autoHideTabStyle
            .dropFirst()
            .sink { [weak self] style in
                self?.refreshAutoHiddenShelfFrames(style: style)
            }
            .store(in: &cancellables)

        AppSettings.shared.$shelfTheme
            .dropFirst()
            .sink { [weak self] theme in
                self?.applyThemeAppearanceToAllWindows(theme)
            }
            .store(in: &cancellables)

        // Combine `@Published` emits in `willSet`, so forward the new blacklist array directly.
        AppSettings.shared.$fullscreenBlacklistBundleIDs
            .dropFirst()
            .sink { [weak self] newBlacklist in
                self?.reconcileFullscreenBlacklistSuppression(blacklistOverride: newBlacklist)
            }
            .store(in: &cancellables)

        spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleActiveSpaceDidChange()
            }
        }

        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleWorkspaceApplicationActivated()
            }
        }

        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenParametersDidChange()
            }
        }

        reconcileFullscreenBlacklistSuppression(animated: false)
    }

    func purgeAllUndoHistory(synchronous: Bool = false) {
        closedShelvesUndoExpirationTask?.cancel()
        closedShelvesUndoExpirationTask = nil
        closedShelvesUndoBuffer.purgeAll(synchronousCleanup: synchronous)
        for shelf in shelves {
            shelf.store.purgeUndoHistory(synchronous: synchronous)
        }
    }

    func shutdown() {
        purgeAllUndoHistory(synchronous: true)
        autoHideWatchdogTimer?.invalidate()
        autoHideWatchdogTimer = nil
        spaceSettleWorkItem?.cancel()
        spaceSettleWorkItem = nil
        blacklistFollowUpWorkItem?.cancel()
        blacklistFollowUpWorkItem = nil
        suppressedDisplayIDs.removeAll()
        activeFilingPanelShelfIDs.removeAll()
        if let observer = spaceChangeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            spaceChangeObserver = nil
        }
        if let observer = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivationObserver = nil
        }
        if let observer = screenParametersObserver {
            NotificationCenter.default.removeObserver(observer)
            screenParametersObserver = nil
        }
        cancellables.removeAll()
        ShelfQuickLookController.shared.closeAndCleanup(synchronous: true)
        ShelfSharingCoordinator.shared.clearAll()
        FilenameTooltipController.shared.hide()
        hideSnapPreview()
        triggerEngine.stop()
        for shelf in shelves {
            shelf.pendingDropGraceTask?.cancel()
            shelf.pendingDropGraceTask = nil
            shelf.pendingAutoHideTask?.cancel()
            shelf.pendingAutoHideTask = nil
            shelf.cancellables.removeAll()
            shelf.store.cancelAllMetadataTasks()
            ShelfQuickLookController.shared.purgeAnchors(forShelfID: shelf.id)
            shelf.panel.dropContainerView.canReorderItems = nil
            shelf.panel.dropContainerView.onReorderItemsDropped = nil
            shelf.panel.dropContainerView.highlightState.resolveReorderInsertionIndex = nil
            shelf.panel.teardown()
        }
        shelves.removeAll()
        randomThemePicker.reset()
        if let settingsWindow {
            settingsWindow.teardown()
        }
        settingsWindow = nil
        ShelfStore.cleanupAllStagingDirectories(at: stagingRoot)
    }

    func refreshPermissionsIfNeeded() {
        triggerEngine.refreshPermissionsIfNeeded()
    }

    func resetDragMonitor() {
        triggerEngine.resetDragMonitor()
        handleScreenParametersDidChange()
    }

    private func applyThemeAppearanceToAllWindows(_ theme: ShelfTheme) {
        if theme.isRandomTheme {
            randomThemePicker.reset()
            var assignedThemes: [ShelfTheme] = []
            for shelf in shelves {
                let picked = randomThemePicker.pickTheme(for: theme, activeThemes: assignedThemes)
                assignedThemes.append(picked)
                shelf.store.assignedRandomTheme = picked
                shelf.panel.appearance = picked.nsAppearance
                shelf.viewController.syncWindowSurfacePalette(
                    selectedTheme: theme,
                    assignedRandomTheme: .some(picked),
                    animated: true
                )
            }
        } else {
            let appearance = theme.nsAppearance
            for shelf in shelves {
                shelf.store.assignedRandomTheme = nil
                shelf.panel.appearance = appearance
                shelf.viewController.syncWindowSurfacePalette(
                    selectedTheme: theme,
                    assignedRandomTheme: .some(nil),
                    animated: true
                )
            }
        }
        settingsWindow?.appearance = theme.nsAppearance
    }

    private func currentAutoHideVisibleWidth() -> CGFloat {
        Constants.Shelf.autoHideVisibleWidth(style: AppSettings.shared.autoHideTabStyle)
    }

    // MARK: - Trigger Handling

    private func handleTrigger(_ event: TriggerEvent) {
        switch event {
        case .edge(let edge, let location, let screen):
            showForEdgeDrag(edge: edge, cursorLocation: location, screen: screen)
        case .shake(let location):
            showForShake(at: location)
        case .hotkey(let location):
            _ = summonShelfAtCursor(at: location)
        }
    }

    func showForEdgeDrag(
        edge: ScreenEdge,
        cursorLocation: NSPoint,
        screen: NSScreen,
        fromEdgeTrigger: Bool = true
    ) {
        if isDisplaySuppressed(for: screen) {
            return
        }
        lastEdgeUsed = edge

        if let hovered = shelves.first(where: {
            $0.isVisible
                && !$0.isManuallyHidden
                && !$0.isSuppressedByFullscreenBlacklist
                && $0.panel.frame.insetBy(dx: -14, dy: -14).contains(cursorLocation)
        }) {
            dismissTemporaryEmptyShelves(keepingID: hovered.id)
            hovered.pendingDropGraceTask?.cancel()
            hovered.pendingDropGraceTask = nil
            hovered.pendingAutoHideTask?.cancel()
            hovered.pendingAutoHideTask = nil
            hovered.isDismissing = false
            if hovered.openedTemporarilyForDrag {
                hovered.hasEnteredTemporaryShelf = true
            }
            hovered.visibilityGeneration &+= 1
            hovered.panel.prepareForShow()
            hovered.panel.orderFrontRegardless()
            if hovered.isAutoHidden {
                revealShelfFromAutoHide(hovered)
            } else {
                let needsRestore = hovered.panel.frame != hovered.expandedFrame || hovered.panel.alphaValue < 0.99
                if needsRestore {
                    hovered.panel.animatePanelFrame(
                        to: hovered.expandedFrame,
                        alpha: 1.0,
                        perceptualDuration: 0.28,
                        bounce: 0.0
                    )
                } else {
                    hovered.panel.alphaValue = 1.0
                }
                updateAutoHideWatchdog()
            }
            return
        }

        if let emptyShelf = shelves.first(where: {
            $0.isVisible
                && !$0.isDismissing
                && !$0.isManuallyHidden
                && !$0.isSuppressedByFullscreenBlacklist
                && $0.store.items.isEmpty
                && $0.dockedEdge == edge
                && $0.dockedScreen == screen
        }) {
            dismissTemporaryEmptyShelves(keepingID: emptyShelf.id)
            emptyShelf.pendingDropGraceTask?.cancel()
            emptyShelf.pendingDropGraceTask = nil
            emptyShelf.pendingAutoHideTask?.cancel()
            emptyShelf.pendingAutoHideTask = nil
            emptyShelf.isDismissing = false
            emptyShelf.isAutoHidden = false
            if emptyShelf.openedTemporarilyForDrag {
                emptyShelf.supportsPullAwayRetraction = fromEdgeTrigger
                emptyShelf.temporaryTriggerAnchor = cursorLocation
                emptyShelf.hasEnteredTemporaryShelf = false
            }
            emptyShelf.visibilityGeneration &+= 1
            emptyShelf.panel.prepareForShow()
            emptyShelf.panel.alphaValue = 1.0
            emptyShelf.panel.orderFrontRegardless()

            let target = computeDockedFrame(
                size: NSSize(width: Constants.Shelf.width, height: emptyShelf.expandedFrame.height),
                edge: edge,
                preferredCenterY: cursorLocation.y,
                on: screen,
                excluding: emptyShelf.id
            )
            emptyShelf.expandedFrame = target
            emptyShelf.panel.animatePanelFrame(
                to: target,
                perceptualDuration: 0.32,
                bounce: 0.0
            )
            return
        }

        // Strict single-temporary-empty-shelf invariant: dismiss any existing temporary empty
        // shelf on another edge or display before opening a new one, leaving pinned, manual,
        // and non-empty shelves untouched.
        dismissTemporaryEmptyShelves(keepingID: nil)

        _ = createAndPresentShelf(
            edge: edge,
            preferredCenterY: cursorLocation.y,
            on: screen,
            temporaryForDrag: true,
            supportsPullAwayRetraction: fromEdgeTrigger,
            temporaryTriggerAnchor: cursorLocation
        )
    }

    func showForShake(at location: NSPoint) {
        guard let screen = DisplayGeometry.screen(containing: location) else { return }
        let edge: ScreenEdge = location.x < screen.frame.midX ? .left : .right
        showForEdgeDrag(edge: edge, cursorLocation: location, screen: screen, fromEdgeTrigger: false)
    }

    func toggleOrCreateManual(near location: NSPoint? = nil) {
        if hasVisibleShelves {
            hideAllShelves()
        } else if !shelves.isEmpty {
            showAllShelves()
        } else {
            createManualShelf(near: location)
        }
    }

    /// Summons a shelf directly under `location` (clamped strictly inside that display's
    /// `visibleFrame` via `DisplayGeometry`), reusing an empty shelf when available or
    /// dismissing an unpinned empty shelf already positioned under the cursor.
    @discardableResult
    func summonShelfAtCursor(at location: NSPoint = NSEvent.mouseLocation) -> ShelfInstance? {
        guard let screen = DisplayGeometry.screen(containing: location) ?? NSScreen.screens.first else {
            return nil
        }

        guard !isDisplaySuppressed(for: screen) else { return nil }
        let display = DisplayDescriptor(
            id: 0,
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            isPrimary: NSScreen.screens.first == screen
        )
        let closestEdge: ScreenEdge = location.x < screen.visibleFrame.midX ? .left : .right

        if let existingUnderCursor = shelves.first(where: {
            !$0.isDismissing && $0.visibilityState.shouldBeVisible
                && $0.isVisible && !$0.isAutoHidden && $0.panel.frame.contains(location)
        }) {
            if existingUnderCursor.store.items.isEmpty && !existingUnderCursor.store.isPinned {
                closeShelf(id: existingUnderCursor.id)
                return nil
            }
            existingUnderCursor.panel.prepareForShow()
            existingUnderCursor.panel.orderFrontRegardless()
            return existingUnderCursor
        }

        let emptySize = NSSize(
            width: Constants.Shelf.width,
            height: Constants.Shelf.preferredHeight(forItemCount: 0)
        )
        let targetFrame = HotkeyShortcut.cursorAnchoredShelfFrame(
            size: emptySize,
            cursorLocation: location,
            in: display,
            margin: Constants.Shelf.edgeMargin
        )

        if let emptyShelf = shelves.first(where: {
            !$0.isDismissing && $0.visibilityState.shouldBeVisible && $0.store.items.isEmpty
        }) {
            emptyShelf.pendingDropGraceTask?.cancel()
            emptyShelf.pendingDropGraceTask = nil
            emptyShelf.pendingAutoHideTask?.cancel()
            emptyShelf.pendingAutoHideTask = nil
            emptyShelf.dockedScreen = screen
            emptyShelf.dockedEdge = closestEdge
            emptyShelf.isDockedToEdge = false
            emptyShelf.isAutoHidden = false
            emptyShelf.openedTemporarilyForDrag = false
            emptyShelf.supportsPullAwayRetraction = false
            emptyShelf.temporaryTriggerAnchor = nil
            emptyShelf.hasEnteredTemporaryShelf = false
            emptyShelf.isDismissing = false
            emptyShelf.expandedFrame = targetFrame
            emptyShelf.visibilityGeneration &+= 1
            emptyShelf.panel.prepareForShow()
            emptyShelf.panel.setFrame(targetFrame, display: true)
            emptyShelf.panel.alphaValue = 1.0
            emptyShelf.panel.orderFrontRegardless()
            updateAutoHideWatchdog()
            return emptyShelf
        }

        return createAndPresentShelf(
            edge: closestEdge,
            preferredCenterY: location.y,
            on: screen,
            temporaryForDrag: false,
            anchoredFrameOverride: targetFrame
        )
    }

    /// Populates and presents a deterministic mock shelf for `--demo-mode` / `--demo-dark`
    /// launches without touching live user files or persisting settings mutations.
    @discardableResult
    func presentDemoShelf(configuration: DemoModeConfiguration) -> ShelfInstance? {
        guard configuration.isEnabled, let screen = NSScreen.screens.first else { return nil }

        let scene = configuration.scene
        AppSettings.shared.applyDemoOverrides(forceDarkMode: configuration.forceDarkMode, scene: scene)
        if configuration.forceDarkMode {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        DemoScenePresentation.prepare(for: scene)
        if let scene, !scene.presentsShelf {
            return nil
        }

        let shelf = createAndPresentShelf(
            edge: .right,
            preferredCenterY: screen.visibleFrame.midY,
            on: screen,
            temporaryForDrag: false,
            animateIn: false,
            demoShelfNumber: scene?.demoShelfNumber
        )

        let demoItems: [ShelfItem]
        if let scene {
            demoItems = DemoSceneSeedCatalog.makeShelfItems(for: scene, in: shelf.store.stagingDirectory)
        } else {
            demoItems = DemoModeSeedCatalog.makeShelfItems(in: shelf.store.stagingDirectory)
        }
        if !demoItems.isEmpty {
            shelf.store.addMany(demoItems)
        }

        shelf.pendingDropGraceTask?.cancel()
        shelf.pendingDropGraceTask = nil
        shelf.pendingAutoHideTask?.cancel()
        shelf.pendingAutoHideTask = nil
        shelf.isAutoHidden = false

        let finalSize = NSSize(
            width: Constants.Shelf.width,
            height: Constants.Shelf.preferredHeight(forItemCount: shelf.store.items.count)
        )
        let finalFrame = computeDockedFrame(
            size: finalSize,
            edge: .right,
            preferredCenterY: screen.visibleFrame.midY,
            on: screen,
            excluding: shelf.id
        )
        shelf.expandedFrame = finalFrame
        shelf.panel.prepareForShow()
        shelf.panel.setFrame(finalFrame, display: true)
        shelf.panel.alphaValue = 1.0
        let resolvedTheme = shelf.store.effectiveTheme(for: AppSettings.shared.shelfTheme)
        if let explicitAppearance = resolvedTheme.nsAppearance {
            shelf.panel.appearance = explicitAppearance
        } else if configuration.forceDarkMode {
            shelf.panel.appearance = NSAppearance(named: .darkAqua)
        }
        shelf.panel.orderFrontRegardless()
        if scene == .quickActions {
            NSApp.activate()
        }
        if let scene {
            scheduleDemoSceneCapturePresentation(scene, for: shelf)
        }
        return shelf
    }

    /// Applies the post-layout capture state for a `--demo-scene` preset once SwiftUI rows exist:
    /// docked auto-hidden tab, forced filename tooltip, or the row's native context menu.
    private func scheduleDemoSceneCapturePresentation(_ scene: DemoModeScene, for shelf: ShelfInstance) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak shelf] in
            MainActor.assumeIsolated {
                guard let self, let shelf, shelf.isVisible else { return }
                if scene.autoHideTabStyle != nil {
                    self.forceDemoAutoHidden(shelf)
                } else if scene == .overview {
                    self.presentDemoFilenameTooltip(for: shelf)
                } else if scene == .quickActions {
                    self.presentDemoContextMenu()
                }
            }
        }
    }

    private func forceDemoAutoHidden(_ shelf: ShelfInstance) {
        guard !shelf.isAutoHidden, let screen = resolveScreen(for: shelf) else { return }
        shelf.pendingAutoHideTask?.cancel()
        shelf.pendingAutoHideTask = nil
        shelf.panel.releaseKeyFocus()
        FilenameTooltipController.shared.hide()
        let hiddenFrame = ShelfLayoutSolver.autoHideFrame(
            from: shelf.expandedFrame,
            edge: shelf.dockedEdge,
            screenFrame: screen.frame,
            visibleWidth: currentAutoHideVisibleWidth()
        )
        shelf.isAutoHidden = true
        shelf.panel.setFrame(hiddenFrame, display: true)
        shelf.panel.alphaValue = 1.0
        updateAutoHideWatchdog()
    }

    private func presentDemoFilenameTooltip(for shelf: ShelfInstance) {
        guard let itemID = DemoScenePresentation.forcedHoverItemID,
              let item = shelf.store.items.first(where: { $0.id == itemID }),
              let rowRect = DemoScenePresentation.anchorRowScreenRect() else {
            return
        }
        FilenameTooltipController.shared.presentForDemo(
            text: item.displayName,
            token: item.id,
            anchorScreenPoint: NSPoint(x: rowRect.midX, y: rowRect.midY),
            shelfScreenRect: shelf.panel.frame,
            theme: shelf.store.effectiveTheme(for: AppSettings.shared.shelfTheme),
            colorVariation: shelf.store.colorVariation
        )
    }

    private func presentDemoContextMenu() {
        guard let anchor = DemoScenePresentation.anchorView, let window = anchor.window else { return }
        let localPoint = NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY)
        let windowPoint = anchor.convert(localPoint, to: nil)
        guard let event = NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
        ), let menu = anchor.menu(for: event) else {
            return
        }
        NSMenu.popUpContextMenu(menu, with: event, for: anchor)
    }

    @discardableResult
    func createManualShelf(
        edge: ScreenEdge? = nil,
        near location: NSPoint? = nil,
        initialItems: [ShelfItem] = []
    ) -> ShelfInstance? {
        let anchor = location ?? NSEvent.mouseLocation
        guard let screen = DisplayGeometry.screen(containing: anchor) ?? NSScreen.screens.first else {
            return nil
        }
        let targetEdge = edge ?? lastEdgeUsed
        lastEdgeUsed = targetEdge

        let shelf = createAndPresentShelf(
            edge: targetEdge,
            preferredCenterY: screen.visibleFrame.midY,
            on: screen,
            temporaryForDrag: false
        )
        if !initialItems.isEmpty {
            let prepared = prepareItemsForShelf(initialItems, targetShelf: shelf)
            shelf.store.addMany(prepared)
        }
        shelf.markActive()
        return shelf
    }

    /// Snapshots active shelves for pure `ExternalShelfTargetPolicy` target routing and queries.
    func shelfLookupDescriptors() -> [ShelfLookupDescriptor] {
        shelves.map { shelf in
            ShelfLookupDescriptor(
                id: shelf.id,
                displayTitle: shelf.store.displayTitle,
                isVisible: shelf.isVisible,
                isManuallyHidden: shelf.isManuallyHidden,
                isSuppressedByFullscreenBlacklist: shelf.isSuppressedByFullscreenBlacklist,
                isDismissing: shelf.isDismissing,
                isAutoHidden: shelf.isAutoHidden,
                lastActiveAt: shelf.lastActiveAt,
                itemCount: shelf.store.items.count
            )
        }
    }

    /// Unified external ingestion entry point shared by Finder selection hotkey, macOS Services,
    /// and Shortcuts `AppIntents`. Preserves staged-file ownership, `ShelfStore.addMany`
    /// deduplication, and single-temporary-empty-shelf invariants.
    @discardableResult
    func ingestExternalItems(
        _ items: [ShelfItem],
        preferredShelfName: String? = nil,
        targetMode: ExternalShelfTargetMode = .matchNamedOrMostRecentVisibleOrCreate
    ) -> ExternalIngestionResult? {
        guard !items.isEmpty else { return nil }

        let resolution = ExternalShelfTargetPolicy.resolveIngestionTarget(
            preferredShelfName: preferredShelfName,
            targetMode: targetMode,
            shelves: shelfLookupDescriptors()
        )

        switch resolution {
        case .existingShelf(let targetID, _):
            guard let shelf = shelves.first(where: { $0.id == targetID && !$0.isDismissing }) else {
                return createShelfForExternalItems(items, requestedCustomTitle: ExternalShelfTargetPolicy.normalizedShelfName(preferredShelfName))
            }

            dismissTemporaryEmptyShelves(keepingID: shelf.id)
            shelf.pendingDropGraceTask?.cancel()
            shelf.pendingDropGraceTask = nil
            shelf.openedTemporarilyForDrag = false
            shelf.supportsPullAwayRetraction = false
            shelf.temporaryTriggerAnchor = nil
            shelf.hasEnteredTemporaryShelf = false

            let prepared = prepareItemsForShelf(items, targetShelf: shelf)
            let beforeCount = shelf.store.items.count
            shelf.store.addMany(prepared)
            let addedCount = max(0, shelf.store.items.count - beforeCount)
            let duplicateCount = max(0, prepared.count - addedCount)

            shelf.markActive()

            if shelf.isManuallyHidden {
                unhideShelfManually(id: shelf.id, animated: true)
            } else if !shelf.isVisible && !shelf.isSuppressedByFullscreenBlacklist {
                presentExistingShelf(shelf)
            } else if shelf.isAutoHidden && !shelf.isSuppressedByFullscreenBlacklist {
                revealShelfFromAutoHide(shelf)
                scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
            } else if shelf.isVisible && !shelf.isSuppressedByFullscreenBlacklist {
                shelf.panel.prepareForShow()
                shelf.panel.orderFrontRegardless()
                scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
            }

            return ExternalIngestionResult(
                shelf: shelf,
                addedCount: addedCount,
                duplicateCount: duplicateCount,
                createdNewShelf: false
            )

        case .createNewShelf(let requestedCustomTitle):
            return createShelfForExternalItems(items, requestedCustomTitle: requestedCustomTitle)
        }
    }

    /// Reads existing file-backed items for `GetShelfItemsIntent` from the matching named shelf
    /// (case-insensitive trimmed match) or across all open shelves when `shelfName` is omitted.
    func fileItemsForIntent(shelfName: String?) -> ShelfFileQueryResult {
        let descriptors = shelfLookupDescriptors()
        let openCount = descriptors.filter { !$0.isDismissing }.count
        let targetIDs = ExternalShelfTargetPolicy.resolveQueryShelfIDs(
            shelfName: shelfName,
            in: descriptors
        )
        let shelvesByID = Dictionary(uniqueKeysWithValues: shelves.map { ($0.id, $0) })

        var candidates: [ShelfFileExportCandidate] = []
        var matchedTitle: String?
        let hasRequestedName = ExternalShelfTargetPolicy.normalizedShelfName(shelfName) != nil

        for id in targetIDs {
            guard let shelf = shelvesByID[id] else { continue }
            if hasRequestedName && matchedTitle == nil {
                matchedTitle = shelf.store.displayTitle
            }
            for item in shelf.store.items {
                candidates.append(
                    ShelfFileExportCandidate(
                        fileURL: item.fileURL,
                        displayName: item.displayName
                    )
                )
            }
        }

        let fileURLs = AppIntentsPolicy.filterExistingFileURLs(from: candidates)
        return ShelfFileQueryResult(
            fileURLs: fileURLs,
            matchedShelfTitle: matchedTitle,
            openShelfCount: openCount
        )
    }

    private func createShelfForExternalItems(
        _ items: [ShelfItem],
        requestedCustomTitle: String?
    ) -> ExternalIngestionResult? {
        dismissTemporaryEmptyShelves(keepingID: nil)
        guard let shelf = createManualShelf(initialItems: items) else {
            return nil
        }
        guard !shelf.store.items.isEmpty else {
            closeShelf(id: shelf.id, animated: false)
            return nil
        }
        if let requestedCustomTitle {
            shelf.store.setCustomTitle(requestedCustomTitle)
        }
        shelf.markActive()
        let addedCount = shelf.store.items.count
        let duplicateCount = max(0, items.count - addedCount)
        return ExternalIngestionResult(
            shelf: shelf,
            addedCount: addedCount,
            duplicateCount: duplicateCount,
            createdNewShelf: true
        )
    }

    private func prepareItemsForShelf(
        _ items: [ShelfItem],
        targetShelf: ShelfInstance
    ) -> [ShelfItem] {
        items.compactMap { item in
            guard let fileURL = item.fileURL else { return item }
            let adopted = PasteboardHandler.adoptStagedFileIfNeeded(
                fileURL,
                into: targetShelf.store.stagingDirectory,
                stagingRoot: stagingRoot
            )
            if adopted.isTemporaryCopy {
                if adopted.url == fileURL && item.isTemporaryCopy {
                    return item
                }
                return ShelfItem.fromFileURL(adopted.url, isTemporaryCopy: true)
            }
            // A failed adoption must not retain an IntentFile that expires after perform().
            return item.isTemporaryCopy ? nil : item
        }
    }

    func createShelfFromClipboard(from pasteboard: NSPasteboard = .general) {
        let hasCandidateContent = PasteboardHandler.canAccept(pasteboard)
            || pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
        guard hasCandidateContent else { return }

        guard let shelf = createManualShelf() else { return }
        let shelfID = shelf.id

        let accepted = PasteboardHandler.extractItems(
            from: pasteboard,
            stagingDirectory: shelf.store.stagingDirectory,
            stagingRoot: shelf.store.stagingRoot
        ) { [weak self, weak shelf] items in
            guard let self else {
                ShelfStore.purgeOrphanedTemporaryFiles(in: items)
                return
            }
            guard let shelf, self.shelves.contains(where: { $0.id == shelfID }) else {
                ShelfStore.purgeOrphanedTemporaryFiles(in: items)
                return
            }
            if !items.isEmpty {
                shelf.store.addMany(items)
            } else if shelf.store.items.isEmpty {
                self.closeShelf(id: shelfID)
            }
        }

        if !accepted && shelf.store.items.isEmpty {
            closeShelf(id: shelfID, animated: false)
        }
    }

    func showAllShelves() {
        refreshSuppressedDisplayIDs()
        for shelf in shelves where !shelf.isDismissing {
            let isSuppressed = isDisplaySuppressed(for: shelf)
            let result = ShelfVisibilityTransition.manualUnhide(
                from: shelf.visibilityState,
                isDisplaySuppressed: isSuppressed
            )
            shelf.isManuallyHidden = result.nextState.isManuallyHidden
            shelf.isSuppressedByFullscreenBlacklist = result.nextState.isSuppressedByFullscreenBlacklist
            if !result.nextState.shouldBeVisible {
                if shelf.isVisible { hideShelfForVisibilityChange(shelf, animated: true) }
            } else if result.action == .slideInFromEdge || !shelf.isVisible {
                presentExistingShelf(shelf)
            }
        }
    }

    func hideAllShelves() {
        FilenameTooltipController.shared.hide()
        for shelf in shelves where !shelf.isDismissing {
            let shouldRemove = ShelfAutoCloseStateMachine.evaluate(
                itemCount: shelf.store.items.count,
                isPinned: shelf.store.isPinned,
                autoCloseWhenEmptyEnabled: true,
                isTemporaryForDrag: false
            ) == .dismissShelf
            if shouldRemove {
                hideShelfAnimated(shelf, removeAfterHide: true)
            } else {
                hideShelfManually(id: shelf.id)
            }
        }
    }

    func hideShelfManually(id: UUID, animated: Bool = true) {
        guard let shelf = shelves.first(where: { $0.id == id && !$0.isDismissing }) else { return }
        let result = ShelfVisibilityTransition.manualHide(from: shelf.visibilityState)
        shelf.isManuallyHidden = result.nextState.isManuallyHidden
        if result.action == .slideOutAndHide || shelf.isVisible {
            hideShelfForVisibilityChange(shelf, animated: animated)
        }
    }

    func unhideShelfManually(id: UUID, animated: Bool = true) {
        guard let shelf = shelves.first(where: { $0.id == id && !$0.isDismissing }) else { return }
        refreshSuppressedDisplayIDs()
        let isSuppressed = isDisplaySuppressed(for: shelf)
        let result = ShelfVisibilityTransition.manualUnhide(
            from: shelf.visibilityState,
            isDisplaySuppressed: isSuppressed
        )
        shelf.isManuallyHidden = result.nextState.isManuallyHidden
        shelf.isSuppressedByFullscreenBlacklist = result.nextState.isSuppressedByFullscreenBlacklist
        if result.action == .slideInFromEdge {
            shelf.isAutoHidden = false
            slideInShelfFromEdge(shelf, animated: animated, scheduleAutoHideAfterReveal: true)
        }
    }

    func unhideAllManuallyHiddenShelves(animated: Bool = true) {
        refreshSuppressedDisplayIDs()
        for shelf in shelves where shelf.isManuallyHidden && !shelf.isDismissing {
            let isSuppressed = isDisplaySuppressed(for: shelf)
            let result = ShelfVisibilityTransition.manualUnhide(
                from: shelf.visibilityState,
                isDisplaySuppressed: isSuppressed
            )
            shelf.isManuallyHidden = result.nextState.isManuallyHidden
            shelf.isSuppressedByFullscreenBlacklist = result.nextState.isSuppressedByFullscreenBlacklist
            if result.action == .slideInFromEdge {
                shelf.isAutoHidden = false
                slideInShelfFromEdge(shelf, animated: animated, scheduleAutoHideAfterReveal: true)
            }
        }
    }

    func clearAndCloseAllShelves() {
        FilenameTooltipController.shared.hide()
        let copy = shelves
        let snapshots = copy.compactMap { makeClosedShelfSnapshot(from: $0) }
        if !snapshots.isEmpty {
            recordClosedShelvesUndo(snapshots)
        }
        for shelf in copy {
            shelf.store.purgeUndoHistory()
            shelf.store.clearAll(recordUndo: false)
            closeShelf(id: shelf.id)
        }
    }

    @discardableResult
    func undoClearShelves(now: Date = Date(), animateIn: Bool = true) -> [ShelfInstance] {
        guard let undoSnapshot = closedShelvesUndoBuffer.popLatestForUndo(now: now) else {
            rescheduleClosedShelvesUndoExpirationTask(relativeTo: now)
            return []
        }
        rescheduleClosedShelvesUndoExpirationTask(relativeTo: now)

        // Release closed-shelf tombstone protection for the popped snapshot; surviving items are
        // handed straight back to the restored shelves and any unrecoverable temp copies cleaned up.
        ShelfStore.unregisterProtectedTombstoneFiles(undoSnapshot.tombstonedTemporaryFiles)

        var restoredShelves: [ShelfInstance] = []
        var unrecoverableTempFiles: [TombstonedTemporaryFile] = []

        for closed in undoSnapshot.shelves {
            var survivingItems: [ShelfItem] = []
            for item in closed.items {
                if let fileURL = item.fileURL, !FileManager.default.fileExists(atPath: fileURL.path) {
                    if let tempURL = item.temporaryFileURL {
                        unrecoverableTempFiles.append(
                            TombstonedTemporaryFile(
                                fileURL: tempURL,
                                shelfStagingDirectory: closed.sourceStagingDirectory
                            )
                        )
                    }
                    continue
                }
                survivingItems.append(item)
            }

            guard !survivingItems.isEmpty else {
                unrecoverableTempFiles.append(contentsOf: closed.tombstonedTemporaryFiles)
                continue
            }

            guard let screen = resolveScreen(forDisplayID: closed.displayID, fallbackFrame: closed.expandedFrame) else {
                unrecoverableTempFiles.append(contentsOf: closed.tombstonedTemporaryFiles)
                continue
            }

            let restored = restoreClosedShelf(
                closed,
                survivingItems: survivingItems,
                on: screen,
                animateIn: animateIn
            )
            restoredShelves.append(restored)
        }

        if !unrecoverableTempFiles.isEmpty {
            ShelfStore.deleteTombstonedTemporaryFiles(unrecoverableTempFiles)
        }

        return restoredShelves
    }

    private func recordClosedShelvesUndo(
        _ snapshots: [ClosedShelfSnapshot],
        now: Date = Date(),
        synchronousCleanup: Bool = false
    ) {
        // Protect the incoming snapshot before push expires or evicts older references.
        ShelfStore.registerProtectedTombstoneFiles(snapshots.flatMap(\.tombstonedTemporaryFiles))
        closedShelvesUndoBuffer.push(shelves: snapshots, now: now, synchronousCleanup: synchronousCleanup)
        rescheduleClosedShelvesUndoExpirationTask(relativeTo: now)
    }

    private func rescheduleClosedShelvesUndoExpirationTask(relativeTo referenceNow: Date = Date()) {
        closedShelvesUndoExpirationTask?.cancel()
        closedShelvesUndoExpirationTask = nil
        guard let nextExpiration = closedShelvesUndoBuffer.nextExpirationDate else { return }
        let delay = max(0.05, nextExpiration.timeIntervalSince(referenceNow))
        closedShelvesUndoExpirationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.closedShelvesUndoExpirationTask = nil
            _ = self.closedShelvesUndoBuffer.purgeExpired()
            self.rescheduleClosedShelvesUndoExpirationTask()
        }
    }

    private func displayID(for screen: NSScreen?) -> Int? {
        guard let screen else { return nil }
        let liveScreens = NSScreen.screens
        guard let index = liveScreens.firstIndex(of: screen) else { return nil }
        let descriptors = DisplayGeometry.descriptors(from: liveScreens)
        guard descriptors.indices.contains(index) else { return nil }
        return descriptors[index].id
    }

    private func resolveScreen(forDisplayID displayID: Int?, fallbackFrame: NSRect) -> NSScreen? {
        let liveScreens = NSScreen.screens
        if let displayID {
            let descriptors = DisplayGeometry.descriptors(from: liveScreens)
            if let index = descriptors.firstIndex(where: { $0.id == displayID }),
               liveScreens.indices.contains(index) {
                return liveScreens[index]
            }
        }
        let center = NSPoint(x: fallbackFrame.midX, y: fallbackFrame.midY)
        return DisplayGeometry.screen(containing: center, in: liveScreens) ?? liveScreens.first
    }

    private func makeClosedShelfSnapshot(
        from shelf: ShelfInstance,
        overrideItems: [ShelfItem]? = nil,
        overrideTombstonedFiles: [TombstonedTemporaryFile]? = nil
    ) -> ClosedShelfSnapshot? {
        let itemsToCapture = overrideItems ?? shelf.store.items
        guard !itemsToCapture.isEmpty else { return nil }
        let screen = resolveScreen(for: shelf)
        return ClosedShelfSnapshot(
            id: shelf.id,
            shelfNumber: shelf.store.shelfNumber,
            customTitle: shelf.store.customTitle,
            colorVariation: shelf.store.colorVariation,
            assignedRandomTheme: shelf.store.assignedRandomTheme,
            isPinned: shelf.store.isPinned,
            isAutoHidden: shelf.isAutoHidden,
            isDockedToEdge: shelf.isDockedToEdge,
            dockedEdge: shelf.dockedEdge,
            displayID: displayID(for: screen),
            expandedFrame: shelf.expandedFrame,
            items: itemsToCapture,
            sourceStagingDirectory: shelf.store.stagingDirectory,
            tombstonedTemporaryFiles: overrideTombstonedFiles
        )
    }

    func focusOrToggleShelf(id: UUID) {
        guard let shelf = shelves.first(where: { $0.id == id && !$0.isDismissing }) else { return }
        if shelf.isManuallyHidden {
            unhideShelfManually(id: shelf.id)
        } else if shelf.isSuppressedByFullscreenBlacklist {
            return
        } else if shelf.isVisible {
            shelf.markActive()
            shelf.pendingDropGraceTask?.cancel()
            shelf.pendingDropGraceTask = nil
            shelf.pendingAutoHideTask?.cancel()
            shelf.pendingAutoHideTask = nil
            shelf.isDismissing = false
            shelf.visibilityGeneration &+= 1
            shelf.panel.prepareForShow()
            shelf.panel.orderFrontRegardless()
            if shelf.isAutoHidden {
                revealShelfFromAutoHide(shelf)
            } else {
                if shelf.panel.frame != shelf.expandedFrame || shelf.panel.alphaValue < 0.99 {
                    shelf.panel.animatePanelFrame(
                        to: shelf.expandedFrame,
                        alpha: 1.0,
                        perceptualDuration: 0.28,
                        bounce: 0.0
                    )
                } else {
                    shelf.panel.alphaValue = 1.0
                }
            }
            scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
        } else {
            presentExistingShelf(shelf)
        }
    }

    func closeShelf(id: UUID, animated: Bool = true) {
        guard let shelf = shelves.first(where: { $0.id == id }) else { return }
        hideShelfAnimated(shelf, removeAfterHide: true, animated: animated)
    }

    func openSettings(activateForDemo: Bool = false) {
        if settingsWindow == nil {
            settingsWindow = SettingsWindow()
        }
        settingsWindow?.appearance = AppSettings.shared.shelfTheme.nsAppearance
        let screen = DisplayGeometry.screen(containing: NSEvent.mouseLocation) ?? NSScreen.screens.first
        if let screen {
            settingsWindow?.showCentered(on: screen)
        }
        if activateForDemo, let settingsWindow {
            NSApp.activate()
            settingsWindow.allowsKeyStatus = true
            settingsWindow.makeKey()
        }
    }

    func showQuickLook(
        items: [ShelfItem],
        forShelfID shelfID: UUID,
        toggle: Bool = false,
        toggleIfSameItem: Bool = false
    ) {
        guard let shelf = shelves.first(where: { $0.id == shelfID }),
              shelf.isVisible,
              !shelf.isAutoHidden else {
            return
        }
        guard !items.isEmpty else { return }

        if toggleIfSameItem,
           ShelfQuickLookController.shared.isPreviewingOrExporting(
               shelfID: shelf.id,
               itemIDs: items.map(\.id)
           ) {
            ShelfQuickLookController.shared.closePanel(restoreShelfFocus: false)
            return
        }

        let navigateHandler: (UUID, Int) -> [ShelfItem]? = { [weak self] targetShelfID, delta in
            guard let self,
                  let targetShelf = self.shelves.first(where: { $0.id == targetShelfID }) else {
                return nil
            }
            return targetShelf.store.moveSelection(by: delta)
        }

        let endedHandler: (UUID) -> Void = { [weak self] endedShelfID in
            guard let self,
                  let endedShelf = self.shelves.first(where: { $0.id == endedShelfID }) else {
                return
            }
            if !self.isPointInShelfOrEdgeGutter(NSEvent.mouseLocation, shelf: endedShelf) {
                endedShelf.isHovered = false
                self.scheduleAutoHideIfEligible(endedShelf, delay: Constants.Shelf.peekDelay)
            }
        }

        if toggle {
            ShelfQuickLookController.shared.togglePreview(
                items: items,
                forShelfID: shelf.id,
                stagingRoot: shelf.store.stagingRoot,
                sourceWindow: shelf.panel,
                onNavigateSelection: navigateHandler,
                onSessionEnded: endedHandler
            )
        } else {
            ShelfQuickLookController.shared.showPreview(
                items: items,
                forShelfID: shelf.id,
                stagingRoot: shelf.store.stagingRoot,
                sourceWindow: shelf.panel,
                onNavigateSelection: navigateHandler,
                onSessionEnded: endedHandler
            )
        }
    }

    // MARK: - Smooth Space Transitions, Per-Display Full-Screen Blacklist & Auto Hide

    func handleActiveSpaceDidChange() {
        FilenameTooltipController.shared.hide()
        spaceSettleWorkItem?.cancel()
        spaceSettleWorkItem = nil

        if !DemoModeConfiguration.current.isEnabled {
            refreshSuppressedDisplayIDs()
        }

        let hideMode = AppSettings.shared.shelfHideBehaviorMode
        let pointerIdle = (NSEvent.pressedMouseButtons == 0)

        for shelf in shelves where !shelf.isDismissing {
            let isSuppressed = DemoModeConfiguration.current.isEnabled ? false : isDisplaySuppressed(for: shelf)
            let result = ShelfVisibilityTransition.spaceChanged(
                from: shelf.visibilityState,
                mode: hideMode,
                isDisplaySuppressed: isSuppressed
            )
            shelf.isManuallyHidden = result.nextState.isManuallyHidden
            shelf.isSuppressedByFullscreenBlacklist = result.nextState.isSuppressedByFullscreenBlacklist

            switch result.action {
            case .slideOutAndHide:
                hideShelfForVisibilityChange(shelf, animated: true)

            case .slideInFromEdge:
                slideInShelfFromEdge(
                    shelf,
                    animated: true,
                    scheduleAutoHideAfterReveal: !shelf.isAutoHidden
                )

            case .replaySpaceSlideIn:
                shelf.panel.ensureSpacesCollectionBehavior()
                let canReplayEdgeSlide = pointerIdle
                    && shelf.isVisible
                    && shelf.isDockedToEdge
                    && !shelf.isManuallyMoving
                    && !shelf.store.isRenaming
                    && !shelf.panel.isRenamingShelf
                    && !shelf.isDragHovered
                    && !shelf.isDropTargeted
                    && SelfDragState.sourceShelfID != shelf.id
                    && !ShelfQuickLookController.shared.isPreviewing(shelfID: shelf.id)
                    && !ShelfSharingCoordinator.shared.isInteractionActive(forShelfID: shelf.id)
                    && !activeFilingPanelShelfIDs.contains(shelf.id)

                if canReplayEdgeSlide {
                    slideInShelfFromEdge(shelf, animated: true, scheduleAutoHideAfterReveal: false)
                    // Switching Virtual Desktops (Spaces) frequently swallows AppKit `mouseExited`
                    // events for `.canJoinAllSpaces` panels; reset stale hover and auto-hide cleanly.
                    if AppSettings.shared.autoHideEnabled,
                       !shelf.isAutoHidden,
                       !shelf.openedTemporarilyForDrag {
                        shelf.isHovered = false
                        scheduleAutoHideIfEligible(shelf, delay: 0.45, ignorePointerPosition: true)
                    }
                }

            case .noChange:
                if shelf.isVisible {
                    shelf.panel.ensureSpacesCollectionBehavior()
                }
            }
        }

        updateAutoHideWatchdog()

        // Re-check once after WindowServer settles the new Space so full-screen windows that
        // appear a frame after `activeSpaceDidChangeNotification` are caught immediately without
        // double-animating shelves whose suppression state did not change.
        guard !DemoModeConfiguration.current.isEnabled else { return }
        let settleWork = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.spaceSettleWorkItem = nil
                self.reconcileFullscreenBlacklistSuppression(animated: true)
            }
        }
        spaceSettleWorkItem = settleWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: settleWork)
    }

    private func handleWorkspaceApplicationActivated() {
        guard !DemoModeConfiguration.current.isEnabled else { return }
        reconcileFullscreenBlacklistSuppression(animated: true)

        blacklistFollowUpWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.blacklistFollowUpWorkItem = nil
                self.reconcileFullscreenBlacklistSuppression(animated: true)
            }
        }
        blacklistFollowUpWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    func reconcileFullscreenBlacklistSuppression(
        blacklistOverride: [String]? = nil,
        animated: Bool = true
    ) {
        guard !DemoModeConfiguration.current.isEnabled else { return }
        refreshSuppressedDisplayIDs(blacklistOverride: blacklistOverride)

        for shelf in shelves where !shelf.isDismissing {
            let isSuppressed = isDisplaySuppressed(for: shelf)
            let result = ShelfVisibilityTransition.blacklistEvaluated(
                from: shelf.visibilityState,
                isDisplaySuppressed: isSuppressed
            )
            shelf.isSuppressedByFullscreenBlacklist = result.nextState.isSuppressedByFullscreenBlacklist

            switch result.action {
            case .slideOutAndHide:
                hideShelfForVisibilityChange(shelf, animated: animated)
            case .slideInFromEdge:
                slideInShelfFromEdge(
                    shelf,
                    animated: animated,
                    scheduleAutoHideAfterReveal: !shelf.isAutoHidden
                )
            case .replaySpaceSlideIn, .noChange:
                break
            }
        }
        updateAutoHideWatchdog()
    }

    private func refreshSuppressedDisplayIDs(blacklistOverride: [String]? = nil) {
        let blacklist = blacklistOverride ?? AppSettings.shared.fullscreenBlacklistBundleIDs
        let updated: Set<Int>
        if blacklist.isEmpty {
            updated = []
        } else {
            let windows = captureOnScreenWindowSnapshots()
            let displays = currentDisplayScreenMetrics()
            updated = FullscreenAppBlacklistPolicy.suppressedDisplayIDs(
                windows: windows,
                displays: displays,
                blacklistedBundleIDs: blacklist
            )
        }
        if updated != suppressedDisplayIDs {
            suppressedDisplayIDs = updated
            triggerEngine.notifySuppressedDisplaysChanged(updated)
        }
    }

    private func isDisplaySuppressed(for screen: NSScreen?) -> Bool {
        guard let id = displayID(for: screen) else { return false }
        return suppressedDisplayIDs.contains(id)
    }

    private func isDisplaySuppressed(for shelf: ShelfInstance) -> Bool {
        isDisplaySuppressed(for: resolveScreen(for: shelf))
    }

    private func currentDisplayScreenMetrics() -> [DisplayScreenMetrics] {
        let screens = NSScreen.screens
        let descriptors = DisplayGeometry.descriptors(from: screens)
        return zip(screens, descriptors).map { screen, descriptor in
            DisplayScreenMetrics(
                descriptor: descriptor,
                safeAreaTopInset: screen.safeAreaInsets.top
            )
        }
    }

    /// Queries on-screen layer-0 windows using only `kCGWindowOwnerPID` →
    /// `NSRunningApplication.bundleIdentifier`, `kCGWindowLayer`, `kCGWindowBounds`, and
    /// `kCGWindowAlpha` (zero Screen Recording permission; never reads window titles).
    private func captureOnScreenWindowSnapshots() -> [OnScreenWindowSnapshot] {
        guard let rawInfo = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var bundleIDByPID: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            if let bundleID = app.bundleIdentifier, !bundleID.isEmpty {
                bundleIDByPID[app.processIdentifier] = bundleID
            }
        }

        let layerKey = kCGWindowLayer as String
        let ownerPIDKey = kCGWindowOwnerPID as String
        let boundsKey = kCGWindowBounds as String
        let alphaKey = kCGWindowAlpha as String

        var snapshots: [OnScreenWindowSnapshot] = []
        snapshots.reserveCapacity(rawInfo.count)

        for entry in rawInfo {
            let layer = (entry[layerKey] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }

            let alpha = (entry[alphaKey] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }

            guard let pidNumber = entry[ownerPIDKey] as? NSNumber else { continue }
            let pid = pid_t(pidNumber.int32Value)
            let bundleID = bundleIDByPID[pid]
                ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            guard let bundleID, !bundleID.isEmpty else { continue }

            guard let rawBounds = entry[boundsKey] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: rawBounds as CFDictionary),
                  quartzBounds.width > 0,
                  quartzBounds.height > 0 else {
                continue
            }

            snapshots.append(
                OnScreenWindowSnapshot(
                    bundleIdentifier: bundleID,
                    layer: layer,
                    quartzBounds: quartzBounds,
                    alpha: alpha
                )
            )
        }

        return snapshots
    }

    func reconcileAutoHideForExpandedShelves(delay: TimeInterval? = nil) {
        guard AppSettings.shared.autoHideEnabled else {
            updateAutoHideWatchdog()
            return
        }
        guard NSEvent.pressedMouseButtons == 0 else { return }

        let resolvedDelay = delay ?? Constants.Shelf.peekDelay
        let cursor = NSEvent.mouseLocation
        for shelf in shelves {
            guard shelf.isVisible,
                  shelf.isDockedToEdge,
                  !shelf.isAutoHidden,
                  !shelf.isManuallyMoving,
                  !shelf.store.isRenaming,
                  !shelf.panel.isRenamingShelf,
                  !shelf.openedTemporarilyForDrag,
                  !shelf.isDragHovered,
                  !shelf.isDropTargeted,
                  SelfDragState.sourceShelfID != shelf.id,
                  !ShelfQuickLookController.shared.isPreviewing(shelfID: shelf.id),
                  !ShelfSharingCoordinator.shared.isInteractionActive(forShelfID: shelf.id),
                  !activeFilingPanelShelfIDs.contains(shelf.id) else {
                continue
            }

            if !isPointInShelfOrEdgeGutter(cursor, shelf: shelf) {
                shelf.isHovered = false
                if shelf.pendingAutoHideTask == nil {
                    scheduleAutoHideIfEligible(shelf, delay: resolvedDelay)
                }
            }
        }
        updateAutoHideWatchdog()
    }

    private func updateAutoHideWatchdog() {
        let needsWatchdog = AppSettings.shared.autoHideEnabled && shelves.contains {
            $0.isVisible
                && $0.isDockedToEdge
                && !$0.isAutoHidden
                && !$0.isManuallyHidden
                && !$0.isSuppressedByFullscreenBlacklist
        }

        if needsWatchdog {
            guard autoHideWatchdogTimer == nil else { return }
            let timer = Timer(timeInterval: 0.40, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reconcileAutoHideForExpandedShelves(delay: Constants.Shelf.peekDelay)
                }
            }
            timer.tolerance = 0.15
            RunLoop.main.add(timer, forMode: .common)
            autoHideWatchdogTimer = timer
        } else {
            autoHideWatchdogTimer?.invalidate()
            autoHideWatchdogTimer = nil
        }
    }

    private func handleAutoHidePreferenceChanged(enabled: Bool) {
        for shelf in shelves where shelf.isVisible && !shelf.isManuallyHidden && !shelf.isSuppressedByFullscreenBlacklist {
            if enabled {
                if !isPointInShelfOrEdgeGutter(NSEvent.mouseLocation, shelf: shelf) {
                    shelf.isHovered = false
                }
                scheduleAutoHideIfEligible(shelf, delay: 0.15)
            } else {
                revealShelfFromAutoHide(shelf)
            }
        }
        updateAutoHideWatchdog()
    }

    func handleScreenParametersDidChange() {
        hideSnapPreview()
        for shelf in shelves {
            guard let screen = resolveScreen(for: shelf) else { continue }
            shelf.dockedScreen = screen
            let clampedExpanded = DisplayGeometry.clampShelfFrame(
                shelf.expandedFrame,
                toVisibleFrame: screen.visibleFrame,
                margin: Constants.Shelf.edgeMargin
            )
            shelf.expandedFrame = clampedExpanded

            guard shelf.isVisible,
                  !shelf.isManuallyMoving,
                  !shelf.isManuallyHidden,
                  !shelf.isSuppressedByFullscreenBlacklist else {
                continue
            }
            shelf.panel.ensureSpacesCollectionBehavior()
            let targetFrame: NSRect
            if shelf.isAutoHidden {
                targetFrame = ShelfLayoutSolver.autoHideFrame(
                    from: clampedExpanded,
                    edge: shelf.dockedEdge,
                    screenFrame: screen.frame,
                    visibleWidth: currentAutoHideVisibleWidth()
                )
            } else {
                targetFrame = clampedExpanded
            }
            if shelf.panel.frame != targetFrame {
                shelf.panel.setFrame(targetFrame, display: true)
            }
        }
        reconcileFullscreenBlacklistSuppression()
    }

    private func resolveScreen(for shelf: ShelfInstance) -> NSScreen? {
        let liveScreens = NSScreen.screens
        if let docked = shelf.dockedScreen, liveScreens.contains(docked) {
            return docked
        }
        let center = NSPoint(x: shelf.expandedFrame.midX, y: shelf.expandedFrame.midY)
        return DisplayGeometry.screen(containing: center, in: liveScreens) ?? liveScreens.first
    }

    func refreshAutoHiddenShelfFrames(style: AutoHideTabStyle? = nil) {
        let resolvedStyle = style ?? AppSettings.shared.autoHideTabStyle
        let visibleWidth = Constants.Shelf.autoHideVisibleWidth(style: resolvedStyle)
        for shelf in shelves where shelf.isVisible && shelf.isAutoHidden && !shelf.isManuallyHidden && !shelf.isSuppressedByFullscreenBlacklist {
            guard let screen = resolveScreen(for: shelf) else {
                continue
            }
            let updatedFrame = ShelfLayoutSolver.autoHideFrame(
                from: shelf.expandedFrame,
                edge: shelf.dockedEdge,
                screenFrame: screen.frame,
                visibleWidth: visibleWidth
            )
            shelf.panel.animatePanelFrame(
                to: updatedFrame,
                perceptualDuration: 0.30,
                bounce: 0.0
            )
        }
    }

    private func isPointInShelfOrEdgeGutter(_ point: NSPoint, shelf: ShelfInstance) -> Bool {
        let frame = shelf.panel.frame
        if frame.insetBy(dx: -2, dy: -2).contains(point) {
            return true
        }
        // Include the thin outer margin between the shelf and the exact monitor border so
        // parking the mouse right against the screen edge after un-hiding never causes bounce.
        guard let screen = resolveScreen(for: shelf) else { return false }
        let inVerticalSpan = point.y >= frame.minY - 2 && point.y <= frame.maxY + 2
        guard inVerticalSpan else { return false }
        switch shelf.dockedEdge {
        case .left:
            return point.x >= screen.frame.minX && point.x <= frame.maxX + 2
        case .right:
            return point.x >= frame.minX - 2 && point.x <= screen.frame.maxX
        }
    }

    private func handleShelfHoverChanged(_ shelf: ShelfInstance, isHovering: Bool) {
        if isHovering {
            shelf.isHovered = true
            revealShelfFromAutoHide(shelf)
        } else {
            // If the pointer is still in the thin outer edge gutter next to the shelf, keep it open!
            if !shelf.isAutoHidden && isPointInShelfOrEdgeGutter(NSEvent.mouseLocation, shelf: shelf) {
                shelf.isHovered = true
                updateAutoHideWatchdog()
                return
            }
            shelf.isHovered = false
            if !shelf.isManuallyMoving {
                scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.peekDelay)
            }
        }
    }

    private func handleShelfDragHoverChanged(_ shelf: ShelfInstance, isDragHovering: Bool) {
        shelf.isDragHovered = isDragHovering
        if isDragHovering {
            if shelf.openedTemporarilyForDrag {
                shelf.hasEnteredTemporaryShelf = true
            }
            revealShelfFromAutoHide(shelf)
        } else {
            scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.peekDelay)
        }
    }

    func revealShelfFromAutoHide(id: UUID) {
        guard let shelf = shelves.first(where: { $0.id == id && !$0.isDismissing }) else { return }
        revealShelfFromAutoHide(shelf)
    }

    /// Executes right-click `Copy to…` / `Move to…` into `destinationURL` while recording the folder
    /// into MRU recent filing folders.
    func fileItemsFromContextMenu(
        shelfID: UUID,
        targetItemIDs: Set<UUID>,
        to destinationURL: URL,
        operation: ShelfFilingOperation
    ) {
        guard !targetItemIDs.isEmpty else { return }
        AppSettings.shared.recordRecentFilingFolder(destinationURL)
        guard let shelf = shelves.first(where: { $0.id == shelfID && !$0.isDismissing }) else { return }
        shelf.store.fileItemsAsync(
            ids: targetItemIDs,
            to: destinationURL,
            operation: operation
        )
    }

    /// Presents a directory-only `NSOpenPanel` cleanly above floating shelves while keeping
    /// Auto-Hide paused until the user picks a folder or cancels.
    func presentFilingFolderPicker(
        forShelfID shelfID: UUID,
        targetItemIDs: Set<UUID>,
        operation: ShelfFilingOperation
    ) {
        guard !targetItemIDs.isEmpty,
              let shelf = shelves.first(where: { $0.id == shelfID && !$0.isDismissing }) else {
            return
        }
        activeFilingPanelShelfIDs.insert(shelfID)
        shelf.pendingAutoHideTask?.cancel()
        shelf.pendingAutoHideTask = nil

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            panel.prompt = (operation == .move) ? "Move Here" : "Copy Here"
            let noun = targetItemIDs.count == 1 ? "item" : "\(targetItemIDs.count) items"
            panel.message = (operation == .move)
                ? "Choose a destination folder to move \(noun)."
                : "Choose a destination folder to copy \(noun)."

            NSApp.activate()
            panel.begin { [weak self] response in
                guard let self else { return }
                self.activeFilingPanelShelfIDs.remove(shelfID)
                if response == .OK, let folderURL = panel.url {
                    self.fileItemsFromContextMenu(
                        shelfID: shelfID,
                        targetItemIDs: targetItemIDs,
                        to: folderURL,
                        operation: operation
                    )
                }
                self.reconcileAutoHideForExpandedShelves()
            }
        }
    }

    func revealShelfFromAutoHide(_ shelf: ShelfInstance) {
        shelf.pendingAutoHideTask?.cancel()
        shelf.pendingAutoHideTask = nil
        shelf.markActive()

        guard shelf.isAutoHidden else { return }
        shelf.isAutoHidden = false

        let targetFrame = shelf.expandedFrame
        // Native critically damped spring so the shelf blooms smoothly out of the edge tab
        // into its full width with zero overshoot beyond `screen.frame`.
        shelf.panel.animatePanelFrame(
            to: targetFrame,
            alpha: 1.0,
            perceptualDuration: 0.34,
            bounce: 0.0
        )
        updateAutoHideWatchdog()
    }

    private func scheduleAutoHideIfEligible(
        _ shelf: ShelfInstance,
        delay: TimeInterval,
        ignorePointerPosition: Bool = false
    ) {
        shelf.pendingAutoHideTask?.cancel()
        shelf.pendingAutoHideTask = nil

        guard AppSettings.shared.autoHideEnabled,
              shelf.isVisible,
              !shelf.isManuallyHidden,
              !shelf.isSuppressedByFullscreenBlacklist,
              shelf.isDockedToEdge,
              !shelf.isManuallyMoving,
              !shelf.store.isRenaming,
              !shelf.panel.isRenamingShelf,
              !shelf.openedTemporarilyForDrag else {
            updateAutoHideWatchdog()
            return
        }

        let work = DispatchWorkItem { [weak self, weak shelf] in
            MainActor.assumeIsolated {
                guard let self, let shelf else { return }
                shelf.pendingAutoHideTask = nil
                self.autoHideShelfIfStillEligible(shelf, ignorePointerPosition: ignorePointerPosition)
            }
        }
        shelf.pendingAutoHideTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        updateAutoHideWatchdog()
    }

    private func autoHideShelfIfStillEligible(
        _ shelf: ShelfInstance,
        ignorePointerPosition: Bool = false
    ) {
        guard AppSettings.shared.autoHideEnabled,
              shelf.isVisible,
              !shelf.isManuallyHidden,
              !shelf.isSuppressedByFullscreenBlacklist,
              shelf.isDockedToEdge,
              !shelf.isAutoHidden,
              !shelf.isManuallyMoving,
              !shelf.store.isRenaming,
              !shelf.panel.isRenamingShelf,
              !shelf.isHovered,
              !shelf.isDragHovered,
              !shelf.isDropTargeted,
              !shelf.openedTemporarilyForDrag,
              SelfDragState.sourceShelfID != shelf.id,
              !ShelfQuickLookController.shared.isPreviewing(shelfID: shelf.id),
              !ShelfSharingCoordinator.shared.isInteractionActive(forShelfID: shelf.id),
              !activeFilingPanelShelfIDs.contains(shelf.id) else {
            updateAutoHideWatchdog()
            return
        }

        if !ignorePointerPosition && isPointInShelfOrEdgeGutter(NSEvent.mouseLocation, shelf: shelf) {
            shelf.isHovered = true
            updateAutoHideWatchdog()
            return
        }

        guard let screen = resolveScreen(for: shelf) else {
            return
        }

        shelf.panel.releaseKeyFocus()
        FilenameTooltipController.shared.hide()

        let targetHiddenFrame = ShelfLayoutSolver.autoHideFrame(
            from: shelf.expandedFrame,
            edge: shelf.dockedEdge,
            screenFrame: screen.frame,
            visibleWidth: currentAutoHideVisibleWidth()
        )

        shelf.isAutoHidden = true
        // Keep resting `alphaValue = 1.0` so Liquid Glass refraction stays active on the Auto-Hide tab.
        shelf.panel.animatePanelFrame(
            to: targetHiddenFrame,
            alpha: 1.0,
            perceptualDuration: 0.32,
            bounce: 0.0
        )
        updateAutoHideWatchdog()
    }

    // MARK: - Custom Drag Shelf Up/Down or Past Halfway to Opposite Side (No macOS Tiling!)

    private func handleShelfManualMoveBegan(_ shelf: ShelfInstance) {
        shelf.isManuallyMoving = true
        shelf.pendingAutoHideTask?.cancel()
        shelf.pendingAutoHideTask = nil
        shelf.panel.releaseKeyFocus()
        FilenameTooltipController.shared.hide()
        if shelf.isAutoHidden {
            revealShelfFromAutoHide(shelf)
        }
    }

    private func occupiedFramesByEdge(
        on screen: NSScreen,
        excluding excludedID: UUID
    ) -> (left: [NSRect], right: [NSRect]) {
        var left: [NSRect] = []
        var right: [NSRect] = []
        for other in shelves where other.id != excludedID && other.isVisible {
            let otherScreen = resolveScreen(for: other)
            guard otherScreen == screen else { continue }
            switch other.dockedEdge {
            case .left:
                left.append(other.expandedFrame)
            case .right:
                right.append(other.expandedFrame)
            }
        }
        return (left, right)
    }

    private func handleShelfManualMoveUpdated(_ shelf: ShelfInstance, currentFrame: NSRect, cursorPoint: NSPoint) {
        let center = NSPoint(x: currentFrame.midX, y: currentFrame.midY)
        guard let screen = DisplayGeometry.screen(containing: cursorPoint)
            ?? DisplayGeometry.screen(containing: center)
            ?? resolveScreen(for: shelf) else {
            return
        }
        let normalizedDragged = NSRect(
            x: currentFrame.origin.x,
            y: currentFrame.origin.y,
            width: Constants.Shelf.width,
            height: shelf.expandedFrame.height
        )
        let occupied = occupiedFramesByEdge(on: screen, excluding: shelf.id)
        let anchored = ShelfLayoutSolver.anchoredFrameAfterDrag(
            draggedFrame: normalizedDragged,
            cursorPoint: cursorPoint,
            visibleFrame: screen.visibleFrame,
            existingFramesOnLeftEdge: occupied.left,
            existingFramesOnRightEdge: occupied.right
        )
        let clampedPreview = DisplayGeometry.clampShelfFrame(
            anchored.frame,
            toVisibleFrame: screen.visibleFrame,
            margin: Constants.Shelf.edgeMargin
        )
        showSnapPreview(edge: anchored.edge, screen: screen, centerY: clampedPreview.midY)
    }

    private func handleShelfManualMoveEnded(_ shelf: ShelfInstance, movedFrame: NSRect) {
        shelf.isManuallyMoving = false
        hideSnapPreview()

        let cursorPoint = NSEvent.mouseLocation
        let center = NSPoint(x: movedFrame.midX, y: movedFrame.midY)
        guard let screen = DisplayGeometry.screen(containing: cursorPoint)
            ?? DisplayGeometry.screen(containing: center)
            ?? resolveScreen(for: shelf) else {
            shelf.expandedFrame = movedFrame
            return
        }

        let normalizedDragged = NSRect(
            x: movedFrame.origin.x,
            y: movedFrame.origin.y,
            width: Constants.Shelf.width,
            height: shelf.expandedFrame.height
        )
        let occupied = occupiedFramesByEdge(on: screen, excluding: shelf.id)
        let anchored = ShelfLayoutSolver.anchoredFrameAfterDrag(
            draggedFrame: normalizedDragged,
            cursorPoint: cursorPoint,
            visibleFrame: screen.visibleFrame,
            existingFramesOnLeftEdge: occupied.left,
            existingFramesOnRightEdge: occupied.right
        )
        let clampedFrame = DisplayGeometry.clampShelfFrame(
            anchored.frame,
            toVisibleFrame: screen.visibleFrame,
            margin: Constants.Shelf.edgeMargin
        )

        shelf.dockedScreen = screen
        shelf.dockedEdge = anchored.edge
        shelf.isDockedToEdge = true
        shelf.expandedFrame = clampedFrame
        shelf.isAutoHidden = false
        shelf.panel.ensureSpacesCollectionBehavior()
        lastEdgeUsed = anchored.edge

        shelf.panel.animatePanelFrame(
            to: clampedFrame,
            alpha: 1.0,
            perceptualDuration: 0.32,
            bounce: 0.0
        )

        let pointerInside = isPointInShelfOrEdgeGutter(NSEvent.mouseLocation, shelf: shelf)
        shelf.isHovered = pointerInside
        if !pointerInside {
            scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.peekDelay)
        } else {
            updateAutoHideWatchdog()
        }
        reconcileFullscreenBlacklistSuppression()
    }

    private func showSnapPreview(edge: ScreenEdge, screen: NSScreen, centerY: CGFloat) {
        if let existing = snapPreviewIndicator, snapPreviewEdge == edge, snapPreviewScreen == screen {
            existing.repositionVertically(around: centerY, on: screen)
            return
        }
        hideSnapPreview()
        let indicator = EdgeIndicatorWindow(edge: edge, screen: screen, centerY: centerY)
        indicator.fadeIn()
        snapPreviewIndicator = indicator
        snapPreviewEdge = edge
        snapPreviewScreen = screen
    }

    private func hideSnapPreview() {
        snapPreviewIndicator?.fadeOut()
        snapPreviewIndicator = nil
        snapPreviewEdge = nil
        snapPreviewScreen = nil
    }

    // MARK: - Shelf Creation & Presentation

    private func nextAvailableShelfNumber() -> Int {
        let used = Set(shelves.map { $0.store.shelfNumber })
        var candidate = 1
        while used.contains(candidate) {
            candidate += 1
        }
        return candidate
    }

    private func pickColorVariation(forShelfNumber number: Int) -> ShelfColorVariation {
        guard number > 1 else { return .identity }
        let usedSlots = Set(shelves.map { $0.store.colorVariation.slotIndex })
        return ShelfColorVariation.randomVariant(excluding: usedSlots)
    }

    private func pickRandomThemeIfNeeded(for selectedTheme: ShelfTheme) -> ShelfTheme? {
        guard selectedTheme.isRandomTheme else { return nil }
        let activeThemes = shelves.map { $0.store.effectiveTheme(for: selectedTheme) }
        return randomThemePicker.pickTheme(for: selectedTheme, activeThemes: activeThemes)
    }

    private func createAndPresentShelf(
        edge: ScreenEdge,
        preferredCenterY: CGFloat,
        on screen: NSScreen,
        temporaryForDrag: Bool,
        supportsPullAwayRetraction: Bool = false,
        temporaryTriggerAnchor: NSPoint? = nil,
        anchoredFrameOverride: NSRect? = nil,
        animateIn: Bool = true,
        demoShelfNumber: Int? = nil
    ) -> ShelfInstance {
        ShelfStore.pruneRetained()
        let number = demoShelfNumber ?? nextAvailableShelfNumber()
        let variation: ShelfColorVariation = (demoShelfNumber != nil) ? .identity : pickColorVariation(forShelfNumber: number)
        let selectedTheme = AppSettings.shared.shelfTheme
        let assignedRandomTheme = pickRandomThemeIfNeeded(for: selectedTheme)
        let effectiveTheme = assignedRandomTheme ?? selectedTheme
        let store = ShelfStore(
            shelfNumber: number,
            colorVariation: variation,
            assignedRandomTheme: assignedRandomTheme,
            stagingRoot: stagingRoot
        )
        let initialSize = NSSize(
            width: Constants.Shelf.width,
            height: Constants.Shelf.preferredHeight(forItemCount: 0)
        )
        let targetFrame: NSRect
        let slideStart: (startFrame: NSRect, isSharedEdge: Bool)
        if let anchoredFrameOverride {
            targetFrame = DisplayGeometry.clampShelfFrame(
                anchoredFrameOverride,
                toVisibleFrame: screen.visibleFrame,
                margin: Constants.Shelf.edgeMargin
            )
            slideStart = (targetFrame, true)
        } else {
            targetFrame = computeDockedFrame(
                size: initialSize,
                edge: edge,
                preferredCenterY: preferredCenterY,
                on: screen,
                excluding: store.id
            )
            slideStart = edgeSlideStartFrame(for: targetFrame, edge: edge, on: screen)
        }

        let panel = ShelfWindow(
            shelfID: store.id,
            stagingDirectory: store.stagingDirectory,
            stagingRoot: store.stagingRoot,
            contentRect: NSRect(origin: .zero, size: initialSize),
            theme: effectiveTheme
        )

        let shelfID = store.id
        let vc = ShelfViewController(
            store: store,
            dropHighlight: panel.dropContainerView.highlightState,
            onRequestClose: { [weak self] in
                self?.closeShelf(id: shelfID)
            },
            onRequestResize: { [weak self] newHeight in
                self?.resizeShelf(id: shelfID, height: newHeight)
            },
            onRequestQuickLook: { [weak self] item in
                self?.showQuickLook(items: [item], forShelfID: shelfID, toggleIfSameItem: true)
            },
            onSelectionInteraction: { [weak self] in
                self?.shelves.first(where: { $0.id == shelfID })?.panel.acquireKeyFocusForKeyboard()
            }
        )

        panel.attachHostingView(vc.view)
        vc.syncWindowSurfacePalette(animated: false)

        let shelf = ShelfInstance(
            store: store,
            panel: panel,
            viewController: vc,
            dockedEdge: edge,
            dockedScreen: screen,
            expandedFrame: targetFrame
        )
        shelf.openedTemporarilyForDrag = temporaryForDrag
        shelf.supportsPullAwayRetraction = temporaryForDrag && supportsPullAwayRetraction
        shelf.temporaryTriggerAnchor = temporaryForDrag ? temporaryTriggerAnchor : nil
        shelf.hasEnteredTemporaryShelf = false
        shelf.isDismissing = false
        if anchoredFrameOverride != nil {
            shelf.isDockedToEdge = false
        }

        bindShelfInteractions(shelf)

        shelves.append(shelf)

        shelf.visibilityGeneration &+= 1
        shelf.isSuppressedByFullscreenBlacklist = isDisplaySuppressed(for: screen)
        if animateIn && !shelf.isSuppressedByFullscreenBlacklist {
            panel.slideInFromEdge(
                startFrame: slideStart.startFrame,
                targetFrame: targetFrame,
                isSharedEdge: slideStart.isSharedEdge,
                perceptualDuration: ShelfEdgeSlideGeometry.slideInDuration
            )

            if !temporaryForDrag && anchoredFrameOverride == nil {
                scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
            }
        }

        return shelf
    }

    private func restoreClosedShelf(
        _ snapshot: ClosedShelfSnapshot,
        survivingItems: [ShelfItem],
        on screen: NSScreen,
        animateIn: Bool
    ) -> ShelfInstance {
        let usedIDs = Set(shelves.map(\.id))
        let reuseOriginalID = !usedIDs.contains(snapshot.id)
        // Finish the previous shelf's queued directory cleanup before reusing its path.
        if reuseOriginalID { ShelfStore.waitForPendingCleanup() }
        let restoredID = reuseOriginalID ? snapshot.id : UUID()
        let usedNumbers = Set(shelves.map { $0.store.shelfNumber })
        let restoredNumber = usedNumbers.contains(snapshot.shelfNumber)
            ? nextAvailableShelfNumber()
            : snapshot.shelfNumber
        let selectedTheme = AppSettings.shared.shelfTheme
        let effectiveAssignedRandomTheme: ShelfTheme?
        if selectedTheme.isRandomTheme {
            let eligible = Set(selectedTheme.eligibleRandomThemes(isSystemDarkMode: ShelfTheme.isSystemDarkMode))
            if let snapshotTheme = snapshot.assignedRandomTheme, eligible.contains(snapshotTheme) {
                effectiveAssignedRandomTheme = snapshotTheme
            } else {
                effectiveAssignedRandomTheme = pickRandomThemeIfNeeded(for: selectedTheme)
            }
        } else {
            effectiveAssignedRandomTheme = nil
        }
        let effectiveTheme = effectiveAssignedRandomTheme ?? selectedTheme

        let store = ShelfStore(
            id: restoredID,
            shelfNumber: restoredNumber,
            customTitle: snapshot.customTitle,
            colorVariation: snapshot.colorVariation,
            assignedRandomTheme: effectiveAssignedRandomTheme,
            isPinned: snapshot.isPinned,
            stagingRoot: stagingRoot
        )

        let preparedItems: [ShelfItem]
        if reuseOriginalID {
            preparedItems = survivingItems
        } else {
            preparedItems = survivingItems.map { item in
                guard let tempURL = item.temporaryFileURL else { return item }
                let adopted = PasteboardHandler.adoptStagedFileIfNeeded(
                    tempURL,
                    into: store.stagingDirectory,
                    stagingRoot: stagingRoot
                )
                return ShelfItem.fromFileURL(adopted.url, isTemporaryCopy: adopted.isTemporaryCopy)
            }
            ShelfStore.deleteTombstonedTemporaryFiles(snapshot.tombstonedTemporaryFiles)
        }
        store.addMany(preparedItems)

        let restoredSize = NSSize(
            width: Constants.Shelf.width,
            height: Constants.Shelf.preferredHeight(forItemCount: store.items.count)
        )
        let targetFrame: NSRect
        if snapshot.isDockedToEdge {
            targetFrame = computeDockedFrame(
                size: restoredSize,
                edge: snapshot.dockedEdge,
                preferredCenterY: snapshot.expandedFrame.midY == 0 ? screen.visibleFrame.midY : snapshot.expandedFrame.midY,
                on: screen,
                excluding: store.id
            )
        } else {
            let candidate = NSRect(
                x: snapshot.expandedFrame.origin.x,
                y: snapshot.expandedFrame.origin.y,
                width: restoredSize.width,
                height: restoredSize.height
            )
            targetFrame = DisplayGeometry.clampShelfFrame(
                candidate,
                toVisibleFrame: screen.visibleFrame,
                margin: Constants.Shelf.edgeMargin
            )
        }

        let panel = ShelfWindow(
            shelfID: store.id,
            stagingDirectory: store.stagingDirectory,
            stagingRoot: store.stagingRoot,
            contentRect: NSRect(origin: .zero, size: restoredSize),
            theme: effectiveTheme
        )

        let shelfID = store.id
        let vc = ShelfViewController(
            store: store,
            dropHighlight: panel.dropContainerView.highlightState,
            onRequestClose: { [weak self] in
                self?.closeShelf(id: shelfID)
            },
            onRequestResize: { [weak self] newHeight in
                self?.resizeShelf(id: shelfID, height: newHeight)
            },
            onRequestQuickLook: { [weak self] item in
                self?.showQuickLook(items: [item], forShelfID: shelfID, toggleIfSameItem: true)
            },
            onSelectionInteraction: { [weak self] in
                self?.shelves.first(where: { $0.id == shelfID })?.panel.acquireKeyFocusForKeyboard()
            }
        )

        panel.attachHostingView(vc.view)
        vc.syncWindowSurfacePalette(animated: false)

        let shelf = ShelfInstance(
            store: store,
            panel: panel,
            viewController: vc,
            dockedEdge: snapshot.dockedEdge,
            dockedScreen: screen,
            expandedFrame: targetFrame
        )
        shelf.isDockedToEdge = snapshot.isDockedToEdge
        shelf.isAutoHidden = false
        shelf.openedTemporarilyForDrag = false
        shelf.isDismissing = false

        bindShelfInteractions(shelf)
        shelves.append(shelf)

        shelf.visibilityGeneration &+= 1
        shelf.isSuppressedByFullscreenBlacklist = isDisplaySuppressed(for: screen)
        if animateIn && !shelf.isSuppressedByFullscreenBlacklist {
            let slideStart = edgeSlideStartFrame(for: targetFrame, edge: snapshot.dockedEdge, on: screen)
            panel.slideInFromEdge(
                startFrame: slideStart.startFrame,
                targetFrame: targetFrame,
                isSharedEdge: slideStart.isSharedEdge,
                perceptualDuration: ShelfEdgeSlideGeometry.slideInDuration
            )
            if snapshot.isDockedToEdge {
                scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
            }
        } else {
            shelf.isAutoHidden = snapshot.isAutoHidden
            panel.setFrame(targetFrame, display: false)
        }

        return shelf
    }

    private func bindShelfInteractions(_ shelf: ShelfInstance) {
        let panel = shelf.panel
        let store = shelf.store

        panel.onManualMoveBegan = { [weak self, weak shelf] in
            guard let self, let shelf else { return }
            self.handleShelfManualMoveBegan(shelf)
        }
        panel.onManualMoveUpdated = { [weak self, weak shelf] frame, cursor in
            guard let self, let shelf else { return }
            self.handleShelfManualMoveUpdated(shelf, currentFrame: frame, cursorPoint: cursor)
        }
        panel.onManualMoveEnded = { [weak self, weak shelf] movedFrame in
            guard let self, let shelf else { return }
            self.handleShelfManualMoveEnded(shelf, movedFrame: movedFrame)
        }
        panel.onQuickLookRequested = { [weak self, weak shelf] in
            guard let self, let shelf else { return }
            self.showQuickLook(items: shelf.store.itemsForQuickLook, forShelfID: shelf.id, toggle: true)
        }
        panel.onNavigateSelection = { [weak shelf] delta in
            guard let shelf else { return }
            _ = shelf.store.moveSelection(by: delta)
        }
        panel.onDeleteSelection = { [weak shelf] in
            guard let shelf else { return }
            _ = shelf.store.removeSelectionOrFocusedItem()
        }
        panel.onSelectAllRequested = { [weak shelf] in
            guard let shelf else { return }
            shelf.store.selectAll()
        }
        panel.onCopyRequested = { [weak shelf] in
            guard let shelf else { return }
            shelf.store.copySelectionOrAllToClipboard()
        }
        panel.onPasteRequested = { [weak shelf] in
            guard let shelf else { return }
            _ = shelf.store.addFromClipboard()
        }
        panel.onUndoRequested = { [weak shelf] in
            guard let shelf else { return }
            _ = shelf.store.undoLastRemoval()
        }
        panel.onRenameFocusLost = { [weak shelf] in
            guard let shelf else { return }
            shelf.store.commitRenaming()
        }
        panel.onCommitInlineRename = { [weak shelf] in
            guard let shelf else { return }
            shelf.store.commitRenaming()
        }
        panel.onCancelInlineRename = { [weak shelf] in
            guard let shelf else { return }
            shelf.store.cancelRenaming()
        }
        panel.onHideRequested = { [weak self, weak shelf] in
            guard let self, let shelf else { return }
            self.hideShelfManually(id: shelf.id)
        }
        panel.dropContainerView.onHoverChanged = { [weak self, weak shelf] hovering in
            guard let self, let shelf else { return }
            self.handleShelfHoverChanged(shelf, isHovering: hovering)
        }
        panel.dropContainerView.onDragHoverChanged = { [weak self, weak shelf] dragHovering in
            guard let self, let shelf else { return }
            self.handleShelfDragHoverChanged(shelf, isDragHovering: dragHovering)
        }
        panel.dropContainerView.onItemsDropped = { [weak self, weak shelf] items in
            guard let self, let shelf, self.shelves.contains(where: { $0.id == shelf.id }) else {
                ShelfStore.purgeOrphanedTemporaryFiles(in: items)
                return
            }
            self.handleItemsDropped(items, into: shelf)
        }
        panel.dropContainerView.canReorderItems = { [weak shelf] ids, targetIndex in
            guard let shelf else { return false }
            return ShelfReorderPolicy.wouldChangeOrder(
                shelf.store.items.map(\.id),
                movingIDs: ids,
                toInsertionIndex: targetIndex
            )
        }
        panel.dropContainerView.onReorderItemsDropped = { [weak shelf] ids, targetIndex in
            guard let shelf else { return }
            _ = shelf.store.reorderItems(ids: ids, toIndex: targetIndex)
        }
        panel.dropContainerView.onDraggingSessionEnded = { [weak self, weak shelf] in
            guard let self, let shelf else { return }
            if shelf.openedTemporarilyForDrag && shelf.store.items.isEmpty {
                self.scheduleTemporaryRetraction(for: shelf)
            } else {
                self.scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
            }
        }

        var lastObservedItemIDs: [UUID] = store.items.map(\.id)
        store.$items
            .dropFirst()
            .sink { [weak self, weak shelf] items in
                guard let self, let shelf else { return }
                let currentIDs = items.map(\.id)
                let membershipChanged = (currentIDs != lastObservedItemIDs)
                lastObservedItemIDs = currentIDs

                if membershipChanged, ShelfQuickLookController.shared.hasActiveSession {
                    ShelfQuickLookController.shared.updatePreviewIfActive(
                        forShelfID: shelf.id,
                        remainingItems: items
                    )
                }
                let autoCloseDecision = ShelfAutoCloseStateMachine.evaluate(
                    itemCount: items.count,
                    isPinned: shelf.store.isPinned,
                    autoCloseWhenEmptyEnabled: AppSettings.shared.autoHideWhenEmpty,
                    isTemporaryForDrag: shelf.openedTemporarilyForDrag
                )
                if autoCloseDecision == .dismissShelf {
                    if let removalSnapshot = shelf.store.extractLatestRemovalForClosedShelfUndo() {
                        let removedItems = removalSnapshot.entries.map(\.item)
                        if let closedSnapshot = self.makeClosedShelfSnapshot(
                            from: shelf,
                            overrideItems: removedItems,
                            overrideTombstonedFiles: removalSnapshot.tombstonedTemporaryFiles
                        ) {
                            self.recordClosedShelvesUndo([closedSnapshot])
                            ShelfStore.unregisterProtectedTombstoneFiles(removalSnapshot.tombstonedTemporaryFiles)
                        } else {
                            ShelfStore.unregisterProtectedTombstoneFiles(removalSnapshot.tombstonedTemporaryFiles)
                            ShelfStore.deleteTombstonedTemporaryFiles(removalSnapshot.tombstonedTemporaryFiles)
                        }
                    }
                    self.closeShelf(id: shelf.id)
                }
            }
            .store(in: &shelf.cancellables)

        store.$isRenaming
            .dropFirst()
            .sink { [weak self, weak shelf] isRenaming in
                guard let self, let shelf else { return }
                if isRenaming {
                    shelf.pendingAutoHideTask?.cancel()
                    shelf.pendingAutoHideTask = nil
                    if shelf.isAutoHidden {
                        self.revealShelfFromAutoHide(shelf)
                    }
                    shelf.panel.beginInlineRename()
                } else {
                    shelf.panel.endInlineRename()
                    // `@Published` emits in `willSet`; schedule auto-hide after `store.isRenaming` settles.
                    DispatchQueue.main.async { [weak self, weak shelf] in
                        guard let self, let shelf, !shelf.store.isRenaming, !shelf.panel.isRenamingShelf else { return }
                        if !self.isPointInShelfOrEdgeGutter(NSEvent.mouseLocation, shelf: shelf) {
                            shelf.isHovered = false
                            self.scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.peekDelay)
                        }
                    }
                }
            }
            .store(in: &shelf.cancellables)

        store.$isPinned
            .dropFirst()
            .sink { [weak self, weak shelf] isPinned in
                guard let self, let shelf else { return }
                if isPinned {
                    shelf.pendingDropGraceTask?.cancel()
                    shelf.pendingDropGraceTask = nil
                    shelf.openedTemporarilyForDrag = false
                    shelf.supportsPullAwayRetraction = false
                    shelf.temporaryTriggerAnchor = nil
                    shelf.hasEnteredTemporaryShelf = false
                } else {
                    let decision = ShelfAutoCloseStateMachine.evaluate(
                        itemCount: shelf.store.items.count,
                        isPinned: false,
                        autoCloseWhenEmptyEnabled: AppSettings.shared.autoHideWhenEmpty,
                        isTemporaryForDrag: shelf.openedTemporarilyForDrag
                    )
                    if decision == .dismissShelf {
                        self.closeShelf(id: shelf.id)
                    }
                }
            }
            .store(in: &shelf.cancellables)

        store.$selectedIDs
            .dropFirst()
            .sink { [weak shelf] newSelectedIDs in
                guard let shelf, !newSelectedIDs.isEmpty else { return }
                let selected = shelf.store.items.filter { newSelectedIDs.contains($0.id) }
                if !selected.isEmpty {
                    ShelfQuickLookController.shared.syncSelectionIfPreviewing(
                        items: selected,
                        forShelfID: shelf.id
                    )
                }
            }
            .store(in: &shelf.cancellables)
    }

    private func presentExistingShelf(_ shelf: ShelfInstance) {
        shelf.pendingDropGraceTask?.cancel()
        shelf.pendingDropGraceTask = nil
        shelf.pendingAutoHideTask?.cancel()
        shelf.pendingAutoHideTask = nil
        shelf.openedTemporarilyForDrag = false
        shelf.supportsPullAwayRetraction = false
        shelf.temporaryTriggerAnchor = nil
        shelf.hasEnteredTemporaryShelf = false
        shelf.isDismissing = false
        shelf.isAutoHidden = false
        shelf.visibilityGeneration &+= 1

        let screen = resolveScreen(for: shelf) ?? DisplayGeometry.screen(containing: NSEvent.mouseLocation) ?? NSScreen.screens.first
        let size = NSSize(
            width: Constants.Shelf.width,
            height: Constants.Shelf.preferredHeight(forItemCount: shelf.store.items.count)
        )

        if let screen {
            let targetFrame = computeDockedFrame(
                size: size,
                edge: shelf.dockedEdge,
                preferredCenterY: shelf.expandedFrame.midY == 0 ? screen.visibleFrame.midY : shelf.expandedFrame.midY,
                on: screen,
                excluding: shelf.id
            )
            shelf.expandedFrame = targetFrame
            let slideStart = edgeSlideStartFrame(for: targetFrame, edge: shelf.dockedEdge, on: screen)
            shelf.panel.slideInFromEdge(
                startFrame: slideStart.startFrame,
                targetFrame: targetFrame,
                isSharedEdge: slideStart.isSharedEdge,
                perceptualDuration: ShelfEdgeSlideGeometry.slideInDuration
            )
        } else {
            shelf.panel.prepareForShow()
            shelf.panel.alphaValue = 1.0
            shelf.panel.orderFrontRegardless()
        }

        scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
    }

    private func slideInShelfFromEdge(
        _ shelf: ShelfInstance,
        animated: Bool,
        scheduleAutoHideAfterReveal: Bool
    ) {
        shelf.pendingDropGraceTask?.cancel()
        shelf.pendingDropGraceTask = nil
        shelf.pendingAutoHideTask?.cancel()
        shelf.pendingAutoHideTask = nil
        shelf.isDismissing = false
        shelf.visibilityGeneration &+= 1
        let expectedGen = shelf.visibilityGeneration

        guard let screen = resolveScreen(for: shelf)
            ?? DisplayGeometry.screen(containing: NSEvent.mouseLocation)
            ?? NSScreen.screens.first else {
            shelf.panel.prepareForShow()
            shelf.panel.alphaValue = 1.0
            shelf.panel.orderFrontRegardless()
            updateAutoHideWatchdog()
            return
        }

        shelf.dockedScreen = screen
        let restingFrame = currentRestingFrame(for: shelf, on: screen)

        if animated {
            let slideStart = edgeSlideStartFrame(for: restingFrame, edge: shelf.dockedEdge, on: screen)
            shelf.panel.slideInFromEdge(
                startFrame: slideStart.startFrame,
                targetFrame: restingFrame,
                isSharedEdge: slideStart.isSharedEdge,
                perceptualDuration: ShelfEdgeSlideGeometry.slideInDuration,
                completion: { [weak self, weak shelf] in
                    guard let self, let shelf, shelf.visibilityGeneration == expectedGen else { return }
                    shelf.panel.alphaValue = 1.0
                    self.updateAutoHideWatchdog()
                }
            )
        } else {
            shelf.panel.prepareForShow()
            shelf.panel.animations = [:]
            shelf.panel.setFrame(restingFrame, display: true)
            shelf.panel.alphaValue = 1.0
            shelf.panel.orderFrontRegardless()
            updateAutoHideWatchdog()
        }

        if scheduleAutoHideAfterReveal,
           !shelf.isAutoHidden,
           shelf.isDockedToEdge,
           !shelf.openedTemporarilyForDrag {
            scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
        }
    }

    /// Smoothly hides a shelf off its docked edge for manual hide or full-screen blacklist
    /// suppression without losing its items, custom title, pin state, or auto-hide state.
    private func hideShelfForVisibilityChange(_ shelf: ShelfInstance, animated: Bool) {
        shelf.pendingDropGraceTask?.cancel()
        shelf.pendingDropGraceTask = nil
        shelf.pendingAutoHideTask?.cancel()
        shelf.pendingAutoHideTask = nil
        shelf.isHovered = false
        shelf.isDragHovered = false
        shelf.visibilityGeneration &+= 1
        let expectedGen = shelf.visibilityGeneration
        let panel = shelf.panel

        let finalize: @MainActor () -> Void = { [weak self, weak shelf] in
            guard let self, let shelf, shelf.visibilityGeneration == expectedGen else { return }
            shelf.panel.orderOut(nil)
            shelf.panel.alphaValue = 1.0
            self.updateAutoHideWatchdog()
        }

        guard animated, panel.isVisible else {
            panel.prepareForHide()
            finalize()
            return
        }

        let screen = resolveScreen(for: shelf)
            ?? DisplayGeometry.screen(containing: panel.frame.origin)
            ?? NSScreen.screens.first
        let currentFrame = panel.frame
        let slideEnd = screen.map { edgeSlideStartFrame(for: currentFrame, edge: shelf.dockedEdge, on: $0) }
            ?? (startFrame: currentFrame, isSharedEdge: true)

        panel.slideOutToEdge(
            endFrame: slideEnd.startFrame,
            isSharedEdge: slideEnd.isSharedEdge,
            perceptualDuration: ShelfEdgeSlideGeometry.slideOutDuration,
            completion: finalize
        )
    }

    private func hideShelfAnimated(_ shelf: ShelfInstance, removeAfterHide: Bool, animated: Bool = true) {
        shelf.pendingDropGraceTask?.cancel()
        shelf.pendingDropGraceTask = nil
        shelf.pendingAutoHideTask?.cancel()
        shelf.pendingAutoHideTask = nil
        shelf.openedTemporarilyForDrag = false
        shelf.supportsPullAwayRetraction = false
        shelf.temporaryTriggerAnchor = nil
        shelf.hasEnteredTemporaryShelf = false
        shelf.isDismissing = removeAfterHide
        shelf.isAutoHidden = false

        shelf.visibilityGeneration &+= 1
        let expectedGen = shelf.visibilityGeneration
        let panel = shelf.panel

        let finalize: @MainActor () -> Void = { [weak self, weak shelf] in
            guard let self, let shelf, shelf.visibilityGeneration == expectedGen else { return }
            if removeAfterHide {
                shelf.cancellables.removeAll()
                shelf.store.cancelAllMetadataTasks()
                ShelfQuickLookController.shared.purgeAnchors(forShelfID: shelf.id)
                ShelfSharingCoordinator.shared.clearState(forShelfID: shelf.id)
                self.activeFilingPanelShelfIDs.remove(shelf.id)
                shelf.panel.dropContainerView.canReorderItems = nil
                shelf.panel.dropContainerView.onReorderItemsDropped = nil
                shelf.panel.dropContainerView.highlightState.resolveReorderInsertionIndex = nil
                shelf.panel.teardown()
                shelf.store.cleanupStagingDirectory()
                ShelfStore.pruneRetained()
                self.shelves.removeAll { $0.id == shelf.id }
            } else {
                shelf.panel.orderOut(nil)
                shelf.panel.alphaValue = 1.0
            }
            self.updateAutoHideWatchdog()
        }

        guard animated, panel.isVisible else {
            panel.prepareForHide()
            finalize()
            return
        }

        let screen = resolveScreen(for: shelf) ?? DisplayGeometry.screen(containing: panel.frame.origin) ?? NSScreen.screens.first
        let currentFrame = panel.frame
        let slideEnd = screen.map { edgeSlideStartFrame(for: currentFrame, edge: shelf.dockedEdge, on: $0) }
            ?? (startFrame: currentFrame, isSharedEdge: true)

        panel.slideOutToEdge(
            endFrame: slideEnd.startFrame,
            isSharedEdge: slideEnd.isSharedEdge,
            perceptualDuration: ShelfEdgeSlideGeometry.slideOutDuration,
            completion: finalize
        )
    }

    func resizeShelf(id: UUID, height: CGFloat) {
        guard let shelf = shelves.first(where: { $0.id == id }) else { return }
        let panel = shelf.panel
        let oldExpanded = shelf.expandedFrame
        let width = Constants.Shelf.width
        guard abs(oldExpanded.height - height) > 1.0 || abs(oldExpanded.width - width) > 1.0 else { return }

        let screen = resolveScreen(for: shelf) ?? NSScreen.screens.first

        var newY = oldExpanded.maxY - height
        var newX = oldExpanded.origin.x

        if let screen {
            let visible = screen.visibleFrame
            let margin = Constants.Shelf.edgeMargin
            newX = min(max(newX, visible.minX + margin), visible.maxX - width - margin)
            let minY = visible.minY + margin
            let maxY = max(minY, visible.maxY - height - margin)
            let clampedY = min(max(newY, minY), maxY)

            let occupied = occupiedFramesByEdge(on: screen, excluding: shelf.id)
            let sameEdge = (shelf.dockedEdge == .left) ? occupied.left : occupied.right
            let sameColumn = sameEdge.filter { abs($0.origin.x - newX) <= 24 }
            if let resolvedY = ShelfLayoutSolver.resolveNonOverlappingY(
                desiredY: clampedY,
                height: height,
                minY: minY,
                maxY: maxY,
                gap: Constants.Shelf.stackSpacing,
                occupied: sameColumn
            ) {
                newY = resolvedY
            } else {
                newY = clampedY
            }
        }

        let rawExpanded = NSRect(x: newX, y: newY, width: width, height: height)
        let newExpanded: NSRect
        if let screen {
            newExpanded = DisplayGeometry.clampShelfFrame(
                rawExpanded,
                toVisibleFrame: screen.visibleFrame,
                margin: Constants.Shelf.edgeMargin
            )
        } else {
            newExpanded = rawExpanded
        }
        shelf.expandedFrame = newExpanded

        guard shelf.isVisible,
              !shelf.isManuallyHidden,
              !shelf.isSuppressedByFullscreenBlacklist else {
            return
        }

        let targetFrame: NSRect
        if shelf.isAutoHidden, let screen {
            targetFrame = ShelfLayoutSolver.autoHideFrame(
                from: newExpanded,
                edge: shelf.dockedEdge,
                screenFrame: screen.frame,
                visibleWidth: currentAutoHideVisibleWidth()
            )
        } else {
            targetFrame = newExpanded
        }

        panel.animatePanelFrame(
            to: targetFrame,
            perceptualDuration: 0.30,
            bounce: 0.0
        )
    }

    // MARK: - Drop & Drag Lifecycle

    private func handleItemsDropped(_ items: [ShelfItem], into shelf: ShelfInstance) {
        shelf.pendingDropGraceTask?.cancel()
        shelf.pendingDropGraceTask = nil
        shelf.openedTemporarilyForDrag = false
        shelf.supportsPullAwayRetraction = false
        shelf.temporaryTriggerAnchor = nil
        shelf.hasEnteredTemporaryShelf = false
        shelf.store.addMany(items)
        shelf.markActive()
        revealShelfFromAutoHide(shelf)
        scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
    }

    func handleExternalDragMoved(at location: NSPoint) {
        let candidates = shelves.filter {
            $0.openedTemporarilyForDrag && $0.supportsPullAwayRetraction && !$0.isDismissing
        }
        guard !candidates.isEmpty else { return }

        for shelf in candidates {
            if shelf.expandedFrame.contains(location) {
                shelf.hasEnteredTemporaryShelf = true
            }
            guard let snapshot = temporaryShelfSnapshot(for: shelf) else { continue }
            if TemporaryEmptyShelfPolicy.shouldRetractDuringDrag(
                shelf: snapshot,
                cursorLocation: location
            ) {
                hideShelfAnimated(shelf, removeAfterHide: true)
            }
        }
    }

    private func dismissTemporaryEmptyShelves(keepingID: UUID?) {
        let snapshots = shelves.compactMap { temporaryShelfSnapshot(for: $0) }
        let idsToDismiss = Set(
            TemporaryEmptyShelfPolicy.temporaryEmptyShelfIDsToDismiss(
                in: snapshots,
                keepingID: keepingID
            )
        )
        guard !idsToDismiss.isEmpty else { return }
        for shelf in shelves where idsToDismiss.contains(shelf.id) {
            hideShelfAnimated(shelf, removeAfterHide: true)
        }
    }

    private func temporaryShelfSnapshot(for shelf: ShelfInstance) -> TemporaryShelfSnapshot? {
        let displayFrame = (resolveScreen(for: shelf) ?? NSScreen.screens.first)?.frame ?? shelf.expandedFrame
        return TemporaryShelfSnapshot(
            id: shelf.id,
            isVisible: shelf.isVisible && !shelf.isDismissing,
            itemCount: shelf.store.items.count,
            isPinned: shelf.store.isPinned,
            openedTemporarilyForDrag: shelf.openedTemporarilyForDrag,
            isDropTargeted: shelf.isDropTargeted,
            isDragHovered: shelf.isDragHovered,
            hasEnteredShelf: shelf.hasEnteredTemporaryShelf,
            frame: shelf.expandedFrame,
            dockedEdge: shelf.dockedEdge.displayEdge,
            displayFrame: displayFrame,
            triggerAnchor: shelf.temporaryTriggerAnchor
        )
    }

    private func handleExternalDragEnded(droppedOnShelf: Bool) {
        let cursorLocation = NSEvent.mouseLocation
        let currentShelves = shelves
        for shelf in currentShelves {
            if shelf.openedTemporarilyForDrag {
                if droppedOnShelf && !shelf.store.items.isEmpty {
                    shelf.pendingDropGraceTask?.cancel()
                    shelf.pendingDropGraceTask = nil
                    shelf.openedTemporarilyForDrag = false
                    shelf.supportsPullAwayRetraction = false
                    shelf.temporaryTriggerAnchor = nil
                    shelf.hasEnteredTemporaryShelf = false
                    scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
                } else if let snapshot = temporaryShelfSnapshot(for: shelf),
                          TemporaryEmptyShelfPolicy.shouldDismissImmediatelyOnDragEnd(
                              shelf: snapshot,
                              droppedOnShelf: droppedOnShelf,
                              cursorLocation: cursorLocation
                          ) {
                    hideShelfAnimated(shelf, removeAfterHide: true)
                } else {
                    scheduleTemporaryRetraction(for: shelf)
                }
            } else {
                scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.peekDelay)
            }
        }
    }

    private func scheduleTemporaryRetraction(for shelf: ShelfInstance) {
        shelf.pendingDropGraceTask?.cancel()
        let work = DispatchWorkItem { [weak self, weak shelf] in
            MainActor.assumeIsolated {
                guard let self, let shelf else { return }
                shelf.pendingDropGraceTask = nil
                guard shelf.openedTemporarilyForDrag else { return }
                let dragStillActive = (NSEvent.pressedMouseButtons & 1) != 0
                let shouldDismiss = !(dragStillActive && shelf.isDropTargeted) && ShelfAutoCloseStateMachine.evaluate(
                    itemCount: shelf.store.items.count,
                    isPinned: shelf.store.isPinned,
                    autoCloseWhenEmptyEnabled: true,
                    isTemporaryForDrag: false
                ) == .dismissShelf
                if shouldDismiss {
                    self.hideShelfAnimated(shelf, removeAfterHide: true)
                } else {
                    shelf.openedTemporarilyForDrag = false
                    shelf.supportsPullAwayRetraction = false
                    shelf.temporaryTriggerAnchor = nil
                    shelf.hasEnteredTemporaryShelf = false
                    self.scheduleAutoHideIfEligible(shelf, delay: Constants.Shelf.postDropPeekGrace)
                }
            }
        }
        shelf.pendingDropGraceTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    // MARK: - Geometry Helpers

    private func computeDockedFrame(
        size: NSSize,
        edge: ScreenEdge,
        preferredCenterY: CGFloat,
        on screen: NSScreen,
        excluding excludedID: UUID
    ) -> NSRect {
        let occupiedFrames = shelves
            .filter { $0.id != excludedID && $0.isVisible && !$0.isDismissing && $0.dockedEdge == edge && $0.dockedScreen == screen }
            .map { $0.expandedFrame }

        let rawFrame = ShelfLayoutSolver.dockedFrame(
            size: size,
            edge: edge,
            preferredCenterY: preferredCenterY,
            visibleFrame: screen.visibleFrame,
            existingFramesOnSameEdge: occupiedFrames
        )
        return DisplayGeometry.clampShelfFrame(
            rawFrame,
            toVisibleFrame: screen.visibleFrame,
            margin: Constants.Shelf.edgeMargin
        )
    }

    private func currentRestingFrame(for shelf: ShelfInstance, on screen: NSScreen) -> NSRect {
        let clampedExpanded = DisplayGeometry.clampShelfFrame(
            shelf.expandedFrame,
            toVisibleFrame: screen.visibleFrame,
            margin: Constants.Shelf.edgeMargin
        )
        shelf.expandedFrame = clampedExpanded
        if shelf.isAutoHidden && shelf.isDockedToEdge {
            return ShelfLayoutSolver.autoHideFrame(
                from: clampedExpanded,
                edge: shelf.dockedEdge,
                screenFrame: screen.frame,
                visibleWidth: currentAutoHideVisibleWidth()
            )
        }
        return clampedExpanded
    }

    private func edgeSlideStartFrame(
        for restingFrame: NSRect,
        edge: ScreenEdge,
        on screen: NSScreen
    ) -> (startFrame: NSRect, isSharedEdge: Bool) {
        let screens = NSScreen.screens
        let descriptors = DisplayGeometry.descriptors(from: screens)
        guard let index = screens.firstIndex(of: screen), descriptors.indices.contains(index) else {
            let fallback = DisplayDescriptor(
                id: 0,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                isPrimary: false
            )
            let frame = ShelfEdgeSlideGeometry.offEdgeFrame(
                for: restingFrame,
                edge: edge.displayEdge,
                on: fallback,
                hasAdjacentDisplayOnEdge: false
            )
            return (frame, false)
        }
        let resolved = ShelfEdgeSlideGeometry.offEdgeFrame(
            for: restingFrame,
            edge: edge.displayEdge,
            on: descriptors[index],
            in: descriptors
        )
        return (resolved.frame, resolved.isSharedEdge)
    }
}
