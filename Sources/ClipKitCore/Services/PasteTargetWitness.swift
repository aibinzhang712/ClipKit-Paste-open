import AppKit
import ApplicationServices
import Foundation

enum PasteConfirmation { case waiting, accepted, unsupported }

/// Reads the target's actual accessibility element, never the clipboard. A
/// clipboard utility fetching promised bytes is not evidence of an insertion.
@MainActor
public final class PasteTargetWitness {
    let app: NSRunningApplication
    private let application: AXUIElement
    private var initialElement: AXUIElement?
    private var initialWindow: AXUIElement?
    private var initialRole: String?
    private let captureStarted = ContinuousClock.now
    private static let containerRoles: Set<String> = [
        "AXApplication", "AXWindow", "AXWebArea", "AXScrollArea", "AXGroup", "AXUnknown"
    ]
    private var before: Snapshot?

    private struct Snapshot {
        let value: String?
        let selection: NSRange?
        let attachments: Int
    }

    /// The panel only needs identity. Never read text, selected text or a
    /// password when the user summons it, even if AX exposes those values.
    public init(app: NSRunningApplication) {
        self.app = app
        application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.025)
        guard !app.isTerminated, PasteService.isAccessibilityTrusted(for: app) else { return }
        // Chromium starts publishing its accessibility tree on a role query.
        // AXFocusedUIElement alone can keep returning .noValue on a fresh tab.
        _ = Self.attribute(application, kAXRoleAttribute)
        initialWindow = Self.element(application, kAXFocusedWindowAttribute)
        captureElement()
    }

    private var hasConcreteElement: Bool {
        guard let initialRole else { return false }
        return !Self.containerRoles.contains(initialRole)
    }

    private func captureElement() {
        guard !hasConcreteElement,
              let element = Self.element(application, kAXFocusedUIElementAttribute) else { return }
        AXUIElementSetMessagingTimeout(element, 0.025)
        initialElement = element
        initialRole = Self.attribute(element, kAXRoleAttribute) as? String
        if initialWindow == nil { initialWindow = Self.element(element, kAXWindowAttribute) }
    }

    /// Only fill gaps *before* the panel takes the keyboard. A field seen for
    /// the first time after dismissal might already be the next form field.
    func finishCaptureBeforePresentation() async {
        guard initialWindow == nil || !hasConcreteElement,
              app.bundleIdentifier != "com.apple.finder", PasteService.isAccessibilityTrusted(for: app) else { return }
        // Give the renderer time to publish its node while the panel lays out.
        // A warm editor needs no extra wait. Never replace a known window or field.
        for delay in [0, 12, 24, 40] {
            if delay > 0 {
                guard ContinuousClock.now - captureStarted < .milliseconds(90) else { return }
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            }
            guard !Task.isCancelled, isFrontmost else { return }
            guard let window = Self.element(application, kAXFocusedWindowAttribute) else { continue }
            if let initialWindow, !CFEqual(initialWindow, window) { return }
            initialWindow = window
            captureElement()
            if hasConcreteElement { return }
        }
    }

    private var isFrontmost: Bool {
        !app.isTerminated && app.isActive &&
            NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    private var hasOriginalWindow: Bool {
        guard isFrontmost, let initialWindow,
              let current = Self.element(application, kAXFocusedWindowAttribute) else { return false }
        return CFEqual(initialWindow, current)
    }

    /// A window or web area alone cannot distinguish adjacent form controls.
    /// Only refocus an existing text input in the original foreground window.
    /// No synthetic click, window raise or search by title/coordinates.
    func restoreFocusIfNeeded() async -> Bool {
        guard isFrontmost else { return false }
        let finder = app.bundleIdentifier == "com.apple.finder"
        // Finder can receive files directly on the desktop without a key window.
        if finder && initialWindow == nil {
            guard Self.element(application, kAXFocusedWindowAttribute) == nil else { return false }
        } else {
            guard hasOriginalWindow else { return false }
        }
        guard let expected = initialElement else {
            return finder && Self.element(application, kAXFocusedUIElementAttribute) == nil
        }
        guard let role = initialRole else { return false }
        if let current = Self.element(application, kAXFocusedUIElementAttribute), CFEqual(expected, current) {
            return finder || hasConcreteElement
        }

        guard [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(role),
              let owner = Self.element(expected, kAXWindowAttribute),
              let initialWindow, CFEqual(owner, initialWindow),
              hasOriginalWindow, !Task.isCancelled,
              AXUIElementSetAttributeValue(expected, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
        else { return false }

        // Web views can acknowledge AXFocused before the document switches
        // fields. Require the original element to be observable again.
        for delay in [20, 30, 40] {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
            guard !Task.isCancelled, hasOriginalWindow else { return false }
            if let current = Self.element(application, kAXFocusedUIElementAttribute), CFEqual(expected, current) {
                return true
            }
        }
        return false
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
