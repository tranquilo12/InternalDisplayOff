import Testing
import Foundation
import CoreGraphics
import Carbon
@testable import InternalDisplayOffCore

// MARK: - Mock Display Bridge

@MainActor
final class MockDisplayBridge: DisplaySystemBridge {
    var isPrivateAPIAvailable: Bool = true
    var simulatedDisplays: [DisplayState]
    var nextConfigureResult: CGError = .success
    var recordedTransactions: [[(CGDirectDisplayID, Bool)]] = []

    init(displays: [DisplayState]) {
        self.simulatedDisplays = displays
    }

    func activeDisplays() -> [DisplayState] {
        simulatedDisplays.filter(\.isEnabled)
    }

    func configureDisplays(_ changes: [(CGDirectDisplayID, Bool)]) -> CGError {
        recordedTransactions.append(changes)
        guard nextConfigureResult == .success else { return nextConfigureResult }
        for (id, enabled) in changes {
            if let idx = simulatedDisplays.firstIndex(where: { $0.id == id }) {
                simulatedDisplays[idx].isEnabled = enabled
            }
        }
        return .success
    }

    func registerReconfigurationCallback(
        _ handler: @escaping @Sendable (CGDirectDisplayID, CGDisplayChangeSummaryFlags) -> Void
    ) {}

    func unregisterReconfigurationCallback() {}
}

// MARK: - Helpers

private func makeBuiltIn(
    id: CGDirectDisplayID = 1,
    frame: CGRect = CGRect(x: 0, y: 0, width: 1512, height: 982),
    isEnabled: Bool = true
) -> DisplayState {
    DisplayState(
        id: id,
        name: "Built-in Retina Display",
        isBuiltin: true,
        physicalSizeInches: 14.2,
        resolution: frame.size,
        refreshRateHz: 120,
        isMain: frame.origin == .zero,
        frame: frame,
        isEnabled: isEnabled
    )
}

private func makeExternal(
    id: CGDirectDisplayID = 2,
    name: String = "T27hv-30",
    inches: Double = 27.0,
    frame: CGRect = CGRect(x: -524, y: 982, width: 2560, height: 1440),
    isEnabled: Bool = true
) -> DisplayState {
    DisplayState(
        id: id,
        name: name,
        isBuiltin: false,
        physicalSizeInches: inches,
        resolution: frame.size,
        refreshRateHz: 75,
        isMain: frame.origin == .zero,
        frame: frame,
        isEnabled: isEnabled
    )
}

private func makeIsolatedDefaults() -> UserDefaults {
    let suiteName = "com.internalDisplayOff.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return defaults
}

// MARK: - DisplayManager Tests

@Suite("DisplayManager State Machine")
@MainActor
struct DisplayManagerTests {
    @Test("Refuses to disable built-in when no external display is connected")
    func safetyLockSingleDisplay() {
        let bridge = MockDisplayBridge(displays: [makeBuiltIn()])
        let defaults = makeIsolatedDefaults()
        let backupURL = FileManager.default.temporaryDirectory.appendingPathComponent("test_backup_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let manager = DisplayManager(
            bridge: bridge,
            defaults: defaults,
            backupFileURL: backupURL,
            notifyToast: { _, _ in },
            invalidateBrightnessCache: {},
            settleDelay: .milliseconds(20),
            observeSystemNotifications: false
        )

        manager.disableInternalDisplay()
        #expect(manager.isInternalDisplayOff == false)
        #expect(bridge.recordedTransactions.isEmpty)
        #expect(manager.lastError == "No external display detected.")
    }

    @Test("Disables and re-enables built-in display cleanly with external connected")
    func disableAndEnableInternal() {
        let bridge = MockDisplayBridge(displays: [makeBuiltIn(), makeExternal()])
        let defaults = makeIsolatedDefaults()
        let backupURL = FileManager.default.temporaryDirectory.appendingPathComponent("test_backup_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: backupURL) }

        var toasts: [String] = []
        let manager = DisplayManager(
            bridge: bridge,
            defaults: defaults,
            backupFileURL: backupURL,
            notifyToast: { msg, _ in toasts.append(msg) },
            invalidateBrightnessCache: {},
            settleDelay: .milliseconds(20),
            observeSystemNotifications: false
        )

        #expect(manager.displays.count == 2)
        #expect(manager.externalDisplayCount == 1)

        manager.disableInternalDisplay()
        #expect(manager.isInternalDisplayOff == true)
        #expect(manager.displays.first(where: { $0.isBuiltin })?.isEnabled == false)
        #expect(toasts.last == "Built-in Display Off")

        manager.enableInternalDisplay()
        #expect(manager.isInternalDisplayOff == false)
        #expect(manager.displays.first(where: { $0.isBuiltin })?.isEnabled == true)
        #expect(toasts.last == "Built-in Display On")
    }

    @Test("Emergency recovery automatically restores built-in when last external disconnects")
    func emergencyRestoreOnDisconnect() {
        let bridge = MockDisplayBridge(displays: [makeBuiltIn(), makeExternal()])
        let defaults = makeIsolatedDefaults()
        let backupURL = FileManager.default.temporaryDirectory.appendingPathComponent("test_backup_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let manager = DisplayManager(
            bridge: bridge,
            defaults: defaults,
            backupFileURL: backupURL,
            notifyToast: { _, _ in },
            invalidateBrightnessCache: {},
            settleDelay: .milliseconds(20),
            observeSystemNotifications: false
        )

        manager.disableInternalDisplay()
        #expect(manager.isInternalDisplayOff == true)

        // Simulate external display unplugged
        bridge.simulatedDisplays.removeAll { !$0.isBuiltin }
        manager.performEmergencyCheck()

        #expect(manager.isInternalDisplayOff == false)
        #expect(bridge.simulatedDisplays.first(where: { $0.isBuiltin })?.isEnabled == true)
    }

    @Test("Atomic cache rollback preserves previously disabled displays if solo fails")
    func soloRollbackPreservesPriorCache() {
        let builtIn = makeBuiltIn(id: 1)
        let extA = makeExternal(id: 2, name: "Monitor A", inches: 27, frame: CGRect(x: 0, y: 982, width: 2560, height: 1440))
        let extB = makeExternal(id: 3, name: "Monitor B", inches: 32, frame: CGRect(x: 2560, y: 982, width: 2560, height: 1440))
        let bridge = MockDisplayBridge(displays: [builtIn, extA, extB])
        let defaults = makeIsolatedDefaults()
        let backupURL = FileManager.default.temporaryDirectory.appendingPathComponent("test_backup_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let manager = DisplayManager(
            bridge: bridge,
            defaults: defaults,
            backupFileURL: backupURL,
            notifyToast: { _, _ in },
            invalidateBrightnessCache: {},
            settleDelay: .milliseconds(20),
            observeSystemNotifications: false
        )

        // First disable extB cleanly
        manager.toggle(3)
        #expect(manager.displays.first(where: { $0.id == 3 })?.isEnabled == false)

        // Now force the next transaction (solo extA) to fail
        bridge.nextConfigureResult = .failure
        manager.solo(2)

        // Refresh should still know about disabled extB because cache rolled back atomically!
        manager.refreshDisplayInfo()
        #expect(manager.displays.contains(where: { $0.id == 3 && !$0.isEnabled }))
        #expect(manager.lastError != nil)
    }

    @Test("Adjusts cached disabled display frame when primary display coordinate origin shifts")
    func originShiftPreservesSpatialArrangement() {
        // External is initially primary at (0,0); built-in sits below at (524, -982)
        let ext = makeExternal(id: 2, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        let builtIn = makeBuiltIn(id: 1, frame: CGRect(x: 524, y: -982, width: 1512, height: 982))
        let bridge = MockDisplayBridge(displays: [builtIn, ext])
        let defaults = makeIsolatedDefaults()
        let backupURL = FileManager.default.temporaryDirectory.appendingPathComponent("test_backup_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let manager = DisplayManager(
            bridge: bridge,
            defaults: defaults,
            backupFileURL: backupURL,
            notifyToast: { _, _ in },
            invalidateBrightnessCache: {},
            settleDelay: .milliseconds(20),
            observeSystemNotifications: false
        )

        // Disable external; macOS shifts origin so built-in becomes (0,0)
        manager.toggle(2)
        bridge.simulatedDisplays[0].frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        manager.refreshDisplayInfo()

        let cachedExt = manager.displays.first(where: { $0.id == 2 })
        #expect(cachedExt?.frame.origin == CGPoint(x: -524, y: 982))
    }

    @Test("Sleep/wake persistence re-disables built-in display after wake when enabled")
    func sleepWakePersistence() async {
        let bridge = MockDisplayBridge(displays: [makeBuiltIn(), makeExternal()])
        let defaults = makeIsolatedDefaults()
        let backupURL = FileManager.default.temporaryDirectory.appendingPathComponent("test_backup_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let manager = DisplayManager(
            bridge: bridge,
            defaults: defaults,
            backupFileURL: backupURL,
            notifyToast: { _, _ in },
            invalidateBrightnessCache: {},
            settleDelay: .milliseconds(10),
            observeSystemNotifications: false
        )

        manager.disableInternalDisplay()
        #expect(manager.isInternalDisplayOff == true)

        // Simulate sleep -> macOS re-enables built-in on wake
        manager.handleWillSleep()
        bridge.simulatedDisplays[0].isEnabled = true
        try? await Task.sleep(for: .milliseconds(30))
        manager.refreshDisplayInfo()
        #expect(manager.isInternalDisplayOff == false)

        // Wake triggers re-disable after short override delay
        manager.handleDidWake(delayOverride: .milliseconds(25))
        try? await Task.sleep(for: .milliseconds(80))
        #expect(manager.isInternalDisplayOff == true)
    }

    @Test("Auto Mode disables built-in when first external monitor connects")
    func autoModeTriggersOnExternalConnect() async {
        let bridge = MockDisplayBridge(displays: [makeBuiltIn()])
        let defaults = makeIsolatedDefaults()
        let backupURL = FileManager.default.temporaryDirectory.appendingPathComponent("test_backup_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let manager = DisplayManager(
            bridge: bridge,
            defaults: defaults,
            backupFileURL: backupURL,
            notifyToast: { _, _ in },
            invalidateBrightnessCache: {},
            settleDelay: .milliseconds(10),
            observeSystemNotifications: false
        )
        manager.autoMode = true

        // Plug in external monitor
        bridge.simulatedDisplays.append(makeExternal())
        manager.handleHardwareDisplayChange(autoDelayOverride: .milliseconds(25))
        try? await Task.sleep(for: .milliseconds(80))

        #expect(manager.isInternalDisplayOff == true)
    }
}

// MARK: - SpatialLayoutEngine Tests

@Suite("SpatialLayoutEngine")
struct SpatialLayoutEngineTests {
    @Test("Maps stacked AppKit y-up displays to SwiftUI y-down without overlap")
    func stackedDisplaysMapping() {
        let builtIn = makeBuiltIn(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
        let external = makeExternal(id: 2, frame: CGRect(x: -524, y: 982, width: 2560, height: 1440))

        let rects = SpatialLayoutEngine.layout(
            displays: [builtIn, external],
            in: CGSize(width: 336, height: 168)
        )

        let builtInRect = try! #require(rects[1])
        let extRect = try! #require(rects[2])

        // In SwiftUI y-down, the upper external monitor has a SMALLER minY than the lower built-in screen.
        #expect(extRect.midY < builtInRect.midY)
        #expect(extRect.width > builtInRect.width)
        #expect(!extRect.intersects(builtInRect))
    }

    @Test("Places zero-frame disabled built-in below external without overlapping")
    func zeroFrameFallbackDoesNotOverlap() {
        let builtIn = makeBuiltIn(id: 1, frame: .zero, isEnabled: false)
        let external = makeExternal(id: 2, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))

        let rects = SpatialLayoutEngine.layout(
            displays: [builtIn, external],
            in: CGSize(width: 336, height: 168)
        )

        let builtInRect = try! #require(rects[1])
        let extRect = try! #require(rects[2])
        #expect(extRect.midY < builtInRect.midY)
        #expect(!extRect.intersects(builtInRect))
    }
}

// MARK: - SceneManager Tests

@Suite("SceneManager")
@MainActor
struct SceneManagerTests {
    @Test("Generates non-duplicated built-in scenes for dual display and disambiguates equal-size triple displays")
    func builtInSceneGeneration() {
        let manager = SceneManager(defaults: makeIsolatedDefaults())
        let builtIn = makeBuiltIn(id: 1)
        let ext1 = makeExternal(id: 2, name: "Monitor A", inches: 27)
        let ext2 = makeExternal(id: 3, name: "Monitor B", inches: 27)

        let dualScenes = manager.builtInScenes(for: [builtIn, ext1])
        #expect(dualScenes.map(\.name) == ["All Displays", "External Only", "Built-in Only"])

        let tripleScenes = manager.builtInScenes(for: [builtIn, ext1, ext2])
        #expect(tripleScenes.map(\.name) == [
            "All Displays",
            "Externals Only",
            "Focus 27\" (1)",
            "Focus 27\" (2)",
            "Built-in Only"
        ])
    }

    @Test("Persists save, rename, and delete for user scenes while protecting built-ins")
    func userSceneCRUD() {
        let defaults = makeIsolatedDefaults()
        let manager = SceneManager(defaults: defaults)
        let scene = DisplayScene(id: "user-1", name: "Desk Focus", state: ["1": false, "2": true], isBuiltIn: false)

        manager.save(scene)
        #expect(manager.userScenes.count == 1)

        manager.rename("user-1", to: "Coding Setup")
        #expect(manager.userScenes.first?.name == "Coding Setup")

        // Reload from same UserDefaults to verify persistence
        let reloaded = SceneManager(defaults: defaults)
        #expect(reloaded.userScenes.first?.name == "Coding Setup")

        reloaded.delete("user-1")
        #expect(reloaded.userScenes.isEmpty)
    }
}

// MARK: - DDC/CI Protocol Tests

@Suite("DDCProtocol")
struct DDCProtocolTests {
    @Test("Encodes VCP Get and Set packets with accurate XOR checksums")
    func encodesPackets() {
        let getPacket = DDCProtocol.encodeGetVCP(code: 0x10)
        // [0x82, 0x01, 0x10, checksum = 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10]
        let expectedGetChecksum: UInt8 = 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10
        #expect(getPacket == [0x82, 0x01, 0x10, expectedGetChecksum])

        let setPacket = DDCProtocol.encodeSetVCP(code: 0x10, value: 75)
        let expectedSetChecksum: UInt8 = 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x4B
        #expect(setPacket == [0x84, 0x03, 0x10, 0x00, 0x4B, expectedSetChecksum])
    }

    @Test("Parses valid VCP reply and rejects corrupted checksum or error code")
    func parsesAndValidatesReply() {
        var payload: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32]
        let chk = DDCProtocol.replyChecksum(payload)
        payload.append(chk)

        let parsed = DDCProtocol.parseGetVCPReply(payload)
        #expect(parsed?.current == 50)
        #expect(parsed?.max == 100)

        // Corrupt checksum
        var badChecksum = payload
        badChecksum[10] ^= 0xFF
        #expect(DDCProtocol.parseGetVCPReply(badChecksum) == nil)

        // Error result code (0x01 = unsupported)
        var unsupported = payload
        unsupported[3] = 0x01
        unsupported[10] = DDCProtocol.replyChecksum(Array(unsupported[0..<10]))
        #expect(DDCProtocol.parseGetVCPReply(unsupported) == nil)
    }
}

// MARK: - Hotkey & Media Key Tests

@Suite("Hotkey & Media Key Parsing")
struct HotkeyTests {
    @Test("Triggers brightness action ONLY on NX_KEYDOWN (0x0A) and ignores NX_KEYUP (0x0B)")
    func filtersKeyUpToPreventDoubleStepping() {
        // keyCode=2 (brightness up), keyState=0x0A (key down)
        let upDown = (2 << 16) | (0x0A << 8)
        // keyCode=2 (brightness up), keyState=0x0B (key up)
        let upRelease = (2 << 16) | (0x0B << 8)
        // keyCode=3 (brightness down), keyState=0x0A, repeat=1
        let downRepeat = (3 << 16) | (0x0A << 8) | 0x01
        // keyCode=0 (volume up), keyState=0x0A
        let volumeUp = (0 << 16) | (0x0A << 8)

        #expect(HotkeyManager.parseMediaBrightnessKey(subtype: 8, data1: upDown) == .increase)
        #expect(HotkeyManager.parseMediaBrightnessKey(subtype: 8, data1: upRelease) == nil)
        #expect(HotkeyManager.parseMediaBrightnessKey(subtype: 8, data1: downRepeat) == .decrease)
        #expect(HotkeyManager.parseMediaBrightnessKey(subtype: 8, data1: volumeUp) == nil)
        #expect(HotkeyManager.parseMediaBrightnessKey(subtype: 7, data1: upDown) == nil)
    }

    @Test("Formats and validates HotkeyBinding")
    func hotkeyBindingFormattingAndValidation() {
        let def = HotkeyBinding.defaultToggle
        #expect(def.isValid)
        #expect(def.displayString == "⌃⌘D")
        #expect(def.keyCaps == ["⌃", "⌘", "D"])

        let invalidBareKey = HotkeyBinding(keyCode: UInt32(kVK_ANSI_D), carbonModifiers: 0)
        #expect(!invalidBareKey.isValid)
    }
}
