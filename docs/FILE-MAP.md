# FILE-MAP — Laplace's Box (`Layer -> File Path -> Key Symbols / Responsibilities`)

| Layer | File Path | Key Symbols / Responsibilities |
| --- | --- | --- |
| App | `Dropi/App/DropiApp.swift` | `DropiApp` — SwiftUI entry, hosts `AppDelegate` |
| App | `Dropi/App/AppDelegate.swift` | `AppDelegate` — status item/menu, `ShelfManager` boot, Services provider & Finder hotkey lifecycle, `--demo-mode` |
| App | `Dropi/App/Permissions.swift` | `Permissions` — Accessibility / Input Monitoring checks for event taps |
| DragDrop | `Dropi/DragDrop/PasteboardHandler.swift` | `PasteboardHandler`, `PromiseURLCollector` — file/URL/promise extraction, staging |
| DragDrop | `Dropi/DragDrop/ShelfDropContainerView.swift` | `ShelfDropContainerView`, `ShelfDropHighlightState` — `NSDraggingDestination` |
| DragDrop | `Dropi/DragDrop/ShelfItemDragWriter.swift` | `ShelfItemDragWriter`, `ShelfFilePromiseProvider`, `SelfDragState` |
| Models | `Dropi/Models/AppSettings.swift` | `AppSettings` — `UserDefaults` prefs, `resolveEdgeCreationSensitivity`, Launch at Login |
| Models | `Dropi/Models/ShelfAutoClosePolicy.swift` | `ShelfAutoCloseStateMachine`, `TemporaryEmptyShelfPolicy`, `TemporaryShelfSnapshot` (single empty shelf, pull-away) |
| Models | `Dropi/Models/ShelfDragLogic.swift` | `ShelfDragOperationResolver`, `ShelfStackPayloadPlanner`, `ShelfDragIntent` |
| Models | `Dropi/Models/ShelfFilingAndReorderPolicy.swift` | `ShelfRecentFoldersPolicy`, `ShelfFilingPolicy`, `ShelfOpenWithPolicy`, `ShelfReorderPolicy`, `ShelfAccessibilityFormatter`, `ShelfReorderDragState` |
| Models | `Dropi/Models/ShelfItem.swift` | `ShelfItem`, `ShelfItemKind`, `LazyImagePasteboardDataProvider` |
| Models | `Dropi/Models/ShelfRemovalUndo.swift` | `ShelfTitleFormatter`, `ShelfKeyboardShortcutResolver`, `ShelfRemovalUndoBuffer`, `ClosedShelvesUndoBuffer` |
| Models | `Dropi/Models/ShelfStore.swift` | `ShelfStore` — items, custom titles/inline rename, undo tombstones, staging dir lifecycle |
| Models | `Dropi/Models/ShelfTheme.swift` | `ShelfTheme`, `ResolvedShelfPalette`, `AutoHideTabStyle`, `ShelfThemeRandomPicker` |
| Models | `Dropi/Models/ShelfVisibilityPolicy.swift` | `ShelfHideBehaviorMode`, `FullscreenAppBlacklistPolicy`, `ShelfVisibilityTransition`, `ShelfMenuBarUnhidePlanner`, `ShelfEdgeSlideGeometry` |
| OSIntegrations | `Dropi/OSIntegrations/OSIntegrationPolicy.swift`, `FinderSelectionReader.swift` | `FinderSelectionPolicy`, `HotkeyConflictPolicy`, `ServicesPasteboardPolicy`, `ExternalShelfTargetPolicy`, `AppIntentsPolicy`, `FinderSelectionReader`, `FinderSelectionHotkeyController` |
| OSIntegrations | `Dropi/OSIntegrations/LaplacesBoxServicesProvider.swift`, `LaplacesBoxAppIntents.swift` | `LaplacesBoxServicesProvider`, `ServicesPasteboardExtractor`, `AddFilesToShelfIntent`, `GetShelfItemsIntent`, `LaplacesBoxShortcuts`, `IntentFileStagingHelper` |
| Shelf | `Dropi/Shelf/ShelfManager.swift` | `ShelfManager`, `ShelfInstance` — create/show/hide shelves, `ingestExternalItems`, `fileItemsForIntent`, edge drag |
| Shelf | `Dropi/Shelf/ShelfWindow.swift` | `ShelfWindow` (`NSPanel`), `ShelfGlassSurfaceView` — key handling, arrow navigation |
| Shelf | `Dropi/Shelf/ShelfViewController.swift` | `ShelfViewController` — hosts `ShelfContentView`, selection, Quick Look |
| Shelf | `Dropi/Shelf/SettingsWindow.swift` | `SettingsWindow` — floating Settings panel |
| Triggers | `Dropi/Triggers/GlobalDragMonitor.swift` | `GlobalDragMonitor`, `DragSessionStateMachine`, `EventTapBox` — `CGEventTap` (do not rewrite) |
| Triggers | `Dropi/Triggers/EdgeTrigger.swift` | `EdgeTrigger` — edge dwell timers, single pooled glow (`updateEdgeIndicator`) |
| Triggers | `Dropi/Triggers/EdgeDwellDetector.swift` | `EdgeDwellDetector`, `EdgeTriggerConfiguration`, `EdgeHit` — shared-edge seam lock |
| Triggers | `Dropi/Triggers/TriggerEngine.swift` | `TriggerEngine` — fans out edge/hotkey/shake, `onExternalDragMoved/Ended` |
| Triggers | `Dropi/Triggers/HotkeyTrigger.swift` | `HotkeyTrigger`, `HotkeyShortcut` — backup global hotkey |
| Triggers | `Dropi/Triggers/ShakeTrigger.swift` | `ShakeTrigger` — drag-shake gesture |
| Triggers | `Dropi/Triggers/TriggerProtocol.swift` | `ShelfTrigger`, `TriggerEvent` |
| Utilities | `Dropi/Utilities/Constants.swift` | `Constants`, `EdgeCreationSensitivity`, `ShelfLayoutSolver`, `ScreenEdge` |
| Utilities | `Dropi/Utilities/DisplayGeometry.swift` | `DisplayGeometry`, `DisplayDescriptor`, `ActiveEdgeGlow` — screens (no `NSScreen.main`), 20% glow band |
| Utilities | `Dropi/Utilities/DemoModeSeed.swift` | `DemoModeConfiguration`, `DemoModeScene`, `DemoModeSeedCatalog`, `DemoScenePresentation` |
| Utilities | `Dropi/Utilities/ShelfItemActions.swift` | `ShelfArchivePlanner`, `ShelfArchiveWorker`, `ShelfSharingCoordinator` — ZIP/Share |
| Utilities | `Dropi/Utilities/ShelfQuickLookController.swift` | `ShelfQuickLookController` — `QLPreviewPanel`, Left/Up & Right/Down navigation |
| Utilities | `Dropi/Utilities/ThumbnailGenerator.swift` | `ThumbnailGenerator`, `ThumbnailConcurrencyLimiter` — QL thumbnails |
| Views | `Dropi/Views/ShelfContentView.swift` | `ShelfContentView`, `ShelfMotion`, `ShelfDragPillView` — shelf UI + springs |
| Views | `Dropi/Views/ShelfItemRowView.swift` | `ShelfItemRowView`, `ShelfRowHoverCoordinator`, context menu overlay |
| Views | `Dropi/Views/ShelfStackDragSourceView.swift` | `ShelfInteractiveDragSource(NSView)` — `NSDraggingSource` for items/stacks |
| Views | `Dropi/Views/SettingsView.swift` | `SettingsView`, `HotkeyRecorderView` |
| Views | `Dropi/Views/EdgeIndicatorWindow.swift` | `EdgeIndicatorWindow` — edge glow panel (`configure`, `hideImmediately`) |
| Views | `Dropi/Views/FilenameTooltipWindow.swift` | `FilenameTooltipController`, `FilenameTooltipLayout` |
| Views | `Dropi/Views/DropZoneView.swift`, `AutoHideTabView.swift`, `HoverDarkenModifier.swift` | Empty drop zone, auto-hide tab, hover darkening |
| Tests | `DropiTests/DisplayGeometryTests.swift` | Swift Testing: geometry, seam lock, sensitivity, 20% glow, `TemporaryEmptyShelfPolicy` |
| Tests | `DropiTests/ShelfInteractionTests.swift`, `ShelfCoreUpgradesTests.swift`, `ShelfVisibilityTests.swift`, `ShelfFilingAndReorderTests.swift`, `OSIntegrationsTests.swift`, `UtilityFeaturesTests.swift` | Drag/auto-close, named shelves/undo, blacklist/hide/slide, filing/reorder/VoiceOver, OS integrations, archive, demo seed |
| Tests | `DropiTests/ShelfQuickLookTests.swift`, `PerformanceReliabilityTests.swift` | Quick Look navigation, perf/reliability (XCTest) |
| Tests | `DropiTests/Pasteboard*`, `PromiseWrite*`, `Staged*`, `StagingSecurityTests.swift` | Pasteboard extraction, promises, staging ownership/security |
| Project | `Dropi/Info.plist`, `Dropi.xcodeproj/project.pbxproj` | `NSServices`, `NSAppleEventsUsageDescription`, `PRODUCT_NAME = "Laplace's Box"`, module `Droptop`, arm64, macOS 27.0, 1.1.0 |
| Project | `Dropi.xcodeproj/xcshareddata/xcschemes/Dropi.xcscheme` | Shared scheme, `BuildableName = "Laplace's Box.app"` + `DropiTests.xctest` |
| CI | `.github/workflows/release.yml` | Manual release: test → Release arm64 → ad-hoc sign → DMG → `gh release` |
| DMG | `scripts/dmg/generate_background.py` | Pillow @1x/@2x background + Retina TIFF (`--app-name`, `--tiff`) |
| DMG | `scripts/dmg/dmgbuild_settings.py` | dmgbuild config: UDZO, app + `/Applications` symlink, background |
| Showcase | `scripts/screenshots/compose_showcase.py` | Pillow compositor for the 5 dark-mode README showcase PNGs |
| Docs | `README.md`, `LICENSE`, `THIRD_PARTY_LICENSES.md`, `docs/screenshots/` | Public docs, GPLv3, attribution, README assets |
