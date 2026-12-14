import Cocoa
import SwiftUI
import OSLog

private let appLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "InternalDisplayOff",
    category: "AppDelegate"
)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private let displayManager = DisplayManager.shared
    private let sceneManager = SceneManager.shared
    private let launchManager = LaunchManager.shared
    private let hotkeyManager = HotkeyManager.shared
    private let brightnessStore = BrightnessStore.shared

    private var notificationTokens: [NSObjectProtocol] = []
    private var popoverCleanupTask: Task<Void, Never>?
    private var lastIconState: IconRenderState?

    private struct IconRenderState: Equatable {
        let onCount: Int
        let totalCount: Int
        let isInternalOff: Bool
    }

    // MARK: - App Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        setupPopover()
        setupBindings()
        setupHotkeys()
    }

    func applicationWillTerminate(_ notification: Notification) {
        appLogger.info("Application terminating: restoring all displays and cleaning up.")
        popoverCleanupTask?.cancel()
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()

        hotkeyManager.stop()
        displayManager.forceEnableAll()
        displayManager.cleanup()
    }

    // MARK: - Setup

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.action = #selector(handleStatusBarClick(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            updateStatusIcon(force: true)
        }
    }

    private func setupPopover() {
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    private func setupBindings() {
        displayManager.onStateChanged = { [weak self] in
            self?.updateStatusIcon()
        }

        displayManager.onWillToggle = { [weak self] in
            self?.closePopover()
        }

        let screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Close any open popover before screen geometry changes so it never anchors off-screen.
                self?.closePopover()
            }
        }
        notificationTokens.append(screenToken)
    }

    private func setupHotkeys() {
        hotkeyManager.onToggleHotkeyPressed = { [weak self] in
            self?.displayManager.toggleInternalDisplay()
            self?.updateStatusIcon()
        }
        hotkeyManager.onBrightnessAdjusted = { result in
            ToastManager.shared.showBrightnessHUD(
                displayName: result.displayName,
                level: result.normalizedBrightness
            )
        }
        hotkeyManager.start()
    }

    // MARK: - Status Icon

    func updateStatusIcon(force: Bool = false) {
        guard let button = statusItem.button else { return }

        let displays = displayManager.displays
        let state = IconRenderState(
            onCount: displays.filter(\.isEnabled).count,
            totalCount: displays.count,
            isInternalOff: displayManager.isInternalDisplayOff
        )

        guard force || state != lastIconState else { return }
        lastIconState = state

        let image = renderStatusImage(for: state)
        button.image = image
        button.contentTintColor = nil

        let shortcut = hotkeyManager.toggleHotkey.displayString
        if state.onCount == state.totalCount || state.totalCount == 0 {
            button.toolTip = "All Displays On (\(shortcut) or ⌥-click to toggle built-in · Right-click for menu)"
        } else if state.isInternalOff {
            button.toolTip = "Built-in Display: OFF (\(shortcut) or ⌥-click to restore · Right-click for menu)"
        } else {
            button.toolTip = "\(state.onCount)/\(state.totalCount) Displays On (\(shortcut) toggles built-in · Right-click for menu)"
        }
    }

    private func renderStatusImage(for state: IconRenderState) -> NSImage {
        let baseConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)

        // Built-in display OFF: bold palette symbol so state is readable on both Light & Dark Liquid Glass menu bars.
        if state.isInternalOff {
            let palette = baseConfig.applying(
                NSImage.SymbolConfiguration(paletteColors: [.systemOrange, .labelColor])
            )
            if let symbol = NSImage(systemSymbolName: "laptopcomputer.slash", accessibilityDescription: "Built-in Display Off")?
                .withSymbolConfiguration(palette) {
                symbol.isTemplate = false
                return symbol
            }
        }

        // Some external display disabled (built-in ON): accented display badge.
        if state.onCount < state.totalCount && state.totalCount > 1 {
            let palette = baseConfig.applying(
                NSImage.SymbolConfiguration(paletteColors: [.systemOrange, .labelColor])
            )
            if let symbol = NSImage(systemSymbolName: "display.trianglebadge.exclamationmark", accessibilityDescription: "Some Displays Off")?
                .withSymbolConfiguration(palette) {
                symbol.isTemplate = false
                return symbol
            }
        }

        // Normal all-on state: true template image that adapts natively to Light, Dark, and Liquid Glass menu bars.
        let symbolName = state.totalCount > 1 ? "display.2" : "laptopcomputer"
        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: "InternalDisplayOff")?
            .withSymbolConfiguration(baseConfig) {
            symbol.isTemplate = true
            return symbol
        }

        // Fallback vector template
        let fallback = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.labelColor.setStroke()
            let rect = NSBezierPath(roundedRect: NSRect(x: 2, y: 6, width: 14, height: 9), xRadius: 1.5, yRadius: 1.5)
            rect.lineWidth = 1.4
            rect.stroke()
            let base = NSBezierPath()
            base.move(to: NSPoint(x: 1, y: 4))
            base.line(to: NSPoint(x: 17, y: 4))
            base.lineWidth = 1.4
            base.stroke()
            return true
        }
        fallback.isTemplate = true
        return fallback
    }

    // MARK: - Status Bar Actions

    @objc private func handleStatusBarClick(_ sender: AnyObject?) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }

        // Right-click (or Ctrl-click) opens native quick-actions menu.
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            closePopover()
            presentContextMenu()
            return
        }

        // Option + Click performs an instant built-in display toggle without opening the popover.
        if event.modifierFlags.contains(.option) {
            closePopover()
            displayManager.toggleInternalDisplay()
            return
        }

        togglePopover()
    }

    private func presentContextMenu() {
        displayManager.refreshDisplayInfo()

        let menu = NSMenu()
        let displays = displayManager.displays
        let shortcutLabel = hotkeyManager.toggleHotkey.displayString

        // Primary built-in toggle
        let toggleTitle = displayManager.isInternalDisplayOff
            ? "Turn On Built-in Display"
            : "Turn Off Built-in Display"
        let toggleItem = NSMenuItem(title: "\(toggleTitle)  (\(shortcutLabel))", action: #selector(menuToggleInternal), keyEquivalent: "")
        toggleItem.target = self
        toggleItem.isEnabled = displayManager.isInternalDisplayOff || displayManager.canDisableInternalDisplay
        toggleItem.image = NSImage(
            systemSymbolName: displayManager.isInternalDisplayOff ? "laptopcomputer" : "laptopcomputer.slash",
            accessibilityDescription: nil
        )
        menu.addItem(toggleItem)

        if displayManager.hasDisabledDisplays {
            let allOnItem = NSMenuItem(title: "All Displays On", action: #selector(menuEnableAll), keyEquivalent: "")
            allOnItem.target = self
            allOnItem.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: nil)
            menu.addItem(allOnItem)
        }

        let scenes = sceneManager.allScenes(for: displays)
        if !scenes.isEmpty {
            menu.addItem(.separator())
            let scenesMenuItem = NSMenuItem(title: "Scenes", action: nil, keyEquivalent: "")
            let subMenu = NSMenu()
            let activeSceneID = sceneManager.matchedScene(displays: displays, among: scenes)?.id

            for scene in scenes {
                let item = NSMenuItem(title: scene.name, action: #selector(menuApplyScene(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = scene
                item.state = (scene.id == activeSceneID) ? .on : .off
                subMenu.addItem(item)
            }
            scenesMenuItem.submenu = subMenu
            menu.addItem(scenesMenuItem)
        }

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "Open Control Panel…", action: #selector(menuOpenPopover), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let quitItem = NSMenuItem(title: "Quit InternalDisplayOff", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuToggleInternal() {
        displayManager.toggleInternalDisplay()
    }

    @objc private func menuEnableAll() {
        displayManager.enableAll()
    }

    @objc private func menuApplyScene(_ sender: NSMenuItem) {
        guard let scene = sender.representedObject as? DisplayScene else { return }
        displayManager.applySceneState(scene.state, sceneName: scene.name)
    }

    @objc private func menuOpenPopover() {
        showPopover()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - Popover

    func togglePopover() {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    func showPopover() {
        guard statusItem.button != nil else { return }
        popoverCleanupTask?.cancel()
        popoverCleanupTask = nil

        displayManager.refreshDisplayInfo()
        launchManager.refreshStatus()
        hotkeyManager.refreshAccessibilityStatus(promptIfNeeded: false)
        updateStatusIcon()

        let hosting = makePopoverController()
        popover.contentViewController = hosting

        Task { @MainActor [weak self] in
            guard let self, !self.popover.isShown, let anchor = self.statusItem.button else { return }
            self.popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }

    func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        // Deallocate the hosting controller shortly after close so zero SwiftUI
        // observations or animations remain resident while the popover is hidden.
        popoverCleanupTask?.cancel()
        popoverCleanupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, !self.popover.isShown else { return }
            self.popover.contentViewController = nil
        }
    }

    private func makePopoverController() -> NSHostingController<PopoverView> {
        let contentView = PopoverView(
            displayManager: displayManager,
            sceneManager: sceneManager,
            launchManager: launchManager,
            hotkeyManager: hotkeyManager,
            brightnessStore: brightnessStore,
            onQuit: { NSApp.terminate(nil) }
        )
        let hc = NSHostingController(rootView: contentView)
        hc.sizingOptions = .preferredContentSize
        return hc
    }
}
