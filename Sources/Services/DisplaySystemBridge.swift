import Foundation
import CoreGraphics
import AppKit
import OSLog

private let bridgeLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "InternalDisplayOff",
    category: "DisplayBridge"
)

/// Abstraction over AppKit/CoreGraphics/SkyLight display APIs so `DisplayManager`
/// can be deterministically unit tested without mutating live monitors.
@MainActor
protocol DisplaySystemBridge: AnyObject {
    var isPrivateAPIAvailable: Bool { get }
    func activeDisplays() -> [DisplayState]
    func configureDisplays(_ changes: [(CGDirectDisplayID, Bool)]) -> CGError
    func registerReconfigurationCallback(
        _ handler: @escaping @Sendable (CGDirectDisplayID, CGDisplayChangeSummaryFlags) -> Void
    )
    func unregisterReconfigurationCallback()
}

// MARK: - Private SkyLight Symbol Loader

private final class SkyLightSymbols: @unchecked Sendable {
    typealias ConfigureDisplayEnabledFn = @convention(c) (OpaquePointer?, CGDirectDisplayID, Int32) -> CGError

    static let shared = SkyLightSymbols()

    let configureDisplayEnabled: ConfigureDisplayEnabledFn?
    private let handle: UnsafeMutableRawPointer?

    private init() {
        let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        self.handle = skyLight

        var resolved: ConfigureDisplayEnabledFn?
        if let skyLight {
            for symbolName in ["SLSConfigureDisplayEnabled", "CGSConfigureDisplayEnabled"] {
                if let sym = dlsym(skyLight, symbolName) {
                    bridgeLogger.debug("Resolved display enable symbol: \(symbolName, privacy: .public)")
                    resolved = unsafeBitCast(sym, to: ConfigureDisplayEnabledFn.self)
                    break
                }
            }
        }
        self.configureDisplayEnabled = resolved
    }
}

// MARK: - Reconfiguration Callback Trampoline

private final class ReconfigCallbackBox: @unchecked Sendable {
    let handler: @Sendable (CGDirectDisplayID, CGDisplayChangeSummaryFlags) -> Void
    init(_ handler: @escaping @Sendable (CGDirectDisplayID, CGDisplayChangeSummaryFlags) -> Void) {
        self.handler = handler
    }
}

private func cgDisplayReconfigurationTrampoline(
    display: CGDirectDisplayID,
    flags: CGDisplayChangeSummaryFlags,
    userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo else { return }
    let box = Unmanaged<ReconfigCallbackBox>.fromOpaque(userInfo).takeUnretainedValue()
    box.handler(display, flags)
}

// MARK: - Live Implementation

@MainActor
final class LiveSkyLightDisplayBridge: DisplaySystemBridge {
    private var callbackBox: ReconfigCallbackBox?

    var isPrivateAPIAvailable: Bool {
        SkyLightSymbols.shared.configureDisplayEnabled != nil
    }

    func activeDisplays() -> [DisplayState] {
        var result: [DisplayState] = []
        var seenIDs = Set<CGDirectDisplayID>()

        for screen in NSScreen.screens {
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  !seenIDs.contains(displayID) else { continue }
            seenIDs.insert(displayID)

            let isBuiltin = CGDisplayIsBuiltin(displayID) != 0
            let rawName = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !isBuiltin && rawName.isEmpty {
                bridgeLogger.debug("Ignoring virtual/ghost display ID=\(displayID)")
                continue
            }

            let inches = physicalDiagonalInches(displayID)
            let displayName: String
            if !rawName.isEmpty {
                displayName = rawName
            } else if isBuiltin {
                displayName = "Built-in Display"
            } else if inches > 0 {
                displayName = "\(Int(inches.rounded()))\" Display"
            } else {
                displayName = "External Display"
            }

            let mode = CGDisplayCopyDisplayMode(displayID)
            let scale = screen.backingScaleFactor
            let pixelSize: CGSize
            if let mode, mode.pixelWidth > 0, mode.pixelHeight > 0 {
                pixelSize = CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
            } else {
                pixelSize = CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale)
            }

            let modeHz = mode?.refreshRate ?? 0
            let refreshHz = modeHz >= 1 ? modeHz : Double(screen.maximumFramesPerSecond)

            let state = DisplayState(
                id: displayID,
                name: displayName,
                isBuiltin: isBuiltin,
                physicalSizeInches: inches,
                resolution: screen.frame.size,
                pixelResolution: pixelSize,
                refreshRateHz: refreshHz,
                isMain: screen.frame.origin == .zero,
                frame: screen.frame,
                isEnabled: true
            )
            result.append(state)
        }

        return result
    }

    func configureDisplays(_ changes: [(CGDirectDisplayID, Bool)]) -> CGError {
        guard let configEnabled = SkyLightSymbols.shared.configureDisplayEnabled else {
            return .failure
        }
        guard !changes.isEmpty else { return .success }

        var configRef: CGDisplayConfigRef?
        var result = CGBeginDisplayConfiguration(&configRef)
        guard result == .success else { return result }

        for (id, enabled) in changes {
            result = configEnabled(configRef, id, enabled ? 1 : 0)
            if result != .success {
                CGCancelDisplayConfiguration(configRef)
                return result
            }
        }

        return CGCompleteDisplayConfiguration(configRef, .forSession)
    }

    func registerReconfigurationCallback(
        _ handler: @escaping @Sendable (CGDirectDisplayID, CGDisplayChangeSummaryFlags) -> Void
    ) {
        unregisterReconfigurationCallback()
        let box = ReconfigCallbackBox(handler)
        callbackBox = box
        let ptr = Unmanaged.passUnretained(box).toOpaque()
        CGDisplayRegisterReconfigurationCallback(cgDisplayReconfigurationTrampoline, ptr)
    }

    func unregisterReconfigurationCallback() {
        guard let box = callbackBox else { return }
        let ptr = Unmanaged.passUnretained(box).toOpaque()
        CGDisplayRemoveReconfigurationCallback(cgDisplayReconfigurationTrampoline, ptr)
        callbackBox = nil
    }

    private func physicalDiagonalInches(_ displayID: CGDirectDisplayID) -> Double {
        let size = CGDisplayScreenSize(displayID)
        guard size.width > 0, size.height > 0 else { return 0 }
        return hypot(size.width, size.height) / 25.4
    }
}
