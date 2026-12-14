import Cocoa
import SwiftUI

@MainActor
final class ToastManager {
    static let shared = ToastManager()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    // MARK: - Public API

    func showToast(message: String, symbol: String? = nil) {
        guard AppPreferences.showStatusNotifications else { return }
        let content = StatusToastHUDView(message: message, symbol: symbol ?? "display")
        presentHUD(content: content, duration: .milliseconds(1900))
    }

    func showBrightnessHUD(displayName: String, level: Double) {
        guard AppPreferences.showStatusNotifications else { return }
        let content = BrightnessOSDView(displayName: displayName, level: level)
        presentHUD(content: content, duration: .milliseconds(1500))
    }

    // MARK: - Presentation

    private func presentHUD<V: View>(content: V, duration: Duration) {
        dismissTask?.cancel()

        let hosting = NSHostingView(rootView: content)
        let fittingSize = hosting.fittingSize
        let width = max(180, min(360, ceil(fittingSize.width)))
        let height = max(42, ceil(fittingSize.height))
        let frameSize = NSSize(width: width, height: height)

        let containerView = makeGlassContainer(hostingView: hosting, size: frameSize)

        let hudPanel: NSPanel
        let wasVisible: Bool
        if let existing = panel {
            hudPanel = existing
            wasVisible = existing.isVisible && existing.alphaValue > 0.1
            hudPanel.setContentSize(frameSize)
            hudPanel.contentView = containerView
        } else {
            wasVisible = false
            hudPanel = NSPanel(
                contentRect: NSRect(origin: .zero, size: frameSize),
                styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
                backing: .buffered,
                defer: false
            )
            hudPanel.level = .popUpMenu
            hudPanel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .stationary]
            hudPanel.backgroundColor = .clear
            hudPanel.isOpaque = false
            hudPanel.hasShadow = true
            hudPanel.ignoresMouseEvents = true
            hudPanel.contentView = containerView
            panel = hudPanel
        }

        positionPanelOnActiveScreen(hudPanel)

        if !wasVisible {
            hudPanel.alphaValue = 0
            hudPanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                hudPanel.animator().alphaValue = 1.0
            }
        } else {
            hudPanel.alphaValue = 1.0
            hudPanel.orderFrontRegardless()
        }

        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, let activePanel = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.28
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                activePanel.animator().alphaValue = 0.0
            }) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.dismissTask?.isCancelled != true else { return }
                    activePanel.orderOut(nil)
                }
            }
        }
    }

    private func makeGlassContainer(hostingView: NSView, size: NSSize) -> NSView {
        let cornerRadius = size.height / 2

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            hostingView.frame = glass.bounds
            hostingView.autoresizingMask = [.width, .height]
            glass.contentView = hostingView
            return glass
        } else {
            let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
            effect.material = .hudWindow
            effect.state = .active
            effect.blendingMode = .behindWindow
            effect.wantsLayer = true
            effect.layer?.cornerRadius = cornerRadius
            effect.layer?.masksToBounds = true
            hostingView.frame = effect.bounds
            hostingView.autoresizingMask = [.width, .height]
            effect.addSubview(hostingView)
            return effect
        }
    }

    private func positionPanelOnActiveScreen(_ panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first {
            NSMouseInRect(mouseLocation, $0.frame, false)
        } ?? NSScreen.main ?? NSScreen.screens.first

        guard let screen = targetScreen else { return }
        let visible = screen.visibleFrame
        let x = visible.midX - panel.frame.width / 2
        let y = visible.minY + 64
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }
}

// MARK: - SwiftUI HUD Views

private struct StatusToastHUDView: View {
    let message: String
    let symbol: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

private struct BrightnessOSDView: View {
    let displayName: String
    let level: Double

    private var clamped: Double { max(0, min(1, level)) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: clamped < 0.35 ? "sun.min.fill" : "sun.max.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("\(Int((clamped * 100).rounded()))%")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.16))
                        Capsule()
                            .fill(Color.primary.opacity(0.9))
                            .frame(width: max(6, geo.size.width * clamped))
                    }
                }
                .frame(width: 156, height: 5)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
