import AppKit
import Foundation
import QuickLookUI

final class ShelfWindow: NSPanel, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// Keeps floating shelf panels visible across all Spaces and over full-screen apps
    /// while remaining freely draggable across connected displays.
    static let shelfCollectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces,
        .fullScreenAuxiliary,
        .ignoresCycle
    ]

    let shelfID: UUID
    let dropContainerView: ShelfDropContainerView
    var onManualMoveBegan: (() -> Void)?
    var onManualMoveUpdated: ((NSRect, NSPoint) -> Void)?
    var onManualMoveEnded: ((NSRect) -> Void)?
    var onQuickLookRequested: (() -> Void)?
    var onNavigateSelection: ((Int) -> Void)?

    private(set) var allowsKeyStatus: Bool = false
    private(set) var allowsMainStatus: Bool = false

    init(
        shelfID: UUID,
        stagingDirectory: URL,
        stagingRoot: URL = ShelfStore.rootStagingDirectory,
        contentRect: NSRect,
        theme: ShelfTheme? = nil
    ) {
        self.shelfID = shelfID
        self.dropContainerView = ShelfDropContainerView(
            shelfID: shelfID,
            stagingDirectory: stagingDirectory,
            stagingRoot: stagingRoot,
            frame: NSRect(origin: .zero, size: contentRect.size)
        )

        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )

        level = .statusBar
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = Self.shelfCollectionBehavior
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        animationBehavior = .none
        appearance = (theme ?? AppSettings.shared.shelfTheme).nsAppearance

        // Explicitly allow shrinking down to a thin 14pt/26pt Auto-Hide strip
        // so the window frame ALWAYS stays 100% inside `screen.frame` (zero Spaces bleed!).
        minSize = NSSize(width: 10, height: 80)
        contentMinSize = NSSize(width: 10, height: 80)

        dropContainerView.autoresizingMask = [.width, .height]
        dropContainerView.wantsLayer = true
        dropContainerView.layer?.cornerRadius = Constants.Shelf.cornerRadius
        dropContainerView.layer?.masksToBounds = true
        contentView = dropContainerView
    }

    override var canBecomeKey: Bool {
        allowsKeyStatus && isVisible && !dropContainerView.highlightState.isAutoHidden
    }

    override var canBecomeMain: Bool {
        allowsMainStatus && isVisible
    }

    func acquireKeyFocusForKeyboard() {
        guard isVisible, !dropContainerView.highlightState.isAutoHidden else { return }
        allowsKeyStatus = true
        makeKey()
        makeFirstResponder(self)
    }

    func releaseKeyFocus() {
        allowsKeyStatus = false
        if isKeyWindow {
            resignKey()
        }
    }

    /// Temporarily permits key + main window status while `QLPreviewPanel` is open so
    /// this shelf stays in AppKit's responder chain even after `QLPreviewPanel` becomes key.
    func beginQuickLookControlFocus() {
        guard isVisible else { return }
        allowsKeyStatus = true
        allowsMainStatus = true
        makeKey()
        makeMain()
        makeFirstResponder(self)
    }

    func endQuickLookControlFocus() {
        allowsMainStatus = false
        if isMainWindow {
            resignMain()
        }
    }

    override func resignKey() {
        super.resignKey()
        if !allowsMainStatus {
            allowsKeyStatus = false
        }
    }

    override func keyDown(with event: NSEvent) {
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let modifiers = event.modifierFlags.intersection(relevant)
        guard modifiers.isEmpty else {
            super.keyDown(with: event)
            return
        }

        switch event.keyCode {
        case 49: // Spacebar
            if !event.isARepeat {
                onQuickLookRequested?()
            }
            return

        case 53: // Escape
            if ShelfQuickLookController.shared.isPreviewing(shelfID: shelfID) {
                ShelfQuickLookController.shared.closePanel(restoreShelfFocus: true)
            } else {
                releaseKeyFocus()
            }
            return

        case 123, 126: // Left / Up arrows
            onNavigateSelection?(-1)
            return

        case 124, 125: // Right / Down arrows
            onNavigateSelection?(1)
            return

        default:
            super.keyDown(with: event)
        }
    }

    // MARK: - QLPreviewPanelController

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        ShelfQuickLookController.shared.acceptsPreviewPanelControl(panel)
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        ShelfQuickLookController.shared.beginPreviewPanelControl(panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        ShelfQuickLookController.shared.endPreviewPanelControl(panel)
    }

    // MARK: - QLPreviewPanelDataSource & QLPreviewPanelDelegate

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        ShelfQuickLookController.shared.numberOfPreviewItems(in: panel)
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard index >= 0, index < numberOfPreviewItems(in: panel) else { return nil }
        return ShelfQuickLookController.shared.previewPanel(panel, previewItemAt: index)
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if let event, event.type == .keyDown {
            let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
            if event.modifierFlags.intersection(relevant).isEmpty,
               event.keyCode == 123 || event.keyCode == 124 {
                let mappedKeyCode: UInt16 = (event.keyCode == 124) ? 125 : 126
                if let synthetic = NSEvent.keyEvent(
                    with: .keyDown,
                    location: event.locationInWindow,
                    modifierFlags: [],
                    timestamp: event.timestamp,
                    windowNumber: event.windowNumber,
                    context: nil,
                    characters: "",
                    charactersIgnoringModifiers: "",
                    isARepeat: event.isARepeat,
                    keyCode: mappedKeyCode
                ) {
                    return ShelfQuickLookController.shared.previewPanel(panel, handle: synthetic)
                }
            }
        }
        return ShelfQuickLookController.shared.previewPanel(panel, handle: event)
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        ShelfQuickLookController.shared.previewPanel(panel, sourceFrameOnScreenFor: item)
    }

    func previewPanel(
        _ panel: QLPreviewPanel!,
        transitionImageFor item: (any QLPreviewItem)!,
        contentRect: UnsafeMutablePointer<NSRect>!
    ) -> Any! {
        ShelfQuickLookController.shared.previewPanel(panel, transitionImageFor: item, contentRect: contentRect)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    func attachHostingView(_ hostingView: NSView) {
        // Use classic autoresizing rather than Auto Layout constraints pinned to contentView
        // so NSHostingView can NEVER propagate a child minWidth constraint up to NSWindow.minSize.
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.frame = dropContainerView.bounds
        hostingView.autoresizingMask = [.width, .height]
        hostingView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostingView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        dropContainerView.addSubview(hostingView)
    }

    func ensureSpacesCollectionBehavior() {
        if collectionBehavior != Self.shelfCollectionBehavior {
            collectionBehavior = Self.shelfCollectionBehavior
        }
    }

    func prepareForShow() {
        ensureSpacesCollectionBehavior()
        ignoresMouseEvents = false
        dropContainerView.registerAllDraggedTypes()
    }

    /// Always called BEFORE any hide/slide-out animation so macOS 26 CoreDragMessageHandler
    /// never delivers a reentrant drag-enter message to a disappearing window.
    func prepareForHide() {
        ShelfQuickLookController.shared.closeIfShowing(forShelfID: shelfID)
        endQuickLookControlFocus()
        releaseKeyFocus()
        FilenameTooltipController.shared.hide()
        dropContainerView.unregisterAllDraggedTypes()
        ignoresMouseEvents = true
    }

    /// Deterministic cleanup for permanently closed shelves (never called on Hide All / Show All).
    /// Breaks closure/view references immediately and closes the panel safely under ARC.
    func teardown() {
        prepareForHide()
        onManualMoveBegan = nil
        onManualMoveUpdated = nil
        onManualMoveEnded = nil
        onQuickLookRequested = nil
        onNavigateSelection = nil
        dropContainerView.onItemsDropped = nil
        dropContainerView.onHoverChanged = nil
        dropContainerView.onDragHoverChanged = nil
        dropContainerView.onDraggingSessionEnded = nil
        isReleasedWhenClosed = false
        for subview in dropContainerView.subviews {
            subview.removeFromSuperview()
        }
        contentView = nil
        close()
    }
}
