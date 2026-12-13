import AppKit
import QuickLookUI
import SwiftUI

@MainActor
final class ShelfViewController: NSHostingController<ShelfContentView>, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    init(
        store: ShelfStore,
        dropHighlight: ShelfDropHighlightState,
        onRequestClose: @escaping () -> Void,
        onRequestResize: @escaping (CGFloat) -> Void,
        onRequestQuickLook: @escaping (ShelfItem) -> Void,
        onSelectionInteraction: @escaping () -> Void
    ) {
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
