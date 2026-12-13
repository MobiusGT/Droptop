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
    @Namespace private var shelfGlassNamespace

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let onRequestClose: () -> Void
    let onRequestResize: (CGFloat) -> Void
    let onRequestQuickLook: (ShelfItem) -> Void
    let onSelectionInteraction: () -> Void

    private var activeTheme: ShelfTheme {
        store.effectiveTheme(for: settings.shelfTheme)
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

    private var glassTransition: GlassEffectTransition {
        reduceMotion ? .materialize : .matchedGeometry
    }

    var body: some View {
        let palette = resolvedPalette
        GeometryReader { geo in
            GlassEffectContainer(spacing: 16) {
                ZStack {
                    // Layer 1: Full shelf content lives inside a zero-min-width overlay so SwiftUI
                    // NEVER enforces a 282pt minimum width on NSWindow during Auto Hide (preventing
                    // any overflow onto adjacent Virtual Desktops), while staying anchored at fixed
                    // full width so growing out from the edge strip blooms smoothly with zero reflow.
                    // Conditional insertion/removal keeps glass controls at full opacity (no ancestor
                    // opacity collapse) and allows native Liquid Glass morphing transitions.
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
                    // (26pt for Handle Bar, 54pt for Icons / Shelf Number) and shares
                    // `shelfGlassNamespace` for smooth glass morphing into/out of the shelf chrome.
                    if isAutoHidden {
                        AutoHideTabView(
                            store: store,
                            style: settings.autoHideTabStyle,
                            palette: palette,
                            glassNamespace: shelfGlassNamespace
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
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background {
            // The outer `NSGlassEffectView` (or opaque Reduce Transparency backing) in `ShelfWindow`
            // owns the panel's Liquid Glass material and native rim. Keep SwiftUI's root transparent,
            // adding only subtle accent elevation feedback while a drag hovers over the shelf.
            RoundedRectangle(cornerRadius: Constants.Shelf.cornerRadius, style: .continuous)
                .fill(
                    palette.accentColor.opacity(
                        dropHighlight.isDropTargeted ? (palette.isLightTheme ? 0.08 : 0.12) : 0.0
                    )
                )
        }
        .overlay {
            RoundedRectangle(cornerRadius: Constants.Shelf.cornerRadius, style: .continuous)
                .strokeBorder(
                    dropHighlight.isDropTargeted ? palette.accentColor.opacity(0.95) : .clear,
                    lineWidth: 2.5
                )
                .allowsHitTesting(false)
        }
        .preferredColorScheme(palette.preferredColorScheme)
        .animation(ShelfMotion.interactive(reduceMotion: reduceMotion), value: dropHighlight.isDropTargeted)
        .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: isAutoHidden)
        .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: activeTheme)
        .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: settings.colorVariationLevel)
        .onChange(of: store.items.count) { _, newCount in
            rowHover.pruneHover(validItemIDs: Set(store.items.map(\.id)))
            rowHover.scheduleReconcile()
            onRequestResize(Constants.Shelf.preferredHeight(forItemCount: newCount))
        }
        .onChange(of: dropHighlight.isPointerInsideShelf) { _, inside in
            if !inside {
                rowHover.clearHover()
            }
        }
        .onChange(of: dropHighlight.isAutoHidden) { _, hidden in
            if hidden {
                rowHover.clearHover()
            }
        }
        .onChange(of: dropHighlight.isDropTargeted) { _, targeted in
            if targeted {
                rowHover.clearHover()
            }
        }
    }

    // MARK: - Full Shelf Body

    private func fullShelfContent(palette: ResolvedShelfPalette) -> some View {
        VStack(spacing: 0) {
            headerBar(palette: palette)

            if store.items.isEmpty {
                VStack(spacing: 4) {
                    DropZoneView(isDropTargeted: dropHighlight.isDropTargeted, palette: palette)
                        .transition(.opacity)
                    HStack {
                        Spacer()
                        Button {
                            _ = store.addFromClipboard()
                        } label: {
                            Label("Paste", systemImage: "doc.on.clipboard")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.primaryTextColor)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 4.5)
                                .background {
                                    Capsule()
                                        .fill(reduceTransparency ? palette.controlFill : .clear)
                                }
                                .overlay {
                                    Capsule()
                                        .strokeBorder(
                                            reduceTransparency ? palette.borderColor : .clear,
                                            lineWidth: 0.75
                                        )
                                }
                                .glassEffect(
                                    reduceTransparency
                                        ? .identity
                                        : .regular.tint(palette.controlGlassTint).interactive(),
                                    in: .capsule
                                )
                                .glassEffectID("pasteButton", in: shelfGlassNamespace)
                                .glassEffectTransition(glassTransition)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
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
                    .background {
                        Circle()
                            .fill(reduceTransparency ? palette.controlFill : .clear)
                    }
                    .overlay {
                        Circle()
                            .strokeBorder(
                                reduceTransparency ? palette.borderColor : .clear,
                                lineWidth: 0.75
                            )
                    }
                    .glassEffect(
                        reduceTransparency
                            ? .identity
                            : .regular.tint(palette.controlGlassTint).interactive(),
                        in: .circle
                    )
                    .glassEffectID("closeButton", in: shelfGlassNamespace)
                    .glassEffectTransition(glassTransition)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close shelf")
            .help("Close this shelf")

            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.tertiaryTextColor)

                Text(store.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryTextColor)

                if !store.items.isEmpty {
                    Text(store.items.count == 1 ? "1 Item" : store.items.dropshelfSummaryLabel)
                        .font(.system(size: 11, weight: .medium))
                        .contentTransition(.numericText())
                        .foregroundStyle(palette.primaryTextColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background {
                            Capsule()
                                .fill(reduceTransparency ? palette.controlFill : .clear)
                        }
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    reduceTransparency ? palette.borderColor : .clear,
                                    lineWidth: 0.75
                                )
                        }
                        .glassEffect(
                            reduceTransparency
                                ? .identity
                                : .regular.tint(palette.controlGlassTint),
                            in: .capsule
                        )
                        .glassEffectID("itemCount", in: shelfGlassNamespace)
                        .glassEffectTransition(glassTransition)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
            .overlay {
                WindowDragGesture()
            }
            .help("Drag up/down to reposition, or past the center of the screen to switch sides")

            Button {
                store.togglePinned()
            } label: {
                // Keep `.rotationEffect` strictly on the inner glyph — never on the glass view itself.
                Image(systemName: store.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(store.isPinned ? palette.accentForegroundColor : palette.primaryTextColor)
                    .rotationEffect(.degrees(store.isPinned ? 0 : 45))
                    .frame(width: 24, height: 24)
                    .background {
                        Circle()
                            .fill(
                                reduceTransparency
                                    ? (store.isPinned ? palette.accentColor : palette.controlFill)
                                    : .clear
                            )
                    }
                    .overlay {
                        Circle()
                            .strokeBorder(
                                reduceTransparency
                                    ? (store.isPinned ? palette.accentColor : palette.borderColor)
                                    : .clear,
                                lineWidth: 0.75
                            )
                    }
                    .glassEffect(
                        reduceTransparency
                            ? .identity
                            : .regular
                                .tint(store.isPinned ? palette.prominentGlassTint : palette.controlGlassTint)
                                .interactive(),
                        in: .circle
                    )
                    .glassEffectID("pinToggle", in: shelfGlassNamespace)
                    .glassEffectTransition(glassTransition)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: store.isPinned)
            .accessibilityLabel(store.isPinned ? "Unpin shelf" : "Pin shelf")
            .accessibilityValue(store.isPinned ? "Pinned" : "Unpinned")
            .help(
                store.isPinned
                    ? "Pinned — stays open when empty (click to unpin)"
                    : "Pin shelf to keep it open when empty"
            )
        }
        .padding(.horizontal, Constants.Shelf.padding)
        .padding(.vertical, 7)
        .animation(ShelfMotion.morph(reduceMotion: reduceMotion), value: store.items.count)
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
                .background {
                    Capsule()
                        .fill(reduceTransparency ? palette.controlFill : .clear)
                }
                .overlay {
                    Capsule()
                        .strokeBorder(
                            reduceTransparency ? palette.borderColor : .clear,
                            lineWidth: 0.75
                        )
                }
                .glassEffect(
                    reduceTransparency
                        ? .identity
                        : .regular
                            .tint(store.isAllSelected ? palette.accentColor.opacity(0.22) : palette.controlGlassTint)
                            .interactive(),
                    in: .capsule
                )
                .glassEffectID("selectAllPill", in: shelfGlassNamespace)
                .glassEffectTransition(glassTransition)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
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
                        .background {
                            Circle()
                                .fill(reduceTransparency ? palette.controlFill : .clear)
                        }
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    reduceTransparency ? palette.borderColor : .clear,
                                    lineWidth: 0.75
                                )
                        }
                        .glassEffect(
                            reduceTransparency
                                ? .identity
                                : .regular.tint(palette.controlGlassTint).interactive(),
                            in: .circle
                        )
                        .glassEffectID("copyButton", in: shelfGlassNamespace)
                        .glassEffectTransition(glassTransition)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.selectedIDs.isEmpty ? "Copy all items" : "Copy selected items")
                .help(store.selectedIDs.isEmpty ? "Copy all items" : "Copy selected items")
            }

            Button {
                if store.selectedIDs.isEmpty {
                    store.clearAll()
                } else {
                    store.removeSelected()
                }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.primaryTextColor)
                    .frame(width: 24, height: 24)
                    .background {
                        Circle()
                            .fill(reduceTransparency ? palette.controlFill : .clear)
                    }
                    .overlay {
                        Circle()
                            .strokeBorder(
                                reduceTransparency ? palette.borderColor : .clear,
                                lineWidth: 0.75
                            )
                    }
                    .glassEffect(
                        reduceTransparency
                            ? .identity
                            : .regular.tint(palette.controlGlassTint).interactive(),
                        in: .circle
                    )
                    .glassEffectID("clearButton", in: shelfGlassNamespace)
                    .glassEffectTransition(glassTransition)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(store.selectedIDs.isEmpty ? "Clear this shelf" : "Remove selected items")
            .help(store.selectedIDs.isEmpty ? "Clear this shelf" : "Remove selected items")
        }
        .padding(.horizontal, Constants.Shelf.padding)
        .padding(.vertical, 6)
        .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: store.selectedIDs)
        .animation(ShelfMotion.morph(reduceMotion: reduceMotion), value: settings.showCopyButtonInShelf)
    }

    // MARK: - Listed Selectable Items

    private func itemListView(palette: ResolvedShelfPalette) -> some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(store.items) { item in
                    ShelfItemRowView(
                        shelfID: store.id,
                        item: item,
                        theme: activeTheme,
                        palette: palette,
                        colorVariation: effectiveColorVariation,
                        hoverCoordinator: rowHover,
                        isHovered: rowHover.hoveredItemID == item.id,
                        isAutoHidden: dropHighlight.isAutoHidden,
                        isSelected: store.selectedIDs.contains(item.id),
                        hasAnySelection: !store.selectedIDs.isEmpty,
                        resolveDragItems: {
                            store.itemsForRowDrag(initiatedOn: item)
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

        return HStack(spacing: 6) {
            dragPill(
                palette: palette,
                title: primaryTitle,
                symbol: primarySymbol,
                isProminent: true,
                glassID: "primaryDragPill",
                helpText: primaryHelp,
                resolveItems: { store.hasPartialSelection ? store.selectedItems : store.items }
            )

            if store.hasPartialSelection {
                dragPill(
                    palette: palette,
                    title: "All (\(count))",
                    symbol: "square.stack.3d.up.fill",
                    isProminent: false,
                    glassID: "secondaryDragPill",
                    helpText: "Drag all \(count) items as a stack · Hold ⌥ Option to copy",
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
        glassID: String,
        helpText: String,
        resolveItems: @escaping () -> [ShelfItem]
    ) -> some View {
        ShelfDragPillView(
            store: store,
            palette: palette,
            title: title,
            symbol: symbol,
            isProminent: isProminent,
            glassID: glassID,
            glassNamespace: shelfGlassNamespace,
            helpText: helpText,
            resolveItems: resolveItems
        )
    }
}

private struct ShelfDragPillView: View {
    @ObservedObject var store: ShelfStore
    let palette: ResolvedShelfPalette
    let title: String
    let symbol: String
    let isProminent: Bool
    let glassID: String
    let glassNamespace: Namespace.ID
    let helpText: String
    let resolveItems: () -> [ShelfItem]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .contentTransition(.numericText())
                .lineLimit(1)
        }
        .foregroundStyle(isProminent ? palette.accentForegroundColor : palette.primaryTextColor)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background {
            shape.fill(
                reduceTransparency
                    ? (isProminent ? palette.accentColor : palette.controlFill)
                    : .clear
            )
        }
        .overlay {
            shape
                .strokeBorder(
                    reduceTransparency
                        ? (isHovered ? palette.primaryTextColor.opacity(0.32) : palette.borderColor)
                        : .clear,
                    lineWidth: isHovered ? 1.0 : 0.75
                )
                .allowsHitTesting(false)
        }
        .glassEffect(
            reduceTransparency
                ? .identity
                : .regular
                    .tint(isProminent ? palette.prominentGlassTint : palette.controlGlassTint)
                    .interactive(),
            in: shape
        )
        .glassEffectID(glassID, in: glassNamespace)
        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
        .contentShape(shape)
        .overlay {
            ShelfInteractiveDragSource(
                shelfID: store.id,
                resolveDragItems: resolveItems,
                contextMenuItem: nil,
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
                }
            )
        }
        .scaleEffect(isHovered && !reduceMotion ? 1.015 : 1.0)
        .help(helpText)
        .animation(ShelfMotion.hover(reduceMotion: reduceMotion), value: isHovered)
    }
}

// MARK: - Custom Window Drag Handle (Zero macOS Half-Screen Window Tiling!)

struct WindowDragGesture: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowDragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Manually tracks mouseDragged and updates `window.setFrameOrigin` directly instead of calling
/// `window.performDrag(with:)`. This completely prevents macOS's native half-screen tiling
/// overlay from ever activating when dragging shelves near screen edges, and guarantees 100%
/// consistent cross-screen side switching when crossing the horizontal halfway line.
private final class WindowDragView: NSView {
    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var didBeginDrag = false
    private var didPushCursor = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        FilenameTooltipController.shared.hide()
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
            (window as? ShelfWindow)?.onManualMoveBegan?()
        }

        let newOrigin = NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)
        window.setFrameOrigin(newOrigin)
        (window as? ShelfWindow)?.onManualMoveUpdated?(window.frame, currentMouse)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragging = didBeginDrag
        dragStartMouse = nil
        dragStartOrigin = nil
        didBeginDrag = false
        if didPushCursor {
            NSCursor.pop()
            didPushCursor = false
        }

        if wasDragging, let shelfWindow = window as? ShelfWindow {
            shelfWindow.onManualMoveEnded?(shelfWindow.frame)
        }
    }
}
