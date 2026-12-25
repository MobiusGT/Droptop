import AppKit
import Combine
import SwiftUI

/// Single mutually-exclusive hover coordinator for all rows in a shelf.
/// Guarantees at most ONE row can ever display hovered chrome (highlight + Eye/X buttons),
/// and reconciles hover against live clipped screen rects on every scroll offset change
/// so scrolling rapidly past many rows never leaves stale hovered rows behind.
@MainActor
final class ShelfRowHoverCoordinator: ObservableObject {
    @Published private(set) var hoveredItemID: UUID?

    private struct WeakRowView {
        weak var view: ShelfRowHoverTrackerNSView?
    }

    private var rowViews: [UUID: WeakRowView] = [:]
    private var hasScheduledReconcile = false

    func register(_ view: ShelfRowHoverTrackerNSView, for itemID: UUID) {
        rowViews[itemID] = WeakRowView(view: view)
    }

    func unregister(_ view: ShelfRowHoverTrackerNSView, for itemID: UUID) {
        if let existing = rowViews[itemID], existing.view == nil || existing.view === view {
            rowViews.removeValue(forKey: itemID)
        }
        if hoveredItemID == itemID {
            scheduleReconcile()
        }
    }

    func setHovered(itemID: UUID, isHovered: Bool) {
        if isHovered {
            if hoveredItemID != itemID {
                hoveredItemID = itemID
            }
        } else if hoveredItemID == itemID {
            hoveredItemID = nil
        }
    }

    func clearHover() {
        if hoveredItemID != nil {
            hoveredItemID = nil
        }
    }

    func scheduleReconcile() {
        guard !hasScheduledReconcile else { return }
        hasScheduledReconcile = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hasScheduledReconcile = false
            self.reconcileWithLivePointer()
        }
    }

    func reconcileWithLivePointer(at screenPoint: NSPoint = NSEvent.mouseLocation) {
        var matchedID: UUID?
        var staleIDs: [UUID] = []

        for (itemID, entry) in rowViews {
            guard let view = entry.view else {
                staleIDs.append(itemID)
                continue
            }
            if matchedID == nil, view.containsScreenPointInVisibleBounds(screenPoint) {
                matchedID = itemID
            }
        }

        for id in staleIDs {
            rowViews.removeValue(forKey: id)
        }

        if hoveredItemID != matchedID {
            hoveredItemID = matchedID
        }
    }

    func pruneHover(validItemIDs: Set<UUID>) {
        if let current = hoveredItemID, !validItemIDs.contains(current) {
            hoveredItemID = nil
        }
    }

    /// Maps a window-space drag location to a live insertion gap index (`0...orderedItemIDs.count`)
    /// using the currently mounted row views' live window-space geometry (scroll-offset accurate).
    func resolveInsertionIndex(
        atWindowPoint windowPoint: NSPoint,
        orderedItemIDs: [UUID]
    ) -> Int? {
        guard !orderedItemIDs.isEmpty else { return nil }

        var visibleRows: [(index: Int, frameInWindow: NSRect, view: ShelfRowHoverTrackerNSView)] = []
        visibleRows.reserveCapacity(orderedItemIDs.count)

        for (index, itemID) in orderedItemIDs.enumerated() {
            guard let view = rowViews[itemID]?.view,
                  let window = view.window,
                  window.isVisible else {
                continue
            }
            let visibleBounds = view.bounds.intersection(view.visibleRect)
            guard !visibleBounds.isNull, !visibleBounds.isEmpty,
                  visibleBounds.width >= 2, visibleBounds.height >= 2 else {
                continue
            }
            let frameInWindow = view.convert(view.bounds, to: nil)
            visibleRows.append((index: index, frameInWindow: frameInWindow, view: view))
        }

        guard !visibleRows.isEmpty else { return nil }

        let listBoundsInWindow: NSRect
        if let scrollView = visibleRows.first?.view.enclosingScrollView {
            listBoundsInWindow = scrollView.convert(scrollView.bounds, to: nil)
        } else {
            var union = visibleRows[0].frameInWindow
            for row in visibleRows.dropFirst() {
                union = union.union(row.frameInWindow)
            }
            listBoundsInWindow = union.insetBy(dx: -8, dy: -12)
        }

        guard listBoundsInWindow.contains(windowPoint) else {
            return nil
        }

        let midYs = visibleRows.map { $0.frameInWindow.midY }
        let localGap = ShelfReorderPolicy.insertionIndex(
            forPointerY: windowPoint.y,
            rowMidYs: midYs,
            isYIncreasingDownward: false
        )

        if localGap < visibleRows.count {
            return visibleRows[localGap].index
        }
        return visibleRows[visibleRows.count - 1].index + 1
    }
}

/// Zero-hit-testing AppKit view spanning a full row (`[Checkbox | Body | Eye + X]`)
/// so moving smoothly across row controls never flickers hover, while `updateTrackingAreas`
/// and scroll reconciliation prevent macOS from leaving stale hover behind on scrolled rows.
struct ShelfRowHoverTracker: NSViewRepresentable {
    let itemID: UUID
    let coordinator: ShelfRowHoverCoordinator

    func makeNSView(context: Context) -> ShelfRowHoverTrackerNSView {
        let view = ShelfRowHoverTrackerNSView()
        view.configure(itemID: itemID, coordinator: coordinator)
        return view
    }

    func updateNSView(_ nsView: ShelfRowHoverTrackerNSView, context: Context) {
        nsView.configure(itemID: itemID, coordinator: coordinator)
    }

    static func dismantleNSView(_ nsView: ShelfRowHoverTrackerNSView, coordinator: ()) {
        nsView.unregister()
    }
}

final class ShelfRowHoverTrackerNSView: NSView {
    private weak var coordinator: ShelfRowHoverCoordinator?
    private var itemID: UUID?
    private var trackingAreaRef: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func isAccessibilityElement() -> Bool {
        false
    }

    func configure(itemID: UUID, coordinator: ShelfRowHoverCoordinator) {
        if self.itemID != itemID || self.coordinator !== coordinator {
            unregister()
            self.itemID = itemID
            self.coordinator = coordinator
        }
        if window != nil {
            coordinator.register(self, for: itemID)
        }
    }

    func unregister() {
        if let itemID, let coordinator {
            coordinator.unregister(self, for: itemID)
        }
        itemID = nil
        coordinator = nil
    }

    func containsScreenPointInVisibleBounds(_ screenPoint: NSPoint) -> Bool {
        guard let window, window.isVisible, !window.ignoresMouseEvents else { return false }
        if let shelfWindow = window as? ShelfWindow,
           shelfWindow.dropContainerView.highlightState.isAutoHidden {
            return false
        }
        let visibleBounds = bounds.intersection(visibleRect)
        guard !visibleBounds.isNull, !visibleBounds.isEmpty,
              visibleBounds.width >= 2, visibleBounds.height >= 2 else {
            return false
        }
        let rectInWindow = convert(visibleBounds, to: nil)
        let screenRect = window.convertToScreen(rectInWindow).intersection(window.frame)
        guard !screenRect.isNull, !screenRect.isEmpty else { return false }
        return screenRect.contains(screenPoint)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let itemID, let coordinator else { return }
        if window != nil {
            coordinator.register(self, for: itemID)
        } else {
            coordinator.unregister(self, for: itemID)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let isCurrentlyInside = containsScreenPointInVisibleBounds(NSEvent.mouseLocation)
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        if isCurrentlyInside {
            options.insert(.assumeInside)
        }
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area

        if let itemID, let coordinator {
            let currentlyMarkedHovered = (coordinator.hoveredItemID == itemID)
            if isCurrentlyInside != currentlyMarkedHovered {
                coordinator.scheduleReconcile()
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard let itemID else { return }
        coordinator?.setHovered(itemID: itemID, isHovered: true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard let itemID else { return }
        coordinator?.setHovered(itemID: itemID, isHovered: false)
    }
}

struct ShelfItemRowView: View {
    let shelfID: UUID
    let item: ShelfItem
    let itemIndex: Int
    let itemCount: Int
    let theme: ShelfTheme
    let palette: ResolvedShelfPalette
    let colorVariation: ShelfColorVariation
    let hoverCoordinator: ShelfRowHoverCoordinator
    let isHovered: Bool
    let isAutoHidden: Bool
    let isSelected: Bool
    let hasAnySelection: Bool
    let showsReorderIndicatorAbove: Bool
    let showsReorderIndicatorBelow: Bool
    let resolveDragItems: () -> [ShelfItem]
    let resolveFilingItems: () -> [ShelfItem]
    let onToggleCheckbox: () -> Void
    let onTapRow: (Bool, Bool) -> Void
    let onDragCompleted: (Set<UUID>, Set<String>) -> Void
    let onQuickLook: () -> Void
    let onRemove: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onFileItems: (Set<UUID>, URL, ShelfFilingOperation) -> Void
    let onChooseFilingFolder: (Set<UUID>, ShelfFilingOperation) -> Void
    let onSelectAll: () -> Void
    let onCopySelection: () -> Void
    let onClearShelf: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var nameAvailableWidth: CGFloat = 0

    private var canMoveUp: Bool {
        ShelfReorderPolicy.canMove(itemIndex: itemIndex, itemCount: itemCount, direction: .up)
    }

    private var canMoveDown: Bool {
        ShelfReorderPolicy.canMove(itemIndex: itemIndex, itemCount: itemCount, direction: .down)
    }

    private var rowAccessibilityLabel: String {
        ShelfAccessibilityFormatter.rowLabel(
            displayName: item.displayName,
            subtitle: item.subtitle,
            kindLabel: item.accessibilityKindLabel,
            isSelected: isSelected
        )
    }

    private var isRowHovered: Bool {
        // `DemoScenePresentation.forcedHoverItemID` is only ever set by `--demo-scene=overview`.
        (isHovered || DemoScenePresentation.forcedHoverItemID == item.id) && !isAutoHidden
    }

    private var isNameTruncated: Bool {
        guard nameAvailableWidth > 10 else { return false }
        let naturalWidth = NSString(string: item.displayName)
            .size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)])
            .width
        return naturalWidth > (nameAvailableWidth - 4)
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onToggleCheckbox) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(
                        isSelected
                            ? palette.accentColor
                            : palette.secondaryTextColor.opacity(isRowHovered || hasAnySelection ? 0.90 : 0.42)
                    )
                    .frame(width: 22, height: 22)
                    .hoverDarken(in: Circle(), isActive: isRowHovered) { hovering in
                        if hovering {
                            FilenameTooltipController.shared.hide(forToken: item.id)
                        }
                    }
                    .accessibilityHidden(true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect \(item.displayName)" : "Select \(item.displayName)")
            .accessibilityHint("Toggles selection for this item.")
            .help(isSelected ? "Deselect item" : "Select item")

            HStack(spacing: 8) {
                itemThumbnail
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(palette.borderColor, lineWidth: 0.75)
                    }
                    .background {
                        ShelfItemIconAnchor(shelfID: shelfID, itemID: item.id)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.primaryTextColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            GeometryReader { geo in
                                Color.clear
                                    .onAppear { nameAvailableWidth = geo.size.width }
                                    .onChange(of: geo.size.width) { _, newWidth in
                                        nameAvailableWidth = newWidth
                                    }
                            }
                        }

                    HStack(spacing: 5) {
                        Text(item.subtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(palette.secondaryTextColor)
                            .lineLimit(1)

                        if shouldShowTypeTag {
                            Text(item.badgeLabel)
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(palette.secondaryTextColor)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(palette.controlFill, in: Capsule())
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay {
                ShelfInteractiveDragSource(
                    shelfID: shelfID,
                    resolveDragItems: resolveDragItems,
                    contextMenuItem: item,
                    allowsInShelfReorder: true,
                    isAccessibilityElementEnabled: false,
                    onDragCompleted: onDragCompleted,
                    onTap: onTapRow,
                    onDoubleClick: { item.openItem() },
                    onQuickLookItem: { _ in onQuickLook() },
                    onRemoveItem: { _ in onRemove() },
                    onSelectAll: onSelectAll,
                    onCopySelection: onCopySelection,
                    onClearShelf: onClearShelf,
                    onHoverChanged: { hovering, _, shelfRect in
                        handleBodyHover(hovering, shelfScreenRect: shelfRect)
                    }
                )
                .accessibilityHidden(true)
            }

            // Permanently reserved width for Quick Look + Remove eliminates hover text spasm completely
            HStack(spacing: 2) {
                Button(action: onQuickLook) {
                    Image(systemName: "eye")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.secondaryTextColor)
                        .frame(width: 22, height: 22)
                        .background(palette.controlFill, in: Circle())
                        .hoverDarken(in: Circle(), isActive: isRowHovered) { hovering in
                            if hovering {
                                FilenameTooltipController.shared.hide(forToken: item.id)
                            }
                        }
                        .accessibilityHidden(true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Quick Look \(item.displayName)")
                .accessibilityHint("Previews this item with Quick Look.")
                .help("Quick Look")

                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(palette.secondaryTextColor)
                        .frame(width: 22, height: 22)
                        .background(palette.controlFill, in: Circle())
                        .hoverDarken(in: Circle(), isActive: isRowHovered) { hovering in
                            if hovering {
                                FilenameTooltipController.shared.hide(forToken: item.id)
                            }
                        }
                        .accessibilityHidden(true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(item.displayName)")
                .accessibilityHint("Removes this item from the shelf.")
                .help("Remove from shelf")
            }
            .opacity(isRowHovered ? 1.0 : 0.0)
            .scaleEffect(isRowHovered || reduceMotion ? 1.0 : 0.92)
            .allowsHitTesting(isRowHovered)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(rowBackgroundColor)
                ShelfRowHoverTracker(itemID: item.id, coordinator: hoverCoordinator)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(rowBorderColor, lineWidth: isSelected ? 1.15 : 0.75)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            reorderInsertionIndicator
                .opacity(showsReorderIndicatorAbove ? 1.0 : 0.0)
                .offset(y: -3)
        }
        .overlay(alignment: .bottom) {
            reorderInsertionIndicator
                .opacity(showsReorderIndicatorBelow ? 1.0 : 0.0)
                .offset(y: 3)
        }
        .scaleEffect(isRowHovered && !reduceMotion ? 1.01 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            ShelfItemContextMenuOverlay(
                shelfID: shelfID,
                item: item,
                isAutoHidden: isAutoHidden,
                resolveFilingItems: resolveFilingItems,
                onQuickLook: onQuickLook,
                onRemove: onRemove,
                onSelectAll: onSelectAll,
                onFileItems: onFileItems,
                onChooseFilingFolder: onChooseFilingFolder
            )
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(rowAccessibilityLabel)
        .accessibilityHint(ShelfAccessibilityFormatter.rowHint(canOpen: item.canOpen))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: Text("Quick Look"), onQuickLook)
        .accessibilityAction(named: Text(isSelected ? "Deselect" : "Select"), onToggleCheckbox)
        .accessibilityAction(named: Text("Remove"), onRemove)
        .accessibilityActions {
            if canMoveUp {
                Button("Move Up", action: onMoveUp)
            }
            if canMoveDown {
                Button("Move Down", action: onMoveDown)
            }
        }
        .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: isRowHovered)
        .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: isSelected)
        .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: showsReorderIndicatorAbove)
        .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: showsReorderIndicatorBelow)
        .onDisappear {
            FilenameTooltipController.shared.hide(forToken: item.id)
        }
    }

    private var reorderInsertionIndicator: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(palette.accentColor)
                .frame(width: 5, height: 5)
            Capsule()
                .fill(palette.accentColor)
                .frame(height: 2)
        }
        .padding(.horizontal, 4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var rowBorderColor: Color {
        if isSelected {
            return palette.accentColor.opacity(reduceTransparency ? 0.85 : 0.65)
        }
        if isRowHovered {
            return palette.borderColor.opacity(reduceTransparency ? 0.90 : 0.65)
        }
        return reduceTransparency ? palette.dividerColor.opacity(0.60) : .clear
    }

    private func handleBodyHover(_ hovering: Bool, shelfScreenRect: NSRect) {
        if hovering && !isAutoHidden && isNameTruncated && shelfScreenRect != .zero {
            FilenameTooltipController.shared.scheduleShow(
                text: item.displayName,
                token: item.id,
                shelfScreenRect: shelfScreenRect,
                theme: theme,
                colorVariation: colorVariation
            )
        } else {
            FilenameTooltipController.shared.hide(forToken: item.id)
        }
    }

    private var rowBackgroundColor: Color {
        if isSelected {
            return palette.accentColor.opacity(palette.isLightTheme ? 0.16 : 0.22)
        }
        if isRowHovered {
            return palette.rowHoverFill
        }
        return palette.rowFill
    }

    private var shouldShowTypeTag: Bool {
        switch item.kind {
        case .webURL, .text, .image:
            return true
        case .file, .folder:
            return false
        }
    }

    @ViewBuilder
    private var itemThumbnail: some View {
        switch item.kind {
        case .file:
            if let thumb = item.thumbnail {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    palette.controlFill
                    Image(nsImage: item.fallbackIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 24, height: 24)
                }
            }

        case .folder:
            ZStack {
                palette.controlFill
                Image(nsImage: item.thumbnail ?? item.fallbackIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 26, height: 26)
            }

        case .image:
            if let img = item.thumbnail {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                symbolThumb("photo.fill", tint: .blue)
            }

        case .webURL:
            symbolThumb("globe", tint: .teal)

        case .text:
            symbolThumb("doc.text.fill", tint: .orange)
        }
    }

    private func symbolThumb(_ symbol: String, tint: Color) -> some View {
        ZStack {
            tint.opacity(0.18)
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
        }
    }
}

/// Topmost context-menu-only AppKit overlay for a shelf row so right-click and Control+Click
/// anywhere on the row open one unified, duplicate-free `NSMenu` (with Open With, Copy to… /
/// Move to… recent folders, Reveal in Finder, Copy Path, async off-`@MainActor` Compress as ZIP,
/// and native Share / AirDrop…) while returning `nil` from `hitTest(_:)` for all left-clicks,
/// drags, hovers, and button taps.
private struct ShelfItemContextMenuOverlay: NSViewRepresentable {
    let shelfID: UUID
    let item: ShelfItem
    let isAutoHidden: Bool
    let resolveFilingItems: () -> [ShelfItem]
    let onQuickLook: () -> Void
    let onRemove: () -> Void
    let onSelectAll: () -> Void
    let onFileItems: (Set<UUID>, URL, ShelfFilingOperation) -> Void
    let onChooseFilingFolder: (Set<UUID>, ShelfFilingOperation) -> Void

    func makeNSView(context: Context) -> ShelfItemContextMenuOverlayNSView {
        ShelfItemContextMenuOverlayNSView()
    }

    func updateNSView(_ nsView: ShelfItemContextMenuOverlayNSView, context: Context) {
        nsView.shelfID = shelfID
        nsView.item = item
        nsView.isAutoHidden = isAutoHidden
        nsView.resolveFilingItems = resolveFilingItems
        nsView.onQuickLook = onQuickLook
        nsView.onRemove = onRemove
        nsView.onSelectAll = onSelectAll
        nsView.onFileItems = onFileItems
        nsView.onChooseFilingFolder = onChooseFilingFolder
        // No-op unless a `--demo-scene` capture preset targets this row.
        DemoScenePresentation.registerAnchorIfNeeded(nsView, itemID: item.id)
    }
}

private final class ShelfItemContextMenuOverlayNSView: NSView, NSMenuDelegate {
    var shelfID: UUID = UUID()
    var item: ShelfItem?
    var isAutoHidden: Bool = false
    var resolveFilingItems: (() -> [ShelfItem])?
    var onQuickLook: (() -> Void)?
    var onRemove: (() -> Void)?
    var onSelectAll: (() -> Void)?
    var onFileItems: ((Set<UUID>, URL, ShelfFilingOperation) -> Void)?
    var onChooseFilingFolder: ((Set<UUID>, ShelfFilingOperation) -> Void)?

    private var lastContextClickPoint: NSPoint?
    private var pendingFilingItemIDs: Set<UUID> = []
    private var pendingOpenWithFileURLs: [URL] = []

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func isAccessibilityElement() -> Bool {
        false
    }

    private static func isContextMenuEvent(_ event: NSEvent?) -> Bool {
        guard let event else { return false }
        if event.type == .rightMouseDown {
            return true
        }
        if event.type == .leftMouseDown {
            let relevant: NSEvent.ModifierFlags = [.control, .command, .option, .shift]
            return event.modifierFlags.intersection(relevant) == .control
        }
        return false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isAutoHidden, !isHidden, alphaValue > 0, let superview else {
            return nil
        }
        let localPoint = convert(point, from: superview)
        guard bounds.contains(localPoint) else {
            return nil
        }
        return Self.isContextMenuEvent(NSApp.currentEvent) ? self : nil
    }

    override func rightMouseDown(with event: NSEvent) {
        lastContextClickPoint = convert(event.locationInWindow, from: nil)
        super.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard Self.isContextMenuEvent(event) else {
            super.mouseDown(with: event)
            return
        }
        lastContextClickPoint = convert(event.locationInWindow, from: nil)
        if let contextMenu = menu(for: event) {
            NSMenu.popUpContextMenu(contextMenu, with: event, for: self)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item else { return nil }
        FilenameTooltipController.shared.hide()
        lastContextClickPoint = convert(event.locationInWindow, from: nil)

        let filingTargets = resolveFilingItems?() ?? (item.fileURL != nil ? [item] : [])
        pendingFilingItemIDs = Set(filingTargets.map(\.id))
        pendingOpenWithFileURLs = filingTargets.compactMap(\.fileURL)

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let quickLookItem = NSMenuItem(
            title: "Quick Look",
            action: #selector(handleQuickLook),
            keyEquivalent: ""
        )
        quickLookItem.target = self
        menu.addItem(quickLookItem)

        if item.canOpen {
            let openItem = NSMenuItem(
                title: "Open",
                action: #selector(handleOpen),
                keyEquivalent: ""
            )
            openItem.target = self
            menu.addItem(openItem)
        }

        if let fileURL = item.fileURL,
           let openWithSubmenu = makeOpenWithSubmenu(for: fileURL) {
            let openWithItem = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            openWithItem.submenu = openWithSubmenu
            menu.addItem(openWithItem)
        }

        let revealItem = NSMenuItem(
            title: "Reveal in Finder",
            action: #selector(handleRevealInFinder),
            keyEquivalent: ""
        )
        revealItem.target = self
        revealItem.isEnabled = item.canRevealInFinder
        menu.addItem(revealItem)

        if !pendingFilingItemIDs.isEmpty {
            menu.addItem(.separator())

            let copyToItem = NSMenuItem(title: "Copy to…", action: nil, keyEquivalent: "")
            copyToItem.submenu = makeFilingSubmenu(operation: .copy)
            menu.addItem(copyToItem)

            let moveToItem = NSMenuItem(title: "Move to…", action: nil, keyEquivalent: "")
            moveToItem.submenu = makeFilingSubmenu(operation: .move)
            menu.addItem(moveToItem)
        }

        menu.addItem(.separator())

        let copyItem = NSMenuItem(
            title: "Copy",
            action: #selector(handleCopy),
            keyEquivalent: ""
        )
        copyItem.target = self
        menu.addItem(copyItem)

        let copyPathItem = NSMenuItem(
            title: "Copy Path",
            action: #selector(handleCopyPath),
            keyEquivalent: ""
        )
        copyPathItem.target = self
        copyPathItem.isEnabled = (item.copyablePathString != nil)
        menu.addItem(copyPathItem)

        let compressItem = NSMenuItem(
            title: "Compress as ZIP",
            action: #selector(handleCompressAsZIP),
            keyEquivalent: ""
        )
        compressItem.target = self
        compressItem.isEnabled = true
        menu.addItem(compressItem)

        let shareItem = NSMenuItem(
            title: "Share / AirDrop…",
            action: #selector(handleShare),
            keyEquivalent: ""
        )
        shareItem.target = self
        shareItem.isEnabled = !item.shareableItems.isEmpty
        menu.addItem(shareItem)

        if item.canSaveAsFile {
            let ext = item.suggestedExportFilename.split(separator: ".").last.map(String.init) ?? "file"
            let saveItem = NSMenuItem(
                title: "Save as .\(ext) File…",
                action: #selector(handleSaveAsFile),
                keyEquivalent: ""
            )
            saveItem.target = self
            menu.addItem(saveItem)
        }

        menu.addItem(.separator())

        let selectAllItem = NSMenuItem(
            title: "Select All in Shelf",
            action: #selector(handleSelectAll),
            keyEquivalent: ""
        )
        selectAllItem.target = self
        menu.addItem(selectAllItem)

        let removeItem = NSMenuItem(
            title: "Remove from Shelf",
            action: #selector(handleRemove),
            keyEquivalent: ""
        )
        removeItem.target = self
        menu.addItem(removeItem)

        return menu
    }

    private func makeOpenWithSubmenu(for fileURL: URL) -> NSMenu? {
        let workspace = NSWorkspace.shared
        let compatibleURLs = workspace.urlsForApplications(toOpen: fileURL)
        let defaultURL = workspace.urlForApplication(toOpen: fileURL)
        let entries = ShelfOpenWithPolicy.orderedApplications(
            compatibleAppURLs: compatibleURLs,
            defaultAppURL: defaultURL,
            displayNameProvider: { appURL in
                FileManager.default.displayName(atPath: appURL.path)
            }
        )
        guard !entries.isEmpty else { return nil }

        let submenu = NSMenu(title: "Open With")
        submenu.autoenablesItems = false
        for (index, entry) in entries.enumerated() {
            let appItem = NSMenuItem(
                title: entry.menuTitle,
                action: #selector(handleOpenWithApplication(_:)),
                keyEquivalent: ""
            )
            appItem.target = self
            appItem.representedObject = entry.applicationURL
            let icon = workspace.icon(forFile: entry.applicationURL.path)
            icon.size = NSSize(width: 16, height: 16)
            appItem.image = icon
            submenu.addItem(appItem)

            if index == 0 && entry.isDefault && entries.count > 1 {
                submenu.addItem(.separator())
            }
        }
        return submenu
    }

    private func makeFilingSubmenu(operation: ShelfFilingOperation) -> NSMenu {
        let title = (operation == .move) ? "Move to…" : "Copy to…"
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false

        let storedPaths = AppSettings.shared.recentFilingFolderPaths
        let entries = ShelfRecentFoldersPolicy.displayEntries(for: storedPaths)
        let folderAction = (operation == .move)
            ? #selector(handleMoveToRecentFolder(_:))
            : #selector(handleCopyToRecentFolder(_:))

        for entry in entries {
            let folderItem = NSMenuItem(
                title: entry.menuTitle,
                action: folderAction,
                keyEquivalent: ""
            )
            folderItem.target = self
            folderItem.representedObject = entry.url
            let icon = NSWorkspace.shared.icon(forFile: entry.path)
            icon.size = NSSize(width: 16, height: 16)
            folderItem.image = icon
            submenu.addItem(folderItem)
        }

        if !entries.isEmpty {
            submenu.addItem(.separator())
        }

        let chooseAction = (operation == .move)
            ? #selector(handleMoveToChooseFolder)
            : #selector(handleCopyToChooseFolder)
        let chooseItem = NSMenuItem(
            title: "Choose Folder…",
            action: chooseAction,
            keyEquivalent: ""
        )
        chooseItem.target = self
        submenu.addItem(chooseItem)

        if !storedPaths.isEmpty {
            let clearItem = NSMenuItem(
                title: "Clear Recent Folders",
                action: #selector(handleClearRecentFolders),
                keyEquivalent: ""
            )
            clearItem.target = self
            submenu.addItem(clearItem)
        }

        return submenu
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        ShelfSharingCoordinator.shared.beginContextMenu(forShelfID: shelfID)
    }

    func menuDidClose(_ menu: NSMenu) {
        ShelfSharingCoordinator.shared.endContextMenu(forShelfID: shelfID)
    }

    // MARK: - Actions

    @objc private func handleQuickLook() {
        onQuickLook?()
    }

    @objc private func handleOpen() {
        item?.openItem()
    }

    @objc private func handleOpenWithApplication(_ sender: NSMenuItem) {
        guard let appURL = sender.representedObject as? URL else { return }
        let urls: [URL]
        if !pendingOpenWithFileURLs.isEmpty {
            urls = pendingOpenWithFileURLs
        } else if let fileURL = item?.fileURL {
            urls = [fileURL]
        } else {
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: configuration, completionHandler: nil)
    }

    @objc private func handleRevealInFinder() {
        item?.revealInFinder()
    }

    @objc private func handleCopyToRecentFolder(_ sender: NSMenuItem) {
        guard let folderURL = sender.representedObject as? URL, !pendingFilingItemIDs.isEmpty else { return }
        onFileItems?(pendingFilingItemIDs, folderURL, .copy)
    }

    @objc private func handleMoveToRecentFolder(_ sender: NSMenuItem) {
        guard let folderURL = sender.representedObject as? URL, !pendingFilingItemIDs.isEmpty else { return }
        onFileItems?(pendingFilingItemIDs, folderURL, .move)
    }

    @objc private func handleCopyToChooseFolder() {
        guard !pendingFilingItemIDs.isEmpty else { return }
        onChooseFilingFolder?(pendingFilingItemIDs, .copy)
    }

    @objc private func handleMoveToChooseFolder() {
        guard !pendingFilingItemIDs.isEmpty else { return }
        onChooseFilingFolder?(pendingFilingItemIDs, .move)
    }

    @objc private func handleClearRecentFolders() {
        AppSettings.shared.clearRecentFilingFolders()
    }

    @objc private func handleCopy() {
        item?.copyToGeneralPasteboard()
    }

    @objc private func handleCopyPath() {
        _ = item?.copyPathToGeneralPasteboard()
    }

    @objc private func handleCompressAsZIP() {
        guard let item else { return }
        ShelfItemArchiveAction.compressItem(item, shelfID: shelfID)
    }

    @objc private func handleShare() {
        guard let item else { return }
        let anchorPoint = lastContextClickPoint ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let clampedX = min(max(anchorPoint.x - 1, bounds.minX), max(bounds.minX, bounds.maxX - 2))
        let clampedY = min(max(anchorPoint.y - 1, bounds.minY), max(bounds.minY, bounds.maxY - 2))
        let anchorRect = NSRect(x: clampedX, y: clampedY, width: 2, height: 2)
        let targetShelfID = shelfID

        // Reserve sharing session before `menuDidClose` runs so Auto-Hide cannot fire in the gap.
        ShelfSharingCoordinator.shared.reserveSharingSession(forShelfID: targetShelfID)
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                ShelfSharingCoordinator.shared.clearState(forShelfID: targetShelfID)
                return
            }
            ShelfSharingCoordinator.shared.presentSharePicker(
                for: item,
                shelfID: targetShelfID,
                anchorView: self,
                anchorRect: anchorRect
            )
        }
    }

    @objc private func handleSaveAsFile() {
        item?.saveAsFile()
    }

    @objc private func handleSelectAll() {
        onSelectAll?()
    }

    @objc private func handleRemove() {
        onRemove?()
    }
}
