import AppKit
import Carbon.HIToolbox
import CoreFoundation
import CoreGraphics
import Foundation

/// Pure, actor-independent representation of Droptop's configurable backup global hotkey.
/// Default shortcut is `Option+Shift+D` (`⌥⇧D`).
nonisolated struct HotkeyShortcut: Equatable, Hashable, Sendable {
    /// Relevant AppKit modifier flag mask (`control`, `option`, `shift`, `command`).
    static let relevantModifierMask: UInt =
        NSEvent.ModifierFlags.control.rawValue
        | NSEvent.ModifierFlags.option.rawValue
        | NSEvent.ModifierFlags.shift.rawValue
        | NSEvent.ModifierFlags.command.rawValue

    /// ANSI `D` virtual key code (`kVK_ANSI_D == 2`).
    static let defaultKeyCode: UInt16 = 2

    /// ANSI `F` virtual key code (`kVK_ANSI_F == 3`).
    static let defaultFinderSelectionKeyCode: UInt16 = 3

    /// Default modifiers: Option + Shift (`⌥⇧`).
    static let defaultModifierRawValue: UInt =
        NSEvent.ModifierFlags.option.rawValue
        | NSEvent.ModifierFlags.shift.rawValue

    /// Default global backup hotkey: `Option+Shift+D` (`⌥⇧D`).
    static let defaultShortcut = HotkeyShortcut(
        keyCode: defaultKeyCode,
        modifierRawValue: defaultModifierRawValue
    )

    /// Default global Send Finder Selection hotkey: `Option+Shift+F` (`⌥⇧F`).
    static let defaultFinderSelectionShortcut = HotkeyShortcut(
        keyCode: defaultFinderSelectionKeyCode,
        modifierRawValue: defaultModifierRawValue
    )

    static let keyCodeDefaultsKey = "hotkeyKeyCode"
    static let modifiersDefaultsKey = "hotkeyModifiers"
    static let finderSelectionKeyCodeDefaultsKey = "finderSelectionHotkeyKeyCode"
    static let finderSelectionModifiersDefaultsKey = "finderSelectionHotkeyModifiers"

    /// Modifier-only macOS virtual key codes that cannot serve as a shortcut's primary key.
    static let modifierOnlyKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    let keyCode: UInt16
    /// Normalized `NSEvent.ModifierFlags.rawValue` masked to `relevantModifierMask`.
    let modifierRawValue: UInt

    init(keyCode: UInt16, modifierRawValue: UInt) {
        self.keyCode = keyCode
        self.modifierRawValue = modifierRawValue & Self.relevantModifierMask
    }

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.init(keyCode: keyCode, modifierRawValue: modifiers.rawValue)
    }

    var modifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifierRawValue)
    }

    var isValid: Bool {
        modifierRawValue != 0
            && !Self.modifierOnlyKeyCodes.contains(keyCode)
            && keyCode <= 126
    }

    var isDefault: Bool {
        self == Self.defaultShortcut
    }

    var isFinderSelectionDefault: Bool {
        self == Self.defaultFinderSelectionShortcut
    }

    /// Carbon `RegisterEventHotKey` modifier bitmask (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`).
    var carbonModifiers: UInt32 {
        var result: UInt32 = 0
        let flags = modifierFlags
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    /// Formatted macOS menu-style glyph string, e.g. `"⌥⇧D"`.
    var displayString: String {
        var parts: [String] = []
        let flags = modifierFlags
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }
        parts.append(Self.keyLabel(for: keyCode))
        return parts.joined()
    }

    /// Human-readable shortcut label, e.g. `"Option+Shift+D"`.
    var accessibilityLabel: String {
        var parts: [String] = []
        let flags = modifierFlags
        if flags.contains(.control) { parts.append("Control") }
        if flags.contains(.option) { parts.append("Option") }
        if flags.contains(.shift) { parts.append("Shift") }
        if flags.contains(.command) { parts.append("Command") }
        parts.append(Self.keyLabel(for: keyCode))
        return parts.joined(separator: "+")
    }

    static func load(from defaults: UserDefaults) -> HotkeyShortcut {
        load(
            from: defaults,
            keyCodeKey: keyCodeDefaultsKey,
            modifiersKey: modifiersDefaultsKey,
            defaultShortcut: defaultShortcut
        )
    }

    static func load(
        from defaults: UserDefaults,
        keyCodeKey: String,
        modifiersKey: String,
        defaultShortcut: HotkeyShortcut
    ) -> HotkeyShortcut {
        guard let storedKeyCode = intValue(forKey: keyCodeKey, in: defaults),
              let storedModifiers = intValue(forKey: modifiersKey, in: defaults),
              storedKeyCode >= 0,
              storedKeyCode <= Int(UInt16.max),
              storedModifiers > 0 else {
            return defaultShortcut
        }

        let candidate = HotkeyShortcut(
            keyCode: UInt16(storedKeyCode),
            modifierRawValue: UInt(storedModifiers)
        )
        return candidate.isValid ? candidate : defaultShortcut
    }

    static func save(_ shortcut: HotkeyShortcut, to defaults: UserDefaults) {
        save(
            shortcut,
            to: defaults,
            keyCodeKey: keyCodeDefaultsKey,
            modifiersKey: modifiersDefaultsKey,
            defaultShortcut: defaultShortcut,
            isDemoMode: false
        )
    }

    static func save(
        _ shortcut: HotkeyShortcut,
        to defaults: UserDefaults,
        keyCodeKey: String,
        modifiersKey: String,
        defaultShortcut: HotkeyShortcut,
        isDemoMode: Bool = false
    ) {
        guard !isDemoMode else { return }
        let normalized = shortcut.isValid ? shortcut : defaultShortcut
        defaults.set(Int(normalized.keyCode), forKey: keyCodeKey)
        defaults.set(Int(normalized.modifierRawValue), forKey: modifiersKey)
    }

    static func reset(in defaults: UserDefaults) {
        save(defaultShortcut, to: defaults)
    }

    static func keyLabel(for keyCode: UInt16) -> String {
        let mapping: [UInt16: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩",
            37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
            44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space",
            50: "`", 51: "⌫", 53: "⎋",
            96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
            103: "F11", 109: "F10", 111: "F12", 118: "F4", 120: "F2", 122: "F1",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        return mapping[keyCode] ?? "Key\(keyCode)"
    }

    /// Computes a shelf frame centered directly under `cursorLocation` and clamped strictly
    /// inside `display.visibleFrame` via `DisplayGeometry`.
    static func cursorAnchoredShelfFrame(
        size: CGSize,
        cursorLocation: CGPoint,
        in display: DisplayDescriptor,
        margin: CGFloat = 8.0
    ) -> CGRect {
        let raw = CGRect(
            x: cursorLocation.x - size.width / 2,
            y: cursorLocation.y - size.height / 2,
            width: size.width,
            height: size.height
        )
        return DisplayGeometry.clampShelfFrame(
            raw,
            toVisibleFrame: display.visibleFrame,
            margin: margin
        )
    }

    /// Rejects `Bool` values bridged as `NSNumber` (`CFBoolean`) or non-integer types.
    private static func intValue(forKey key: String, in defaults: UserDefaults) -> Int? {
        guard let raw = defaults.object(forKey: key) else { return nil }
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return nil
        }
        return raw as? Int
    }
}

@MainActor
final class HotkeyTrigger: ShelfTrigger {
    private struct WeakTriggerBox {
        weak var trigger: HotkeyTrigger?
    }

    /// Carbon FourCC signature `'DRPT'` (`0x44525054`).
    private nonisolated static let carbonSignature: OSType = 0x44525054

    private static var nextCarbonHotKeyID: UInt32 = 1
    private static var activeCarbonTriggers: [UInt32: WeakTriggerBox] = [:]
    private static var sharedCarbonEventHandler: EventHandlerRef?

    private nonisolated static let carbonEventCallback: EventHandlerUPP = { _, event, _ -> OSStatus in
        guard let event else { return OSStatus(eventNotHandledErr) }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr, hotKeyID.signature == HotkeyTrigger.carbonSignature else {
            return OSStatus(eventNotHandledErr)
        }
        let id = hotKeyID.id
        Task { @MainActor in
            HotkeyTrigger.dispatchCarbonHotKey(id: id)
        }
        return noErr
    }

    private let carbonInstanceID: UInt32
    private let defaultShortcut: HotkeyShortcut
    private var carbonHotKeyRef: EventHotKeyRef?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var isStarted = false

    var isEnabled: Bool = true {
        didSet {
            guard isStarted, oldValue != isEnabled else { return }
            if isEnabled && !isSuspendedForRecording {
                installMonitors()
            } else {
                removeMonitors()
            }
        }
    }

    var isSuspendedForRecording: Bool = false {
        didSet {
            guard isStarted, oldValue != isSuspendedForRecording else { return }
            if isEnabled && !isSuspendedForRecording {
                installMonitors()
            } else {
                removeMonitors()
            }
        }
    }

    var shortcut: HotkeyShortcut {
        didSet {
            guard isStarted, isEnabled, !isSuspendedForRecording, oldValue != shortcut else { return }
            installMonitors()
        }
    }

    var keyCode: UInt16 {
        get { shortcut.keyCode }
        set { shortcut = HotkeyShortcut(keyCode: newValue, modifierRawValue: shortcut.modifierRawValue) }
    }

    var modifiers: NSEvent.ModifierFlags {
        get { shortcut.modifierFlags }
        set { shortcut = HotkeyShortcut(keyCode: shortcut.keyCode, modifiers: newValue) }
    }

    var onTrigger: ((TriggerEvent) -> Void)?
    var onRegistrationStatusChanged: ((String?) -> Void)?
    private(set) var registrationErrorMessage: String?

    var hasInstalledMonitors: Bool {
        carbonHotKeyRef != nil || localMonitor != nil || globalMonitor != nil
    }

    init(defaultShortcut: HotkeyShortcut = .defaultShortcut) {
        let allocatedID = Self.nextCarbonHotKeyID
        Self.nextCarbonHotKeyID &+= 1
        self.carbonInstanceID = allocatedID
        self.defaultShortcut = defaultShortcut
        self.shortcut = defaultShortcut
    }

    func start() {
        isStarted = true
        if isEnabled && !isSuspendedForRecording {
            installMonitors()
        } else {
            removeMonitors()
        }
    }

    func stop() {
        isStarted = false
        removeMonitors()
    }

    func refreshPermissionIfNeeded() {
        guard isStarted, isEnabled, !isSuspendedForRecording,
              carbonHotKeyRef == nil, globalMonitor == nil,
              Permissions.isAccessibilityGranted else {
            return
        }
        installMonitors()
    }

    private static func installSharedCarbonEventHandlerIfNeeded() {
        guard sharedCarbonEventHandler == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonEventCallback,
            1,
            &spec,
            nil,
            &handlerRef
        )
        if status == noErr {
            sharedCarbonEventHandler = handlerRef
        }
    }

    private static func dispatchCarbonHotKey(id: UInt32) {
        guard let trigger = activeCarbonTriggers[id]?.trigger,
              trigger.isEnabled,
              !trigger.isSuspendedForRecording else {
            return
        }
        trigger.onTrigger?(.hotkey(location: NSEvent.mouseLocation))
    }

    private func installMonitors() {
        removeMonitors()
        guard isEnabled, !isSuspendedForRecording else { return }

        Self.installSharedCarbonEventHandlerIfNeeded()

        let activeShortcut = shortcut.isValid ? shortcut : defaultShortcut
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.carbonSignature, id: carbonInstanceID)
        let status = RegisterEventHotKey(
            UInt32(activeShortcut.keyCode),
            activeShortcut.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        if status == noErr, let hotKeyRef {
            carbonHotKeyRef = hotKeyRef
            Self.activeCarbonTriggers[carbonInstanceID] = WeakTriggerBox(trigger: self)
            updateRegistrationError(nil)
            return
        }

        updateRegistrationError(
            "Shortcut \(activeShortcut.displayString) is unavailable or already used by another app."
        )

        // Fallback local/global monitors if Carbon registration failed (e.g., shortcut conflict).
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.matches(event) else { return event }
            self.onTrigger?(.hotkey(location: NSEvent.mouseLocation))
            return nil
        }

        if Permissions.isAccessibilityGranted {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, self.matches(event) else { return }
                    self.onTrigger?(.hotkey(location: NSEvent.mouseLocation))
                }
            }
        }
    }

    private func removeMonitors() {
        if let carbonHotKeyRef {
            UnregisterEventHotKey(carbonHotKeyRef)
            self.carbonHotKeyRef = nil
        }
        Self.activeCarbonTriggers.removeValue(forKey: carbonInstanceID)

        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil

        if !isEnabled || !isStarted {
            updateRegistrationError(nil)
        }
    }

    private func updateRegistrationError(_ message: String?) {
        guard registrationErrorMessage != message else { return }
        registrationErrorMessage = message
        onRegistrationStatusChanged?(message)
    }

    private func matches(_ event: NSEvent) -> Bool {
        guard isEnabled, !isSuspendedForRecording else { return false }
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let pressed = event.modifierFlags.intersection(relevant)
        return event.keyCode == shortcut.keyCode && pressed == shortcut.modifierFlags.intersection(relevant)
    }
}
