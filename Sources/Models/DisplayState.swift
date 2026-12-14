import Foundation
import CoreGraphics

// MARK: - DisplayState

struct DisplayState: Identifiable, Equatable, Sendable {
    let id: CGDirectDisplayID
    let name: String
    let isBuiltin: Bool
    let physicalSizeInches: Double
    let resolution: CGSize
    let pixelResolution: CGSize
    let refreshRateHz: Double
    let isMain: Bool
    var frame: CGRect
    var isEnabled: Bool

    init(
        id: CGDirectDisplayID,
        name: String,
        isBuiltin: Bool,
        physicalSizeInches: Double,
        resolution: CGSize,
        pixelResolution: CGSize = .zero,
        refreshRateHz: Double = 0,
        isMain: Bool = false,
        frame: CGRect,
        isEnabled: Bool
    ) {
        self.id = id
        self.name = name
        self.isBuiltin = isBuiltin
        self.physicalSizeInches = physicalSizeInches
        self.resolution = resolution
        self.pixelResolution = pixelResolution == .zero ? resolution : pixelResolution
        self.refreshRateHz = refreshRateHz
        self.isMain = isMain
        self.frame = frame
        self.isEnabled = isEnabled
    }

    var sizeLabel: String {
        physicalSizeInches > 0
            ? "\(Int(physicalSizeInches.rounded()))\""
            : (isBuiltin ? "Built-in" : "Display")
    }

    var resolutionLabel: String? {
        guard resolution.width > 0, resolution.height > 0 else { return nil }
        return "\(Int(resolution.width.rounded()))×\(Int(resolution.height.rounded()))"
    }

    var refreshRateLabel: String? {
        guard refreshRateHz >= 1 else { return nil }
        return "\(Int(refreshRateHz.rounded())) Hz"
    }

    var specSummary: String {
        var parts: [String] = []
        if let res = resolutionLabel { parts.append(res) }
        if let hz = refreshRateLabel { parts.append(hz) }
        if physicalSizeInches > 0 { parts.append(sizeLabel) }
        if parts.isEmpty {
            return isBuiltin ? "Built-in Display" : "External Display"
        }
        return parts.joined(separator: " · ")
    }

    var shortName: String {
        if isBuiltin {
            return "Built-in"
        }
        return name
    }
}

// MARK: - DisplayScene

struct DisplayScene: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var name: String
    var state: [String: Bool]  // String(CGDirectDisplayID) -> isEnabled
    var isBuiltIn: Bool
}

// MARK: - SpatialLayoutEngine

/// Maps AppKit display coordinates (y-up) into SwiftUI canvas coordinates (y-down).
enum SpatialLayoutEngine {
    static let fallbackBuiltInSize = CGSize(width: 1512, height: 982)
    static let fallbackExternalSize = CGSize(width: 2560, height: 1440)

    /// Computes normalized display rectangles within `containerSize` in a single pass.
    static func layout(
        displays: [DisplayState],
        in containerSize: CGSize,
        padding: CGFloat = 18
    ) -> [CGDirectDisplayID: CGRect] {
        guard !displays.isEmpty, containerSize.width > 0, containerSize.height > 0 else {
            return [:]
        }

        // First collect valid (non-zero) frames so any zero-frame fallback display
        // can be placed cleanly alongside/below them without overlapping.
        var effectiveFrames: [CGDirectDisplayID: CGRect] = [:]
        effectiveFrames.reserveCapacity(displays.count)

        var validUnion = CGRect.null
        var zeroFrameDisplays: [DisplayState] = []

        for display in displays {
            if display.frame.width > 0 && display.frame.height > 0 {
                effectiveFrames[display.id] = display.frame
                validUnion = validUnion.isNull ? display.frame : validUnion.union(display.frame)
            } else {
                zeroFrameDisplays.append(display)
            }
        }

        // Place zero-frame disabled displays below (built-in) or to the right (external).
        for (idx, display) in zeroFrameDisplays.enumerated() {
            let fallbackSize = display.isBuiltin ? fallbackBuiltInSize : fallbackExternalSize
            let frame: CGRect
            if validUnion.isNull {
                frame = CGRect(
                    x: CGFloat(idx) * (fallbackSize.width + 80),
                    y: 0,
                    width: fallbackSize.width,
                    height: fallbackSize.height
                )
            } else if display.isBuiltin {
                // Place built-in centered below existing external(s) in AppKit y-up coordinates.
                let x = validUnion.midX - fallbackSize.width / 2
                let y = validUnion.minY - fallbackSize.height - 60
                frame = CGRect(x: x, y: y, width: fallbackSize.width, height: fallbackSize.height)
            } else {
                let x = validUnion.maxX + 60 + CGFloat(idx) * (fallbackSize.width + 60)
                let y = validUnion.midY - fallbackSize.height / 2
                frame = CGRect(x: x, y: y, width: fallbackSize.width, height: fallbackSize.height)
            }
            effectiveFrames[display.id] = frame
            validUnion = validUnion.isNull ? frame : validUnion.union(frame)
        }

        guard !validUnion.isNull, validUnion.width > 0, validUnion.height > 0 else {
            return [:]
        }

        let availW = max(1, containerSize.width - padding * 2)
        let availH = max(1, containerSize.height - padding * 2)
        let scale = min(availW / validUnion.width, availH / validUnion.height) * 0.92

        let scaledW = validUnion.width * scale
        let scaledH = validUnion.height * scale
        let offsetX = padding + (availW - scaledW) / 2
        let offsetY = padding + (availH - scaledH) / 2

        var result: [CGDirectDisplayID: CGRect] = [:]
        result.reserveCapacity(displays.count)

        for display in displays {
            guard let df = effectiveFrames[display.id] else { continue }
            let rawW = df.width * scale
            let rawH = df.height * scale
            let w = max(rawW, 56)
            let h = max(rawH, 36)

            let rawX = (df.minX - validUnion.minX) * scale + offsetX
            // Convert AppKit y-up coordinates to SwiftUI y-down coordinates.
            let rawY = scaledH - (df.minY - validUnion.minY) * scale - rawH + offsetY

            // Center any clamped rect around its true geometric center so alignment stays faithful.
            let x = rawX - (w - rawW) / 2
            let y = rawY - (h - rawH) / 2
            result[display.id] = CGRect(x: x, y: y, width: w, height: h)
        }

        return result
    }
}
