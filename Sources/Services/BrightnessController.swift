import Foundation
import IOKit
import CoreGraphics
import Observation
import OSLog

private let brightnessLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "InternalDisplayOff",
    category: "Brightness"
)

// MARK: - VESA DDC/CI Protocol

enum DDCProtocol {
    static let vcpBrightness: UInt8 = 0x10
    static let i2cChipAddress: UInt32 = 0x37
    static let hostWriteAddress: UInt32 = 0x51
    static let replyReadAddress: UInt32 = 0x6E

    /// VESA DDC/CI write checksum: XOR of dest (0x6E = 0x37<<1), source (0x51), and payload bytes.
    static func writeChecksum(_ payload: [UInt8]) -> UInt8 {
        payload.reduce(UInt8(0x6E ^ 0x51)) { $0 ^ $1 }
    }

    /// VESA DDC/CI reply checksum: XOR of host address (0x50) and all reply bytes up to checksum.
    static func replyChecksum(_ replyBytesIncludingSource: [UInt8]) -> UInt8 {
        replyBytesIncludingSource.reduce(UInt8(0x50)) { $0 ^ $1 }
    }

    static func encodeGetVCP(code: UInt8 = vcpBrightness) -> [UInt8] {
        let payload: [UInt8] = [0x82, 0x01, code]
        return payload + [writeChecksum(payload)]
    }

    static func encodeSetVCP(code: UInt8 = vcpBrightness, value: UInt16) -> [UInt8] {
        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        let payload: [UInt8] = [0x84, 0x03, code, hi, lo]
        return payload + [writeChecksum(payload)]
    }

    /// Parses an 11-byte DDC/CI VCP Feature Reply packet and validates header, code, and checksum.
    static func parseGetVCPReply(_ response: [UInt8], expectedCode: UInt8 = vcpBrightness) -> (current: Int, max: Int)? {
        guard response.count >= 10 else { return nil }
        let hasSourcePrefix = response[0] == 0x6E
        let base = hasSourcePrefix ? 1 : 0
        guard response.count >= base + 10 else { return nil }

        // Reply layout from `base`:
        // [0] lengthFlags (0x88 typically), [1] replyOp (0x02), [2] resultCode (0x00=OK),
        // [3] vcpCode, [4] vcpType, [5] maxHi, [6] maxLo, [7] curHi, [8] curLo, [9] checksum
        guard response[base + 1] == 0x02,
              response[base + 2] == 0x00,
              response[base + 3] == expectedCode else {
            return nil
        }

        // Verify checksum when source prefix is present (standard IOAVService response).
        if hasSourcePrefix {
            let expectedChecksum = replyChecksum(Array(response[0 ..< (base + 9)]))
            guard response[base + 9] == expectedChecksum else {
                return nil
            }
        }

        let maxVal = (Int(response[base + 5]) << 8) | Int(response[base + 6])
        let curVal = (Int(response[base + 7]) << 8) | Int(response[base + 8])
        let safeMax = maxVal > 0 ? maxVal : 100
        return (min(max(0, curVal), safeMax), safeMax)
    }
}

// MARK: - Brightness Adjustment Outcome

struct BrightnessAdjustmentResult: Sendable, Equatable {
    let displayName: String
    let normalizedBrightness: Double // 0.0 ... 1.0
    let displayID: CGDirectDisplayID?
}

struct ExternalBrightnessItem: Identifiable, Sendable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    var brightness: Double // 0.0 ... 1.0
}

// MARK: - Private Framework Symbols

private final class BrightnessSymbols: @unchecked Sendable {
    typealias DSGetFn   = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias DSSetFn   = @convention(c) (CGDirectDisplayID, Float) -> Int32
    typealias AVNewFn   = @convention(c) (CFAllocator?, io_service_t) -> UnsafeMutableRawPointer?
    typealias AVWriteFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, Int) -> IOReturn
    typealias AVReadFn  = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, Int) -> IOReturn

    static let shared = BrightnessSymbols()

    let dsGet: DSGetFn?
    let dsSet: DSSetFn?
    let avNew: AVNewFn?
    let avWrite: AVWriteFn?
    let avRead: AVReadFn?

    private let dsLib: UnsafeMutableRawPointer?
    private let ioLib: UnsafeMutableRawPointer?

    private init() {
        let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        let io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        self.dsLib = ds
        self.ioLib = io

        func resolve<T>(_ name: String, from handle: UnsafeMutableRawPointer?) -> T? {
            guard let s = dlsym(handle, name) else { return nil }
            return unsafeBitCast(s, to: T.self)
        }

        self.dsGet = ds.flatMap { resolve("DisplayServicesGetBrightness", from: $0) }
        self.dsSet = ds.flatMap { resolve("DisplayServicesSetBrightness", from: $0) }
        self.avNew = io.flatMap { resolve("IOAVServiceCreateWithService", from: $0) }
            ?? resolve("IOAVServiceCreateWithService", from: UnsafeMutableRawPointer(bitPattern: -2))
        self.avWrite = io.flatMap { resolve("IOAVServiceWriteI2C", from: $0) }
            ?? resolve("IOAVServiceWriteI2C", from: UnsafeMutableRawPointer(bitPattern: -2))
        self.avRead = io.flatMap { resolve("IOAVServiceReadI2C", from: $0) }
            ?? resolve("IOAVServiceReadI2C", from: UnsafeMutableRawPointer(bitPattern: -2))
    }
}

/// ARC-managed CoreFoundation handle for `IOAVServiceRef` (follows Create Rule; releases cleanly on deinit).
private final class ManagedAVService: @unchecked Sendable {
    let rawPointer: UnsafeMutableRawPointer
    private let retainedObject: AnyObject

    init(takingRetained ptr: UnsafeMutableRawPointer) {
        self.rawPointer = ptr
        self.retainedObject = Unmanaged<AnyObject>.fromOpaque(ptr).takeRetainedValue()
    }
}

// MARK: - BrightnessController Actor

actor BrightnessController {
    static let shared = BrightnessController()

    private struct CachedDDCValue {
        var current: Int
        var maxVal: Int
        var timestamp: ContinuousClock.Instant
    }

    private var avServices: [ManagedAVService]?
    private var dsCapable: [CGDirectDisplayID: Bool] = [:]
    private var ddcCache: [Int: CachedDDCValue] = [:]
    private var pendingDDCWrites: [Int: Int] = [:]
    private var ddcFlushTask: Task<Void, Never>?

    private let cacheTTL: Duration = .seconds(8)
    private let ddcWriteSpacing: Duration = .milliseconds(35)

    private init() {}

    // MARK: - Public API

    func invalidateCache() {
        ddcFlushTask?.cancel()
        ddcFlushTask = nil
        pendingDDCWrites.removeAll()
        avServices = nil
        dsCapable.removeAll()
        ddcCache.removeAll()
    }

    /// Adjusts brightness by 1/16 step on all enabled external displays and returns the latest level for HUD display.
    func adjustAllExternalBrightness(
        externals: [DisplayState],
        increase: Bool
    ) async -> BrightnessAdjustmentResult? {
        guard !externals.isEmpty else { return nil }

        var latestResult: BrightnessAdjustmentResult?
        var ddcCandidates: [DisplayState] = []

        for display in externals {
            if let level = tryDisplayServicesStep(display.id, increase: increase) {
                latestResult = BrightnessAdjustmentResult(
                    displayName: display.name,
                    normalizedBrightness: level,
                    displayID: display.id
                )
            } else {
                ddcCandidates.append(display)
            }
        }

        if !ddcCandidates.isEmpty {
            let services = discoverExternalAVServices()
            for (index, svc) in services.enumerated() {
                if let level = await adjustDDCStep(serviceIndex: index, service: svc, increase: increase) {
                    let target = index < ddcCandidates.count ? ddcCandidates[index] : ddcCandidates.first
                    latestResult = BrightnessAdjustmentResult(
                        displayName: target?.name ?? "External Display",
                        normalizedBrightness: level,
                        displayID: target?.id
                    )
                }
            }
        }

        return latestResult
    }

    /// Reads current brightness for controllable external displays (used to populate popover sliders).
    func readExternalBrightness(for externals: [DisplayState]) async -> [ExternalBrightnessItem] {
        guard !externals.isEmpty else { return [] }

        var items: [ExternalBrightnessItem] = []
        var ddcCandidates: [DisplayState] = []

        for display in externals {
            if let value = tryDisplayServicesGet(display.id) {
                items.append(ExternalBrightnessItem(id: display.id, name: display.name, brightness: value))
            } else {
                ddcCandidates.append(display)
            }
        }

        if !ddcCandidates.isEmpty {
            let services = discoverExternalAVServices()
            for (index, display) in ddcCandidates.enumerated() where index < services.count {
                if let (cur, maxVal) = await readDDCValue(serviceIndex: index, service: services[index]) {
                    let normalized = Double(cur) / Double(max(1, maxVal))
                    items.append(ExternalBrightnessItem(id: display.id, name: display.name, brightness: normalized))
                }
            }
        }

        return items
    }

    /// Sets brightness directly (`0.0...1.0`) for a specific external display (from popover slider).
    func setBrightness(
        _ normalized: Double,
        for displayID: CGDirectDisplayID,
        externals: [DisplayState]
    ) async {
        let clamped = max(0.0, min(1.0, normalized))

        if tryDisplayServicesSet(displayID, value: Float(clamped)) {
            return
        }

        let ddcCandidates = externals.filter { dsCapable[$0.id] != true }
        guard let candidateIndex = ddcCandidates.firstIndex(where: { $0.id == displayID }) else { return }

        let services = discoverExternalAVServices()
        guard candidateIndex < services.count else { return }

        let maxVal = ddcCache[candidateIndex]?.maxVal ?? 100
        let targetRaw = Int((clamped * Double(maxVal)).rounded())
        ddcCache[candidateIndex] = CachedDDCValue(
            current: targetRaw,
            maxVal: maxVal,
            timestamp: .now
        )
        scheduleCoalescedDDCWrite(serviceIndex: candidateIndex, value: targetRaw)
    }

    // MARK: - DisplayServices Path (Apple Studio Display, Pro Display XDR, USB-C HID)

    private func tryDisplayServicesGet(_ id: CGDirectDisplayID) -> Double? {
        guard let get = BrightnessSymbols.shared.dsGet else { return nil }
        if dsCapable[id] == false { return nil }
        var current: Float = 0
        guard get(id, &current) == 0 else {
            dsCapable[id] = false
            return nil
        }
        dsCapable[id] = true
        return Double(max(0, min(1, current)))
    }

    private func tryDisplayServicesSet(_ id: CGDirectDisplayID, value: Float) -> Bool {
        guard let set = BrightnessSymbols.shared.dsSet, dsCapable[id] != false else { return false }
        if dsCapable[id] == nil {
            guard tryDisplayServicesGet(id) != nil else { return false }
        }
        let clamped = max(0, min(1, value))
        guard set(id, clamped) == 0 else { return false }
        return true
    }

    private func tryDisplayServicesStep(_ id: CGDirectDisplayID, increase: Bool) -> Double? {
        guard let current = tryDisplayServicesGet(id),
              let set = BrightnessSymbols.shared.dsSet else { return nil }
        let delta: Float = increase ? (1.0 / 16.0) : (-1.0 / 16.0)
        let next = max(0, min(1, Float(current) + delta))
        _ = set(id, next)
        brightnessLogger.debug("DisplayServices brightness \(current, format: .fixed(precision: 2)) -> \(next, format: .fixed(precision: 2)) on display \(id)")
        return Double(next)
    }

    // MARK: - DDC/CI Path with Cache + Write Coalescing

    private func readDDCValue(serviceIndex: Int, service: ManagedAVService) async -> (Int, Int)? {
        let now = ContinuousClock.now
        if let cached = ddcCache[serviceIndex], now - cached.timestamp < cacheTTL {
            return (cached.current, cached.maxVal)
        }

        // Up to 2 attempts in case of transient I2C bus contention.
        for attempt in 0..<2 {
            if let value = await performDDCGet(service) {
                ddcCache[serviceIndex] = CachedDDCValue(
                    current: value.current,
                    maxVal: value.max,
                    timestamp: .now
                )
                return value
            }
            if attempt == 0 {
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        return nil
    }

    private func adjustDDCStep(
        serviceIndex: Int,
        service: ManagedAVService,
        increase: Bool
    ) async -> Double? {
        guard let (cur, maxVal) = await readDDCValue(serviceIndex: serviceIndex, service: service) else {
            return nil
        }
        let step = max(1, Int((Double(maxVal) / 16.0).rounded()))
        let next = increase ? min(maxVal, cur + step) : max(0, cur - step)

        ddcCache[serviceIndex] = CachedDDCValue(
            current: next,
            maxVal: maxVal,
            timestamp: .now
        )
        scheduleCoalescedDDCWrite(serviceIndex: serviceIndex, value: next)
        brightnessLogger.debug("DDC brightness \(cur)/\(maxVal) -> \(next) (service #\(serviceIndex))")
        return Double(next) / Double(max(1, maxVal))
    }

    private func scheduleCoalescedDDCWrite(serviceIndex: Int, value: Int) {
        pendingDDCWrites[serviceIndex] = value
        guard ddcFlushTask == nil else { return }

        ddcFlushTask = Task { [weak self] in
            guard let self else { return }
            await self.flushPendingDDCWrites()
        }
    }

    private func flushPendingDDCWrites() async {
        defer { ddcFlushTask = nil }

        while !pendingDDCWrites.isEmpty, !Task.isCancelled {
            let batch = pendingDDCWrites
            pendingDDCWrites.removeAll()

            let services = discoverExternalAVServices()
            for (index, targetValue) in batch where index < services.count {
                performDDCSet(services[index], value: targetValue)
            }

            if !pendingDDCWrites.isEmpty {
                try? await Task.sleep(for: ddcWriteSpacing)
            }
        }
    }

    // MARK: - Apple Silicon DCPAVServiceProxy Discovery (External Ports Only)

    private func discoverExternalAVServices() -> [ManagedAVService] {
        if let cached = avServices { return cached }
        guard let create = BrightnessSymbols.shared.avNew else {
            avServices = []
            return []
        }

        var services: [ManagedAVService] = []
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("DCPAVServiceProxy"),
            &iter
        ) == KERN_SUCCESS else {
            avServices = []
            return []
        }
        defer { IOObjectRelease(iter) }

        var entry = IOIteratorNext(iter)
        while entry != IO_OBJECT_NULL {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iter)
            }

            // Skip embedded (built-in laptop panel) proxy so we never waste 50ms I2C timeouts on it.
            if let locRef = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
               let location = locRef as? String,
               location.caseInsensitiveCompare("Embedded") == .orderedSame {
                continue
            }

            if let ptr = create(kCFAllocatorDefault, entry) {
                services.append(ManagedAVService(takingRetained: ptr))
            }
        }

        brightnessLogger.info("Discovered \(services.count) external DCPAVServiceProxy service(s).")
        avServices = services
        return services
    }

    // MARK: - Low-Level I2C DDC Read / Write

    private func performDDCGet(_ service: ManagedAVService) async -> (current: Int, max: Int)? {
        guard let write = BrightnessSymbols.shared.avWrite,
              let read = BrightnessSymbols.shared.avRead else { return nil }

        var request = DDCProtocol.encodeGetVCP()
        let requestLen = request.count
        let writeOK = request.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress else { return false }
            return write(service.rawPointer, DDCProtocol.i2cChipAddress, DDCProtocol.hostWriteAddress, base, requestLen) == kIOReturnSuccess
        }
        guard writeOK else { return nil }

        // Non-blocking sleep per VESA DDC/CI spec (>= 40ms between write and read).
        try? await Task.sleep(for: .milliseconds(45))
        guard !Task.isCancelled else { return nil }

        var response = [UInt8](repeating: 0, count: 11)
        let responseLen = response.count
        let readOK = response.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress else { return false }
            return read(service.rawPointer, DDCProtocol.i2cChipAddress, DDCProtocol.replyReadAddress, base, responseLen) == kIOReturnSuccess
        }
        guard readOK else { return nil }

        return DDCProtocol.parseGetVCPReply(response)
    }

    private func performDDCSet(_ service: ManagedAVService, value: Int) {
        guard let write = BrightnessSymbols.shared.avWrite else { return }
        let clamped = UInt16(max(0, min(0xFFFF, value)))
        var request = DDCProtocol.encodeSetVCP(value: clamped)
        let requestLen = request.count
        request.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress else { return }
            _ = write(service.rawPointer, DDCProtocol.i2cChipAddress, DDCProtocol.hostWriteAddress, base, requestLen)
        }
    }
}

// MARK: - MainActor BrightnessStore for Popover Sliders

@MainActor
@Observable
final class BrightnessStore {
    static let shared = BrightnessStore()

    var items: [ExternalBrightnessItem] = []
    private(set) var isLoading = false

    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    private init() {}

    func refresh(for externals: [DisplayState]) {
        refreshTask?.cancel()
        guard !externals.isEmpty else {
            items = []
            isLoading = false
            return
        }

        isLoading = true
        refreshTask = Task { [weak self] in
            let loaded = await BrightnessController.shared.readExternalBrightness(for: externals)
            guard !Task.isCancelled, let self else { return }
            self.items = loaded
            self.isLoading = false
        }
    }

    func updateFromHardwareStep(_ result: BrightnessAdjustmentResult) {
        if let id = result.displayID,
           let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].brightness = result.normalizedBrightness
        }
    }

    func setBrightness(_ value: Double, for displayID: CGDirectDisplayID, externals: [DisplayState]) {
        let clamped = max(0, min(1, value))
        if let idx = items.firstIndex(where: { $0.id == displayID }) {
            items[idx].brightness = clamped
        }
        Task {
            await BrightnessController.shared.setBrightness(clamped, for: displayID, externals: externals)
        }
    }
}
