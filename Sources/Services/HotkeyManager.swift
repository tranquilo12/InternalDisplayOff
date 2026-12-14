import Foundation
import AppKit
import Carbon
import Observation
import OSLog

private let hotkeyLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "InternalDisplayOff",
    category: "HotkeyManager"
)

/// Parsed brightness media-key event from an `NX_SYSDEFINED` (subtype 8) system event.
enum MediaBrightnessAction: Equatable, Sendable {
    case increase
    case decrease
}

/// Manages the global toggle shortcut (Carbon) and F1/F2 external brightness key rerouting (`CGEventTap`).
@MainActor
@Observable
final class HotkeyManager {
    static let shared = HotkeyManager()

    // MARK: - Observable State

    private(set) var toggleHotkey: HotkeyBinding
    private(set) var isAccessibilityGranted: Bool
    private(set) var isBrightnessTapActive: Bool = false

    var rerouteBrightnessKeys: Bool {
        didSet {
            guard oldValue != rerouteBrightnessKeys else { return }
            AppPreferences.rerouteBrightnessKeys = rerouteBrightnessKeys
            if rerouteBrightnessKeys {
                installBrightnessTapIfPossible(promptIfNeeded: !isAccessibilityGranted)
            } else {
                teardownBrightnessTap()
            }
        }
    }

    // MARK: - Callbacks

    @ObservationIgnored var onToggleHotkeyPressed: (() -> Void)?
    @ObservationIgnored var onBrightnessAdjusted: ((BrightnessAdjustmentResult) -> Void)?

    // MARK: - Carbon & CGEventTap Handles

    @ObservationIgnored private var hotKeyRef: EventHotKeyRef?
    @ObservationIgnored private var carbonEventHandlerRef: EventHandlerRef?
    @ObservationIgnored private var eventTap: CFMachPort?
    @ObservationIgnored private var tapRunLoopSource: CFRunLoopSource?
    @ObservationIgnored private var isRecordingSuspended = false

    private static let hotkeySignature = OSType(0x4944_4F66) // "IDOf"
    private static let toggleHotkeyID: UInt32 = 1

    private init() {
        self.toggleHotkey = HotkeyBinding.load()
        self.isAccessibilityGranted = AXIsProcessTrusted()
        self.rerouteBrightnessKeys = AppPreferences.rerouteBrightnessKeys
    }

    // MARK: - Lifecycle

    func start() {
        installCarbonHandlerIfNeeded()
        registerToggleHotkey()
        refreshAccessibilityStatus(promptIfNeeded: false)
    }

    func stop() {
        unregisterToggleHotkey()
        if let handler = carbonEventHandlerRef {
            RemoveEventHandler(handler)
            carbonEventHandlerRef = nil
        }
        teardownBrightnessTap()
    }

    // MARK: - Customizable Global Shortcut

    func updateToggleHotkey(_ newBinding: HotkeyBinding) {
        guard newBinding.isValid else { return }
        toggleHotkey = newBinding
        newBinding.save()
        if !isRecordingSuspended {
            registerToggleHotkey()
        }
    }

    func resetToggleHotkey() {
        updateToggleHotkey(.defaultToggle)
    }

    func setRecordingSuspended(_ suspended: Bool) {
        guard isRecordingSuspended != suspended else { return }
        isRecordingSuspended = suspended
        if suspended {
            unregisterToggleHotkey()
        } else {
            registerToggleHotkey()
        }
    }

    private func installCarbonHandlerIfNeeded() {
        guard carbonEventHandlerRef == nil else { return }
        let eventSpec = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
        ]

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotkeyTrampoline,
            1,
            eventSpec,
            userInfo,
            &carbonEventHandlerRef
        )
        if status != noErr {
            hotkeyLogger.error("Failed to install Carbon event handler: \(status)")
        }
    }

    private func registerToggleHotkey() {
        unregisterToggleHotkey()
        let status = RegisterEventHotKey(
            toggleHotkey.keyCode,
            toggleHotkey.carbonModifiers,
            EventHotKeyID(signature: Self.hotkeySignature, id: Self.toggleHotkeyID),
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status == noErr {
            hotkeyLogger.info("Registered global hotkey: \(self.toggleHotkey.displayString, privacy: .public)")
        } else {
            hotkeyLogger.error("Failed to register hotkey \(self.toggleHotkey.displayString, privacy: .public) (status \(status))")
        }
    }

    private func unregisterToggleHotkey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    fileprivate func handleCarbonHotkey(id: UInt32) {
        guard !isRecordingSuspended, id == Self.toggleHotkeyID else { return }
        onToggleHotkeyPressed?()
    }

    // MARK: - Accessibility & F1/F2 Brightness Key Monitoring

    func refreshAccessibilityStatus(promptIfNeeded: Bool = false) {
        let trusted: Bool
        if promptIfNeeded {
            // Note: kAXTrustedCheckOptionPrompt is a constant CFStringRef; build key string safely for Swift 6.
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            trusted = AXIsProcessTrustedWithOptions(options)
        } else {
            trusted = AXIsProcessTrusted()
        }
        isAccessibilityGranted = trusted

        if rerouteBrightnessKeys {
            if trusted && eventTap == nil {
                installBrightnessTap()
            } else if !trusted && eventTap != nil {
                teardownBrightnessTap()
            }
        } else if eventTap != nil {
            teardownBrightnessTap()
        }
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systemsettings:com.apple.PrivacySecurity.extension?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func installBrightnessTapIfPossible(promptIfNeeded: Bool) {
        refreshAccessibilityStatus(promptIfNeeded: promptIfNeeded)
        if isAccessibilityGranted && eventTap == nil {
            installBrightnessTap()
        }
    }

    private func installBrightnessTap() {
        teardownBrightnessTap()

        // NX_SYSDEFINED = 14 (media / brightness / volume aux control keys)
        let sysDefinedMask = CGEventMask(1 << 14)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: sysDefinedMask,
            callback: brightnessEventTapTrampoline,
            userInfo: userInfo
        ) else {
            isBrightnessTapActive = false
            hotkeyLogger.warning("CGEventTap creation failed; Accessibility permission may not be granted.")
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        tapRunLoopSource = source
        isBrightnessTapActive = true
        hotkeyLogger.info("CGEventTap installed for F1/F2 external brightness rerouting.")
    }

    private func teardownBrightnessTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = tapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            tapRunLoopSource = nil
        }
        isBrightnessTapActive = false
    }

    fileprivate func reenableTapIfNeeded() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
            hotkeyLogger.info("Re-enabled CGEventTap after macOS timeout/disable.")
        }
    }

    fileprivate func handleBrightnessAction(_ action: MediaBrightnessAction) {
        guard rerouteBrightnessKeys,
              DisplayManager.shared.isInternalDisplayOff else { return }

        let externals = DisplayManager.shared.enabledExternalDisplays
        guard !externals.isEmpty else { return }

        let increase = (action == .increase)
        Task { [weak self] in
            if let result = await BrightnessController.shared.adjustAllExternalBrightness(
                externals: externals,
                increase: increase
            ) {
                BrightnessStore.shared.updateFromHardwareStep(result)
                self?.onBrightnessAdjusted?(result)
            }
        }
    }

    // MARK: - Media Key Parsing

    /// Parses an `NX_SYSDEFINED` event payload (`subtype` and `data1`) and returns a brightness
    /// action ONLY on key-down (`NX_KEYDOWN == 0x0A`), filtering out key-up (`0x0B`) to prevent double-stepping.
    nonisolated static func parseMediaBrightnessKey(subtype: Int16, data1: Int) -> MediaBrightnessAction? {
        // NX_SUBTYPE_AUX_CONTROL_BUTTONS = 8
        guard subtype == 8 else { return nil }

        let keyCode = (data1 & 0xFFFF_0000) >> 16
        let keyFlags = data1 & 0x0000_FFFF
        let keyState = (keyFlags & 0xFF00) >> 8

        // NX_KEYDOWN = 0x0A (key-up is 0x0B)
        guard keyState == 0x0A else { return nil }

        // NX_KEYTYPE_BRIGHTNESS_UP = 2, NX_KEYTYPE_BRIGHTNESS_DOWN = 3
        switch keyCode {
        case 2: return .increase
        case 3: return .decrease
        default: return nil
        }
    }
}

// MARK: - C Trampolines

private func carbonHotkeyTrampoline(
    _: EventHandlerCallRef?,
    event: EventRef?,
    userInfo: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userInfo else { return noErr }
    var hkID = EventHotKeyID()
    GetEventParameter(
        event,
        UInt32(kEventParamDirectObject),
        UInt32(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hkID
    )
    let id = hkID.id
    let manager = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()
    Task { @MainActor in
        manager.handleCarbonHotkey(id: id)
    }
    return noErr
}

private func brightnessEventTapTrampoline(
    _: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let manager = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()

    // Re-enable automatically if macOS disables the tap due to timeout or user input.
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated {
            manager.reenableTapIfNeeded()
        }
        return Unmanaged.passUnretained(event)
    }

    // NX_SYSDEFINED = 14
    if type.rawValue == 14,
       let nsEvent = NSEvent(cgEvent: event),
       let action = HotkeyManager.parseMediaBrightnessKey(
           subtype: nsEvent.subtype.rawValue,
           data1: nsEvent.data1
       ) {
        MainActor.assumeIsolated {
            manager.handleBrightnessAction(action)
        }
    }

    // Return unretained; retaining the original event leaks every intercepted CGEvent.
    return Unmanaged.passUnretained(event)
}
