import AppKit
import Combine
import Foundation

/// Reads Finder's current selection off `@MainActor` via AppleEvents (`NSAppleScript`)
/// so slow Finder responses never block Laplace's Box's UI.
nonisolated enum FinderSelectionReader {
    private static let scriptQueue = DispatchQueue(
        label: "com.local.Droptop.FinderSelectionReader",
        qos: .userInitiated
    )

    /// Queries Finder's current selection asynchronously on a background serial queue.
    /// Never launches Finder if Finder is not running.
    static func readCurrentSelection() async -> FinderSelectionOutcome {
        let isFinderRunning = await MainActor.run {
            !NSRunningApplication.runningApplications(
                withBundleIdentifier: FinderSelectionPolicy.finderBundleIdentifier
            ).isEmpty
        }
        guard isFinderRunning else {
            return .failure(.finderNotRunning)
        }

        return await withCheckedContinuation { continuation in
            scriptQueue.async {
                let outcome = executeSelectionScriptSynchronously()
                continuation.resume(returning: outcome)
            }
        }
    }

    private static func executeSelectionScriptSynchronously() -> FinderSelectionOutcome {
        guard let script = NSAppleScript(source: FinderSelectionPolicy.finderSelectionAppleScript) else {
            return .failure(.scriptExecutionFailed(code: nil, message: "Could not initialize Finder script."))
        }

        var compileError: NSDictionary?
        guard script.compileAndReturnError(&compileError) else {
            let code = (compileError?[NSAppleScript.errorNumber] as? NSNumber)?.intValue
            let message = (compileError?[NSAppleScript.errorMessage] as? String)
                ?? (compileError?[NSAppleScript.errorBriefMessage] as? String)
            return .failure(FinderSelectionPolicy.classifyAppleScriptError(errorCode: code, errorMessage: message))
        }

        var executionError: NSDictionary?
        let descriptor = script.executeAndReturnError(&executionError)
        if let executionError {
            let code = (executionError[NSAppleScript.errorNumber] as? NSNumber)?.intValue
            let message = (executionError[NSAppleScript.errorMessage] as? String)
                ?? (executionError[NSAppleScript.errorBriefMessage] as? String)
            return .failure(FinderSelectionPolicy.classifyAppleScriptError(errorCode: code, errorMessage: message))
        }

        let rawPaths = extractRawPaths(from: descriptor)
        return FinderSelectionPolicy.classifyOutcome(rawPaths: rawPaths)
    }

    static func extractRawPaths(from descriptor: NSAppleEventDescriptor) -> [String] {
        let count = descriptor.numberOfItems
        if count > 0 {
            var paths: [String] = []
            paths.reserveCapacity(count)
            for index in 1...count {
                guard let item = descriptor.atIndex(index) else { continue }
                if let path = item.stringValue, !path.isEmpty {
                    paths.append(path)
                } else if let fileURL = item.fileURLValue {
                    paths.append(fileURL.path)
                }
            }
            return paths
        }

        if let singlePath = descriptor.stringValue, !singlePath.isEmpty {
            return [singlePath]
        }
        if let singleURL = descriptor.fileURLValue {
            return [singleURL.path]
        }
        return []
    }
}

/// Manages the configurable global **Send Finder Selection** hotkey lifecycle using
/// the shared Carbon `HotkeyTrigger` infrastructure and routes Finder items into `ShelfManager`.
@MainActor
final class FinderSelectionHotkeyController {
    private let hotkey = HotkeyTrigger(defaultShortcut: .defaultFinderSelectionShortcut)
    private weak var shelfManager: ShelfManager?
    private var cancellables = Set<AnyCancellable>()
    private var isStarted = false
    private var isQueryInFlight = false
    private var isPresentingAutomationAlert = false
    private var activeQueryTask: Task<Void, Never>?

    var isMonitoringActive: Bool {
        hotkey.hasInstalledMonitors
    }

    init(shelfManager: ShelfManager) {
        self.shelfManager = shelfManager
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        hotkey.onRegistrationStatusChanged = { message in
            let settings = AppSettings.shared
            if let message {
                settings.finderSelectionHotkeyError = message
            } else if settings.finderSelectionHotkeyError?.contains("unavailable or already used by another app") == true {
                settings.finderSelectionHotkeyError = nil
            }
        }
        hotkey.onTrigger = { [weak self] _ in
            self?.triggerSendFinderSelection()
        }

        applySettings()
        hotkey.start()
        observeSettings()
    }

    func stop() {
        isStarted = false
        activeQueryTask?.cancel()
        activeQueryTask = nil
        isQueryInFlight = false
        hotkey.onTrigger = nil
        hotkey.onRegistrationStatusChanged = nil
        hotkey.stop()
        cancellables.removeAll()
    }

    func refreshPermissionsIfNeeded() {
        guard isStarted, Permissions.isAccessibilityGranted else { return }
        hotkey.refreshPermissionIfNeeded()
    }

    func triggerSendFinderSelection() {
        guard !DemoModeConfiguration.current.isEnabled else { return }
        guard !isQueryInFlight else { return }
        isQueryInFlight = true

        activeQueryTask = Task { @MainActor [weak self] in
            let outcome = await FinderSelectionReader.readCurrentSelection()
            guard !Task.isCancelled, let self else { return }
            self.isQueryInFlight = false
            self.activeQueryTask = nil
            self.handleSelectionOutcome(outcome)
        }
    }

    private func handleSelectionOutcome(_ outcome: FinderSelectionOutcome) {
        switch outcome {
        case .items(let urls):
            guard !urls.isEmpty, let shelfManager else { return }
            let shelfItems = urls.map { ShelfItem.fromFileURL($0, isTemporaryCopy: false) }
            _ = shelfManager.ingestExternalItems(
                shelfItems,
                preferredShelfName: nil,
                targetMode: .matchNamedOrMostRecentVisibleOrCreate
            )

        case .emptySelection, .failure(.finderNotRunning), .failure(.scriptExecutionFailed):
            // Clean no-op without spawning an empty shelf or crashing.
            break

        case .failure(.automationPermissionDenied):
            presentAutomationPermissionDeniedPrompt()
        }
    }

    private func presentAutomationPermissionDeniedPrompt() {
        guard !isPresentingAutomationAlert,
              !DemoModeConfiguration.current.isEnabled else {
            return
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        #endif

        isPresentingAutomationAlert = true
        defer { isPresentingAutomationAlert = false }

        let copy = FinderSelectionPolicy.automationDeniedAlertContent()
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = copy.title
        alert.informativeText = copy.message
        alert.addButton(withTitle: copy.openSettingsButtonTitle)
        alert.addButton(withTitle: "Cancel")
        alert.window.level = .floating

        NSApp.activate()
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            NSWorkspace.shared.open(FinderSelectionPolicy.automationPrivacySettingsURL)
        }
    }

    private func applySettings() {
        let settings = AppSettings.shared
        hotkey.isEnabled = settings.finderSelectionHotkeyEnabled
        hotkey.isSuspendedForRecording = settings.isRecordingHotkey
        hotkey.shortcut = settings.finderSelectionHotkeyShortcut
    }

    private func observeSettings() {
        let settings = AppSettings.shared

        // Combine `@Published` emits in `willSet`; forward emitted values directly.
        settings.$finderSelectionHotkeyEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                self?.hotkey.isEnabled = enabled
            }
            .store(in: &cancellables)

        settings.$finderSelectionHotkeyShortcut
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
