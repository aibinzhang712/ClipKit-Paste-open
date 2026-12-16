@preconcurrency import AppKit
import Carbon.HIToolbox
@preconcurrency import CoreGraphics
import Foundation

/// Diagnostic status for the Right Command (`右⌘ + 1~9`) global CGEventTap.
public enum QuickSlotTapStatus: Equatable, Sendable {
    case active
    case needsAccessibility
    case needsInputMonitoring
    case tapCreateFailed
}

/// Handles Right Command (`右⌘`) Quick Slots:
/// - Panel open + hold Right `⌘` > 220ms -> opens 3×3 Liquid Glass dial HUD
/// - Panel open + Right `⌘ + 1~9` -> bind/unbind selected item to slot
/// - Panel closed + Right `⌘ + 1~9` -> blind-paste bound slot directly into active app
/// Left Command (`左⌘ + 1~9`) is never intercepted by this manager.
@MainActor
public final class QuickSlotManager {
    public static let shared = QuickSlotManager()

    private static let rightCommandMask: UInt64 = 0x0000_0010 // NX_DEVICERCMDKEYMASK
    private static let leftCommandMask: UInt64 = 0x0000_0008  // NX_DEVICELCMDKEYMASK

    private weak var viewModel: ClipStoreViewModel?
    private var isMainPanelVisible: (() -> Bool)?
    private var onBlindPasteSlot: ((Int) -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var appActiveObserver: NSObjectProtocol?
    private var rightCommandDown = false
    private var rightCommandUsedWithDigit = false
    private var dialHoldTask: Task<Void, Never>?

    public var isTapActive: Bool {
        eventTap != nil
    }

    public var tapStatus: QuickSlotTapStatus {
        if eventTap != nil { return .active }
        if !PasteService.isAccessibilityTrusted(prompt: false) { return .needsAccessibility }
        if !CGPreflightListenEventAccess() { return .needsInputMonitoring }
        return .tapCreateFailed
    }

    private init() {}

    public func start(
        viewModel: ClipStoreViewModel,
        isMainPanelVisible: @escaping () -> Bool,
        onBlindPasteSlot: @escaping (Int) -> Void
    ) {
        self.viewModel = viewModel
        self.isMainPanelVisible = isMainPanelVisible
        self.onBlindPasteSlot = onBlindPasteSlot
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.refreshTapPermissionState()
            }
        }
        installTapIfNeeded()
    }

    public func stop() {
        dialHoldTask?.cancel()
        dialHoldTask = nil
        rightCommandDown = false
        rightCommandUsedWithDigit = false
        viewModel?.showQuickSlotDial = false
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
            self.appActiveObserver = nil
        }
        teardownEventTap()
    }

    private func teardownEventTap() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let eventTap {
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
    }

    private func installTapIfNeeded() {
        guard eventTap == nil, PasteService.isAccessibilityTrusted(prompt: false) else { return }
        let mask = CGEventMask(
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)
        )
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<QuickSlotManager>.fromOpaque(refcon).takeUnretainedValue()
                let unsafeEvent = Unmanaged.passUnretained(event)
                return MainActor.assumeIsolated {
                    manager.handleCGEvent(type: type, event: unsafeEvent.takeUnretainedValue())
                }
            },
            userInfo: userInfo
        ) else {
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
    }

    @discardableResult
    public func refreshTapPermissionState() -> QuickSlotTapStatus {
        if let tap = eventTap {
            if !PasteService.isAccessibilityTrusted(prompt: false) {
                teardownEventTap()
            } else if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
        if eventTap == nil {
            installTapIfNeeded()
        }
        return tapStatus
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let viewModel, viewModel.settings.enableQuickSlots else {
            dismissDialIfShowing()
            return Unmanaged.passUnretained(event)
        }

        let rawFlags = event.flags.rawValue
        let isRightCmd = (rawFlags & Self.rightCommandMask) != 0
        let isLeftCmd = (rawFlags & Self.leftCommandMask) != 0
        let hasOtherModifiers = event.flags.contains(.maskAlternate) || event.flags.contains(.maskControl) || event.flags.contains(.maskShift)

        if type == .flagsChanged {
            let panelVisible = isMainPanelVisible?() ?? false
            if isRightCmd && !isLeftCmd && !hasOtherModifiers {
                if !rightCommandDown {
                    rightCommandDown = true
                    rightCommandUsedWithDigit = false
                    if (panelVisible || viewModel.isNotchIslandAvailable) && viewModel.editingTitleItemId == nil && viewModel.editingContentItemId == nil {
                        scheduleDialShow()
                    }
                }
            } else {
                rightCommandDown = false
                rightCommandUsedWithDigit = false
                dismissDialIfShowing()
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown && isRightCmd && !isLeftCmd && !hasOtherModifiers {
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if let slot = Self.slotNumber(forKeyCode: keyCode) {
                rightCommandUsedWithDigit = true
                dialHoldTask?.cancel()
                dialHoldTask = nil
                viewModel.showQuickSlotDial = false

                let panelVisible = isMainPanelVisible?() ?? false
                if panelVisible {
                    guard viewModel.editingTitleItemId == nil && viewModel.editingContentItemId == nil else {
                        return Unmanaged.passUnretained(event)
                    }
                    if let selected = viewModel.selectedItem {
                        viewModel.toggleQuickSlot(slot, for: selected.id)
                    }
                } else {
                    onBlindPasteSlot?(slot)
                }
                return nil // Swallow Right ⌘ + digit so target app does not also receive ⌘1..9
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func scheduleDialShow() {
        dialHoldTask?.cancel()
        dialHoldTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard let self,
                  self.rightCommandDown,
                  !self.rightCommandUsedWithDigit,
                  let vm = self.viewModel,
                  (self.isMainPanelVisible?() ?? false) || vm.isNotchIslandAvailable else { return }
            vm.showQuickSlotDial = true
            HapticService.alignment()
        }
    }

    private func dismissDialIfShowing() {
        dialHoldTask?.cancel()
        dialHoldTask = nil
        if viewModel?.showQuickSlotDial == true {
            viewModel?.showQuickSlotDial = false
        }
    }

    private static func slotNumber(forKeyCode keyCode: Int) -> Int? {
        switch keyCode {
        case kVK_ANSI_1: return 1
        case kVK_ANSI_2: return 2
        case kVK_ANSI_3: return 3
        case kVK_ANSI_4: return 4
        case kVK_ANSI_5: return 5
        case kVK_ANSI_6: return 6
        case kVK_ANSI_7: return 7
        case kVK_ANSI_8: return 8
        case kVK_ANSI_9: return 9
        default: return nil
        }
    }
}
