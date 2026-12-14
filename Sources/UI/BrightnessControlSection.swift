import SwiftUI
import CoreGraphics

/// External display brightness sliders backed by DisplayServices and DDC/CI.
struct BrightnessControlSection: View {
    let items: [ExternalBrightnessItem]
    let onSetBrightness: (CGDirectDisplayID, Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("EXTERNAL BRIGHTNESS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .kerning(0.5)
                Spacer()
                if items.count == 1, let only = items.first {
                    Text("\(Int((only.brightness * 100).rounded()))%")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            VStack(spacing: 8) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        if items.count > 1 {
                            HStack {
                                Text(item.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(Int((item.brightness * 100).rounded()))%")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }

                        ControlCenterBrightnessSlider(
                            value: item.brightness,
                            label: item.name
                        ) { newValue in
                            onSetBrightness(item.id, newValue)
                        }
                    }
                }
            }
        }
    }
}

private struct ControlCenterBrightnessSlider: View {
    let value: Double
    let label: String
    let onChange: (Double) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isDragging = false

    private let trackHeight: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let clamped = max(0, min(1, value))
            let fillWidth = max(trackHeight, width * clamped)

            ZStack(alignment: .leading) {
                // Track well
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )

                // Active brightness fill
                Capsule()
                    .fill(
                        colorScheme == .dark
                            ? Color.white.opacity(isDragging ? 0.96 : 0.88)
                            : Color.white.opacity(0.95)
                    )
                    .frame(width: fillWidth)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.18 : 0.12), radius: 2, y: 0.5)

                // Sun icon inside the left cap
                HStack {
                    Image(systemName: clamped < 0.35 ? "sun.min.fill" : "sun.max.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.black.opacity(0.65))
                        .padding(.leading, 6)
                    Spacer()
                }
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        isDragging = true
                        let proportion = max(0, min(1, drag.location.x / width))
                        onChange(proportion)
                    }
                    .onEnded { drag in
                        isDragging = false
                        let proportion = max(0, min(1, drag.location.x / width))
                        onChange(proportion)
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("\(label) brightness")
            .accessibilityValue("\(Int((clamped * 100).rounded())) percent")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    onChange(min(1, clamped + 1.0 / 16.0))
                case .decrement:
                    onChange(max(0, clamped - 1.0 / 16.0))
                @unknown default:
                    break
                }
            }
        }
        .frame(height: trackHeight)
    }
}
