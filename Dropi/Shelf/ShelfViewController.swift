import AppKit
import Combine
import Foundation
import QuickLookUI
import SwiftUI

@MainActor
final class ShelfViewController: NSHostingController<ShelfContentView>, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private let store: ShelfStore
    private var cancellables = Set<AnyCancellable>()

    init(
        store: ShelfStore,
        dropHighlight: ShelfDropHighlightState,
        onRequestClose: @escaping () -> Void,
        onRequestResize: @escaping (CGFloat) -> Void,
        onRequestQuickLook: @escaping (ShelfItem) -> Void,
        onSelectionInteraction: @escaping () -> Void
    ) {
        self.store = store
        super.init(
            rootView: ShelfContentView(
                store: store,
                dropHighlight: dropHighlight,
                onRequestClose: onRequestClose,
                onRequestResize: onRequestResize,
                onRequestQuickLook: onRequestQuickLook,
                onSelectionInteraction: onSelectionInteraction
            )
        )
        // CRITICAL: Prevent NSHostingController from propagating SwiftUI child widths onto
        // NSWindow.minSize so Auto Hide can cleanly shrink the window to 26pt/54pt strictly
        // inside `screen.frame` with ZERO bleeding into adjacent Virtual Desktops (Spaces)!
        sizingOptions = []
        bindSurfacePaletteUpdates()
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let hostingView = view as? NSHostingView<ShelfContentView> {
            hostingView.sizingOptions = []
        }
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.isOpaque = false
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        syncWindowSurfacePalette(animated: false)
    }

    override func cancelOperation(_ sender: Any?) {
        if store.isRenaming {
            store.cancelRenaming()
            return
        }
        super.cancelOperation(sender)
    }

    /// Synchronizes the enclosing `ShelfWindow`'s appearance, untinted `NSGlassEffectView`
    /// backing, and Reduce Transparency fallback surface whenever theme, random assignment,
    /// color variation, or system accent updates.
    func syncWindowSurfacePalette(
        selectedTheme: ShelfTheme? = nil,
        assignedRandomTheme: ShelfTheme?? = nil,
        colorVariationLevel: ColorVariationLevel? = nil,
        animated: Bool
    ) {
        guard let shelfWindow = view.window as? ShelfWindow else { return }
        let themeSetting = selectedTheme ?? AppSettings.shared.shelfTheme
        let effectiveTheme: ShelfTheme
        if themeSetting.isRandomTheme {
            let resolvedRandom = assignedRandomTheme ?? store.assignedRandomTheme
            effectiveTheme = resolvedRandom
                ?? themeSetting.fallbackConcreteTheme(isSystemDarkMode: ShelfTheme.isSystemDarkMode)
        } else {
            effectiveTheme = themeSetting
        }
        let variation = themeSetting.isRandomTheme ? ShelfColorVariation.identity : store.colorVariation
        let level = colorVariationLevel ?? AppSettings.shared.colorVariationLevel
        let palette = effectiveTheme.palette(variation: variation, level: level)
        shelfWindow.applySurfacePalette(palette, animated: animated)
    }

    private func bindSurfacePaletteUpdates() {
        // Combine `@Published` emits in `willSet`, so forward the emitted values explicitly.
        AppSettings.shared.$shelfTheme
            .dropFirst()
            .sink { [weak self] newTheme in
                self?.syncWindowSurfacePalette(selectedTheme: newTheme, animated: true)
            }
            .store(in: &cancellables)

        AppSettings.shared.$colorVariationLevel
            .dropFirst()
            .sink { [weak self] newLevel in
                self?.syncWindowSurfacePalette(colorVariationLevel: newLevel, animated: true)
            }
            .store(in: &cancellables)

        store.$assignedRandomTheme
            .dropFirst()
            .sink { [weak self] newAssignedTheme in
                self?.syncWindowSurfacePalette(assignedRandomTheme: .some(newAssignedTheme), animated: true)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncWindowSurfacePalette(animated: true)
            }
            .store(in: &cancellables)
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
}
