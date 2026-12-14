import Foundation
import CoreGraphics
import AppKit
import Observation
import OSLog

private let displayLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "InternalDisplayOff",
    category: "DisplayManager"
)

@MainActor
@Observable
final class DisplayManager {
    static let shared = DisplayManager()

    // MARK: - Observable State

    var isInternalDisplayOff: Bool {
        didSet {
            guard oldValue != isInternalDisplayOff else { return }
            defaults.set(isInternalDisplayOff, forKey: PreferenceKey.isInternalDisplayOff)
            updateSafetyMonitor()
            notifyStateChanged()
        }
    }

    var autoMode: Bool {
        didSet {
            guard oldValue != autoMode else { return }
            defaults.set(autoMode, forKey: PreferenceKey.autoMode)
            if !autoMode { autoModeTask?.cancel() }
        }
    }

    var autoModeDelaySeconds: Double {
        didSet {
            let clamped = max(0.5, min(10.0, autoModeDelaySeconds))
            if clamped != autoModeDelaySeconds {
                autoModeDelaySeconds = clamped
                return
            }
            defaults.set(clamped, forKey: PreferenceKey.autoModeDelaySeconds)
        }
    }

    var persistAcrossSleep: Bool {
        didSet {
            guard oldValue != persistAcrossSleep else { return }
            defaults.set(persistAcrossSleep, forKey: PreferenceKey.persistAcrossSleep)
        }
    }

    private(set) var displays: [DisplayState] = []
    private(set) var externalDisplayCount: Int = 0
    var lastError: String? = nil
    private(set) var backupInternalDisplayID: CGDirectDisplayID?

    // MARK: - Derived Conveniences

    var enabledDisplayCount: Int {
        displays.filter(\.isEnabled).count
    }

    var hasDisabledDisplays: Bool {
        displays.contains { !$0.isEnabled }
    }

    var internalDisplay: DisplayState? {
        displays.first { $0.isBuiltin }
    }

    var enabledExternalDisplays: [DisplayState] {
        displays.filter { !$0.isBuiltin && $0.isEnabled }
    }

    var canDisableInternalDisplay: Bool {
        !isInternalDisplayOff && externalDisplayCount > 0 && internalDisplay != nil
    }

    // MARK: - Hooks

    @ObservationIgnored var onStateChanged: (() -> Void)?
    @ObservationIgnored var onWillToggle: (() -> Void)?

    // MARK: - Internal Dependencies & State

    @ObservationIgnored private let bridge: any DisplaySystemBridge
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let backupFileURL: URL
    @ObservationIgnored private let notifyToast: @MainActor (String, String?) -> Void
    @ObservationIgnored private let invalidateBrightnessCache: @Sendable () -> Void
    @ObservationIgnored private let settleDelay: Duration
    @ObservationIgnored private let emergencyPollInterval: Duration
    @ObservationIgnored private let observeSystemNotifications: Bool

    @ObservationIgnored private var disabledDisplayCache: [CGDirectDisplayID: DisplayState] = [:]
    @ObservationIgnored private var pendingDisabledIDs: Set<CGDirectDisplayID> = []
    @ObservationIgnored private var lastKnownFrames: [CGDirectDisplayID: CGRect] = [:]
    @ObservationIgnored private var lastHardwareExternalCount = 0
    @ObservationIgnored private var wasInternalDisplayOffBeforeSleep = false

    @ObservationIgnored private var safetyMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var postEnableRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var autoModeTask: Task<Void, Never>?
    @ObservationIgnored private var wakeRestoreTask: Task<Void, Never>?
    @ObservationIgnored private var notificationTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var workspaceTokens: [NSObjectProtocol] = []

    // MARK: - Init

    init(
        bridge: (any DisplaySystemBridge)? = nil,
        defaults: UserDefaults = .standard,
        backupFileURL: URL? = nil,
        notifyToast: (@MainActor (String, String?) -> Void)? = nil,
        invalidateBrightnessCache: (@Sendable () -> Void)? = nil,
        settleDelay: Duration = .milliseconds(1500),
        emergencyPollInterval: Duration = .seconds(5),
        observeSystemNotifications: Bool = true
    ) {
        self.bridge = bridge ?? LiveSkyLightDisplayBridge()
        self.defaults = defaults
        self.backupFileURL = backupFileURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".internal_display_backup_id")
        self.notifyToast = notifyToast ?? { message, symbol in
            ToastManager.shared.showToast(message: message, symbol: symbol)
        }
        self.invalidateBrightnessCache = invalidateBrightnessCache ?? {
            Task { await BrightnessController.shared.invalidateCache() }
        }
        self.settleDelay = settleDelay
        self.emergencyPollInterval = emergencyPollInterval
        self.observeSystemNotifications = observeSystemNotifications

        self.isInternalDisplayOff = defaults.bool(forKey: PreferenceKey.isInternalDisplayOff)
        self.autoMode = defaults.bool(forKey: PreferenceKey.autoMode)
        self.autoModeDelaySeconds = defaults.object(forKey: PreferenceKey.autoModeDelaySeconds) as? Double ?? 2.0
        self.persistAcrossSleep = defaults.object(forKey: PreferenceKey.persistAcrossSleep) as? Bool ?? true

        if let diskID = Self.loadDisplayIDFromDisk(at: self.backupFileURL) {
            self.backupInternalDisplayID = diskID
        } else if let savedID = defaults.object(forKey: PreferenceKey.backupInternalDisplayID) as? Int {
            self.backupInternalDisplayID = CGDirectDisplayID(savedID)
        }

        // Pre-populate built-in cache if previously disabled across launch.
        if isInternalDisplayOff, let id = backupInternalDisplayID {
            disabledDisplayCache[id] = DisplayState(
                id: id,
                name: "Built-in Display",
                isBuiltin: true,
                physicalSizeInches: 0,
                resolution: .zero,
                frame: .zero,
                isEnabled: false
            )
        }

        restorePersistedExternalDisplays()
        refreshDisplayInfo()
        lastHardwareExternalCount = externalDisplayCount

        if observeSystemNotifications {
            setupObservers()
        }
        updateSafetyMonitor()
    }

    // MARK: - Lifecycle & Observers

    private func setupObservers() {
        let screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenParametersChange()
            }
        }
        notificationTokens.append(screenToken)

        let sleepToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleWillSleep()
            }
        }
        let wakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleDidWake()
            }
        }
        workspaceTokens.append(contentsOf: [sleepToken, wakeToken])

        bridge.registerReconfigurationCallback { [weak self] _, flags in
            guard !flags.contains(.beginConfigurationFlag) else { return }
            let isRemove = flags.contains(.removeFlag)
            let isAdd = flags.contains(.addFlag)
            guard isRemove || isAdd else { return }

            Task { @MainActor [weak self] in
                guard let self else { return }
                if isRemove {
                    self.performEmergencyCheck()
                }
                self.handleHardwareDisplayChange()
            }
        }
    }

    func cleanup() {
        safetyMonitorTask?.cancel()
        settleTask?.cancel()
        postEnableRefreshTask?.cancel()
        autoModeTask?.cancel()
        wakeRestoreTask?.cancel()

        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()

        for token in workspaceTokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        workspaceTokens.removeAll()

        bridge.unregisterReconfigurationCallback()
    }

    /// Runs a lightweight safety monitor ONLY while the internal display is disabled.
    /// When all displays are enabled, zero timers run (0% idle wakeups).
    private func updateSafetyMonitor() {
        safetyMonitorTask?.cancel()
        safetyMonitorTask = nil

        guard isInternalDisplayOff else { return }
        let interval = emergencyPollInterval
        safetyMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval, tolerance: .seconds(1))
                guard !Task.isCancelled, let self, self.isInternalDisplayOff else { break }
                self.performEmergencyCheck()
            }
        }
    }

    // MARK: - Sleep / Wake & Hardware Hot-Plug

    func handleWillSleep() {
        wakeRestoreTask?.cancel()
        wasInternalDisplayOffBeforeSleep = persistAcrossSleep && isInternalDisplayOff
    }

    func handleDidWake(delayOverride: Duration? = nil) {
        guard persistAcrossSleep, wasInternalDisplayOffBeforeSleep else {
            wasInternalDisplayOffBeforeSleep = false
            return
        }
        wasInternalDisplayOffBeforeSleep = false
        wakeRestoreTask?.cancel()

        let delay = delayOverride ?? .seconds(2)
        wakeRestoreTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.refreshDisplayInfo()
            guard self.persistAcrossSleep, self.externalDisplayCount > 0, !self.isInternalDisplayOff else { return }
            displayLogger.info("Wake from sleep: re-applying internal display off setting.")
            self.disableInternalDisplay()
        }
    }

    func handleHardwareDisplayChange(autoDelayOverride: Duration? = nil) {
        displayLogger.info("Hardware display reconfiguration detected.")
        invalidateBrightnessCache()
        let previousExternalCount = lastHardwareExternalCount
        refreshDisplayInfo()
        lastHardwareExternalCount = externalDisplayCount

        // Cancel any queued auto-mode disable if conditions no longer apply.
        guard autoMode, !isInternalDisplayOff, externalDisplayCount > 0 else {
            autoModeTask?.cancel()
            return
        }

        guard previousExternalCount == 0 else { return }

        autoModeTask?.cancel()
        let delay = autoDelayOverride ?? .milliseconds(Int(autoModeDelaySeconds * 1000))
        displayLogger.info("Auto mode: external connected, scheduling internal disable.")
        autoModeTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.refreshDisplayInfo()
            guard self.autoMode, !self.isInternalDisplayOff, self.externalDisplayCount > 0 else {
                displayLogger.info("Auto mode: conditions changed before timer fired; skipping.")
                return
            }
            displayLogger.info("Auto mode: disabling internal display.")
            self.disableInternalDisplay()
        }
    }

    private func handleScreenParametersChange() {
        displayLogger.debug("Screen parameters changed.")
        invalidateBrightnessCache()
        refreshDisplayInfo()
    }

    // MARK: - Unified Display Transaction Engine

    private func commitDisplayChanges(
        _ changes: [(CGDirectDisplayID, Bool)],
        updatingCache updates: [CGDirectDisplayID: DisplayState?],
        postToggleNotification: Bool = true
    ) -> CGError {
        guard bridge.isPrivateAPIAvailable else { return .failure }
        guard !changes.isEmpty else { return .success }

        // Save exact pre-transaction cache for atomic rollback on failure.
        let previousCache = disabledDisplayCache
        let disablingIDs = changes.compactMap { !$0.1 ? $0.0 : nil }
        let hasEnables = changes.contains { $0.1 }

        for (id, maybeState) in updates {
            if var state = maybeState {
                state.isEnabled = false
                disabledDisplayCache[id] = state
            } else {
                disabledDisplayCache.removeValue(forKey: id)
            }
        }
        pendingDisabledIDs.formUnion(disablingIDs)

        if postToggleNotification {
            onWillToggle?()
            NotificationCenter.default.post(name: NSNotification.Name("DisplayWillToggle"), object: nil)
        }

        let result = bridge.configureDisplays(changes)

        if result == .success {
            persistDisabledExternalIDs()
            invalidateBrightnessCache()

            // Immediately reflect new display states in memory so the UI updates without lag.
            applyOptimisticState(changes)

            if !disablingIDs.isEmpty {
                settleTask?.cancel()
                let idsToRelease = Set(disablingIDs)
                let delay = settleDelay
                settleTask = Task { [weak self] in
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled, let self else { return }
                    self.pendingDisabledIDs.subtract(idsToRelease)
                    self.refreshDisplayInfo()
                }
            }

            if hasEnables {
                postEnableRefreshTask?.cancel()
                postEnableRefreshTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled, let self else { return }
                    self.refreshDisplayInfo()
                }
            }
        } else {
            // Exact rollback
            disabledDisplayCache = previousCache
            pendingDisabledIDs.subtract(disablingIDs)
            persistDisabledExternalIDs()
        }

        return result
    }

    private func applyOptimisticState(_ changes: [(CGDirectDisplayID, Bool)]) {
        let changeMap = Dictionary(uniqueKeysWithValues: changes)
        var updated = displays
        for i in updated.indices {
            if let newEnabled = changeMap[updated[i].id] {
                updated[i].isEnabled = newEnabled
            }
        }
        displays = updated
        externalDisplayCount = updated.filter { !$0.isBuiltin && $0.isEnabled }.count
        notifyStateChanged()
    }

    // MARK: - Multi-Display Operations

    func toggle(_ id: CGDirectDisplayID) {
        guard let display = displays.first(where: { $0.id == id }) else { return }

        if display.isEnabled {
            // Safety lock: never allow turning off the last active display.
            guard enabledDisplayCount > 1 else {
                lastError = "At least one display must remain on."
                return
            }
            if display.isBuiltin {
                disableInternalDisplay()
                return
            }
        } else if display.isBuiltin {
            enableInternalDisplay()
            return
        }

        let newEnabled = !display.isEnabled
        let cacheUpdate: [CGDirectDisplayID: DisplayState?] = [id: newEnabled ? nil : display]
        let result = commitDisplayChanges([(id, newEnabled)], updatingCache: cacheUpdate)

        if result == .success {
            lastError = nil
            notifyToast(
                newEnabled ? "\(display.name) Enabled" : "\(display.name) Disabled",
                newEnabled ? "display" : "display.slash"
            )
        } else {
            lastError = "Failed to toggle \(display.name) (Error \(result.rawValue))."
        }
    }

    func solo(_ id: CGDirectDisplayID) {
        guard let targetDisplay = displays.first(where: { $0.id == id }) else { return }

        let changes = displays.compactMap { display -> (CGDirectDisplayID, Bool)? in
            let shouldEnable = (display.id == id)
            return display.isEnabled != shouldEnable ? (display.id, shouldEnable) : nil
        }

        guard !changes.isEmpty else {
            notifyToast("Only \(targetDisplay.name) On", "display")
            return
        }

        var cacheUpdates: [CGDirectDisplayID: DisplayState?] = [:]
        for display in displays {
            cacheUpdates[display.id] = (display.id == id) ? nil : display
        }

        autoModeTask?.cancel()
        wakeRestoreTask?.cancel()

        let result = commitDisplayChanges(changes, updatingCache: cacheUpdates)
        if result == .success {
            lastError = nil
            isInternalDisplayOff = (backupInternalDisplayID != nil && id != backupInternalDisplayID)
            notifyToast("Only \(targetDisplay.name) On", "display")
        } else {
            lastError = "Failed to solo \(targetDisplay.name) (Error \(result.rawValue))."
        }
    }

    func enableAll() {
        autoModeTask?.cancel()
        wakeRestoreTask?.cancel()

        let disabled = displays.filter { !$0.isEnabled }
        guard !disabled.isEmpty else {
            notifyToast("All Displays On", "display.2")
            return
        }

        var cacheUpdates: [CGDirectDisplayID: DisplayState?] = [:]
        for d in disabled { cacheUpdates[d.id] = nil }

        let result = commitDisplayChanges(
            disabled.map { ($0.id, true) },
            updatingCache: cacheUpdates
        )

        if result == .success {
            lastError = nil
            isInternalDisplayOff = false
            notifyToast("All Displays On", "display.2")
        } else {
            lastError = "Failed to enable all displays (Error \(result.rawValue))."
        }
    }

    func applySceneState(_ state: [String: Bool], sceneName: String) {
        autoModeTask?.cancel()
        wakeRestoreTask?.cancel()

        // Safety: verify the target state leaves at least one display enabled.
        let resultingEnabled = displays.filter { display in
            state[String(display.id)] ?? display.isEnabled
        }.count
        guard resultingEnabled > 0 else {
            lastError = "Cannot turn off all displays."
            return
        }

        var changes: [(CGDirectDisplayID, Bool)] = []
        var cacheUpdates: [CGDirectDisplayID: DisplayState?] = [:]

        for display in displays {
            guard let targetEnabled = state[String(display.id)] else { continue }
            if targetEnabled != display.isEnabled {
                changes.append((display.id, targetEnabled))
                cacheUpdates[display.id] = targetEnabled ? nil : display
            }
        }

        guard !changes.isEmpty else {
            notifyToast("Active: \(sceneName)", "sparkles.tv")
            return
        }

        let result = commitDisplayChanges(changes, updatingCache: cacheUpdates)
        if result == .success {
            lastError = nil
            if let internalDisplay = displays.first(where: { $0.isBuiltin }),
               let targetEnabled = state[String(internalDisplay.id)] {
                isInternalDisplayOff = !targetEnabled
            }
            notifyToast("Applied: \(sceneName)", "display.2")
        } else {
            lastError = "Failed to apply \"\(sceneName)\" (Error \(result.rawValue))."
        }
    }

    // MARK: - Internal Display Operations (also invoked by Global Shortcut)

    func getInternalDisplayID() -> CGDirectDisplayID? {
        if let cached = backupInternalDisplayID { return cached }
        if let diskID = Self.loadDisplayIDFromDisk(at: backupFileURL) {
            backupInternalDisplayID = diskID
            return diskID
        }
        if let saved = defaults.object(forKey: PreferenceKey.backupInternalDisplayID) as? Int {
            let id = CGDirectDisplayID(saved)
            backupInternalDisplayID = id
            return id
        }
        refreshDisplayInfo()
        return backupInternalDisplayID
    }

    func toggleInternalDisplay() {
        isInternalDisplayOff ? enableInternalDisplay() : disableInternalDisplay()
    }

    func disableInternalDisplay() {
        autoModeTask?.cancel()
        wakeRestoreTask?.cancel()

        guard externalDisplayCount > 0 else {
            lastError = "No external display detected."
            notifyToast("Connect an External Display First", "exclamationmark.triangle")
            return
        }
        guard let displayID = getInternalDisplayID() else {
            lastError = "Could not find built-in display ID."
            return
        }
        guard bridge.isPrivateAPIAvailable else {
            lastError = "SkyLight display API unavailable."
            return
        }

        // Capture freshest display geometry before disabling so the spatial map stays exact.
        let freshActive = bridge.activeDisplays().first { $0.id == displayID }
        let cacheState = freshActive
            ?? displays.first { $0.id == displayID }
            ?? DisplayState(
                id: displayID,
                name: "Built-in Display",
                isBuiltin: true,
                physicalSizeInches: 0,
                resolution: .zero,
                frame: .zero,
                isEnabled: true
            )

        displayLogger.info("Disabling internal display \(displayID)")
        let result = commitDisplayChanges(
            [(displayID, false)],
            updatingCache: [displayID: cacheState]
        )

        if result == .success {
            isInternalDisplayOff = true
            lastError = nil
            notifyToast("Built-in Display Off", "laptopcomputer.slash")
        } else {
            lastError = "Failed to turn off built-in display (Error \(result.rawValue))."
            displayLogger.error("Failed to disable internal display: \(result.rawValue)")
        }
    }

    func enableInternalDisplay() {
        autoModeTask?.cancel()
        wakeRestoreTask?.cancel()

        guard let displayID = getInternalDisplayID() else {
            lastError = "Built-in display ID not found."
            return
        }
        guard bridge.isPrivateAPIAvailable else {
            lastError = "SkyLight display API unavailable."
            return
        }

        displayLogger.info("Enabling internal display \(displayID)")
        let result = commitDisplayChanges(
            [(displayID, true)],
            updatingCache: [displayID: nil]
        )

        if result == .success {
            isInternalDisplayOff = false
            lastError = nil
            notifyToast("Built-in Display On", "laptopcomputer")
        } else {
            lastError = "Failed to turn on built-in display (Error \(result.rawValue))."
            displayLogger.error("Failed to enable internal display: \(result.rawValue)")
        }
    }

    func forceEnableFromBackup() {
        guard let displayID = getInternalDisplayID() else {
            displayLogger.error("No backed-up internal display ID to restore.")
            return
        }
        guard bridge.isPrivateAPIAvailable else {
            displayLogger.error("Private API not found during forced restore.")
            return
        }

        disabledDisplayCache.removeValue(forKey: displayID)
        pendingDisabledIDs.remove(displayID)
        _ = bridge.configureDisplays([(displayID, true)])
        isInternalDisplayOff = false
        defaults.set(false, forKey: PreferenceKey.isInternalDisplayOff)
    }

    func forceEnableAll() {
        autoModeTask?.cancel()
        wakeRestoreTask?.cancel()
        forceEnableFromBackup()

        let disabledExternals = disabledDisplayCache.values.filter { !$0.isBuiltin }
        if !disabledExternals.isEmpty {
            _ = bridge.configureDisplays(disabledExternals.map { ($0.id, true) })
            for d in disabledExternals {
                disabledDisplayCache.removeValue(forKey: d.id)
                pendingDisabledIDs.remove(d.id)
            }
        }
        defaults.removeObject(forKey: PreferenceKey.disabledExternalDisplayIDs)
    }

    // MARK: - Refresh & Origin-Shift Preservation

    func refreshDisplayInfo() {
        let enabledDisplays = bridge.activeDisplays()
        var foundInternalID: CGDirectDisplayID?

        for display in enabledDisplays {
            if display.isBuiltin {
                foundInternalID = display.id
            }
            if !pendingDisabledIDs.contains(display.id) {
                disabledDisplayCache.removeValue(forKey: display.id)
            }
        }

        // Adjust cached disabled display frames when macOS reassigns the main display
        // (shifting the global coordinate origin to the new main display).
        if let newPrimary = enabledDisplays.first(where: { $0.frame.origin == .zero }),
           let oldFrame = lastKnownFrames[newPrimary.id],
           oldFrame.origin != .zero,
           !disabledDisplayCache.isEmpty {
            let shiftX = oldFrame.minX
            let shiftY = oldFrame.minY
            for id in Array(disabledDisplayCache.keys) {
                disabledDisplayCache[id]?.frame.origin.x -= shiftX
                disabledDisplayCache[id]?.frame.origin.y -= shiftY
            }
        }

        for display in enabledDisplays {
            lastKnownFrames[display.id] = display.frame
        }

        let enabledIDs = Set(enabledDisplays.map(\.id))
        var allDisplays = enabledDisplays
        for var cached in disabledDisplayCache.values {
            guard !enabledIDs.contains(cached.id) else { continue }
            cached.isEnabled = false
            allDisplays.append(cached)
        }

        allDisplays.sort { a, b in
            if a.isBuiltin != b.isBuiltin { return a.isBuiltin }
            if a.physicalSizeInches != b.physicalSizeInches {
                return a.physicalSizeInches > b.physicalSizeInches
            }
            return a.id < b.id
        }

        let validExternals = enabledDisplays.filter { !$0.isBuiltin }.count
        let displaysChanged = (allDisplays != displays) || (validExternals != externalDisplayCount)

        displays = allDisplays
        externalDisplayCount = validExternals

        if validExternals > 0 && lastError == "No external display detected." {
            lastError = nil
        }

        if let id = foundInternalID {
            if backupInternalDisplayID != id {
                backupInternalDisplayID = id
                defaults.set(Int(id), forKey: PreferenceKey.backupInternalDisplayID)
                saveDisplayIDToDisk(id)
            }
            if isInternalDisplayOff && !pendingDisabledIDs.contains(id) {
                isInternalDisplayOff = false
            }
        }

        if isInternalDisplayOff && validExternals == 0 {
            displayLogger.warning("Emergency: internal off with no external displays. Restoring.")
            notifyToast("Built-in Display Restored", "laptopcomputer")
            forceEnableFromBackup()
        }

        // Ensure disabled built-in always remains visible in UI even after cold-start cache miss.
        if isInternalDisplayOff,
           let internalID = backupInternalDisplayID,
           !displays.contains(where: { $0.id == internalID }) {
            let placeholder = DisplayState(
                id: internalID,
                name: "Built-in Display",
                isBuiltin: true,
                physicalSizeInches: 0,
                resolution: .zero,
                frame: .zero,
                isEnabled: false
            )
            disabledDisplayCache[internalID] = placeholder
            displays.insert(placeholder, at: 0)
        }

        if displaysChanged {
            notifyStateChanged()
        }
    }

    // MARK: - Emergency Safety Check

    func performEmergencyCheck() {
        let active = bridge.activeDisplays()
        let validExternals = active.filter { !$0.isBuiltin }.count
        if isInternalDisplayOff && validExternals == 0 {
            displayLogger.warning("Emergency check: no external displays active. Restoring built-in display.")
            notifyToast("Built-in Display Restored", "laptopcomputer")
            forceEnableFromBackup()
            refreshDisplayInfo()
        }
    }

    // MARK: - Persistence Helpers

    private func persistDisabledExternalIDs() {
        let ids = disabledDisplayCache.values
            .filter { !$0.isBuiltin }
            .map { Int($0.id) }
        defaults.set(ids, forKey: PreferenceKey.disabledExternalDisplayIDs)
    }

    private func restorePersistedExternalDisplays() {
        guard let ids = defaults.array(forKey: PreferenceKey.disabledExternalDisplayIDs) as? [Int],
              !ids.isEmpty else { return }
        guard bridge.isPrivateAPIAvailable else { return }

        displayLogger.info("Restoring \(ids.count) persisted disabled external display(s) from previous session.")
        let changes = ids.map { (CGDirectDisplayID($0), true) }
        _ = bridge.configureDisplays(changes)
        defaults.removeObject(forKey: PreferenceKey.disabledExternalDisplayIDs)
    }

    private func saveDisplayIDToDisk(_ displayID: CGDirectDisplayID) {
        try? String(displayID).write(to: backupFileURL, atomically: true, encoding: .utf8)
    }

    private static func loadDisplayIDFromDisk(at url: URL) -> CGDirectDisplayID? {
        guard let str = try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let raw = UInt32(str) else { return nil }
        return CGDirectDisplayID(raw)
    }

    private func notifyStateChanged() {
        onStateChanged?()
    }
}
