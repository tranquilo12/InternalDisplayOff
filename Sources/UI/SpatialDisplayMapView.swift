import SwiftUI
import CoreGraphics

struct SpatialDisplayMapView: View {
    let displays: [DisplayState]
    let draftEnabled: [CGDirectDisplayID: Bool]
    let onStageToggle: (CGDirectDisplayID) -> Bool  // returns false if blocked by safety lock
    let onImmediateToggle: (CGDirectDisplayID) -> Void
    let onSolo: (CGDirectDisplayID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredDisplayID: CGDirectDisplayID?
    @State private var shakeTriggerID: CGDirectDisplayID?
    @State private var shakePhase: CGFloat = 0

    private func isDraftOn(_ display: DisplayState) -> Bool {
        draftEnabled[display.id] ?? display.isEnabled
    }

    private var draftOnCount: Int {
        displays.filter { isDraftOn($0) }.count
    }

    private var hoveredDisplay: DisplayState? {
        guard let hoveredDisplayID else { return nil }
        return displays.first { $0.id == hoveredDisplayID }
    }

    var body: some View {
        VStack(spacing: 7) {
            GeometryReader { geo in
                let layoutRects = SpatialLayoutEngine.layout(
                    displays: displays,
                    in: geo.size,
                    padding: 18
                )

                ZStack(alignment: .topLeading) {
                    deskSurfaceBackground

                    if displays.isEmpty {
                        emptyDisplaysOverlay
                            .frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        ForEach(displays) { display in
                            if let rect = layoutRects[display.id] {
                                let draftOn = isDraftOn(display)
                                let willChange = draftEnabled[display.id] != nil
                                    && draftEnabled[display.id] != display.isEnabled
                                let isLastActive = draftOn && draftOnCount == 1
                                let isHovered = hoveredDisplayID == display.id

                                DisplayCardView(
                                    display: display,
                                    draftOn: draftOn,
                                    willChange: willChange,
                                    isLastActive: isLastActive,
                                    isHovered: isHovered,
                                    cardSize: rect.size
                                )
                                .frame(width: rect.width, height: rect.height)
                                .offset(x: shakeTriggerID == display.id ? shakePhase : 0)
                                .position(x: rect.midX, y: rect.midY)
                                .zIndex(isHovered ? 10 : (display.isMain ? 2 : 1))
                                .onHover { hovering in
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        hoveredDisplayID = hovering ? display.id : (hoveredDisplayID == display.id ? nil : hoveredDisplayID)
                                    }
                                }
                                .onTapGesture(count: 2) {
                                    onSolo(display.id)
                                }
                                .onTapGesture(count: 1) {
                                    let allowed = onStageToggle(display.id)
                                    if !allowed {
                                        triggerSafetyShake(for: display.id)
                                    }
                                }
                                .contextMenu {
                                    Button {
                                        onImmediateToggle(display.id)
                                    } label: {
                                        Label(
                                            display.isEnabled ? "Turn Off Now" : "Turn On Now",
                                            systemImage: display.isEnabled ? "power" : "display"
                                        )
                                    }
                                    .disabled(display.isEnabled && displays.filter(\.isEnabled).count <= 1)

                                    if displays.count > 1 {
                                        Button {
                                            onSolo(display.id)
                                        } label: {
                                            Label("Solo This Display", systemImage: "scope")
                                        }
                                    }

                                    Divider()

                                    Button {
                                        _ = onStageToggle(display.id)
                                    } label: {
                                        Label(
                                            willChange ? "Clear Staged Change" : "Stage \(draftOn ? "Off" : "On")",
                                            systemImage: "slider.horizontal.3"
                                        )
                                    }
                                    .disabled(isLastActive && !willChange)
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(display.name), \(draftOn ? "on" : "off")\(willChange ? ", staged change" : "")")
                                .accessibilityHint("Click to stage toggle, double-click to solo.")
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                            lineWidth: 0.75
                        )
                )
            }
            .frame(height: 168)

            inspectorStrip
        }
    }

    // MARK: - Canvas Background

    private var deskSurfaceBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    colorScheme == .dark
                        ? Color.black.opacity(0.28)
                        : Color.primary.opacity(0.055)
                )

            Canvas { context, size in
                let spacing: CGFloat = 14
                let dotRadius: CGFloat = 0.75
                let dotColor = colorScheme == .dark
                    ? Color.white.opacity(0.09)
                    : Color.black.opacity(0.08)

                var y: CGFloat = spacing
                while y < size.height {
                    var x: CGFloat = spacing
                    while x < size.width {
                        let rect = CGRect(
                            x: x - dotRadius,
                            y: y - dotRadius,
                            width: dotRadius * 2,
                            height: dotRadius * 2
                        )
                        context.fill(Path(ellipseIn: rect), with: .color(dotColor))
                        x += spacing
                    }
                    y += spacing
                }
            }
            .allowsHitTesting(false)
        }
    }

    private var emptyDisplaysOverlay: some View {
        VStack(spacing: 4) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.secondary)
            Text("No Displays Detected")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Inspector Bar

    private var inspectorStrip: some View {
        HStack(spacing: 6) {
            if let display = hoveredDisplay {
                let draftOn = isDraftOn(display)
                let isLastActive = draftOn && draftOnCount == 1

                Circle()
                    .fill(statusDotColor(display: display, draftOn: draftOn))
                    .frame(width: 6, height: 6)

                Text(display.name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("·")
                    .foregroundStyle(.tertiary)

                Text(display.specSummary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)

                Spacer(minLength: 4)

                if isLastActive {
                    Label("Protected", systemImage: "lock.fill")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                } else if displays.count > 1 {
                    Text("2× Solo")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            } else {
                Text(displays.count > 1 ? "Click to stage · Double-click to solo" : "Connect an external monitor to turn off built-in")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .frame(height: 16)
        .animation(.easeOut(duration: 0.12), value: hoveredDisplayID)
    }

    private func statusDotColor(display: DisplayState, draftOn: Bool) -> Color {
        let willChange = draftEnabled[display.id] != nil && draftEnabled[display.id] != display.isEnabled
        if willChange {
            return draftOn ? .teal : .orange
        }
        return draftOn ? .green : .secondary
    }

    private func triggerSafetyShake(for id: CGDirectDisplayID) {
        shakeTriggerID = id
        withAnimation(.interpolatingSpring(stiffness: 900, damping: 14)) {
            shakePhase = 5
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            withAnimation(.interpolatingSpring(stiffness: 900, damping: 16)) {
                shakePhase = -4
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            withAnimation(.interpolatingSpring(stiffness: 900, damping: 20)) {
                shakePhase = 0
            }
        }
    }
}

// MARK: - Display Card

private struct DisplayCardView: View {
    let display: DisplayState
    let draftOn: Bool
    let willChange: Bool
    let isLastActive: Bool
    let isHovered: Bool
    let cardSize: CGSize

    private var isCompact: Bool {
        cardSize.width < 58 || cardSize.height < 36
    }

    var body: some View {
        VStack(spacing: 0) {
            // Monitor / Laptop screen bezel
            ZStack {
                // Outer aluminum/dark bezel
                RoundedRectangle(cornerRadius: display.isBuiltin ? 6 : 5, style: .continuous)
                    .fill(Color(white: 0.12))
                    .overlay(
                        RoundedRectangle(cornerRadius: display.isBuiltin ? 6 : 5, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: borderWidth)
                    )
                    .shadow(
                        color: shadowColor,
                        radius: isHovered ? 8 : (willChange ? 6 : 3),
                        y: isHovered ? 2 : 1
                    )

                // Screen glass panel
                RoundedRectangle(cornerRadius: display.isBuiltin ? 4 : 3.5, style: .continuous)
                    .fill(screenGradient)
                    .overlay(alignment: .top) {
                        // Top micro-menubar strip on active main display
                        if draftOn && display.isMain {
                            Rectangle()
                                .fill(Color.white.opacity(0.22))
                                .frame(height: 2.5)
                        }
                    }
                    .overlay(alignment: .top) {
                        // Subtle MacBook notch silhouette on built-in display
                        if display.isBuiltin && cardSize.width >= 68 {
                            UnevenRoundedRectangle(
                                topLeadingRadius: 0,
                                bottomLeadingRadius: 2.5,
                                bottomTrailingRadius: 2.5,
                                topTrailingRadius: 0
                            )
                            .fill(Color(white: 0.08))
                            .frame(width: min(16, cardSize.width * 0.18), height: 3.5)
                        }
                    }
                    .overlay {
                        screenLabels
                    }
                    .clipShape(RoundedRectangle(cornerRadius: display.isBuiltin ? 4 : 3.5, style: .continuous))
                    .padding(3)
            }

            // Laptop chin or monitor stand foot
            if display.isBuiltin {
                Capsule()
                    .fill(Color.primary.opacity(draftOn ? 0.35 : 0.18))
                    .frame(width: min(cardSize.width * 1.05, cardSize.width + 5), height: 2.5)
                    .padding(.top, 1.5)
            } else if cardSize.height >= 44 {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.primary.opacity(draftOn ? 0.28 : 0.14))
                    .frame(width: min(22, cardSize.width * 0.22), height: 2)
                    .padding(.top, 1.5)
                    .padding(.bottom, 2)
            }
        }
        .scaleEffect(isHovered ? 1.028 : 1.0)
        .opacity(draftOn ? 1.0 : (willChange ? 0.85 : 0.62))
        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isHovered)
        .animation(.easeInOut(duration: 0.2), value: draftOn)
        .animation(.easeInOut(duration: 0.2), value: willChange)
    }

    private var screenLabels: some View {
        VStack(spacing: isCompact ? 1 : 2.5) {
            Text(display.shortName)
                .font(.system(size: isCompact ? 8 : 9.5, weight: .semibold))
                .foregroundStyle(draftOn ? Color.white : Color.white.opacity(0.5))
                .lineLimit(1)
                .truncationMode(.tail)

            statusBadge
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var statusBadge: some View {
        if willChange {
            Text(draftOn ? "→ ON" : "→ OFF")
                .font(.system(size: isCompact ? 7.5 : 8.5, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Capsule().fill((draftOn ? Color.teal : Color.orange).opacity(0.85))
                )
        } else if !draftOn {
            HStack(spacing: 2) {
                Image(systemName: "power")
                    .font(.system(size: 7, weight: .semibold))
                Text("OFF")
                    .font(.system(size: 7.5, weight: .semibold))
            }
            .foregroundStyle(Color.white.opacity(0.45))
        } else if !isCompact {
            Text(display.physicalSizeInches > 0 ? display.sizeLabel : (display.isBuiltin ? "Built-in" : "Active"))
                .font(.system(size: 8.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.75))
        }
    }

    private var borderColor: Color {
        if willChange {
            return draftOn ? .teal : .orange
        }
        if isHovered {
            return Color.white.opacity(0.65)
        }
        if isLastActive {
            return Color.accentColor.opacity(0.85)
        }
        return Color.white.opacity(draftOn ? 0.18 : 0.1)
    }

    private var borderWidth: CGFloat {
        if willChange { return 1.75 }
        if isHovered || isLastActive { return 1.4 }
        return 0.75
    }

    private var shadowColor: Color {
        if willChange {
            return (draftOn ? Color.teal : Color.orange).opacity(0.35)
        }
        if isHovered {
            return Color.black.opacity(0.28)
        }
        return Color.black.opacity(0.18)
    }

    private var screenGradient: LinearGradient {
        if !draftOn && willChange {
            return LinearGradient(
                colors: [Color.orange.opacity(0.52), Color.orange.opacity(0.28)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        if !draftOn {
            return LinearGradient(
                colors: [Color(white: 0.14), Color(white: 0.08)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        if willChange {
            return LinearGradient(
                colors: [Color.teal.opacity(0.75), Color.cyan.opacity(0.45)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        if display.isBuiltin {
            return LinearGradient(
                colors: [
                    Color(red: 0.16, green: 0.48, blue: 0.46),
                    Color(red: 0.11, green: 0.33, blue: 0.37)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [
                Color(red: 0.20, green: 0.42, blue: 0.72),
                Color(red: 0.14, green: 0.27, blue: 0.52)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}
