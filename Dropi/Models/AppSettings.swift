import AppKit
import Combine
import CoreFoundation
import ServiceManagement

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var edgeEnabled: Bool {
        didSet { UserDefaults.standard.set(edgeEnabled, forKey: Keys.edgeEnabled) }
    }
    @Published var leftEdgeEnabled: Bool {
        didSet { UserDefaults.standard.set(leftEdgeEnabled, forKey: Keys.leftEdgeEnabled) }
    }
    @Published var rightEdgeEnabled: Bool {
        didSet { UserDefaults.standard.set(rightEdgeEnabled, forKey: Keys.rightEdgeEnabled) }
    }
    @Published var allowInnerDisplayEdges: Bool {
        didSet { UserDefaults.standard.set(allowInnerDisplayEdges, forKey: Keys.allowInnerDisplayEdges) }
    }
    @Published var showEdgeIndicators: Bool {
        didSet { UserDefaults.standard.set(showEdgeIndicators, forKey: Keys.showEdgeIndicators) }
    }
    @Published var edgeCreationSensitivity: EdgeCreationSensitivity {
        didSet { UserDefaults.standard.set(edgeCreationSensitivity.rawValue, forKey: Keys.edgeCreationSensitivity) }
    }
    @Published var shakeEnabled: Bool {
        didSet { UserDefaults.standard.set(shakeEnabled, forKey: Keys.shakeEnabled) }
    }
    @Published var hotkeyEnabled: Bool {
        didSet { UserDefaults.standard.set(hotkeyEnabled, forKey: Keys.hotkeyEnabled) }
    }
    @Published var autoRemoveOnDragOut: Bool {
        didSet { UserDefaults.standard.set(autoRemoveOnDragOut, forKey: Keys.autoRemoveOnDragOut) }
    }
    @Published var autoHideWhenEmpty: Bool {
        didSet { UserDefaults.standard.set(autoHideWhenEmpty, forKey: Keys.autoHideWhenEmpty) }
    }
    @Published var showCopyButtonInShelf: Bool {
        didSet { UserDefaults.standard.set(showCopyButtonInShelf, forKey: Keys.showCopyButtonInShelf) }
    }
    /// Auto Hide: tucks inactive shelves away into the docked screen edge.
    @Published var autoHideEnabled: Bool {
        didSet {
            if !isApplyingEphemeralDemoOverrides {
                UserDefaults.standard.set(autoHideEnabled, forKey: Keys.autoHideEnabled)
            }
        }
    }
    /// Controls how auto-hidden shelves appear while tucked at the screen edge.
    @Published var autoHideTabStyle: AutoHideTabStyle {
        didSet {
            if !isApplyingEphemeralDemoOverrides {
                UserDefaults.standard.set(autoHideTabStyle.rawValue, forKey: Keys.autoHideTabStyle)
                UserDefaults.standard.removeObject(forKey: Keys.prettyAutoHideTab)
            }
        }
    }
    /// Bundle identifiers of apps that suppress shelves and edge triggers on the display
    /// where they occupy a full-screen window.
    @Published var fullscreenBlacklistBundleIDs: [String] {
        didSet {
            let normalized = FullscreenAppBlacklistPolicy.normalizeBundleIDs(fullscreenBlacklistBundleIDs)
            if normalized != fullscreenBlacklistBundleIDs {
                fullscreenBlacklistBundleIDs = normalized
                return
            }
            Self.saveFullscreenBlacklistBundleIDs(
                normalized,
                to: UserDefaults.standard,
                isDemoMode: isDemoModePersistenceSuppressed
            )
        }
    }
    /// Controls whether manually hiding a shelf clears on Space change or requires explicit Unhide.
    @Published var shelfHideBehaviorMode: ShelfHideBehaviorMode {
        didSet {
            Self.saveShelfHideBehaviorMode(
                shelfHideBehaviorMode,
                to: UserDefaults.standard,
                isDemoMode: isDemoModePersistenceSuppressed
            )
        }
    }
    /// Recently used destination folder paths for right-click "Copy to…" / "Move to…" filing
    /// (deduplicated, MRU-ordered, capped at 8 folders; never persisted during `--demo-mode`).
    @Published var recentFilingFolderPaths: [String] {
        didSet {
            let normalized = ShelfRecentFoldersPolicy.normalize(recentFilingFolderPaths)
            if normalized != recentFilingFolderPaths {
                recentFilingFolderPaths = normalized
                return
            }
            Self.saveRecentFilingFolderPaths(
                normalized,
                to: UserDefaults.standard,
                isDemoMode: isDemoModePersistenceSuppressed
            )
        }
    }
    @Published var shelfTheme: ShelfTheme {
        didSet {
            if !isApplyingEphemeralDemoOverrides {
                UserDefaults.standard.set(shelfTheme.rawValue, forKey: Keys.shelfTheme)
            }
        }
    }
    @Published var colorVariationLevel: ColorVariationLevel {
        didSet { UserDefaults.standard.set(colorVariationLevel.rawValue, forKey: Keys.colorVariationLevel) }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            guard !isSyncingLaunchAtLogin, oldValue != launchAtLogin else { return }
            applyLaunchAtLoginChange(desired: launchAtLogin)
        }
    }
    @Published private(set) var launchAtLoginStatusMessage: String? = nil
    @Published var showMenuBarIcon: Bool {
        didSet {
            UserDefaults.standard.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon)
            onMenuBarChanged?(showMenuBarIcon)
        }
    }
    @Published var hotkeyShortcut: HotkeyShortcut {
        didSet {
            guard oldValue != hotkeyShortcut else { return }
            if !isDemoModePersistenceSuppressed {
                HotkeyShortcut.save(hotkeyShortcut, to: UserDefaults.standard)
            }
        }
    }
    @Published var finderSelectionHotkeyEnabled: Bool {
        didSet {
            Self.saveFinderSelectionHotkeyEnabled(
                finderSelectionHotkeyEnabled,
                to: UserDefaults.standard,
                isDemoMode: isDemoModePersistenceSuppressed
            )
            if !finderSelectionHotkeyEnabled {
                finderSelectionHotkeyError = nil
            }
        }
    }
    @Published var finderSelectionHotkeyShortcut: HotkeyShortcut {
        didSet {
            guard oldValue != finderSelectionHotkeyShortcut else { return }
            Self.saveFinderSelectionHotkeyShortcut(
                finderSelectionHotkeyShortcut,
                to: UserDefaults.standard,
                isDemoMode: isDemoModePersistenceSuppressed
            )
        }
    }
    @Published var isRecordingHotkey: Bool = false
    @Published var hotkeyRegistrationError: String? = nil
    @Published var finderSelectionHotkeyError: String? = nil

    private var isSyncingLaunchAtLogin = false
    private var isApplyingEphemeralDemoOverrides = false

    private var isDemoModePersistenceSuppressed: Bool {
        isApplyingEphemeralDemoOverrides || DemoModeConfiguration.current.isEnabled
    }

    var onMenuBarChanged: ((Bool) -> Void)?

    var hotkeyKeyCode: UInt16 {
        get { hotkeyShortcut.keyCode }
        set {
            let candidate = HotkeyShortcut(keyCode: newValue, modifierRawValue: hotkeyShortcut.modifierRawValue)
            if candidate.isValid {
                hotkeyShortcut = candidate
            }
        }
    }

    var hotkeyModifiers: Int {
        get { Int(hotkeyShortcut.modifierRawValue) }
        set {
            guard newValue > 0 else { return }
            let candidate = HotkeyShortcut(keyCode: hotkeyShortcut.keyCode, modifierRawValue: UInt(newValue))
            if candidate.isValid {
                hotkeyShortcut = candidate
            }
        }
    }

    var modifierFlags: NSEvent.ModifierFlags {
        hotkeyShortcut.modifierFlags
    }

    var hotkeyDisplayString: String {
        hotkeyShortcut.displayString
    }

    var finderSelectionHotkeyDisplayString: String {
        finderSelectionHotkeyShortcut.displayString
    }

    func isEdgeAllowed(_ edge: ScreenEdge) -> Bool {
        guard edgeEnabled else { return false }
        switch edge {
        case .left: return leftEdgeEnabled
        case .right: return rightEdgeEnabled
        }
    }

    private init() {
        let defaults = UserDefaults.standard
        Self.migrateLegacyPreferencesIfNeeded(into: defaults)

        edgeEnabled = defaults.object(forKey: Keys.edgeEnabled) as? Bool ?? true
        leftEdgeEnabled = defaults.object(forKey: Keys.leftEdgeEnabled) as? Bool ?? true
        rightEdgeEnabled = defaults.object(forKey: Keys.rightEdgeEnabled) as? Bool ?? true
        allowInnerDisplayEdges = Self.resolveAllowInnerDisplayEdges(in: defaults)
        showEdgeIndicators = defaults.object(forKey: Keys.showEdgeIndicators) as? Bool ?? true
        edgeCreationSensitivity = Self.resolveEdgeCreationSensitivity(in: defaults)
        shakeEnabled = defaults.object(forKey: Keys.shakeEnabled) as? Bool ?? false
        hotkeyEnabled = defaults.object(forKey: Keys.hotkeyEnabled) as? Bool ?? true
        autoRemoveOnDragOut = defaults.object(forKey: Keys.autoRemoveOnDragOut) as? Bool ?? true
        autoHideWhenEmpty = defaults.object(forKey: Keys.autoHideWhenEmpty) as? Bool ?? true
        showCopyButtonInShelf = defaults.object(forKey: Keys.showCopyButtonInShelf) as? Bool ?? false
        autoHideEnabled = Self.resolveAutoHideEnabled(in: defaults)
        let resolvedAutoHideTabStyle = Self.resolveAutoHideTabStyle(in: defaults)
        autoHideTabStyle = resolvedAutoHideTabStyle
        if defaults.object(forKey: Keys.prettyAutoHideTab) != nil ||
           (defaults.object(forKey: Keys.autoHideTabStyle) != nil &&
            defaults.string(forKey: Keys.autoHideTabStyle) != resolvedAutoHideTabStyle.rawValue) {
            defaults.set(resolvedAutoHideTabStyle.rawValue, forKey: Keys.autoHideTabStyle)
            defaults.removeObject(forKey: Keys.prettyAutoHideTab)
        }
        fullscreenBlacklistBundleIDs = Self.resolveFullscreenBlacklistBundleIDs(in: defaults)
        shelfHideBehaviorMode = Self.resolveShelfHideBehaviorMode(in: defaults)
        recentFilingFolderPaths = Self.resolveRecentFilingFolderPaths(in: defaults)
        if let rawTheme = defaults.string(forKey: Keys.shelfTheme),
           let parsedTheme = ShelfTheme(rawValue: rawTheme) {
            shelfTheme = parsedTheme
        } else {
            shelfTheme = .systemGlass
        }
        colorVariationLevel = Self.resolveColorVariationLevel(in: defaults)
        let initialLoginStatus = SMAppService.mainApp.status
        launchAtLogin = (initialLoginStatus == .enabled || initialLoginStatus == .requiresApproval)
        if initialLoginStatus == .requiresApproval {
            launchAtLoginStatusMessage = "Approve Laplace's Box in System Settings → General → Login Items."
        }
        showMenuBarIcon = defaults.object(forKey: Keys.showMenuBarIcon) as? Bool ?? true
        let loadedPrimaryHotkey = HotkeyShortcut.load(from: defaults)
        hotkeyShortcut = loadedPrimaryHotkey
        finderSelectionHotkeyEnabled = Self.resolveFinderSelectionHotkeyEnabled(in: defaults)
        finderSelectionHotkeyShortcut = Self.resolveFinderSelectionHotkeyShortcut(
            in: defaults,
            avoiding: loadedPrimaryHotkey
        )
    }

    @discardableResult
    func updateHotkey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let candidate = HotkeyShortcut(keyCode: keyCode, modifiers: modifiers)
        let validation = HotkeyConflictPolicy.validate(
            candidate: candidate,
            against: finderSelectionHotkeyShortcut,
            otherLabel: "Send Finder Selection"
        )
        switch validation {
        case .valid(let validShortcut):
            hotkeyRegistrationError = nil
            hotkeyShortcut = validShortcut
            return true
        case .invalidShortcut, .conflictsWithOtherShortcut:
            hotkeyRegistrationError = HotkeyConflictPolicy.conflictMessage(for: validation)
            return false
        }
    }

    @discardableResult
    func resetHotkeyToDefault() -> Bool {
        let validation = HotkeyConflictPolicy.validate(
            candidate: .defaultShortcut,
            against: finderSelectionHotkeyShortcut,
            otherLabel: "Send Finder Selection"
        )
        switch validation {
        case .valid(let validShortcut):
            hotkeyRegistrationError = nil
            hotkeyShortcut = validShortcut
            return true
        case .invalidShortcut, .conflictsWithOtherShortcut:
            hotkeyRegistrationError = HotkeyConflictPolicy.conflictMessage(for: validation)
            return false
        }
    }

    @discardableResult
    func updateFinderSelectionHotkey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let candidate = HotkeyShortcut(keyCode: keyCode, modifiers: modifiers)
        let validation = HotkeyConflictPolicy.validate(
            candidate: candidate,
            against: hotkeyShortcut,
            otherLabel: "Summon Shelf"
        )
        switch validation {
        case .valid(let validShortcut):
            finderSelectionHotkeyError = nil
            finderSelectionHotkeyShortcut = validShortcut
            return true
        case .invalidShortcut, .conflictsWithOtherShortcut:
            finderSelectionHotkeyError = HotkeyConflictPolicy.conflictMessage(for: validation)
            return false
        }
    }

    @discardableResult
    func resetFinderSelectionHotkeyToDefault() -> Bool {
        let validation = HotkeyConflictPolicy.validate(
            candidate: .defaultFinderSelectionShortcut,
            against: hotkeyShortcut,
            otherLabel: "Summon Shelf"
        )
        switch validation {
        case .valid(let validShortcut):
            finderSelectionHotkeyError = nil
            finderSelectionHotkeyShortcut = validShortcut
            return true
        case .invalidShortcut, .conflictsWithOtherShortcut:
            finderSelectionHotkeyError = HotkeyConflictPolicy.conflictMessage(for: validation)
            return false
        }
    }

    func addFullscreenBlacklistedApp(bundleID: String) {
        let updated = FullscreenAppBlacklistPolicy.adding(bundleID, to: fullscreenBlacklistBundleIDs)
        if updated != fullscreenBlacklistBundleIDs {
            fullscreenBlacklistBundleIDs = updated
        }
    }

    func removeFullscreenBlacklistedApp(bundleID: String) {
        let updated = FullscreenAppBlacklistPolicy.removing(bundleID, from: fullscreenBlacklistBundleIDs)
        if updated != fullscreenBlacklistBundleIDs {
            fullscreenBlacklistBundleIDs = updated
        }
    }

    func recordRecentFilingFolder(_ url: URL) {
        let updated = ShelfRecentFoldersPolicy.recording(url, into: recentFilingFolderPaths)
        if updated != recentFilingFolderPaths {
            recentFilingFolderPaths = updated
        }
    }

    func recordRecentFilingFolderPath(_ path: String) {
        let updated = ShelfRecentFoldersPolicy.recording(path, into: recentFilingFolderPaths)
        if updated != recentFilingFolderPaths {
            recentFilingFolderPaths = updated
        }
    }

    func clearRecentFilingFolders() {
        if !recentFilingFolderPaths.isEmpty {
            recentFilingFolderPaths = []
        }
    }

    func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
        setLaunchAtLoginSilently(status == .enabled || status == .requiresApproval)
        switch status {
        case .enabled:
            launchAtLoginStatusMessage = nil
        case .requiresApproval:
            launchAtLoginStatusMessage = "Approve Laplace's Box in System Settings → General → Login Items."
        case .notRegistered, .notFound:
            launchAtLoginStatusMessage = nil
        @unknown default:
            launchAtLoginStatusMessage = nil
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Applies ephemeral in-memory settings for `--demo-mode` / `--demo-dark` launches
    /// without mutating persisted `UserDefaults` values. An optional `--demo-scene` preset
    /// additionally forces its auto-hide tab style or dark theme, still in memory only.
    func applyDemoOverrides(forceDarkMode: Bool, scene: DemoModeScene? = nil) {
        isApplyingEphemeralDemoOverrides = true
        defer { isApplyingEphemeralDemoOverrides = false }
        let sceneTabStyle = scene?.autoHideTabStyle
        autoHideEnabled = (sceneTabStyle != nil)
        if let sceneTabStyle {
            autoHideTabStyle = sceneTabStyle
        }
        if let sceneTheme = scene?.themeOverride {
            shelfTheme = sceneTheme
        } else if forceDarkMode {
            shelfTheme = .systemGlass
        }
    }

    private func applyLaunchAtLoginChange(desired: Bool) {
        do {
            if desired {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            let liveStatus = SMAppService.mainApp.status
            switch liveStatus {
            case .enabled:
                setLaunchAtLoginSilently(true)
                launchAtLoginStatusMessage = nil
            case .requiresApproval:
                setLaunchAtLoginSilently(true)
                launchAtLoginStatusMessage = "Approve Laplace's Box in System Settings → General → Login Items."
            case .notRegistered, .notFound:
                setLaunchAtLoginSilently(false)
                launchAtLoginStatusMessage = desired
                    ? "macOS did not enable Launch at Login. Check System Settings → General → Login Items."
                    : nil
            @unknown default:
                setLaunchAtLoginSilently(false)
                launchAtLoginStatusMessage = desired
                    ? "Unable to verify Launch at Login status."
                    : nil
            }
        } catch {
            let liveStatus = SMAppService.mainApp.status
            let reverted = (liveStatus == .enabled || liveStatus == .requiresApproval)
            setLaunchAtLoginSilently(reverted)
            let action = desired ? "enable" : "disable"
            let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty {
                launchAtLoginStatusMessage = "Could not \(action) Launch at Login."
            } else {
                launchAtLoginStatusMessage = "Could not \(action) Launch at Login: \(detail)"
            }
        }
    }

    private func setLaunchAtLoginSilently(_ value: Bool) {
        isSyncingLaunchAtLogin = true
        if launchAtLogin != value {
            launchAtLogin = value
        }
        if !isApplyingEphemeralDemoOverrides {
            UserDefaults.standard.set(value, forKey: Keys.launchAtLogin)
        }
        isSyncingLaunchAtLogin = false
    }

    static func resolveAutoHideEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: Keys.autoHideEnabled) as? Bool ?? true
    }

    nonisolated static func resolveAllowInnerDisplayEdges(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: Keys.allowInnerDisplayEdges) as? Bool ?? true
    }

    nonisolated static func resolveEdgeCreationSensitivity(in defaults: UserDefaults) -> EdgeCreationSensitivity {
        guard let rawSensitivity = defaults.string(forKey: Keys.edgeCreationSensitivity),
              let parsedSensitivity = EdgeCreationSensitivity(rawValue: rawSensitivity) else {
            return .low
        }
        return parsedSensitivity
    }

    /// Pure resolution helper migrating legacy `"standard"` / `"Standard"` values, legacy
    /// `prettyAutoHideTab == false`, or unknown strings to `AutoHideTabStyle.defaultStyle` (`.minimalColor`).
    nonisolated static func resolveAutoHideTabStyle(in defaults: UserDefaults) -> AutoHideTabStyle {
        if let legacyPretty = defaults.object(forKey: Keys.prettyAutoHideTab) as? Bool,
           !legacyPretty {
            return AutoHideTabStyle.defaultStyle
        }
        return AutoHideTabStyle.resolved(from: defaults.string(forKey: Keys.autoHideTabStyle))
    }

    nonisolated static func resolveFullscreenBlacklistBundleIDs(in defaults: UserDefaults) -> [String] {
        let raw = defaults.stringArray(forKey: Keys.fullscreenBlacklistBundleIDs) ?? []
        return FullscreenAppBlacklistPolicy.normalizeBundleIDs(raw)
    }

    @discardableResult
    nonisolated static func saveFullscreenBlacklistBundleIDs(
        _ bundleIDs: [String],
        to defaults: UserDefaults,
        isDemoMode: Bool = false
    ) -> [String] {
        let normalized = FullscreenAppBlacklistPolicy.normalizeBundleIDs(bundleIDs)
        guard !isDemoMode else { return normalized }
        defaults.set(normalized, forKey: Keys.fullscreenBlacklistBundleIDs)
        return normalized
    }

    nonisolated static func resolveShelfHideBehaviorMode(in defaults: UserDefaults) -> ShelfHideBehaviorMode {
        ShelfHideBehaviorMode.resolved(from: defaults.string(forKey: Keys.shelfHideBehaviorMode))
    }

    nonisolated static func saveShelfHideBehaviorMode(
        _ mode: ShelfHideBehaviorMode,
        to defaults: UserDefaults,
        isDemoMode: Bool = false
    ) {
        guard !isDemoMode else { return }
        defaults.set(mode.rawValue, forKey: Keys.shelfHideBehaviorMode)
    }

    nonisolated static func resolveRecentFilingFolderPaths(in defaults: UserDefaults) -> [String] {
        let raw = defaults.stringArray(forKey: Keys.recentFilingFolderPaths) ?? []
        return ShelfRecentFoldersPolicy.normalize(raw)
    }

    @discardableResult
    nonisolated static func saveRecentFilingFolderPaths(
        _ paths: [String],
        to defaults: UserDefaults,
        isDemoMode: Bool = false
    ) -> [String] {
        let normalized = ShelfRecentFoldersPolicy.normalize(paths)
        guard !isDemoMode else { return normalized }
        defaults.set(normalized, forKey: Keys.recentFilingFolderPaths)
        return normalized
    }

    nonisolated static func resolveFinderSelectionHotkeyEnabled(in defaults: UserDefaults) -> Bool {
        guard let raw = defaults.object(forKey: Keys.finderSelectionHotkeyEnabled) else {
            return true
        }
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        return true
    }

    nonisolated static func saveFinderSelectionHotkeyEnabled(
        _ enabled: Bool,
        to defaults: UserDefaults,
        isDemoMode: Bool = false
    ) {
        guard !isDemoMode else { return }
        defaults.set(enabled, forKey: Keys.finderSelectionHotkeyEnabled)
    }

    nonisolated static func resolveFinderSelectionHotkeyShortcut(
        in defaults: UserDefaults,
        avoiding primaryShortcut: HotkeyShortcut
    ) -> HotkeyShortcut {
        let loaded = HotkeyShortcut.load(
            from: defaults,
            keyCodeKey: HotkeyShortcut.finderSelectionKeyCodeDefaultsKey,
            modifiersKey: HotkeyShortcut.finderSelectionModifiersDefaultsKey,
            defaultShortcut: .defaultFinderSelectionShortcut
        )
        return HotkeyConflictPolicy.resolveNonCollidingFinderShortcut(
            loaded: loaded,
            primaryShortcut: primaryShortcut
        )
    }

    nonisolated static func saveFinderSelectionHotkeyShortcut(
        _ shortcut: HotkeyShortcut,
        to defaults: UserDefaults,
        isDemoMode: Bool = false
    ) {
        HotkeyShortcut.save(
            shortcut,
            to: defaults,
            keyCodeKey: HotkeyShortcut.finderSelectionKeyCodeDefaultsKey,
            modifiersKey: HotkeyShortcut.finderSelectionModifiersDefaultsKey,
            defaultShortcut: .defaultFinderSelectionShortcut,
            isDemoMode: isDemoMode
        )
    }

    static func resolveColorVariationLevel(in defaults: UserDefaults) -> ColorVariationLevel {
        if let rawVar = defaults.string(forKey: Keys.colorVariationLevel),
           let parsedVar = ColorVariationLevel(rawValue: rawVar) {
            return parsedVar
        }
        if let legacyVary = defaults.object(forKey: Keys.legacyVaryColors) as? Bool {
            return legacyVary ? .low : .off
        }
        return .low
    }

    private static func migrateLegacyPreferencesIfNeeded(into defaults: UserDefaults) {
        let migrationFlag = "didMigrateFromDropshelfReplacement"
        guard !defaults.bool(forKey: migrationFlag) else { return }
        if let legacy = defaults.persistentDomain(forName: "com.local.DropshelfReplacement") {
            migrateLegacyPreferences(from: legacy, into: defaults)
        }
        defaults.set(true, forKey: migrationFlag)
    }

    static func migrateLegacyPreferences(from legacy: [String: Any], into defaults: UserDefaults) {
        for (key, expectedType) in Keys.migratableKeys {
            guard defaults.object(forKey: key) == nil, let rawValue = legacy[key] else {
                continue
            }
            switch expectedType {
            case .bool:
                if let number = rawValue as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                    defaults.set(number.boolValue, forKey: key)
                }
            case .int:
                if let number = rawValue as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                   let intValue = rawValue as? Int {
                    defaults.set(intValue, forKey: key)
                }
            case .string:
                if let stringValue = rawValue as? String {
                    defaults.set(stringValue, forKey: key)
                }
            }
        }
    }

    private enum LegacyValueType {
        case bool
        case int
        case string
    }

    private enum Keys {
        static let edgeEnabled = "edgeEnabled"
        static let leftEdgeEnabled = "leftEdgeEnabled"
        static let rightEdgeEnabled = "rightEdgeEnabled"
        nonisolated static let allowInnerDisplayEdges = "allowInnerDisplayEdges"
        static let showEdgeIndicators = "showEdgeIndicators"
        nonisolated static let edgeCreationSensitivity = "edgeCreationSensitivity"
        static let shakeEnabled = "shakeEnabled"
        static let hotkeyEnabled = "hotkeyEnabled"
        static let autoRemoveOnDragOut = "autoRemoveOnDragOut"
        static let autoHideWhenEmpty = "autoHideWhenEmpty"
        static let showCopyButtonInShelf = "showCopyButtonInShelf"
        static let autoHideEnabled = "peekWhenUnfocused"
        nonisolated static let prettyAutoHideTab = "prettyAutoHideTab"
        nonisolated static let autoHideTabStyle = "autoHideTabStyle"
        nonisolated static let fullscreenBlacklistBundleIDs = "fullscreenBlacklistBundleIDs"
        nonisolated static let shelfHideBehaviorMode = "shelfHideBehaviorMode"
        nonisolated static let recentFilingFolderPaths = "recentFilingFolderPaths"
        static let shelfTheme = "shelfTheme"
        static let colorVariationLevel = "colorVariationLevel"
        static let legacyVaryColors = "varyAdditionalShelfColors"
        static let launchAtLogin = "launchAtLogin"
        static let showMenuBarIcon = "showMenuBarIcon"
        static let hotkeyKeyCode = "hotkeyKeyCode"
        static let hotkeyModifiers = "hotkeyModifiers"
        nonisolated static let finderSelectionHotkeyEnabled = "finderSelectionHotkeyEnabled"

        static let migratableKeys: [String: LegacyValueType] = [
            edgeEnabled: .bool,
            leftEdgeEnabled: .bool,
            rightEdgeEnabled: .bool,
            allowInnerDisplayEdges: .bool,
            showEdgeIndicators: .bool,
            shakeEnabled: .bool,
            hotkeyEnabled: .bool,
            autoRemoveOnDragOut: .bool,
            autoHideWhenEmpty: .bool,
            autoHideEnabled: .bool,
            prettyAutoHideTab: .bool,
            autoHideTabStyle: .string,
            shelfTheme: .string,
            colorVariationLevel: .string,
            legacyVaryColors: .bool,
            launchAtLogin: .bool,
            showMenuBarIcon: .bool,
            hotkeyKeyCode: .int,
            hotkeyModifiers: .int
        ]
    }
}
