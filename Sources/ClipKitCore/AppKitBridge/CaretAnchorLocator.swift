import AppKit
import ApplicationServices
import Foundation

/// Locates the current text insertion caret rect in the frontmost external app via Accessibility API.
/// Operates under a strict 60ms total budget (25ms per AX IPC) and falls back cleanly to `nil`.
@MainActor
public enum CaretAnchorLocator {
    private static let callTimeoutSeconds: Float = 0.025
    private static let totalBudgetSeconds: CFTimeInterval = 0.060

    /// Returns a screen-space AppKit anchor rect for the focused text caret, or `nil` if unavailable.
    public static func locateCaretScreenRect(in pid: pid_t?) -> CGRect? {
        guard let pid, pid > 0, AXIsProcessTrusted() else { return nil }
        let deadline = CACurrentMediaTime() + totalBudgetSeconds

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, callTimeoutSeconds)

        var focusedRef: CFTypeRef?
        let focusedErr = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedRef)
        guard focusedErr == .success, let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return nil
        }

        let focused = unsafeDowncast(focusedRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(focused, callTimeoutSeconds)

        // Tier 1: Standard Cocoa/macOS AXSelectedTextRange -> AXBoundsForRange
        if let axRect = selectedTextRangeBounds(of: focused), let appKitRect = convertAXRectToAppKit(axRect) {
            return appKitRect
        }
        guard CACurrentMediaTime() < deadline else { return nil }

        // Tier 2: WebKit / Chromium / Electron AXSelectedTextMarkerRange -> AXBoundsForTextMarkerRange
        if let axRect = textMarkerRangeBounds(of: focused), let appKitRect = convertAXRectToAppKit(axRect) {
            return appKitRect
        }
        guard CACurrentMediaTime() < deadline else { return nil }

        // Tier 3: Focused input control frame (only reasonable-sized controls, never full window)
        if let axRect = elementFrame(of: focused),
           axRect.width > 0, axRect.height > 0,
           axRect.width <= 960, axRect.height <= 420,
           let appKitRect = convertAXRectToAppKit(axRect) {
            return appKitRect
        }
        return nil
    }

    private static func selectedTextRangeBounds(of element: AXUIElement) -> CGRect? {
        var rangeRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef)
        guard err == .success, let rangeRef else { return nil }

        var boundsRef: CFTypeRef?
        let boundsErr = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeRef,
            &boundsRef
        )
        guard boundsErr == .success, let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID() else {
            return nil
        }
        var rect = CGRect.zero
        let axValue = unsafeDowncast(boundsRef, to: AXValue.self)
        guard AXValueGetValue(axValue, .cgRect, &rect), rect.height > 0 else {
            return nil
        }
        return rect
    }

    private static func textMarkerRangeBounds(of element: AXUIElement) -> CGRect? {
        var markerRangeRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &markerRangeRef)
        guard err == .success, let markerRangeRef else { return nil }

        var boundsRef: CFTypeRef?
        let boundsErr = AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXBoundsForTextMarkerRange" as CFString,
            markerRangeRef,
            &boundsRef
        )
        guard boundsErr == .success, let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID() else {
            return nil
        }
        var rect = CGRect.zero
        let axValue = unsafeDowncast(boundsRef, to: AXValue.self)
        guard AXValueGetValue(axValue, .cgRect, &rect), rect.height > 0 else {
            return nil
        }
        return rect
    }

    private static func elementFrame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(posRef, to: AXValue.self), .cgPoint, &pos),
              AXValueGetValue(unsafeDowncast(sizeRef, to: AXValue.self), .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: pos, size: size)
    }

    /// Converts Accessibility global screen coordinates (top-left origin of primary screen) into AppKit bottom-left coordinates.
    private static func convertAXRectToAppKit(_ axRect: CGRect) -> CGRect? {
        guard let primaryScreen = NSScreen.screens.first else { return nil }
        let primaryMaxY = primaryScreen.frame.maxY
        let appKitY = primaryMaxY - axRect.origin.y - axRect.height
        let converted = CGRect(x: axRect.origin.x, y: appKitY, width: max(1, axRect.width), height: max(1, axRect.height))
        guard converted.origin.x.isFinite, converted.origin.y.isFinite else { return nil }
        return converted
    }
}
