import AppKit
import Darwin
import Foundation

/// Configurable intensity presets for the hardware Force Touch Taptic Engine trackpad actuator.
public enum HapticStrength: String, Codable, CaseIterable, Identifiable, Sendable {
    case light
    case medium
    case strong
    case heavy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "轻柔"
        case .medium: return "标准"
        case .strong: return "清晰"
        case .heavy: return "强烈"
        }
    }

    public var summary: String {
        switch self {
        case .light: return "细微轻触刻度，适合安静夜间或高频轻量操作"
        case .medium: return "近似系统原生 Force Touch 触发手感，适中稳重"
        case .strong: return "清晰硬件脉冲（推荐），主操作配清脆双振确认"
        case .heavy: return "最强硬件级 Taptic Engine 双连振，手感最明显"
        }
    }
}

/// Centralized macOS Force Touch trackpad haptic feedback engine.
/// Drives the physical trackpad Taptic Engine via `MultitouchSupport` when available
/// (working even on keyboard shortcuts without finger pressure) and safely falls back to
/// `NSHapticFeedbackManager` on unsupported hardware.
@MainActor
public enum HapticService {
    private static var lastFiredUptime: [NSHapticFeedbackManager.FeedbackPattern: TimeInterval] = [:]
    private static let minInterval: TimeInterval = 0.028
    private static var pendingPulseTask: Task<Void, Never>?
    private static let bridge = TrackpadActuatorBridge()

    /// Crisp tactile detent for alignments, tab switches, drag-target snaps, zoom 100%, and edge docking.
    public static func alignment() {
        perform(.alignment)
    }

    /// Distinct tactile step for level/state transitions: relay advance, slot bind/paste, OCR/translation ready, pin image.
    public static func levelChange() {
        perform(.levelChange)
    }

    /// Firm confirmation tap for primary actions: paste, delete, undo, pause/resume, archive, save/share.
    public static func generic() {
        perform(.generic)
    }

    /// Immediate tactile preview used when toggling haptics or changing haptic strength in Settings.
    public static func previewStrength() {
        perform(.generic, force: true)
    }

    /// Releases hardware actuator handles before application termination.
    public static func shutdown() {
        pendingPulseTask?.cancel()
        pendingPulseTask = nil
        bridge.shutdown()
    }

    public static func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern, force: Bool = false) {
        guard AppSettings.shared.enableHaptics else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !force, let prev = lastFiredUptime[pattern], (now - prev) < minInterval {
            return
        }
        lastFiredUptime[pattern] = now

        let plan = pulsePlan(strength: AppSettings.shared.hapticStrength, pattern: pattern)
        if bridge.actuate(actuationID: plan.pulses[0]) {
            if plan.pulses.count > 1 {
                let secondID = plan.pulses[1]
                let delayNs = UInt64(plan.secondPulseDelayMs) * 1_000_000
                pendingPulseTask?.cancel()
                pendingPulseTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: delayNs)
                    guard !Task.isCancelled, AppSettings.shared.enableHaptics else { return }
                    _ = bridge.actuate(actuationID: secondID)
                }
            }
            return
        }

        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    private static func pulsePlan(
        strength: HapticStrength,
        pattern: NSHapticFeedbackManager.FeedbackPattern
    ) -> (pulses: [Int32], secondPulseDelayMs: Int) {
        switch strength {
        case .light:
            switch pattern {
            case .alignment: return ([3], 0)
            case .levelChange: return ([15], 0)
            default: return ([4], 0)
            }
        case .medium:
            switch pattern {
            case .alignment: return ([4], 0)
            case .levelChange: return ([5], 0)
            default: return ([6], 0)
            }
        case .strong:
            switch pattern {
            case .alignment: return ([5], 0)
            case .levelChange: return ([6], 0)
            default: return ([6, 4], 34)
            }
        case .heavy:
            switch pattern {
            case .alignment: return ([6], 0)
            case .levelChange: return ([6, 6], 32)
            default: return ([6, 5], 36)
            }
        }
    }
}

@MainActor
private final class TrackpadActuatorBridge {
    private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias MTDeviceGetDeviceIDFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
    private typealias MTActuatorCreateFromDeviceIDFn = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias MTActuatorOpenFn = @convention(c) (CFTypeRef) -> Int32
    private typealias MTActuatorCloseFn = @convention(c) (CFTypeRef) -> Int32
    private typealias MTActuatorActuateFn = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32
    private typealias MTActuatorIsOpenFn = @convention(c) (CFTypeRef) -> UInt8

    private struct Symbols {
        let deviceCreateList: MTDeviceCreateListFn
        let deviceGetDeviceID: MTDeviceGetDeviceIDFn
        let actuatorCreateFromDeviceID: MTActuatorCreateFromDeviceIDFn
        let actuatorOpen: MTActuatorOpenFn
        let actuatorClose: MTActuatorCloseFn
        let actuatorActuate: MTActuatorActuateFn
        let actuatorIsOpen: MTActuatorIsOpenFn
    }

    private var frameworkHandle: UnsafeMutableRawPointer?
    private var symbols: Symbols?
    private var actuators: [CFTypeRef] = []
    private var didAttemptLoad = false
    private var lastEnumerateAttemptUptime: TimeInterval = 0
    private var wakeObserver: NSObjectProtocol?

    init() {
        wakeObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resetActuators()
            }
        }
    }

    func actuate(actuationID: Int32) -> Bool {
        guard let symbols = loadSymbolsIfNeeded() else { return false }
        if actuators.isEmpty {
            openActuators(using: symbols)
        }
        guard !actuators.isEmpty else { return false }

        if performPulse(actuationID: actuationID, using: symbols) {
            return true
        }

        // Handle may become stale after external trackpad reconnect or display/clamshell wake.
        resetActuators()
        lastEnumerateAttemptUptime = 0
        openActuators(using: symbols)
        guard !actuators.isEmpty else { return false }
        return performPulse(actuationID: actuationID, using: symbols)
    }

    func shutdown() {
        if let wakeObserver {
            NotificationCenter.default.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        resetActuators()
        if let frameworkHandle {
            dlclose(frameworkHandle)
            self.frameworkHandle = nil
        }
        symbols = nil
    }

    private func performPulse(actuationID: Int32, using symbols: Symbols) -> Bool {
        var didActuate = false
        for actuator in actuators {
            if symbols.actuatorIsOpen(actuator) == 0 {
                guard symbols.actuatorOpen(actuator) == 0 else { continue }
            }
            if symbols.actuatorActuate(actuator, actuationID, 0, 0, 0) == 0 {
                didActuate = true
            }
        }
        return didActuate
    }

    private func openActuators(using symbols: Symbols) {
        let now = ProcessInfo.processInfo.systemUptime
        // Avoid enumerating multitouch hardware on every keystroke if no Force Touch trackpad is attached.
        guard (now - lastEnumerateAttemptUptime) >= 2.0 || lastEnumerateAttemptUptime == 0 else {
            return
        }
        lastEnumerateAttemptUptime = now

        guard let cfDevices = symbols.deviceCreateList()?.takeRetainedValue() else { return }
        let count = CFArrayGetCount(cfDevices)
        var opened: [CFTypeRef] = []

        for index in 0..<count {
            guard let rawPtr = CFArrayGetValueAtIndex(cfDevices, index) else { continue }
            let mutableDev = UnsafeMutableRawPointer(mutating: rawPtr)
            var deviceID: UInt64 = 0
            guard symbols.deviceGetDeviceID(mutableDev, &deviceID) == 0, deviceID != 0 else { continue }
            guard let actuator = symbols.actuatorCreateFromDeviceID(deviceID)?.takeRetainedValue() else { continue }
            if symbols.actuatorOpen(actuator) == 0 {
                opened.append(actuator)
            }
        }

        actuators = opened
    }

    private func resetActuators() {
        if let symbols {
            for actuator in actuators {
                _ = symbols.actuatorClose(actuator)
            }
        }
        actuators.removeAll()
    }

    private func loadSymbolsIfNeeded() -> Symbols? {
        if let symbols { return symbols }
        guard !didAttemptLoad else { return nil }
        didAttemptLoad = true

        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_LAZY) else { return nil }

        guard
            let listPtr = dlsym(handle, "MTDeviceCreateList"),
            let idPtr = dlsym(handle, "MTDeviceGetDeviceID"),
            let createPtr = dlsym(handle, "MTActuatorCreateFromDeviceID"),
            let openPtr = dlsym(handle, "MTActuatorOpen"),
            let closePtr = dlsym(handle, "MTActuatorClose"),
            let actuatePtr = dlsym(handle, "MTActuatorActuate"),
            let isOpenPtr = dlsym(handle, "MTActuatorIsOpen")
        else {
            dlclose(handle)
            return nil
        }

        frameworkHandle = handle
        let loaded = Symbols(
            deviceCreateList: unsafeBitCast(listPtr, to: MTDeviceCreateListFn.self),
            deviceGetDeviceID: unsafeBitCast(idPtr, to: MTDeviceGetDeviceIDFn.self),
            actuatorCreateFromDeviceID: unsafeBitCast(createPtr, to: MTActuatorCreateFromDeviceIDFn.self),
            actuatorOpen: unsafeBitCast(openPtr, to: MTActuatorOpenFn.self),
            actuatorClose: unsafeBitCast(closePtr, to: MTActuatorCloseFn.self),
            actuatorActuate: unsafeBitCast(actuatePtr, to: MTActuatorActuateFn.self),
            actuatorIsOpen: unsafeBitCast(isOpenPtr, to: MTActuatorIsOpenFn.self)
        )
        symbols = loaded
        return loaded
    }
}
