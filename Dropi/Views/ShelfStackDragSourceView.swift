import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// SwiftUI bridge for shelf row and stack drag-out supporting single-item, multi-selection,
/// and all-items multi-item `NSDraggingSession` drags with Option-drag `.copy` support.
struct ShelfInteractiveDragSource: NSViewRepresentable {
    let shelfID: UUID
    let resolveDragItems: () -> [ShelfItem]
    let contextMenuItem: ShelfItem?
    var allowsInShelfReorder: Bool = false
    var isAccessibilityElementEnabled: Bool = false
    var accessibilityLabelText: String? = nil
    var accessibilityHintText: String? = nil
    var onDragCompleted: ((Set<UUID>, Set<String>) -> Void)?
    var onTap: ((Bool, Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onQuickLookItem: ((ShelfItem) -> Void)?
    var onRemoveItem: ((ShelfItem) -> Void)?
    var onSelectAll: (() -> Void)?
    var onCopySelection: (() -> Void)?
    var onClearShelf: (() -> Void)?
    var onHoverChanged: ((Bool, NSRect, NSRect) -> Void)?
    var onPressChanged: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> ShelfInteractiveDragSourceNSView {
        ShelfInteractiveDragSourceNSView()
    }

    func updateNSView(_ nsView: ShelfInteractiveDragSourceNSView, context: Context) {
        nsView.shelfID = shelfID
        nsView.resolveDragItems = resolveDragItems
        nsView.contextMenuItem = contextMenuItem
        nsView.allowsInShelfReorder = allowsInShelfReorder
        nsView.isAccessibilityElementEnabled = isAccessibilityElementEnabled
        nsView.accessibilityLabelText = accessibilityLabelText
        nsView.accessibilityHintText = accessibilityHintText
        nsView.onDragCompleted = onDragCompleted
        nsView.onTap = onTap
        nsView.onDoubleClick = onDoubleClick
        nsView.onQuickLookItem = onQuickLookItem
        nsView.onRemoveItem = onRemoveItem
        nsView.onSelectAll = onSelectAll
        nsView.onCopySelection = onCopySelection
        nsView.onClearShelf = onClearShelf
        nsView.onHoverChanged = onHoverChanged
        nsView.onPressChanged = onPressChanged
    }
}

/// AppKit `NSDraggingSource` backing single-item and multi-item stack drag-out from a shelf.
/// - Validates and preserves item order via `ShelfStackPayloadPlanner`.
/// - Resolves Option-drag `.copy` vs default `.move` via `ShelfDragOperationResolver`,
///   and enables dynamic mid-drag Option modifier updates (`ignoreModifierKeys(for:) == false`).
final class ShelfInteractiveDragSourceNSView: NSView, NSDraggingSource {
    var shelfID: UUID = UUID()
    var resolveDragItems: (() -> [ShelfItem])?
    var contextMenuItem: ShelfItem?
    var allowsInShelfReorder: Bool = false
    var isAccessibilityElementEnabled: Bool = false
    var accessibilityLabelText: String? = nil
    var accessibilityHintText: String? = nil
    var onDragCompleted: ((Set<UUID>, Set<String>) -> Void)?
    var onTap: ((Bool, Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onQuickLookItem: ((ShelfItem) -> Void)?
    var onRemoveItem: ((ShelfItem) -> Void)?
    var onSelectAll: (() -> Void)?
    var onCopySelection: (() -> Void)?
    var onClearShelf: (() -> Void)?
    var onHoverChanged: ((Bool, NSRect, NSRect) -> Void)?
    var onPressChanged: ((Bool) -> Void)?

    private var mouseDownLocation: NSPoint?
    private var mouseDownEvent: NSEvent?
    private var draggedItemIDs: Set<UUID> = []
    private var draggedContainsTemporaryCopy: Bool = false
    private var startedWithOptionCopy: Bool = false
    private var lastObservedOptionPressed: Bool = false
    private var trackingAreaRef: NSTrackingArea?
    private var isPointerInside: Bool = false
    private var isPressed: Bool = false
    private let dragThreshold: CGFloat = 4.0

    /// Returns the default outside-application `NSDragOperation` mask for staged temporary copies
    /// vs regular shelf items (without Option held), delegating to `ShelfDragOperationResolver`.
    static func outsideApplicationOperationMask(containsTemporaryCopy: Bool) -> NSDragOperation {
        ShelfDragOperationResolver.sourceOperationMask(
            for: .outsideApplication,
            optionKeyPressed: false,
            containsTemporaryCopy: containsTemporaryCopy
        )
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    // MARK: - NSAccessibility (Stack Drag Pill)

    override func isAccessibilityElement() -> Bool {
        isAccessibilityElementEnabled
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        isAccessibilityElementEnabled ? .button : nil
    }

    override func accessibilityLabel() -> String? {
        isAccessibilityElementEnabled ? accessibilityLabelText : nil
    }

    override func accessibilityHelp() -> String? {
        isAccessibilityElementEnabled ? accessibilityHintText : nil
    }

    private func pointerIsInsideVisibleBounds() -> Bool {
        guard let window, window.isVisible, !window.ignoresMouseEvents else { return false }
        let visibleBounds = bounds.intersection(visibleRect)
        guard !visibleBounds.isNull, !visibleBounds.isEmpty else { return false }
        let rectInWindow = convert(visibleBounds, to: nil)
        let screenRect = window.convertToScreen(rectInWindow).intersection(window.frame)
        guard !screenRect.isNull, !screenRect.isEmpty else { return false }
        return screenRect.contains(NSEvent.mouseLocation)
    }

    private func setPressed(_ pressed: Bool) {
        guard isPressed != pressed else { return }
        isPressed = pressed
        onPressChanged?(pressed)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if isPressed {
                isPressed = false
                DispatchQueue.main.async { [weak self] in
                    self?.onPressChanged?(false)
                }
            }
            if isPointerInside {
                isPointerInside = false
                DispatchQueue.main.async { [weak self] in
                    self?.onHoverChanged?(false, .zero, .zero)
                }
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let currentlyInside = pointerIsInsideVisibleBounds()
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        if currentlyInside {
            options.insert(.assumeInside)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: options,
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area

        if isPointerInside && !currentlyInside {
            isPointerInside = false
            DispatchQueue.main.async { [weak self] in
                self?.onHoverChanged?(false, .zero, .zero)
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isPointerInside = true
        let rowScreenRect: NSRect
        let shelfScreenRect: NSRect
        if let window {
            let rectInWindow = convert(bounds, to: nil)
            rowScreenRect = window.convertToScreen(rectInWindow)
            shelfScreenRect = window.frame
        } else {
            rowScreenRect = .zero
            shelfScreenRect = .zero
        }
        onHoverChanged?(true, rowScreenRect, shelfScreenRect)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isPointerInside = false
        onHoverChanged?(false, .zero, .zero)
    }

    // MARK: - NSDraggingSource

    /// Honors dynamic Option/Command modifier key transitions mid-drag in AppKit.
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        false
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        let optionPressed = startedWithOptionCopy || NSEvent.modifierFlags.contains(.option)
        return ShelfDragOperationResolver.sourceOperationMask(
            for: ShelfDragContext(appKitContext: context),
            optionKeyPressed: optionPressed,
            containsTemporaryCopy: draggedContainsTemporaryCopy
        )
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        ShelfQuickLookController.shared.closeIfShowing(forShelfID: shelfID)
        (window as? ShelfWindow)?.releaseKeyFocus()
        FilenameTooltipController.shared.hide()
        SelfDragState.begin(fromShelf: shelfID)
        ShelfReorderDragState.begin(
            shelfID: shelfID,
            itemIDs: draggedItemIDs,
            allowsInShelfReorder: allowsInShelfReorder
        )
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        lastObservedOptionPressed = NSEvent.modifierFlags.contains(.option)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        let completedInShelfReorder = ShelfReorderDragState.consumeInShelfReorderCompleted()
        ShelfReorderDragState.reset()
        (window as? ShelfWindow)?.dropContainerView.highlightState.reorderInsertionIndex = nil
        let adoptedPaths = SelfDragState.consumeAdoptedStagedSourcePaths()
        SelfDragState.end()
        GlobalDragMonitor.shared.syncAfterInternalDragEnded()

        let finishedIDs = draggedItemIDs
        let optionCopyForced = startedWithOptionCopy
            || NSEvent.modifierFlags.contains(.option)
            || (lastObservedOptionPressed && operation == .copy)

        draggedItemIDs = []
        draggedContainsTemporaryCopy = false
        startedWithOptionCopy = false
        lastObservedOptionPressed = false
        setPressed(false)

        let droppedOnSameShelf = completedInShelfReorder || (window?.frame.contains(screenPoint) ?? false)
        let shouldRemove = ShelfDragOperationResolver.shouldRemoveDraggedItemsFromShelf(
            completedOperation: operation,
            droppedOnSameShelf: droppedOnSameShelf,
            optionCopyForced: optionCopyForced,
            autoRemoveOnDragOut: AppSettings.shared.autoRemoveOnDragOut
        )
        if shouldRemove, !finishedIDs.isEmpty {
            onDragCompleted?(finishedIDs, adoptedPaths)
        }

        if let shelfWindow = window as? ShelfWindow,
           !shelfWindow.frame.contains(NSEvent.mouseLocation) {
            shelfWindow.dropContainerView.onHoverChanged?(false)
        }
    }

    // MARK: - Pointer & Stack Drag Initiation

    override func mouseDown(with event: NSEvent) {
        FilenameTooltipController.shared.hide()
        mouseDownLocation = event.locationInWindow
        mouseDownEvent = event
        setPressed(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startLocation = mouseDownLocation else { return }
        let current = event.locationInWindow
        let dx = current.x - startLocation.x
        let dy = current.y - startLocation.y
        guard (dx * dx + dy * dy).squareRoot() >= dragThreshold else { return }

        let candidateItems = resolveDragItems?() ?? []
        guard !candidateItems.isEmpty else { return }

        let descriptors = candidateItems.map(\.dragPayloadDescriptor)
        let prepared = ShelfStackPayloadPlanner.prepareStack(
            from: descriptors,
            fileExists: { FileManager.default.fileExists(atPath: $0.path) }
        )
        guard !prepared.isEmpty else { return }

        let itemsByID = Dictionary(
            candidateItems.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let orderedValidItems = prepared.itemIDs.compactMap { itemsByID[$0] }
        guard !orderedValidItems.isEmpty else { return }

        FilenameTooltipController.shared.hide()

        let anchorInView = convert(startLocation, from: nil)
        let originEvent = mouseDownEvent ?? event
        let optionAtStart = originEvent.modifierFlags.contains(.option)
            || event.modifierFlags.contains(.option)
            || NSEvent.modifierFlags.contains(.option)

        mouseDownLocation = nil
        mouseDownEvent = nil

        let draggingItems = ShelfItemDragWriter.draggingItems(for: orderedValidItems, anchorPoint: anchorInView)
        guard !draggingItems.isEmpty else { return }

        draggedItemIDs = Set(orderedValidItems.map(\.id))
        draggedContainsTemporaryCopy = prepared.containsTemporaryCopy
        startedWithOptionCopy = optionAtStart
        lastObservedOptionPressed = optionAtStart

        let session = beginDraggingSession(with: draggingItems, event: originEvent, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = prepared.isMultiItemStack ? .pile : .none
    }

    override func mouseUp(with event: NSEvent) {
        setPressed(false)
        guard mouseDownLocation != nil else { return }
        mouseDownLocation = nil
        mouseDownEvent = nil

        if event.clickCount == 2 {
            onDoubleClick?()
        } else {
            let cmd = event.modifierFlags.contains(.command)
            let shift = event.modifierFlags.contains(.shift)
            onTap?(cmd, shift)
            (window as? ShelfWindow)?.acquireKeyFocusForKeyboard()
        }
    }

    // MARK: - Context Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        FilenameTooltipController.shared.hide()
        let menu = NSMenu()

        if let item = contextMenuItem {
            let quickLookItem = NSMenuItem(title: "Quick Look", action: #selector(handleQuickLook), keyEquivalent: "")
            quickLookItem.target = self
            menu.addItem(quickLookItem)

            if item.canOpen {
                let openItem = NSMenuItem(title: "Open", action: #selector(handleOpen), keyEquivalent: "")
                openItem.target = self
                menu.addItem(openItem)
            }
            if item.canRevealInFinder {
                let revealItem = NSMenuItem(title: "Show in Finder", action: #selector(handleReveal), keyEquivalent: "")
                revealItem.target = self
                menu.addItem(revealItem)
            }

            let copyItem = NSMenuItem(title: "Copy", action: #selector(handleCopy), keyEquivalent: "")
            copyItem.target = self
            menu.addItem(copyItem)

            if item.canSaveAsFile {
                let ext = item.suggestedExportFilename.split(separator: ".").last.map(String.init) ?? "file"
                let saveItem = NSMenuItem(title: "Save as .\(ext) File…", action: #selector(handleSaveAsFile), keyEquivalent: "")
                saveItem.target = self
                menu.addItem(saveItem)
            }

            menu.addItem(.separator())

            let selectAllItem = NSMenuItem(title: "Select All in Shelf", action: #selector(handleSelectAll), keyEquivalent: "")
            selectAllItem.target = self
            menu.addItem(selectAllItem)

            let removeItem = NSMenuItem(title: "Remove from Shelf", action: #selector(handleRemove), keyEquivalent: "")
            removeItem.target = self
            menu.addItem(removeItem)
        } else {
            let copyAll = NSMenuItem(title: "Copy Items", action: #selector(handleCopySelection), keyEquivalent: "")
            copyAll.target = self
            menu.addItem(copyAll)

            let selectAllItem = NSMenuItem(title: "Select All in Shelf", action: #selector(handleSelectAll), keyEquivalent: "")
            selectAllItem.target = self
            menu.addItem(selectAllItem)

            menu.addItem(.separator())

            let clearAll = NSMenuItem(title: "Clear This Shelf", action: #selector(handleClearShelf), keyEquivalent: "")
            clearAll.target = self
            menu.addItem(clearAll)
        }

        return menu.items.isEmpty ? nil : menu
    }

    @objc private func handleQuickLook() {
        guard let item = contextMenuItem else { return }
        onQuickLookItem?(item)
    }

    @objc private func handleOpen() {
        contextMenuItem?.openItem()
    }

    @objc private func handleReveal() {
        contextMenuItem?.revealInFinder()
    }

    @objc private func handleCopy() {
        contextMenuItem?.copyToGeneralPasteboard()
    }

    @objc private func handleSaveAsFile() {
        contextMenuItem?.saveAsFile()
    }

    @objc private func handleRemove() {
        guard let item = contextMenuItem else { return }
        onRemoveItem?(item)
    }

    @objc private func handleSelectAll() {
        onSelectAll?()
    }

    @objc private func handleCopySelection() {
        onCopySelection?()
    }

    @objc private func handleClearShelf() {
        onClearShelf?()
    }
}
