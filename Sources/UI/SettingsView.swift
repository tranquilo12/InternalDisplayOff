import SwiftUI
import AppKit

struct SettingsView: View {
    @Bindable var displayManager: DisplayManager
    @Bindable var launchManager: LaunchManager
    @Bindable var hotkeyManager: HotkeyManager
    let onBack: () -> Void

    @AppStorage(PreferenceKey.showStatusNotifications) private var showNotifications = true
    @State private var isRecordingShortcut = false
    @State private var keyMonitor: Any?

    private let delayOptions: [(label: String, seconds: Double)] = [
        ("1s", 1.0),
        ("2s", 2.0),
        ("4s", 4.0)
    ]

    var body: some View {
        VStack(spacing: 0) {
            settingsHeader

            Divider().opacity(0.35)

            VStack(spacing: 10) {
                automationCard
                controlsCard
                feedbackCard
                safetyCard
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .onAppear {
            launchManager.refreshStatus()
            hotkeyManager.refreshAccessibilityStatus(promptIfNeeded: false)
        }
        .onDisappear {
            stopRecordingShortcut()
        }
    }

    // MARK: - Header

    private var settingsHeader: some View {
        ZStack {
            Text("Settings")
                .font(.system(size: 13, weight: .semibold))

            HStack {
                Button(action: {
                    stopRecordingShortcut()
                    onBack()
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Displays")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.primary.opacity(0.88))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                            )
                    )
                }
                .buttonStyle(.plain)

                Spacer()

                Text("v\(appVersion)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: - Automation Card

    private var automationCard: some View {
        settingsGroup(title: "AUTOMATION") {
            toggleRow(
                icon: "arrow.right.to.line.alt",
                title: "Launch at Login",
                subtitle: "Start automatically when you sign in",
                isOn: $launchManager.isLaunchAtLoginEnabled
            )

            settingsDivider

            VStack(spacing: 8) {
                toggleRow(
                    icon: "display.and.arrow.down",
                    title: "Auto Mode",
                    subtitle: "Turn off built-in when an external connects",
                    isOn: $displayManager.autoMode
                )

                if displayManager.autoMode {
                    HStack {
                        Text("Trigger Delay")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 4) {
                            ForEach(delayOptions, id: \.seconds) { option in
                                let selected = abs(displayManager.autoModeDelaySeconds - option.seconds) < 0.2
                                Button(option.label) {
                                    displayManager.autoModeDelaySeconds = option.seconds
                                }
                                .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                .monospacedDigit()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                .background(
                                    Capsule().fill(
                                        selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06)
                                    )
                                )
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.leading, 24)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(.easeInOut(duration: 0.18), value: displayManager.autoMode)

            settingsDivider

            toggleRow(
                icon: "moon.zzz",
                title: "Persist Across Sleep",
                subtitle: "Re-apply built-in off state after wake",
                isOn: $displayManager.persistAcrossSleep
            )
        }
    }

    // MARK: - Controls & Shortcuts Card

    private var controlsCard: some View {
        settingsGroup(title: "CONTROLS & SHORTCUTS") {
            HStack(spacing: 8) {
                Image(systemName: "command")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Toggle Built-in Shortcut")
                        .font(.system(size: 12, weight: .medium))
                    Text(isRecordingShortcut ? "Press keys with ⌘, ⌃, or ⌥ · Esc cancels" : "Global keyboard toggle")
                        .font(.system(size: 10))
                        .foregroundStyle(isRecordingShortcut ? Color.accentColor : .secondary)
                }

                Spacer()

                HStack(spacing: 5) {
                    Button {
                        if isRecordingShortcut {
                            stopRecordingShortcut()
                        } else {
                            startRecordingShortcut()
                        }
                    } label: {
                        Group {
                            if isRecordingShortcut {
                                Text("Recording…")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            } else {
                                KeycapBadge(caps: hotkeyManager.toggleHotkey.keyCaps)
                            }
                        }
                        .padding(.horizontal, isRecordingShortcut ? 8 : 2)
                        .padding(.vertical, isRecordingShortcut ? 3 : 1)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(
                                    isRecordingShortcut ? Color.accentColor : Color.primary.opacity(0.12),
                                    lineWidth: isRecordingShortcut ? 1.25 : 0.75
                                )
                        )
                    }
                    .buttonStyle(.plain)

                    if hotkeyManager.toggleHotkey != .defaultToggle && !isRecordingShortcut {
                        Button {
                            hotkeyManager.resetToggleHotkey()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Reset to ⌃⌘D")
                    }
                }
            }

            settingsDivider

            VStack(spacing: 8) {
                toggleRow(
                    icon: "sun.max",
                    title: "Reroute Brightness Keys",
                    subtitle: "F1/F2 adjusts external display brightness",
                    isOn: $hotkeyManager.rerouteBrightnessKeys
                )

                if hotkeyManager.rerouteBrightnessKeys || !hotkeyManager.isAccessibilityGranted {
                    accessibilityStatusRow
                        .padding(.leading, 24)
                }
            }
        }
    }

    private var accessibilityStatusRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(hotkeyManager.isAccessibilityGranted ? Color.green : Color.orange)
                .frame(width: 6, height: 6)

            Text(hotkeyManager.isAccessibilityGranted ? "Accessibility granted" : "Accessibility required")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if !hotkeyManager.isAccessibilityGranted {
                Button("Open Settings") {
                    hotkeyManager.openAccessibilitySettings()
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)

                Button {
                    hotkeyManager.refreshAccessibilityStatus(promptIfNeeded: false)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Re-check Accessibility permission")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    // MARK: - Feedback Card

    private var feedbackCard: some View {
        settingsGroup(title: "FEEDBACK") {
            toggleRow(
                icon: "bell.badge",
                title: "Status & Brightness HUD",
                subtitle: "Show floating overlay on display or brightness changes",
                isOn: $showNotifications
            )
        }
    }

    // MARK: - Safety & Recovery Card

    private var safetyCard: some View {
        settingsGroup(title: "SAFETY & RECOVERY") {
            HStack(spacing: 8) {
                Image(systemName: "shield.checkered")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Auto-Restore Protection")
                        .font(.system(size: 12, weight: .medium))
                    if let backupID = displayManager.backupInternalDisplayID {
                        Text("Built-in ID #\(backupID) backed up · Restores on unplug or quit")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        Text("Restores built-in display automatically on unplug or quit")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if displayManager.hasDisabledDisplays {
                    Button("Restore All") {
                        displayManager.enableAll()
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Reusable Setting Building Blocks

    private func settingsGroup<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .kerning(0.5)
                .padding(.leading, 4)

            VStack(spacing: 7) {
                content()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
                    )
            )
        }
    }

    private func toggleRow(
        icon: String,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 6)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(PopoverSwitchToggleStyle())
        }
    }

    private var settingsDivider: some View {
        Divider().opacity(0.35)
    }

    // MARK: - Interactive Shortcut Capture

    private func startRecordingShortcut() {
        stopRecordingShortcut()
        isRecordingShortcut = true
        hotkeyManager.setRecordingSuspended(true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels recording immediately.
            if event.keyCode == 53 {
                MainActor.assumeIsolated {
                    stopRecordingShortcut()
                }
                return nil
            }
            if let binding = HotkeyBinding.from(event: event) {
                MainActor.assumeIsolated {
                    hotkeyManager.updateToggleHotkey(binding)
                    stopRecordingShortcut()
                }
                return nil
            }
            return nil
        }
    }

    private func stopRecordingShortcut() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if isRecordingShortcut {
            isRecordingShortcut = false
            hotkeyManager.setRecordingSuspended(false)
        }
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0"
    }
}
