import AppKit
import ApplicationServices
import Foundation

enum PasteConfirmation { case waiting, accepted, unsupported }

/// Reads the target's actual accessibility element, never the clipboard. A
/// clipboard utility fetching promised bytes is not evidence of an insertion.
@MainActor
final class PasteTargetWitness {
    private let app: NSRunningApplication
    private let application: AXUIElement
    private let initialElement: AXUIElement?
    private let initialWindow: AXUIElement?
    private var before: Snapshot?

    private struct Snapshot {
        let value: String?
        let selection: NSRange?
        let attachments: Int
    }

    init(app: NSRunningApplication) {
        self.app = app
        application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.15)
        initialElement = Self.element(application, kAXFocusedUIElementAttribute)
        initialWindow = Self.element(application, kAXFocusedWindowAttribute)
        if let element = initialElement { before = Self.snapshot(element) }
    }

    var isSameTarget: Bool {
        guard app.isActive, let expected = initialElement,
              let focused = Self.element(application, kAXFocusedUIElementAttribute), CFEqual(expected, focused) else { return false }
        if let window = initialWindow {
            guard let focusedWindow = Self.element(application, kAXFocusedWindowAttribute), CFEqual(window, focusedWindow) else { return false }
        }
        return true
    }

    /// AX evidence is optional. Missing focus/value attributes must not disable
    /// paste. Where a window/element is exposed, still stop on a real change.
    var isCompatibleTarget: Bool {
        guard app.isActive else { return false }
        if let expected = initialWindow, let current = Self.element(application, kAXFocusedWindowAttribute), !CFEqual(expected, current) { return false }
        if let expected = initialElement, let current = Self.element(application, kAXFocusedUIElementAttribute), !CFEqual(expected, current) { return false }
        return true
    }

    var canVerify: Bool { isSameTarget && before?.value != nil }

    func prepare() {
        if let element = initialElement, isSameTarget { before = Self.snapshot(element) }
    }

    func confirmation(for item: ClipItem) -> PasteConfirmation {
        guard let before, let element = initialElement, isSameTarget else { return .waiting }
        let after = Self.snapshot(element)
        guard let old = before.value, let new = after.value else { return .unsupported }
        if item.contentType == .image || item.contentType == .file {
            let oldCount = old.filter { $0 == "\u{FFFC}" }.count
            let newCount = new.filter { $0 == "\u{FFFC}" }.count
            return newCount > oldCount || after.attachments > before.attachments ? .accepted : .waiting
        }
        let expected = item.plainText
        if let range = before.selection, NSMaxRange(range) <= (old as NSString).length {
            return new == (old as NSString).replacingCharacters(in: range, with: expected) && (new != old || after.selection != before.selection) ? .accepted : .waiting
        }
        return new != old && new.contains(expected) ? .accepted : .waiting
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }
    private static func element(_ owner: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(owner, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    private static func snapshot(_ element: AXUIElement) -> Snapshot {
        let value = attribute(element, kAXValueAttribute) as? String
        var range: NSRange?
        if let raw = attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() {
            var cfRange = CFRange()
            if AXValueGetValue(raw as! AXValue, .cfRange, &cfRange), cfRange.location >= 0, cfRange.length >= 0 {
                range = NSRange(location: cfRange.location, length: cfRange.length)
            }
        }
        let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        let attachments = children.filter {
            let role = attribute($0, kAXRoleAttribute) as? String
            return role == kAXImageRole || role == "AXAttachment"
        }.count
        return Snapshot(value: value, selection: range, attachments: attachments)
    }
}
