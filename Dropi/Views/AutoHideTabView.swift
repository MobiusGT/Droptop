import AppKit
import SwiftUI

struct AutoHideTabView: View {
    @ObservedObject var store: ShelfStore
    let style: AutoHideTabStyle
    let palette: ResolvedShelfPalette
    let glassNamespace: Namespace.ID
    var onRequestExpand: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            switch style {
            case .minimalColor:
                minimalColorStrip
            case .shelfNumber:
                shelfNumberStrip
            case .fileIcons:
                fileIconsStrip
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            ShelfAccessibilityFormatter.autoHideTabLabel(
                displayTitle: store.displayTitle,
                itemCount: store.items.count
            )
        )
        .accessibilityHint(ShelfAccessibilityFormatter.autoHideTabHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            onRequestExpand?()
        }
        .animation(ShelfMotion.chrome(reduceMotion: reduceMotion), value: style)
        .animation(ShelfMotion.interactive(reduceMotion: reduceMotion), value: store.items.map(\.id))
    }

    private var minimalColorStrip: some View {
        VStack(spacing: 0) {
            Spacer()
            Capsule()
                .fill(reduceTransparency ? palette.accentColor : palette.accentColor.opacity(0.32))
                .frame(width: 6, height: 44)
                .glassEffect(
                    reduceTransparency ? .identity : .regular.tint(palette.prominentGlassTint),
                    in: .capsule
                )
                .glassEffectID("autoHideAnchor", in: glassNamespace)
                .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
            Spacer()
        }
    }

    private var shelfNumberStrip: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 8)

            VStack(spacing: 3) {
                Text("SHELF")
                    .font(.system(size: 8.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(palette.secondaryTextColor)

                Text("\(store.shelfNumber)")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.primaryTextColor)
            }

            if !store.items.isEmpty {
                Text("\(store.items.count)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .contentTransition(.numericText())
                    .foregroundStyle(palette.accentForegroundColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background {
                        Capsule()
                            .fill(reduceTransparency ? palette.accentColor : .clear)
                    }
                    .glassEffect(
                        reduceTransparency ? .identity : .regular.tint(palette.prominentGlassTint),
                        in: .capsule
                    )
                    .glassEffectID("itemCount", in: glassNamespace)
                    .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
            }

            Spacer(minLength: 8)
        }
    }

    private var fileIconsStrip: some View {
        let maxIcons = 5
        let shownItems = Array(store.items.prefix(maxIcons))
        let remainingCount = max(0, store.items.count - maxIcons)

        return VStack(spacing: 6) {
            Spacer(minLength: 8)

            if shownItems.isEmpty {
                Image(systemName: "tray")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(palette.secondaryTextColor)
                    .frame(width: 30, height: 30)
                    .background {
                        Circle()
                            .fill(reduceTransparency ? palette.controlFill : .clear)
                    }
                    .glassEffect(
                        reduceTransparency ? .identity : .regular.tint(palette.controlGlassTint),
                        in: .circle
                    )
                    .glassEffectID("autoHideAnchor", in: glassNamespace)
                    .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
            } else {
                ForEach(shownItems) { item in
                    miniIcon(for: item)
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.borderColor, lineWidth: 0.75)
                        }
                        .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                }

                if remainingCount > 0 {
                    Text("+\(remainingCount)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                        .foregroundStyle(palette.accentForegroundColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background {
                            Capsule()
                                .fill(reduceTransparency ? palette.accentColor : .clear)
                        }
                        .glassEffect(
                            reduceTransparency ? .identity : .regular.tint(palette.prominentGlassTint),
                            in: .capsule
                        )
                        .glassEffectID("itemCount", in: glassNamespace)
                        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
                }
            }

            Spacer(minLength: 8)
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func miniIcon(for item: ShelfItem) -> some View {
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
                        .frame(width: 20, height: 20)
                }
            }

        case .folder:
            ZStack {
                palette.controlFill
                Image(nsImage: item.thumbnail ?? item.fallbackIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
            }

        case .image:
            if let img = item.thumbnail {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                symbolMini("photo.fill", tint: .blue)
            }

        case .webURL:
            symbolMini("globe", tint: .teal)

        case .text:
            symbolMini("doc.text.fill", tint: .orange)
        }
    }

    private func symbolMini(_ symbol: String, tint: Color) -> some View {
        ZStack {
            tint.opacity(0.20)
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
        }
    }
}
