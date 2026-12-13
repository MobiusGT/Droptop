import SwiftUI

struct DropZoneView: View {
    let isDropTargeted: Bool
    let palette: ResolvedShelfPalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(
                        isDropTargeted
                            ? palette.accentColor.opacity(reduceTransparency ? 0.28 : 0.22)
                            : palette.controlFill
                    )
                    .overlay {
                        Circle()
                            .strokeBorder(
                                isDropTargeted
                                    ? palette.accentColor.opacity(0.65)
                                    : (reduceTransparency ? palette.borderColor : .clear),
                                lineWidth: isDropTargeted ? 1.5 : 0.75
                            )
                    }
                    .frame(width: 54, height: 54)
                    .scaleEffect(isDropTargeted && !reduceMotion ? 1.07 : 1.0)

                Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "tray.and.arrow.down")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(isDropTargeted ? palette.accentColor : palette.secondaryTextColor)
                    .contentTransition(.symbolEffect(.replace))
                    .scaleEffect(isDropTargeted && !reduceMotion ? 1.08 : 1.0)
                    .offset(y: isDropTargeted && !reduceMotion ? -1.5 : 0)
            }

            VStack(spacing: 4) {
                Text(isDropTargeted ? "Release to Hold" : "Drop Here")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(isDropTargeted ? palette.accentColor : palette.primaryTextColor)

                Text("Files, folders, images,\nURLs, or text snippets")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryTextColor)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(14)
        .background {
            let zoneShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            ZStack {
                zoneShape
                    .fill(
                        palette.accentColor.opacity(
                            isDropTargeted ? (palette.isLightTheme ? 0.08 : 0.12) : 0.0
                        )
                    )

                zoneShape
                    .strokeBorder(
                        isDropTargeted ? palette.accentColor.opacity(0.88) : palette.borderColor,
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.2, dash: [6, 5])
                    )
            }
            .scaleEffect(isDropTargeted && !reduceMotion ? 1.015 : 1.0)
            .padding(10)
        }
        .animation(ShelfMotion.interactive(reduceMotion: reduceMotion), value: isDropTargeted)
    }
}
