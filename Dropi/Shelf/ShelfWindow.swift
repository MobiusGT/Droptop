import AppKit
import Foundation
import QuartzCore
import QuickLookUI

/// Non-activating `NSGlassEffectView` host surface that preserves first-mouse interactivity
/// across the entire floating shelf without interfering with drag-and-drop or context menus.
private final class ShelfGlassSurfaceView: NSGlassEffectView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// High-contrast opaque rounded backing displayed in place of `NSGlassEffectView`
/// whenever macOS Reduce Transparency is enabled.
private final class ShelfReducedTransparencySurfaceView: NSView {
    private var palette: ResolvedShelfPalette?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Constants.Shelf.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1.0
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    func updatePalette(_ palette: ResolvedShelfPalette) {
        self.palette = palette
        refreshLayerColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshLayerColors()
    }

    private func refreshLayerColors() {
        guard let palette else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let baseColor: NSColor
            if let variationTint = palette.nsOpaqueVariationTint, palette.opaqueVariationFraction > 0 {
                let srgbBase = palette.nsOpaqueFallbackColor.usingColorSpace(.sRGB)
                    ?? NSColor(srgbRed: 0.14, green: 0.15, blue: 0.17, alpha: 1.0)
                let srgbTint = variationTint.usingColorSpace(.sRGB) ?? variationTint
                baseColor = srgbBase.blended(withFraction: palette.opaqueVariationFraction, of: srgbTint) ?? srgbBase
            } else {
                baseColor = palette.nsOpaqueFallbackColor
            }

            let borderNSColor: NSColor
            if palette.isSystemGlass {
                borderNSColor = NSColor.separatorColor
            } else {
                borderNSColor = palette.nsAccentColor.withAlphaComponent(palette.isLightTheme ? 0.34 : 0.42)
            }

            layer?.backgroundColor = baseColor.withAlphaComponent(1.0).cgColor
            layer?.borderColor = borderNSColor.cgColor
        }
    }
}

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
    let glassEffectView: NSGlassEffectView
    private let reducedTransparencySurfaceView: ShelfReducedTransparencySurfaceView
    private let hostedContentContainer: NSView
    private weak var attachedHostingView: NSView?
    private var surfacePalette: ResolvedShelfPalette
    private var isUsingReducedTransparencyFallback: Bool = false

    var onManualMoveBegan: (() -> Void)?
    var onManualMoveUpdated: ((NSRect, NSPoint) -> Void)?
    var onManualMoveEnded: ((NSRect) -> Void)?
    var onQuickLookRequested: (() -> Void)?
    var onNavigateSelection: ((Int) -> Void)?
    var onDeleteSelection: (() -> Void)?
    var onSelectAllRequested: (() -> Void)?
    var onCopyRequested: (() -> Void)?
    var onPasteRequested: (() -> Void)?
    var onUndoRequested: (() -> Void)?
    var onRenameFocusLost: (() -> Void)?
    var onCommitInlineRename: (() -> Void)?
    var onCancelInlineRename: (() -> Void)?
    var onHideRequested: (() -> Void)?

    private(set) var allowsKeyStatus: Bool = false
    private(set) var allowsMainStatus: Bool = false
    private(set) var isRenamingShelf: Bool = false

    var isTextEditingActive: Bool {
        isRenamingShelf || (firstResponder is NSText)
    }

    init(
        shelfID: UUID,
        stagingDirectory: URL,
        stagingRoot: URL = ShelfStore.rootStagingDirectory,
        contentRect: NSRect,
        theme: ShelfTheme? = nil
    ) {
        self.shelfID = shelfID
        let initialBounds = NSRect(origin: .zero, size: contentRect.size)
        let resolvedTheme = theme ?? AppSettings.shared.shelfTheme
        self.surfacePalette = resolvedTheme.palette()
        self.dropContainerView = ShelfDropContainerView(
            shelfID: shelfID,
            stagingDirectory: stagingDirectory,
            stagingRoot: stagingRoot,
            frame: initialBounds
        )
        let glassView = ShelfGlassSurfaceView(frame: initialBounds)
        glassView.autoresizingMask = [.width, .height]
        glassView.cornerRadius = Constants.Shelf.cornerRadius
        glassView.style = .regular
        glassView.effectIsInteractive = false
        glassView.tintColor = self.surfacePalette.nsGlassTintColor
        self.glassEffectView = glassView

        let fallbackView = ShelfReducedTransparencySurfaceView(frame: initialBounds)
        fallbackView.autoresizingMask = [.width, .height]
        fallbackView.updatePalette(self.surfacePalette)
        self.reducedTransparencySurfaceView = fallbackView

        let contentHost = NSView(frame: initialBounds)
        contentHost.translatesAutoresizingMaskIntoConstraints = true
        contentHost.autoresizingMask = [.width, .height]
        contentHost.wantsLayer = true
        contentHost.layer?.backgroundColor = NSColor.clear.cgColor
        contentHost.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        contentHost.setContentHuggingPriority(.defaultLow, for: .horizontal)
        self.hostedContentContainer = contentHost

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
        appearance = resolvedTheme.nsAppearance

        // Explicitly allow shrinking down to a thin 14pt/26pt Auto-Hide strip
        // so the window frame ALWAYS stays 100% inside `screen.frame` (zero Spaces bleed!).
        minSize = NSSize(width: 10, height: 80)
        contentMinSize = NSSize(width: 10, height: 80)

        dropContainerView.autoresizingMask = [.width, .height]
        dropContainerView.wantsLayer = true
        // Leave `masksToBounds = false` on `dropContainerView` so `NSGlassEffectView` renders
        // its native macOS 27 outer specular rim and lensing without layer clipping.
        dropContainerView.layer?.masksToBounds = false

        dropContainerView.addSubview(glassEffectView)
        dropContainerView.addSubview(reducedTransparencySurfaceView)
        contentView = dropContainerView

        syncSurfacePresentationForAccessibility(force: true)

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleAccessibilityDisplayOptionsDidChange(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    override var canBecomeKey: Bool {
        (allowsKeyStatus || isRenamingShelf) && isVisible && !dropContainerView.highlightState.isAutoHidden
    }

    override var canBecomeMain: Bool {
        allowsMainStatus && isVisible
    }

    func acquireKeyFocusForKeyboard() {
        guard isVisible, !dropContainerView.highlightState.isAutoHidden else { return }
        allowsKeyStatus = true
        makeKey()
        if !isRenamingShelf {
            makeFirstResponder(self)
        }
    }

    func beginInlineRename() {
        guard isVisible, !dropContainerView.highlightState.isAutoHidden else { return }
        isRenamingShelf = true
        allowsKeyStatus = true
        makeKey()
    }

    func endInlineRename() {
        let wasRenaming = isRenamingShelf
        isRenamingShelf = false
        guard wasRenaming else { return }
        if allowsMainStatus {
            makeFirstResponder(self)
        } else {
            allowsKeyStatus = false
            if isKeyWindow {
                resignKey()
            }
        }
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
        let wasRenaming = isRenamingShelf
        super.resignKey()
        if wasRenaming {
            isRenamingShelf = false
            onRenameFocusLost?()
        }
        if !allowsMainStatus && !isRenamingShelf {
            allowsKeyStatus = false
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if isRenamingShelf {
            onCancelInlineRename?()
            return
        }
        if ShelfQuickLookController.shared.isPreviewing(shelfID: shelfID) {
            ShelfQuickLookController.shared.closePanel(restoreShelfFocus: true)
        } else {
            releaseKeyFocus()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }

        let modifiers = ShelfKeyboardModifiers(eventModifierFlags: event.modifierFlags)
        let command = ShelfKeyboardShortcutResolver.resolve(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifiers: modifiers,
            isRepeat: event.isARepeat,
            isRenamingShelf: isRenamingShelf,
            isFieldEditorActive: firstResponder is NSText
        )

        switch command {
        case .passThroughToTextEditor:
            if isRenamingShelf && modifiers.isEmpty && event.keyCode == ShelfKeyboardShortcutResolver.keyCodeEscape {
                onCancelInlineRename?()
                return true
            }
            if super.performKeyEquivalent(with: event) {
                return true
            }
            return forwardTextEditorKeyEquivalentIfNeeded(event, modifiers: modifiers)

        case .selectAll:
            onSelectAllRequested?()
            return true

        case .copy:
            onCopyRequested?()
            return true

        case .paste:
            onPasteRequested?()
            return true

        case .undo:
            onUndoRequested?()
            return true

        case .ignoreRepeat:
            return true

        case .deleteSelection, .quickLook, .escape, .navigateSelection, .unhandled:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = ShelfKeyboardModifiers(eventModifierFlags: event.modifierFlags)
        let isFieldEditor = firstResponder is NSText
        let command = ShelfKeyboardShortcutResolver.resolve(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifiers: modifiers,
            isRepeat: event.isARepeat,
            isRenamingShelf: isRenamingShelf,
            isFieldEditorActive: isFieldEditor
        )

        switch command {
        case .passThroughToTextEditor:
            if isRenamingShelf && !isFieldEditor && modifiers.isEmpty {
                if event.keyCode == ShelfKeyboardShortcutResolver.keyCodeEscape {
                    onCancelInlineRename?()
                    return
                }
                if event.keyCode == ShelfKeyboardShortcutResolver.keyCodeReturn
                    || event.keyCode == ShelfKeyboardShortcutResolver.keyCodeEnterKeypad {
                    onCommitInlineRename?()
                    return
                }
            }
            super.keyDown(with: event)

        case .deleteSelection:
            onDeleteSelection?()

        case .selectAll:
            onSelectAllRequested?()

        case .copy:
            onCopyRequested?()

        case .paste:
            onPasteRequested?()

        case .undo:
            onUndoRequested?()

        case .quickLook:
            onQuickLookRequested?()

        case .escape:
            if ShelfQuickLookController.shared.isPreviewing(shelfID: shelfID) {
                ShelfQuickLookController.shared.closePanel(restoreShelfFocus: true)
            } else {
                releaseKeyFocus()
            }

        case .navigateSelection(let delta):
            onNavigateSelection?(delta)

        case .ignoreRepeat:
            return

        case .unhandled:
            super.keyDown(with: event)
        }
    }

    /// Ensures standard text-editing shortcuts (`⌘A`/`⌘C`/`⌘V`/`⌘X`/`⌘Z`/`⇧⌘Z`) reach the active
    /// `NSTextView` field editor even while this `.nonactivatingPanel` belongs to an `.accessory` app.
    private func forwardTextEditorKeyEquivalentIfNeeded(
        _ event: NSEvent,
        modifiers: ShelfKeyboardModifiers
    ) -> Bool {
        guard let textView = firstResponder as? NSTextView else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if modifiers == .command {
            switch key {
            case "a":
                textView.selectAll(nil)
                return true
            case "c":
                textView.copy(nil)
                return true
            case "v":
                textView.paste(nil)
                return true
            case "x":
                textView.cut(nil)
                return true
            case "z":
                textView.undoManager?.undo()
                return true
            default:
                return false
            }
        }
        if modifiers == [.command, .shift], key == "z" {
            textView.undoManager?.redo()
            return true
        }
        return false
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
        attachedHostingView?.removeFromSuperview()
        attachedHostingView = hostingView
        // Use classic autoresizing rather than Auto Layout constraints pinned to contentView
        // so NSHostingView can NEVER propagate a child minWidth constraint up to NSWindow.minSize.
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.frame = hostedContentContainer.bounds
        hostingView.autoresizingMask = [.width, .height]
        hostingView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostingView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostedContentContainer.addSubview(hostingView)
        syncSurfacePresentationForAccessibility(force: true)
    }

    /// Synchronizes the `NSGlassEffectView` tint and Reduce Transparency opaque surface
    /// with the shelf's resolved theme palette (including `ColorVariationLevel`).
    func applySurfacePalette(_ palette: ResolvedShelfPalette, animated: Bool = false) {
        surfacePalette = palette
        reducedTransparencySurfaceView.updatePalette(palette)
        glassEffectView.cornerRadius = Constants.Shelf.cornerRadius
        glassEffectView.style = .regular

        guard !isUsingReducedTransparencyFallback else {
            glassEffectView.tintColor = palette.nsGlassTintColor
            return
        }

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                glassEffectView.animator().tintColor = palette.nsGlassTintColor
            }
        } else {
            glassEffectView.tintColor = palette.nsGlassTintColor
        }
    }

    @objc private func handleAccessibilityDisplayOptionsDidChange(_ notification: Notification) {
        syncSurfacePresentationForAccessibility(force: false)
    }

    /// Switches seamlessly between `NSGlassEffectView` (normal Liquid Glass) and a crisp
    /// non-transparent rounded backing whenever macOS Reduce Transparency toggles.
    func syncSurfacePresentationForAccessibility(force: Bool = false) {
        let shouldReduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        guard force || shouldReduceTransparency != isUsingReducedTransparencyFallback else { return }
        isUsingReducedTransparencyFallback = shouldReduceTransparency

        if shouldReduceTransparency {
            if glassEffectView.contentView != nil {
                glassEffectView.contentView = nil
            }
            glassEffectView.isHidden = true

            reducedTransparencySurfaceView.updatePalette(surfacePalette)
            reducedTransparencySurfaceView.isHidden = false
            if hostedContentContainer.superview !== reducedTransparencySurfaceView {
                hostedContentContainer.removeFromSuperview()
                hostedContentContainer.frame = reducedTransparencySurfaceView.bounds
                hostedContentContainer.autoresizingMask = [.width, .height]
                reducedTransparencySurfaceView.addSubview(hostedContentContainer)
            } else {
                hostedContentContainer.frame = reducedTransparencySurfaceView.bounds
            }
        } else {
            reducedTransparencySurfaceView.isHidden = true
            glassEffectView.isHidden = false
            glassEffectView.cornerRadius = Constants.Shelf.cornerRadius
            glassEffectView.style = .regular
            glassEffectView.tintColor = surfacePalette.nsGlassTintColor

            if glassEffectView.contentView !== hostedContentContainer {
                hostedContentContainer.removeFromSuperview()
                hostedContentContainer.frame = glassEffectView.bounds
                hostedContentContainer.autoresizingMask = [.width, .height]
                glassEffectView.contentView = hostedContentContainer
            } else {
                hostedContentContainer.frame = glassEffectView.bounds
            }
        }

        if let attachedHostingView {
            attachedHostingView.frame = hostedContentContainer.bounds
        }
    }

    /// Drives window frame and alpha transitions with native Apple spring physics
    /// (`CASpringAnimation(perceptualDuration:bounce:)`) while respecting macOS Reduce Motion
    /// by substituting short, zero-bounce crossfades or direct settles.
    func animatePanelFrame(
        to targetFrame: NSRect,
        alpha targetAlpha: CGFloat? = nil,
        perceptualDuration: TimeInterval = 0.32,
        bounce: CGFloat = 0.0,
        crossfadeOnlyWhenReduceMotion: Bool = false,
        completion: (@MainActor () -> Void)? = nil
    ) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if reduceMotion {
            animations = [:]
            if crossfadeOnlyWhenReduceMotion {
                let isDismissing = (targetAlpha ?? alphaValue) < 0.01
                if !isDismissing && frame != targetFrame {
                    setFrame(targetFrame, display: true)
                }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = isDismissing ? 0.14 : 0.15
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    if let targetAlpha {
                        self.animator().alphaValue = targetAlpha
                    }
                }, completionHandler: {
                    MainActor.assumeIsolated {
                        completion?()
                    }
                })
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.14
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    ctx.allowsImplicitAnimation = true
                    self.animator().setFrame(targetFrame, display: true)
                    if let targetAlpha {
                        self.animator().alphaValue = targetAlpha
                    }
                }, completionHandler: {
                    MainActor.assumeIsolated {
                        completion?()
                    }
                })
            }
            return
        }

        let frameSpring = CASpringAnimation(perceptualDuration: perceptualDuration, bounce: bounce)
        frameSpring.duration = frameSpring.settlingDuration

        let alphaAnimation = CABasicAnimation()
        alphaAnimation.duration = min(perceptualDuration * 0.72, 0.22)
        alphaAnimation.timingFunction = CAMediaTimingFunction(name: .easeOut)

        animations = [
            "frame": frameSpring,
            "alphaValue": alphaAnimation
        ]

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = frameSpring.settlingDuration
            ctx.allowsImplicitAnimation = true
            self.animator().setFrame(targetFrame, display: true)
            if let targetAlpha {
                self.animator().alphaValue = targetAlpha
            }
        }, completionHandler: {
            MainActor.assumeIsolated {
                completion?()
            }
        })
    }

    /// Slides the shelf smoothly horizontally into `targetFrame` from `startFrame` using
    /// critically damped deceleration (`bounce: 0.0`). When Reduce Motion is enabled, uses
    /// a fast opacity crossfade in place with zero horizontal travel, restoring `alphaValue == 1.0`.
    func slideInFromEdge(
        startFrame: NSRect,
        targetFrame: NSRect,
        isSharedEdge: Bool,
        perceptualDuration: TimeInterval = ShelfEdgeSlideGeometry.slideInDuration,
        completion: (@MainActor () -> Void)? = nil
    ) {
        prepareForShow()
        animations = [:]

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            setFrame(targetFrame, display: false)
            alphaValue = 0.0
            orderFrontRegardless()
        } else {
            setFrame(startFrame, display: false)
            alphaValue = isSharedEdge ? 0.0 : 1.0
            orderFrontRegardless()
        }

        animatePanelFrame(
            to: targetFrame,
            alpha: 1.0,
            perceptualDuration: perceptualDuration,
            bounce: 0.0,
            crossfadeOnlyWhenReduceMotion: true,
            completion: { [weak self] in
                self?.alphaValue = 1.0
                completion?()
            }
        )
    }

    /// Slides the shelf smoothly horizontally off its docked screen edge toward `endFrame`
    /// using critically damped deceleration (`bounce: 0.0`), or fast opacity crossfade when
    /// Reduce Motion is enabled. Calls `prepareForHide()` up front to keep CoreDrag safe.
    func slideOutToEdge(
        endFrame: NSRect,
        isSharedEdge: Bool,
        perceptualDuration: TimeInterval = ShelfEdgeSlideGeometry.slideOutDuration,
        completion: (@MainActor () -> Void)? = nil
    ) {
        prepareForHide()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let targetAlpha: CGFloat = (reduceMotion || isSharedEdge) ? 0.0 : 1.0

        animatePanelFrame(
            to: endFrame,
            alpha: targetAlpha,
            perceptualDuration: perceptualDuration,
            bounce: 0.0,
            crossfadeOnlyWhenReduceMotion: true,
            completion: completion
        )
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
        if isRenamingShelf {
            isRenamingShelf = false
            onRenameFocusLost?()
        }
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
        NSWorkspace.shared.notificationCenter.removeObserver(
            self,
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        prepareForHide()
        onManualMoveBegan = nil
        onManualMoveUpdated = nil
        onManualMoveEnded = nil
        onQuickLookRequested = nil
        onNavigateSelection = nil
        onDeleteSelection = nil
        onSelectAllRequested = nil
        onCopyRequested = nil
        onPasteRequested = nil
        onUndoRequested = nil
        onRenameFocusLost = nil
        onCommitInlineRename = nil
        onCancelInlineRename = nil
        onHideRequested = nil
        dropContainerView.onItemsDropped = nil
        dropContainerView.onHoverChanged = nil
        dropContainerView.onDragHoverChanged = nil
        dropContainerView.onDraggingSessionEnded = nil
        isReleasedWhenClosed = false
        attachedHostingView?.removeFromSuperview()
        attachedHostingView = nil
        glassEffectView.contentView = nil
        hostedContentContainer.removeFromSuperview()
        for subview in dropContainerView.subviews {
            subview.removeFromSuperview()
        }
        contentView = nil
        close()
    }
}
