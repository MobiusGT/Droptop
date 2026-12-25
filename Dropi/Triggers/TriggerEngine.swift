import AppKit
import Combine

@MainActor
final class TriggerEngine {
    private let hotkey = HotkeyTrigger()
    private let edge = EdgeTrigger()
    private let shake = ShakeTrigger()

    private var triggers: [ShelfTrigger] { [edge, shake, hotkey] }
    private var cancellables = Set<AnyCancellable>()
    private var isStarted = false

    var isHotkeyMonitoringActive: Bool {
        hotkey.hasInstalledMonitors
    }

    var isDragMonitoringActive: Bool {
        GlobalDragMonitor.shared.isMonitoringActive
    }

    var onTrigger: ((TriggerEvent) -> Void)? {
        didSet {
            triggers.forEach { $0.onTrigger = onTrigger }
        }
    }

    var onExternalDragMoved: ((NSPoint) -> Void)? {
        didSet {
            edge.onDragMoved = onExternalDragMoved
        }
    }

    var onExternalDragEnded: ((Bool) -> Void)? {
        didSet {
            edge.onDragEnded = onExternalDragEnded
        }
    }

    /// Lightweight per-display suppression predicate forwarded to `EdgeTrigger` so displays
    /// hosting a blacklisted full-screen app pause edge spawning and edge glow without affecting
    /// other displays.
    var isDisplaySuppressed: ((Int) -> Bool)? {
        didSet {
            edge.isDisplaySuppressed = isDisplaySuppressed
        }
    }

    func notifySuppressedDisplaysChanged(_ suppressedDisplayIDs: Set<Int>) {
        edge.handleSuppressedDisplaysChanged(suppressedDisplayIDs)
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        hotkey.onRegistrationStatusChanged = { message in
            AppSettings.shared.hotkeyRegistrationError = message
        }
        applySettings()
        triggers.forEach { $0.start() }
        syncDragMonitorState(edgeEnabled: edge.isEnabled, shakeEnabled: shake.isEnabled)
        observeSettings()
    }

    func stop() {
        isStarted = false
        hotkey.onRegistrationStatusChanged = nil
        AppSettings.shared.hotkeyRegistrationError = nil
        triggers.forEach { $0.stop() }
        GlobalDragMonitor.shared.stop()
        cancellables.removeAll()
    }

    func refreshPermissionsIfNeeded() {
        guard isStarted, Permissions.isAccessibilityGranted else { return }
        hotkey.refreshPermissionIfNeeded()
        GlobalDragMonitor.shared.refreshEventTapIfNeeded()
    }

    /// 1-click recovery trigger: resets the drag monitor / event tap cleanly and refreshes
    /// per-display edge geometry across all connected screens.
    func resetDragMonitor() {
        edge.refreshDisplayGeometry()

        guard isStarted else { return }
        applySettings()

        if edge.isEnabled || shake.isEnabled {
            if GlobalDragMonitor.shared.isMonitoringActive {
                GlobalDragMonitor.shared.reset(reason: "manual")
            } else {
                GlobalDragMonitor.shared.start()
            }
        } else {
            GlobalDragMonitor.shared.stop()
        }

        if Permissions.isAccessibilityGranted {
            hotkey.refreshPermissionIfNeeded()
        }
    }

    private func applySettings() {
        let settings = AppSettings.shared
        edge.isEnabled = settings.edgeEnabled
        shake.isEnabled = settings.shakeEnabled
        hotkey.isEnabled = settings.hotkeyEnabled
        hotkey.isSuspendedForRecording = settings.isRecordingHotkey
        hotkey.shortcut = settings.hotkeyShortcut
    }

    private func syncDragMonitorState(edgeEnabled: Bool, shakeEnabled: Bool) {
        guard isStarted else { return }
        if edgeEnabled || shakeEnabled {
            GlobalDragMonitor.shared.start()
        } else {
            GlobalDragMonitor.shared.stop()
        }
    }

    private func observeSettings() {
        let settings = AppSettings.shared

        // Combine `@Published` emits in `willSet` (before the property updates), so pass
        // the emitted values directly into `syncDragMonitorState`.
        settings.$edgeEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                self.edge.isEnabled = enabled
                if !enabled {
                    self.edge.cancelActiveEdgeSession()
                }
                self.syncDragMonitorState(edgeEnabled: enabled, shakeEnabled: self.shake.isEnabled)
            }
            .store(in: &cancellables)

        settings.$allowInnerDisplayEdges
            .dropFirst()
            .sink { [weak self] _ in
                self?.edge.refreshDisplayGeometry()
            }
            .store(in: &cancellables)

        settings.$shakeEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                self.shake.isEnabled = enabled
                self.syncDragMonitorState(edgeEnabled: self.edge.isEnabled, shakeEnabled: enabled)
            }
            .store(in: &cancellables)

        settings.$hotkeyEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                self?.hotkey.isEnabled = enabled
            }
            .store(in: &cancellables)

        settings.$hotkeyShortcut
            .dropFirst()
            .sink { [weak self] shortcut in
                self?.hotkey.shortcut = shortcut
            }
            .store(in: &cancellables)

        settings.$isRecordingHotkey
            .dropFirst()
            .sink { [weak self] isRecording in
                self?.hotkey.isSuspendedForRecording = isRecording
            }
            .store(in: &cancellables)
    }
}
