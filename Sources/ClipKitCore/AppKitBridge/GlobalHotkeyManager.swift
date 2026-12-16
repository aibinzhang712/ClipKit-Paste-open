import Carbon.HIToolbox
import Foundation

@MainActor
public final class GlobalHotkeyManager {
    public static let shared = GlobalHotkeyManager()

    private static let signature: OSType = 0x434B5054 // "CKPT"
    private static let toggleHotKeyID: UInt32 = 1
    private static let previewEscapeHotKeyID: UInt32 = 2

    private var hotKeyRef: EventHotKeyRef?
    private var previewEscapeHotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onToggle: (() -> Void)?
    private var currentBinding: HotkeyBinding?
    private var onPreviewEscape: (() -> Void)?
    public private(set) var lastRegistrationStatus: OSStatus = noErr

    public var isPreviewEscapeInterceptActive: Bool {
        previewEscapeHotKeyRef != nil
    }

    private init() {}

    private func ensureEventHandlerInstalled() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hkID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                if status == noErr && hkID.signature == 0x434B5054 {
                    if hkID.id == 1 {
                        Task { @MainActor in
                            GlobalHotkeyManager.shared.handleHotKeyPressed()
                        }
                        return noErr
                    } else if hkID.id == 2 {
                        Task { @MainActor in
                            GlobalHotkeyManager.shared.handlePreviewEscapePressed()
                        }
                        return noErr
                    }
                }
                return OSStatus(eventNotHandledErr)
            },
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
    }

    @discardableResult
    public func register(binding: HotkeyBinding, onToggle: @escaping @MainActor () -> Void) -> Bool {
        guard binding.hasActivationModifier else { lastRegistrationStatus = OSStatus(paramErr); return false }
        if currentBinding == binding, hotKeyRef != nil { self.onToggle = onToggle; return true }
        ensureEventHandlerInstalled()

        let hkID = EventHotKeyID(signature: Self.signature, id: Self.toggleHotKeyID)
        var candidate: EventHotKeyRef?
        lastRegistrationStatus = RegisterEventHotKey(
            binding.keyCode,
            binding.carbonModifiers,
            hkID,
            GetApplicationEventTarget(),
            0,
            &candidate
        )
        guard lastRegistrationStatus == noErr, let candidate else { return false }
        unregisterCurrentHotKey()
        hotKeyRef = candidate
        currentBinding = binding
        self.onToggle = onToggle
        return true
    }

    public func unregisterCurrentHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
            self.currentBinding = nil
        }
    }

    public func setPreviewEscapeIntercept(enabled: Bool, onEscape: (@MainActor () -> Void)? = nil) {
        if enabled {
            self.onPreviewEscape = onEscape
            ensureEventHandlerInstalled()
            guard previewEscapeHotKeyRef == nil else { return }
            let hkID = EventHotKeyID(signature: Self.signature, id: Self.previewEscapeHotKeyID)
            RegisterEventHotKey(
                UInt32(kVK_Escape),
                0,
                hkID,
                GetApplicationEventTarget(),
                0,
                &previewEscapeHotKeyRef
            )
        } else {
            if let ref = previewEscapeHotKeyRef {
                UnregisterEventHotKey(ref)
                self.previewEscapeHotKeyRef = nil
            }
            self.onPreviewEscape = nil
        }
    }

    public func handleHotKeyPressed() {
        onToggle?()
    }

    public func handlePreviewEscapePressed() {
        onPreviewEscape?()
    }
}
