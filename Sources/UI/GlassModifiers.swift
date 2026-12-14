import SwiftUI

// MARK: - Glass Modifiers

struct AdaptiveGlassContainer<Content: View>: View {
    let spacing: CGFloat?
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

extension View {
    /// Translucent card with macOS 26 glass overlay that preserves contrast in non-activating popovers.
    @ViewBuilder
    func adaptiveGlassCard<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        let baseSurface = self
            .background {
                shape
                    .fill(tint ?? Color.primary.opacity(0.07))
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.28),
                                    Color.primary.opacity(0.08)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                    }
            }

        if #available(macOS 26.0, *) {
            baseSurface.glassEffect(
                interactive ? .clear.interactive() : .clear,
                in: shape
            )
        } else {
            baseSurface
        }
    }

    /// Prominent capsule button with explicit white label for non-activating popovers.
    func adaptiveProminentGlassButton(tint: Color = .accentColor) -> some View {
        self.buttonStyle(LiquidGlassProminentButtonStyle(tint: tint))
    }

    /// Secondary capsule button for non-activating popovers.
    func adaptiveGlassButton() -> some View {
        self.buttonStyle(LiquidGlassSecondaryButtonStyle())
    }
}

// MARK: - Liquid Glass Button Styles

private struct LiquidGlassProminentButtonStyle: ButtonStyle {
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule()
        let content = configuration.label
            .padding(.horizontal, 14)
            .padding(.vertical, 8.5)
            .foregroundStyle(Color.white)
            .background {
                shape
                    .fill(
                        LinearGradient(
                            colors: [
                                tint.opacity(configuration.isPressed ? 0.86 : (isHovering ? 1.0 : 0.94)),
                                tint.opacity(configuration.isPressed ? 0.74 : 0.82)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.45), Color.white.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                    }
                    .shadow(color: tint.opacity(0.28), radius: 5, y: 2)
            }
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { isHovering = $0 }

        if #available(macOS 26.0, *) {
            content.glassEffect(.clear.interactive(), in: shape)
        } else {
            content
        }
    }
}

private struct LiquidGlassSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule()
        let fillAlpha: Double = {
            if configuration.isPressed { return colorScheme == .dark ? 0.20 : 0.14 }
            if isHovering { return colorScheme == .dark ? 0.15 : 0.10 }
            return colorScheme == .dark ? 0.11 : 0.065
        }()
        let labelColor: Color = {
            if !isEnabled {
                return colorScheme == .dark ? Color.white.opacity(0.4) : Color.black.opacity(0.4)
            }
            return colorScheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.85)
        }()

        let content = configuration.label
            .padding(.horizontal, 14)
            .padding(.vertical, 8.5)
            .foregroundStyle(labelColor)
            .background {
                shape
                    .fill(Color.primary.opacity(fillAlpha))
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.22 : 0.55),
                                    Color.primary.opacity(0.10)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                    }
            }
            .opacity(isEnabled ? 1 : 0.55)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { isHovering = $0 }

        if #available(macOS 26.0, *) {
            content.glassEffect(.clear.interactive(), in: shape)
        } else {
            content
        }
    }
}

// MARK: - Switch Toggle Style

/// Switch toggle that retains accent color inside non-activating LSUIElement popovers,
/// where native NSSwitch renders in inactive gray.
struct PopoverSwitchToggleStyle: ToggleStyle {
    var tint: Color = .accentColor
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
                configuration.isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(
                        isOn
                            ? tint
                            : Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.16)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isOn
                                    ? Color.white.opacity(0.22)
                                    : Color.primary.opacity(0.08),
                                lineWidth: 0.5
                            )
                    )

                Capsule()
                    .fill(Color.white)
                    .frame(width: 19, height: 14)
                    .shadow(color: .black.opacity(0.20), radius: 1.5, y: 0.5)
                    .padding(2)
            }
            .frame(width: 34, height: 18)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

// MARK: - Keycap Badge

struct KeycapBadge: View {
    let caps: [String]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                Text(cap)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        }
        .foregroundStyle(.primary.opacity(0.82))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
        )
    }
}
