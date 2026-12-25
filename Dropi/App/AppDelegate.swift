import AppKit
import QuickLookUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private(set) var shelfManager: ShelfManager?
    private var servicesProvider: LaplacesBoxServicesProvider?
    private var finderSelectionController: FinderSelectionHotkeyController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        #endif
        ProcessInfo.processInfo.disableAutomaticTermination("Active background drag shelf")
        ProcessInfo.processInfo.disableSuddenTermination()
        NSApp.setActivationPolicy(.accessory)
        ShelfStore.cleanupAllStagingDirectories()
        let demoConfig = DemoModeConfiguration.current
        if demoConfig.forceDarkMode {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        shelfManager = ShelfManager(startTriggers: !demoConfig.isEnabled)
        if !demoConfig.isEnabled {
            let provider = LaplacesBoxServicesProvider(shelfManager: shelfManager)
            servicesProvider = provider
            NSApp.servicesProvider = provider

            if let shelfManager {
                let controller = FinderSelectionHotkeyController(shelfManager: shelfManager)
                finderSelectionController = controller
                controller.start()
            }
        }
        setupMenuBar()
        bindSettings()
        if demoConfig.isEnabled {
            _ = shelfManager?.presentDemoShelf(configuration: demoConfig)
            if ProcessInfo.processInfo.arguments.contains("--demo-settings")
                || demoConfig.scene == .settings {
                shelfManager?.openSettings(activateForDemo: true)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        finderSelectionController?.stop()
        finderSelectionController = nil
        if servicesProvider != nil {
            NSApp.servicesProvider = nil
            servicesProvider = nil
        }
        shelfManager?.purgeAllUndoHistory(synchronous: true)
        shelfManager?.shutdown()
    }

    private func setupMenuBar() {
        if AppSettings.shared.showMenuBarIcon {
            showMenuBarIcon()
        }
    }

    private func bindSettings() {
        AppSettings.shared.onMenuBarChanged = { [weak self] show in
            if show {
                self?.showMenuBarIcon()
            } else {
                self?.hideMenuBarIcon()
            }
        }
    }

    private func showMenuBarIcon() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let icon = NSImage(named: "MenuBarIcon")
                ?? NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: "Laplace's Box")
            icon?.size = NSSize(width: 18, height: 18)
            icon?.isTemplate = true
            button.image = icon
            button.toolTip = "Laplace's Box"
        }

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        self.statusMenu = menu
        self.statusItem = item
    }

    private func hideMenuBarIcon() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
        statusMenu = nil
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        shelfManager?.refreshPermissionsIfNeeded()
        finderSelectionController?.refreshPermissionsIfNeeded()
        menu.removeAllItems()

        let settings = AppSettings.shared
        let shelves = shelfManager?.shelves ?? []

        let newShelfItem = NSMenuItem(title: "New Shelf", action: #selector(newShelf), keyEquivalent: "n")
        newShelfItem.target = self
        menu.addItem(newShelfItem)

        let pasteItem = NSMenuItem(title: "New Shelf from Clipboard", action: #selector(newShelfFromClipboard), keyEquivalent: "")
        pasteItem.target = self
        menu.addItem(pasteItem)

        if !shelves.isEmpty {
            menu.addItem(.separator())

            for shelf in shelves {
                let summary = shelf.store.items.isEmpty ? "Empty" : shelf.store.items.dropshelfSummaryLabel
                let edgeText = shelf.dockedEdge == .left ? "Left" : "Right"
                let shelfItem = NSMenuItem(
                    title: ShelfTitleFormatter.menuBarTitle(
                        customTitle: shelf.store.customTitle,
                        shelfNumber: shelf.store.shelfNumber,
                        itemSummary: summary,
                        edgeLabel: edgeText
                    ),
                    action: #selector(focusShelf(_:)),
                    keyEquivalent: ""
                )
                shelfItem.target = self
                shelfItem.representedObject = shelf.id
                shelfItem.state = shelf.isVisible ? .on : .off
                menu.addItem(shelfItem)
            }

            if let unhidePlan = shelfManager?.menuBarUnhidePlan, !unhidePlan.isEmpty {
                menu.addItem(.separator())

                for entry in unhidePlan.shelfEntries {
                    let unhideItem = NSMenuItem(
                        title: entry.title,
                        action: #selector(unhideShelf(_:)),
                        keyEquivalent: ""
                    )
                    unhideItem.target = self
                    unhideItem.representedObject = entry.shelfID
                    menu.addItem(unhideItem)
                }

                if unhidePlan.showUnhideAll {
                    let unhideAll = NSMenuItem(
                        title: "Unhide All Shelves",
                        action: #selector(unhideAllShelves),
                        keyEquivalent: ""
                    )
                    unhideAll.target = self
                    menu.addItem(unhideAll)
                }
            }

            menu.addItem(.separator())

            if shelfManager?.hasVisibleShelves == true {
                let hideAll = NSMenuItem(title: "Hide All Shelves", action: #selector(hideAllShelves), keyEquivalent: "")
                hideAll.target = self
                menu.addItem(hideAll)
            } else {
                let showAll = NSMenuItem(title: "Show All Shelves", action: #selector(showAllShelves), keyEquivalent: "")
                showAll.target = self
                menu.addItem(showAll)
            }

            let closeAll = NSMenuItem(title: "Clear & Close All Shelves", action: #selector(clearAndCloseAllShelves), keyEquivalent: "")
            closeAll.target = self
            menu.addItem(closeAll)

            if shelfManager?.canUndoClearShelves == true {
                let undoClear = NSMenuItem(title: "Undo Clear Shelves", action: #selector(undoClearShelves), keyEquivalent: "")
                undoClear.target = self
                menu.addItem(undoClear)
            }
        } else if shelfManager?.canUndoClearShelves == true {
            menu.addItem(.separator())

            let undoClear = NSMenuItem(title: "Undo Clear Shelves", action: #selector(undoClearShelves), keyEquivalent: "")
            undoClear.target = self
            menu.addItem(undoClear)
        }

        menu.addItem(.separator())

        let triggerToggleTitle = settings.edgeEnabled ? "Pause Shelf Trigger" : "Enable Shelf Trigger"
        let triggerToggle = NSMenuItem(
            title: triggerToggleTitle,
            action: #selector(toggleShelfTrigger),
            keyEquivalent: ""
        )
        triggerToggle.target = self
        menu.addItem(triggerToggle)

        let resetDragMonitorItem = NSMenuItem(
            title: "Reset Drag Monitor",
            action: #selector(resetDragMonitor),
            keyEquivalent: ""
        )
        resetDragMonitorItem.target = self
        menu.addItem(resetDragMonitorItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Laplace's Box", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func newShelf() {
        _ = shelfManager?.createManualShelf()
    }

    @objc private func newShelfFromClipboard() {
        shelfManager?.createShelfFromClipboard()
    }

    @objc private func focusShelf(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        shelfManager?.focusOrToggleShelf(id: id)
    }

    @objc private func unhideShelf(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        shelfManager?.unhideShelfManually(id: id)
    }

    @objc private func unhideAllShelves() {
        shelfManager?.unhideAllManuallyHiddenShelves()
    }

    @objc private func hideAllShelves() {
        shelfManager?.hideAllShelves()
    }

    @objc private func showAllShelves() {
        shelfManager?.showAllShelves()
    }

    @objc private func clearAndCloseAllShelves() {
        shelfManager?.clearAndCloseAllShelves()
    }

    @objc private func undoClearShelves() {
        _ = shelfManager?.undoClearShelves()
    }

    @objc private func toggleShelfTrigger() {
        AppSettings.shared.edgeEnabled.toggle()
    }

    @objc private func resetDragMonitor() {
        shelfManager?.resetDragMonitor()
    }

    @objc private func openSettings() {
        // Never activate NSApp here so opening Settings never pulls the user to a different Space.
        shelfManager?.openSettings()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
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
}
