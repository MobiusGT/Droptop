import AppKit
import SwiftUI

/// Shared native Apple spring motion tokens for Droptop shelf chrome, controls, and transitions.
/// Every token adapts automatically to macOS Reduce Motion by substituting a short, zero-bounce
/// ease/crossfade curve.
enum ShelfMotion {
    /// Tap- and hover-driven chrome changes, auto-hide expand/collapse, and theme transitions.
    /// Critically damped (`bounce: 0`) so docked panels and controls never wobble on tap.
    static func chrome(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.32)
    }

    /// Drag-over elevation, drop-zone targeting, and item insertion/removal.
    /// Slight brisk overshoot under normal motion; flattens to easeOut under Reduce Motion.
    static func interactive(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.30)
    }

    /// Responsive hover and selection highlight settling with zero overshoot.
    static func hover(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.22)
    }

    /// Liquid Glass morphing transitions inside `GlassEffectContainer`.
    static func morph(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.34)
    }
}

struct ShelfContentView: View {
    @ObservedObject var store: ShelfStore
    @ObservedObject var dropHighlight: ShelfDropHighlightState
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var rowHover = ShelfRowHoverCoordinator()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var isRenameFieldFocused: Bool

    let onRequestClose: () -> Void
    let onRequestResize: (CGFloat) -> Void
    let onRequestQuickLook: (ShelfItem) -> Void
    let onSelectionInteraction: () -> Void
    var onRequestHide: (() -> Void)? = nil

    private var desiredShelfHeight: CGFloat {
        let base = Constants.Shelf.preferredHeight(forItemCount: store.items.count)
        guard store.activeUndoBanner != nil else { return base }
        return min(base + 34, Constants.Shelf.maxPopulatedHeight)
    }

    private var activeTheme: ShelfTheme {
        if settings.shelfTheme.isRandomTheme {
            return store.assignedRandomTheme
                ?? settings.shelfTheme.fallbackConcreteTheme(isSystemDarkMode: ShelfTheme.isSystemDarkMode)
        }
        return store.effectiveTheme(for: settings.shelfTheme)
    }

    private var effectiveColorVariation: ShelfColorVariation {
        settings.shelfTheme.isRandomTheme ? .identity : store.colorVariation
    }

    private var resolvedPalette: ResolvedShelfPalette {
        activeTheme.palette(
            variation: effectiveColorVariation,
            level: settings.colorVariationLevel
        )
    }

    private var isAutoHidden: Bool {
        dropHighlight.isAutoHidden
    }

    private var growthAnchor: UnitPoint {
        dropHighlight.dockedEdge == .left ? .leading : .trailing
    }

    private var contentAlignment: Alignment {
        dropHighlight.dockedEdge == .left ? .trailing : .leading
    }

    var body: some View {
        let palette = resolvedPalette
        let panelShape = RoundedRectangle(cornerRadius: Constants.Shelf.cornerRadius, style: .continuous)
        GeometryReader { geo in
            ZStack {
                // Layer 1: Full shelf content lives inside a zero-min-width overlay so SwiftUI
                // NEVER enforces a 282pt minimum width on NSWindow during Auto Hide (preventing
                // any overflow onto adjacent Virtual Desktops), while staying anchored at fixed
                // full width so growing out from the edge strip blooms smoothly with zero reflow.
                Color.clear
                    .frame(width: geo.size.width, height: geo.size.height)
                    .overlay(alignment: contentAlignment) {
                        if !isAutoHidden {
                            fullShelfContent(palette: palette)
                                .frame(width: Constants.Shelf.width, height: geo.size.height)
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .scale(scale: 0.96, anchor: growthAnchor)
                                )
                        }
                    }
                    .clipped()

                // Layer 2: Auto-Hide edge tab fills the exact live collapsed window bounds
                // (26pt for Handle Bar, 54pt for Icons / Shelf Number).
                if isAutoHidden {
                    AutoHideTabView(
                        store: store,
                        style: settings.autoHideTabStyle,
                        palette: palette,
                        onRequestExpand: {
                            ShelfManager.shared?.revealShelfFromAutoHide(id: store.id)
                        }
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(false)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .scale(scale: 0.94, anchor: growthAnchor)
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background {
            // The outer untinted `NSGlassEffectView` in `ShelfWindow` provides genuine macOS 27
            // Liquid Glass refraction. Layering the explicit theme wash & top specular sheen here
            // keeps Dark and Light theme colors 100% consistent in both inactive and active states
            // with zero monochrome desaturation or active-focus double-saturation.
            ZStack {
                if !reduceTransparency {
                    panelShape
                        .fill(
                            LinearGradient(
                                colors: [palette.surfaceTopWash, palette.surfaceBottomWash],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    panelShape
                        .fill(
                            LinearGradient(
                                stops: [
                                    .init(color: palette.surfaceSpecularTop, location: 0.0),
                                    .init(color: .clear, location: 0.34)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }

                panelShape
                    .fill(
                        palette.accentColor.opacity(
                            dropHighlight.isDropTargeted ? (palette.isLightTheme ? 0.10 : 0.14) : 0.0
                        )
                    )
            }
        }
        .overlay {
            if dropHighlight.isDropTargeted {
                panelShape
                    .strokeBorder(palette.accentColor.opacity(0.95), lineWidth: 2.5)
                    .allowsHitTesting(false)
            } else if !reduceTransparency {
                panelShape
                    .strokeBorder(
                        LinearGradient(
                            colors: [palette.surfaceRimTop, palette.surfaceRimBottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
                    .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(palette.preferredColorScheme)
        .animation(ShelfMotion.interactive(reduceMotion: reduceMotion), value: dropHighlight.isDropTargeted)
        .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: isAutoHidden)
        .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: activeTheme)
        .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: settings.colorVariationLevel)
        .onChange(of: store.items.count) { _, _ in
            rowHover.pruneHover(validItemIDs: Set(store.items.map(\.id)))
            rowHover.scheduleReconcile()
            onRequestResize(desiredShelfHeight)
        }
        .onChange(of: store.items.map(\.id)) { _, _ in
            rowHover.scheduleReconcile()
        }
        .onChange(of: store.activeUndoBanner?.id) { _, _ in
            onRequestResize(desiredShelfHeight)
        }
        .onChange(of: rowHover.hoveredItemID) { _, newID in
            store.highlightedItemID = newID
        }
        .onChange(of: store.isRenaming) { _, renaming in
            if renaming {
                DispatchQueue.main.async {
                    if store.isRenaming {
                        isRenameFieldFocused = true
                    }
                }
            } else {
                isRenameFieldFocused = false
            }
        }
        .onChange(of: isRenameFieldFocused) { wasFocused, isFocused in
            if isFocused && store.isRenaming {
                if !store.renameDraft.isEmpty {
                    DispatchQueue.main.async {
                        if store.isRenaming {
                            (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                        }
                    }
                }
            } else if wasFocused && !isFocused && store.isRenaming {
                store.commitRenaming()
            }
        }
        .onChange(of: dropHighlight.isPointerInsideShelf) { _, inside in
            if !inside {
                rowHover.clearHover()
            }
        }
        .onChange(of: dropHighlight.isAutoHidden) { _, hidden in
            if hidden {
                rowHover.clearHover()
                if store.isRenaming {
                    store.commitRenaming()
                }
            }
        }
        .onChange(of: dropHighlight.isDropTargeted) { _, targeted in
            if targeted {
                rowHover.clearHover()
            }
        }
        .onAppear { [rowHover, store] in
            dropHighlight.resolveReorderInsertionIndex = { [weak rowHover, weak store] windowPoint in
                guard let rowHover, let store else { return nil }
                return rowHover.resolveInsertionIndex(
                    atWindowPoint: windowPoint,
                    orderedItemIDs: store.items.map(\.id)
                )
            }
        }
        .onDisappear {
            dropHighlight.resolveReorderInsertionIndex = nil
        }
    }

    // MARK: - Full Shelf Body

    private func fullShelfContent(palette: ResolvedShelfPalette) -> some View {
        VStack(spacing: 0) {
            headerBar(palette: palette)

            if let banner = store.activeUndoBanner {
                undoBanner(banner, palette: palette)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .top).combined(with: .opacity)
                    )
            }

            if store.items.isEmpty {
                VStack(spacing: 4) {
                    DropZoneView(isDropTargeted: dropHighlight.isDropTargeted, palette: palette)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(
                            dropHighlight.isDropTargeted
                                ? "Release to hold dropped items"
                                : "Empty shelf drop zone"
                        )
                        .accessibilityHint("Drop files, folders, images, links, or text snippets here to hold them on this shelf.")
                        .transition(.opacity)
                    HStack {
                        Spacer()
                        Button {
                            _ = store.addFromClipboard()
                            onSelectionInteraction()
                        } label: {
                            Label("Paste", systemImage: "doc.on.clipboard")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.primaryTextColor)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 4.5)
                        }
                        .buttonStyle(
                            ShelfChromeButtonStyle(
                                shape: Capsule(),
                                palette: palette,
                                variant: .neutral
                            )
                        )
                        .accessibilityLabel("Paste from clipboard")
                        .accessibilityHint("Adds clipboard contents to this shelf.")
                        .help("Paste clipboard items into this shelf")
                        Spacer()
                    }
                    .padding(.bottom, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                themeDivider(palette: palette)
                selectionToolbar(palette: palette)
                themeDivider(palette: palette)
                itemListView(palette: palette)
                themeDivider(palette: palette)
                bottomDragBar(palette: palette)
            }
        }
        .animation(ShelfMotion.interactive(reduceMotion: reduceMotion), value: store.items.isEmpty)
        .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: store.activeUndoBanner?.id)
    }

    private func undoBanner(_ banner: ShelfUndoBannerState, palette: ResolvedShelfPalette) -> some View {
        let bannerShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return HStack(spacing: 6) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.secondaryTextColor)
                .accessibilityHidden(true)

            Text(banner.message)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.primaryTextColor)
                .lineLimit(1)

            Spacer(minLength: 0)

            Button {
                _ = store.undoLastRemoval()
                onSelectionInteraction()
            } label: {
                Text("Undo")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.accentForegroundColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
            }
            .buttonStyle(
                ShelfChromeButtonStyle(
                    shape: Capsule(),
                    palette: palette,
                    variant: .prominent
                )
            )
            .accessibilityLabel("Undo \(banner.message)")
            .accessibilityHint("Restores the recently removed items to this shelf.")
            .help("Undo removal (⌘Z)")

            Button {
                store.dismissUndoBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(palette.tertiaryTextColor)
                    .frame(width: 18, height: 18)
                    .contentShape(Circle())
                    .accessibilityHidden(true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss undo banner")
            .accessibilityHint("Hides this undo notice.")
            .help("Dismiss")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            bannerShape.fill(palette.controlFill)
        }
        .overlay {
            bannerShape
                .strokeBorder(palette.borderColor, lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, Constants.Shelf.padding)
        .padding(.bottom, 6)
    }

    private func themeDivider(palette: ResolvedShelfPalette) -> some View {
        Rectangle()
            .fill(palette.dividerColor)
            .frame(height: 0.75)
    }

    // MARK: - Header (Custom Drag Handle — Never Triggers macOS Half-Screen Tiling!)

    private func headerBar(palette: ResolvedShelfPalette) -> some View {
        HStack(spacing: 6) {
            Button(action: onRequestClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.primaryTextColor)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            }
            .buttonStyle(
                ShelfChromeButtonStyle(
                    shape: Circle(),
                    palette: palette,
                    variant: .neutral
                )
            )
            .accessibilityLabel("Close shelf")
            .accessibilityHint("Closes this shelf and clears its contents.")
            .help("Close this shelf")

            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.tertiaryTextColor)
                    .accessibilityHidden(true)

                if store.isRenaming {
                    let fieldShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                    TextField(store.defaultTitle, text: $store.renameDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.primaryTextColor)
                        .lineLimit(1)
                        .focused($isRenameFieldFocused)
                        .onSubmit {
                            store.commitRenaming()
                        }
                        .onExitCommand {
                            store.cancelRenaming()
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                        .background {
                            fieldShape.fill(
                                reduceTransparency ? palette.controlFill : palette.controlSurfaceFill
                            )
                        }
                        .overlay {
                            fieldShape
                                .strokeBorder(
                                    palette.accentColor.opacity(reduceTransparency ? 0.85 : 0.78),
                                    lineWidth: 1.0
                                )
                                .allowsHitTesting(false)
                        }
                        .accessibilityLabel("Shelf name")
                        .accessibilityHint("Type a name for this shelf, press Return to save, or Escape to cancel.")
                } else {
                    HStack(spacing: 5) {
                        Text(store.displayTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.primaryTextColor)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if !store.items.isEmpty {
                            Text(store.items.count == 1 ? "1 Item" : store.items.dropshelfSummaryLabel)
                                .font(.system(size: 11, weight: .medium))
                                .contentTransition(.numericText())
                                .foregroundStyle(palette.primaryTextColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background {
                                    Capsule()
                                        .fill(
                                            reduceTransparency
                                                ? palette.controlFill
                                                : palette.controlSurfaceFill
                                        )
                                }
                                .overlay {
                                    Capsule()
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: reduceTransparency
                                                    ? [palette.borderColor, palette.borderColor]
                                                    : [palette.controlRimTop, palette.controlRimBottom],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            ),
                                            lineWidth: 0.85
                                        )
                                        .allowsHitTesting(false)
                                }
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        ShelfAccessibilityFormatter.shelfHeaderLabel(
                            displayTitle: store.displayTitle,
                            itemCount: store.items.count
                        )
                    )
                    .accessibilityHint(ShelfAccessibilityFormatter.shelfHeaderHint)
                    .accessibilityAction(named: Text("Rename Shelf")) {
                        store.beginRenaming()
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
            .overlay {
                if !store.isRenaming {
                    WindowDragGesture {
                        store.beginRenaming()
                    }
                    .accessibilityHidden(true)
                }
            }
            .help(
                store.isRenaming
                    ? "Press Return to save shelf name, or Escape to cancel"
                    : "Drag up/down to reposition, or past the center of the screen to switch sides · Double-click to rename"
            )

            Button {
                if let onRequestHide {
                    onRequestHide()
                } else {
                    ShelfManager.shared?.hideShelfManually(id: store.id)
                }
            } label: {
                Image(systemName: "eye.slash")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.primaryTextColor)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            }
            .buttonStyle(
                ShelfChromeButtonStyle(
                    shape: Circle(),
                    palette: palette,
                    variant: .neutral
                )
            )
            .accessibilityLabel("Hide shelf")
            .accessibilityHint("Hides this shelf from view without removing its items.")
            .help("Hide Shelf")

            Button {
                store.togglePinned()
            } label: {
                Image(systemName: store.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(store.isPinned ? palette.accentForegroundColor : palette.primaryTextColor)
                    .rotationEffect(.degrees(store.isPinned ? 0 : 45))
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            }
            .buttonStyle(
                ShelfChromeButtonStyle(
                    shape: Circle(),
                    palette: palette,
                    variant: store.isPinned ? .prominent : .neutral
                )
            )
            .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: store.isPinned)
            .accessibilityLabel(store.isPinned ? "Unpin shelf" : "Pin shelf")
            .accessibilityValue(store.isPinned ? "Pinned" : "Unpinned")
            .accessibilityHint(
                store.isPinned
                    ? "Shelf stays open when empty. Activate to unpin."
                    : "Keeps this shelf open when empty."
            )
            .help(
                store.isPinned
                    ? "Pinned — stays open when empty (click to unpin)"
                    : "Pin shelf to keep it open when empty"
            )
        }
        .padding(.horizontal, Constants.Shelf.padding)
        .padding(.vertical, 7)
        .animation(ShelfMotion.morph(reduceMotion: reduceMotion), value: store.items.count)
        .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: store.isRenaming)
    }

    // MARK: - Selection Toolbar

    private func selectionToolbar(palette: ResolvedShelfPalette) -> some View {
        HStack(spacing: 6) {
            Button {
                store.toggleSelectAll()
                onSelectionInteraction()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: store.isAllSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(store.isAllSelected ? "None" : "All")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(store.isAllSelected ? palette.accentColor : palette.primaryTextColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
            }
            .buttonStyle(
                ShelfChromeButtonStyle(
                    shape: Capsule(),
                    palette: palette,
                    variant: store.isAllSelected ? .selected : .neutral
                )
            )
            .accessibilityLabel(store.isAllSelected ? "Deselect all items" : "Select all items")
            .accessibilityValue(
                store.selectedIDs.isEmpty
                    ? "None selected"
                    : "\(store.selectedIDs.count) of \(store.items.count) selected"
            )
            .accessibilityHint(
                store.isAllSelected
                    ? "Clears the current selection."
                    : "Selects all items in this shelf."
            )
            .help(store.isAllSelected ? "Deselect all items" : "Select all items in this shelf")

            if !store.selectedIDs.isEmpty {
                Text("\(store.selectedIDs.count) of \(store.items.count) selected")
                    .font(.system(size: 11, weight: .medium))
                    .contentTransition(.numericText())
                    .foregroundStyle(palette.accentColor)
                    .lineLimit(1)
            } else {
                Text("Click to select · Drag any row")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.tertiaryTextColor)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if settings.showCopyButtonInShelf {
                Button {
                    store.copySelectionOrAllToClipboard()
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.primaryTextColor)
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                }
                .buttonStyle(
                    ShelfChromeButtonStyle(
                        shape: Circle(),
                        palette: palette,
                        variant: .neutral
                    )
                )
                .accessibilityLabel(store.selectedIDs.isEmpty ? "Copy all items" : "Copy selected items")
                .accessibilityHint(
                    store.selectedIDs.isEmpty
                        ? "Copies all items in this shelf to the clipboard."
                        : "Copies the selected items to the clipboard."
                )
                .help(store.selectedIDs.isEmpty ? "Copy all items" : "Copy selected items")
            }
        }
        .padding(.horizontal, Constants.Shelf.padding)
        .padding(.vertical, 6)
        .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: store.selectedIDs)
        .animation(ShelfMotion.morph(reduceMotion: reduceMotion), value: settings.showCopyButtonInShelf)
    }

    // MARK: - Listed Selectable Items

    private func itemListView(palette: ResolvedShelfPalette) -> some View {
        let itemCount = store.items.count
        let indexByID = Dictionary(
            uniqueKeysWithValues: store.items.enumerated().map { ($0.element.id, $0.offset) }
        )
        let reorderIndex = dropHighlight.reorderInsertionIndex

        return ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(store.items) { item in
                    let itemIndex = indexByID[item.id] ?? 0
                    let showsIndicatorAbove = (reorderIndex == itemIndex)
                    let showsIndicatorBelow = (itemIndex == itemCount - 1 && reorderIndex == itemCount)

                    ShelfItemRowView(
                        shelfID: store.id,
                        item: item,
                        itemIndex: itemIndex,
                        itemCount: itemCount,
                        theme: activeTheme,
                        palette: palette,
                        colorVariation: effectiveColorVariation,
                        hoverCoordinator: rowHover,
                        isHovered: rowHover.hoveredItemID == item.id,
                        isAutoHidden: dropHighlight.isAutoHidden,
                        isSelected: store.selectedIDs.contains(item.id),
                        hasAnySelection: !store.selectedIDs.isEmpty,
                        showsReorderIndicatorAbove: showsIndicatorAbove,
                        showsReorderIndicatorBelow: showsIndicatorBelow,
                        resolveDragItems: {
                            store.itemsForRowDrag(initiatedOn: item)
                        },
                        resolveFilingItems: {
                            store.filingTargetItems(forClickedItem: item)
                        },
                        onToggleCheckbox: {
                            store.toggleSelection(itemID: item.id)
                            onSelectionInteraction()
                        },
                        onTapRow: { cmdPressed, shiftPressed in
                            store.handleRowTap(
                                itemID: item.id,
                                commandPressed: cmdPressed,
                                shiftPressed: shiftPressed
                            )
                        },
                        onDragCompleted: { draggedIDs, adoptedPaths in
                            store.removeDraggedOut(draggedIDs, adoptedSourcePaths: adoptedPaths)
                        },
                        onQuickLook: {
                            onRequestQuickLook(item)
                        },
                        onRemove: {
                            store.remove(item)
                            onSelectionInteraction()
                        },
                        onMoveUp: {
                            _ = store.moveItem(id: item.id, direction: .up)
                            onSelectionInteraction()
                        },
                        onMoveDown: {
                            _ = store.moveItem(id: item.id, direction: .down)
                            onSelectionInteraction()
                        },
                        onFileItems: { targetIDs, folderURL, operation in
                            if let manager = ShelfManager.shared {
                                manager.fileItemsFromContextMenu(
                                    shelfID: store.id,
                                    targetItemIDs: targetIDs,
                                    to: folderURL,
                                    operation: operation
                                )
                            } else {
                                AppSettings.shared.recordRecentFilingFolder(folderURL)
                                store.fileItemsAsync(ids: targetIDs, to: folderURL, operation: operation)
                            }
                        },
                        onChooseFilingFolder: { targetIDs, operation in
                            ShelfManager.shared?.presentFilingFolderPicker(
                                forShelfID: store.id,
                                targetItemIDs: targetIDs,
                                operation: operation
                            )
                        },
                        onSelectAll: {
                            store.selectAll()
                            onSelectionInteraction()
                        },
                        onCopySelection: {
                            store.copySelectionOrAllToClipboard()
                        },
                        onClearShelf: {
                            store.clearAll()
                            onSelectionInteraction()
                        }
                    )
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .scale(scale: 0.94).combined(with: .opacity),
                                removal: .scale(scale: 0.94).combined(with: .opacity)
                            )
                    )
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .animation(ShelfMotion.interactive(reduceMotion: reduceMotion), value: store.items.map(\.id))
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y
        } action: { _, _ in
            FilenameTooltipController.shared.hide()
            rowHover.reconcileWithLivePointer()
        }
    }

    // MARK: - Bottom Drag-Out Bar

    private func bottomDragBar(palette: ResolvedShelfPalette) -> some View {
        let count = store.items.count
        let primaryCount = store.hasPartialSelection ? store.selectedIDs.count : count
        let primaryTitle = store.hasPartialSelection
            ? "Drag \(store.selectedIDs.count) Selected"
            : (count == 1 ? "Drag Item" : "Drag All (\(count))")
        let primarySymbol = store.hasPartialSelection
            ? "hand.draw.fill"
            : (count == 1 ? "hand.draw.fill" : "square.stack.3d.up.fill")
        let primaryHelp = store.hasPartialSelection
            ? "Drag selected items out together · Hold ⌥ Option to copy"
            : (count == 1
                ? "Drag item out · Hold ⌥ Option to copy"
                : "Drag all \(count) items out as a stack · Hold ⌥ Option to copy")
        let primaryAccessibilityLabel = ShelfAccessibilityFormatter.dragPillLabel(
            itemCount: primaryCount,
            isPartialSelection: store.hasPartialSelection
        )

        return HStack(spacing: 6) {
            dragPill(
                palette: palette,
                title: primaryTitle,
                symbol: primarySymbol,
                isProminent: true,
                helpText: primaryHelp,
                accessibilityLabel: primaryAccessibilityLabel,
                resolveItems: { store.hasPartialSelection ? store.selectedItems : store.items }
            )

            if store.hasPartialSelection {
                dragPill(
                    palette: palette,
                    title: "All (\(count))",
                    symbol: "square.stack.3d.up.fill",
                    isProminent: false,
                    helpText: "Drag all \(count) items as a stack · Hold ⌥ Option to copy",
                    accessibilityLabel: ShelfAccessibilityFormatter.dragPillLabel(
                        itemCount: count,
                        isPartialSelection: false
                    ),
                    resolveItems: { store.items }
                )
                .frame(width: 84)
            }
        }
        .padding(.horizontal, Constants.Shelf.padding)
        .padding(.vertical, 8)
        .animation(ShelfMotion.morph(reduceMotion: reduceMotion), value: store.hasPartialSelection)
    }

    private func dragPill(
        palette: ResolvedShelfPalette,
        title: String,
        symbol: String,
        isProminent: Bool,
        helpText: String,
        accessibilityLabel: String,
        resolveItems: @escaping () -> [ShelfItem]
    ) -> some View {
        ShelfDragPillView(
            store: store,
            palette: palette,
            title: title,
            symbol: symbol,
            isProminent: isProminent,
            helpText: helpText,
            accessibilityLabel: accessibilityLabel,
            accessibilityHint: ShelfAccessibilityFormatter.dragPillHint,
            resolveItems: resolveItems
        )
    }
}

private enum ShelfChromeVariant {
    case neutral
    case selected
    case prominent
}

private struct ShelfChromeButtonStyle<S: InsettableShape>: ButtonStyle {
    let shape: S
    let palette: ResolvedShelfPalette
    let variant: ShelfChromeVariant

    func makeBody(configuration: Configuration) -> some View {
        ShelfChromeButtonBody(
            configuration: configuration,
            shape: shape,
            palette: palette,
            variant: variant
        )
    }
}

private struct ShelfChromeButtonBody<S: InsettableShape>: View {
    let configuration: ButtonStyle.Configuration
    let shape: S
    let palette: ResolvedShelfPalette
    let variant: ShelfChromeVariant

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHovered = false

    var body: some View {
        let isPressed = configuration.isPressed
        configuration.label
            .background {
                ZStack {
                    switch variant {
                    case .prominent:
                        shape.fill(
                            LinearGradient(
                                colors: reduceTransparency
                                    ? [palette.accentColor, palette.accentColor]
                                    : [palette.prominentPillTop, palette.prominentPillBottom],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        if !reduceTransparency {
                            shape.fill(
                                LinearGradient(
                                    stops: [
                                        .init(
                                            color: Color.white.opacity(palette.isLightTheme ? 0.20 : 0.14),
                                            location: 0.0
                                        ),
                                        .init(color: .clear, location: 0.48)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        }
                    case .selected:
                        shape.fill(
                            palette.accentColor.opacity(
                                reduceTransparency
                                    ? 0.26
                                    : (palette.isLightTheme ? 0.16 : 0.22)
                            )
                        )
                    case .neutral:
                        shape.fill(
                            reduceTransparency
                                ? (isHovered ? palette.rowHoverFill : palette.controlFill)
                                : (isHovered ? palette.controlSurfaceHoverFill : palette.controlSurfaceFill)
                        )
                    }

                    if isPressed {
                        shape.fill(Color.black.opacity(palette.isLightTheme ? 0.10 : 0.16))
                    } else if isHovered && variant == .prominent {
                        shape.fill(Color.white.opacity(0.10))
                    }
                }
            }
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: borderGradientColors,
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: isHovered ? 1.0 : 0.85
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: variant == .prominent ? palette.accentColor.opacity(0.24) : .clear,
                radius: 3,
                y: 1
            )
            .contentShape(shape)
            .scaleEffect(isPressed && !reduceMotion ? 0.96 : 1.0)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: isHovered)
            .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: isPressed)
    }

    private var borderGradientColors: [Color] {
        if reduceTransparency {
            switch variant {
            case .prominent:
                return [palette.accentColor, palette.accentColor]
            case .selected:
                return [palette.accentColor.opacity(0.75), palette.accentColor.opacity(0.55)]
            case .neutral:
                return [palette.borderColor, palette.borderColor]
            }
        }
        switch variant {
        case .prominent:
            return [palette.prominentPillRimTop, palette.prominentPillRimBottom]
        case .selected:
            return [palette.accentColor.opacity(0.62), palette.accentColor.opacity(0.32)]
        case .neutral:
            return [palette.controlRimTop, palette.controlRimBottom]
        }
    }
}

private struct ShelfDragPillView: View {
    @ObservedObject var store: ShelfStore
    let palette: ResolvedShelfPalette
    let title: String
    let symbol: String
    let isProminent: Bool
    let helpText: String
    let accessibilityLabel: String
    let accessibilityHint: String
    let resolveItems: () -> [ShelfItem]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHovered = false
    @State private var isPressed = false

    private var targetScale: CGFloat {
        guard !reduceMotion else { return 1.0 }
        if isPressed { return 0.985 }
        if isHovered { return 1.015 }
        return 1.0
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .contentTransition(.numericText())
                .lineLimit(1)
                .accessibilityHidden(true)
        }
        .foregroundStyle(isProminent ? palette.accentForegroundColor : palette.primaryTextColor)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background {
            ZStack {
                if isProminent {
                    shape.fill(
                        LinearGradient(
                            colors: reduceTransparency
                                ? [palette.accentColor, palette.accentColor]
                                : [palette.prominentPillTop, palette.prominentPillBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    if !reduceTransparency {
                        shape.fill(
                            LinearGradient(
                                stops: [
                                    .init(
                                        color: Color.white.opacity(palette.isLightTheme ? 0.22 : 0.16),
                                        location: 0.0
                                    ),
                                    .init(color: .clear, location: 0.46)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                } else {
                    shape.fill(
                        reduceTransparency
                            ? (isHovered ? palette.rowHoverFill : palette.controlFill)
                            : (isHovered ? palette.controlSurfaceHoverFill : palette.controlSurfaceFill)
                    )
                }

                if isPressed {
                    shape.fill(Color.black.opacity(palette.isLightTheme ? 0.10 : 0.14))
                } else if isHovered && isProminent {
                    shape.fill(Color.white.opacity(0.10))
                }
            }
        }
        .overlay {
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: pillBorderColors,
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: isHovered ? 1.1 : 0.9
                )
                .allowsHitTesting(false)
        }
        .shadow(
            color: isProminent ? palette.accentColor.opacity(reduceTransparency ? 0.0 : 0.26) : .clear,
            radius: isHovered ? 5 : 3.5,
            y: 1
        )
        .contentShape(shape)
        .overlay {
            ShelfInteractiveDragSource(
                shelfID: store.id,
                resolveDragItems: resolveItems,
                contextMenuItem: nil,
                allowsInShelfReorder: false,
                isAccessibilityElementEnabled: true,
                accessibilityLabelText: accessibilityLabel,
                accessibilityHintText: accessibilityHint,
                onDragCompleted: { draggedIDs, adoptedPaths in
                    store.removeDraggedOut(draggedIDs, adoptedSourcePaths: adoptedPaths)
                },
                onSelectAll: {
                    store.selectAll()
                },
                onCopySelection: {
                    store.copySelectionOrAllToClipboard()
                },
                onClearShelf: {
                    store.clearAll()
                },
                onHoverChanged: { hovering, _, _ in
                    isHovered = hovering
                },
                onPressChanged: { pressed in
                    isPressed = pressed
                }
            )
        }
        .scaleEffect(targetScale)
        .help(helpText)
        .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: isHovered)
        .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: isPressed)
    }

    private var pillBorderColors: [Color] {
        if reduceTransparency {
            if isHovered {
                return [palette.primaryTextColor.opacity(0.32), palette.primaryTextColor.opacity(0.22)]
            }
            return isProminent
                ? [palette.accentColor, palette.accentColor]
                : [palette.borderColor, palette.borderColor]
        }
        if isProminent {
            return [
                isHovered ? Color.white.opacity(0.62) : palette.prominentPillRimTop,
                palette.prominentPillRimBottom
            ]
        }
        return [
            isHovered ? palette.primaryTextColor.opacity(0.28) : palette.controlRimTop,
            palette.controlRimBottom
        ]
    }
}

// MARK: - Custom Window Drag Handle (Zero macOS Half-Screen Window Tiling!)

struct WindowDragGesture: NSViewRepresentable {
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = WindowDragView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? WindowDragView)?.onDoubleClick = onDoubleClick
    }
}

/// Manually tracks mouseDragged and updates `window.setFrameOrigin` directly instead of calling
/// `window.performDrag(with:)`. This completely prevents macOS's native half-screen tiling
/// overlay from ever activating when dragging shelves near screen edges, and guarantees 100%
/// consistent cross-screen side switching when crossing the horizontal halfway line.
private final class WindowDragView: NSView {
    var onDoubleClick: (() -> Void)?
    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var didBeginDrag = false
    private var didPushCursor = false
    private var pendingDoubleClick = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        FilenameTooltipController.shared.hide()
        if event.clickCount == 2, onDoubleClick != nil {
            pendingDoubleClick = true
            dragStartMouse = nil
            dragStartOrigin = nil
            didBeginDrag = false
            return
        }
        pendingDoubleClick = false
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = window.frame.origin
        didBeginDrag = false
        if !didPushCursor {
            NSCursor.closedHand.push()
            didPushCursor = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let startMouse = dragStartMouse, let startOrigin = dragStartOrigin else { return }
        let currentMouse = NSEvent.mouseLocation
        let dx = currentMouse.x - startMouse.x
        let dy = currentMouse.y - startMouse.y

        if !didBeginDrag {
            guard hypot(dx, dy) >= 2.0 else { return }
            didBeginDrag = true
            pendingDoubleClick = false
            (window as? ShelfWindow)?.onManualMoveBegan?()
        }

        let newOrigin = NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)
        window.setFrameOrigin(newOrigin)
        (window as? ShelfWindow)?.onManualMoveUpdated?(window.frame, currentMouse)
    }

    override func mouseUp(with event: NSEvent) {
        let shouldTriggerDoubleClick = pendingDoubleClick && !didBeginDrag
        pendingDoubleClick = false
        let wasDragging = didBeginDrag
        dragStartMouse = nil
        dragStartOrigin = nil
        didBeginDrag = false
        if didPushCursor {
            NSCursor.pop()
            didPushCursor = false
        }

        if shouldTriggerDoubleClick {
            onDoubleClick?()
            return
        }

        if wasDragging, let shelfWindow = window as? ShelfWindow {
            shelfWindow.onManualMoveEnded?(shelfWindow.frame)
        }
    }
}
