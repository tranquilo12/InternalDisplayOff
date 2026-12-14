import Foundation
import ServiceManagement
import Observation
import OSLog

private let launchLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "InternalDisplayOff",
    category: "LaunchManager"
)

@MainActor
@Observable
final class LaunchManager {
    static let shared = LaunchManager()

    var isLaunchAtLoginEnabled: Bool {
        didSet {
            guard !isSyncing, oldValue != isLaunchAtLoginEnabled else { return }
            updateLaunchAtLogin(enabled: isLaunchAtLoginEnabled)
        }
    }

    @ObservationIgnored private var isSyncing = false

    private init() {
        self.isLaunchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    }

    private func updateLaunchAtLogin(enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled {
                    try service.register()
                    launchLogger.info("Registered launch-at-login item.")
                }
            } else {
                if service.status == .enabled {
                    try service.unregister()
                    launchLogger.info("Unregistered launch-at-login item.")
                }
            }
        } catch {
            launchLogger.error("Failed to update launch-at-login: \(error.localizedDescription, privacy: .public)")
            syncValue(service.status == .enabled)
        }
    }

    func refreshStatus() {
        syncValue(SMAppService.mainApp.status == .enabled)
    }

    private func syncValue(_ newValue: Bool) {
        guard isLaunchAtLoginEnabled != newValue else { return }
        isSyncing = true
        isLaunchAtLoginEnabled = newValue
        isSyncing = false
    }
}
