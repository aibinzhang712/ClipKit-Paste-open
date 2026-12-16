import AppKit
import SwiftUI

public enum PanelPositionMode: String, CaseIterable, Identifiable, Sendable {
    case cursor
    case caret
    case lastPosition

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .cursor: return "鼠标旁边"
        case .caret: return "输入光标旁边"
        case .lastPosition: return "记住上次位置"
        }
    }
}

/// A display identity and top-left anchor relative to its usable area, independent
/// of desktop arrangement, resolution, and the panel's current size.
public struct SavedPanelPosition: Codable, Equatable, Sendable {
    public let screenID: String
    public let x: Double
    public let y: Double

    public init(screenID: String, frame: CGRect, visibleFrame: CGRect) {
        self.screenID = screenID
        x = Double((frame.minX - visibleFrame.minX) / max(1, visibleFrame.width))
        y = Double((visibleFrame.maxY - frame.maxY) / max(1, visibleFrame.height))
    }

    public func frame(size: CGSize, visibleFrame: CGRect) -> CGRect {
        let normalizedX = x.isFinite ? min(max(x, 0), 1) : 0.5
        let normalizedY = y.isFinite ? min(max(y, 0), 1) : 0.2
        return WindowAnchorCalculator.constrainPanelFrame(
            CGRect(x: visibleFrame.minX + visibleFrame.width * normalizedX,
                   y: visibleFrame.maxY - visibleFrame.height * normalizedY - size.height,
                   width: size.width, height: size.height),
            visibleFrame: visibleFrame
        )
    }
}

extension NSScreen {
    var panelPositionID: String {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return localizedName
        }
        if let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return number.stringValue
    }
}

/// A transparent layout marker for the first row. Read once before presentation;
/// it does not publish state or move the window when search/thumbnails change.
@MainActor
final class FirstPanelRowAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct FirstPanelRowAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> FirstPanelRowAnchorView { FirstPanelRowAnchorView() }
    func updateNSView(_ nsView: FirstPanelRowAnchorView, context: Context) {}
}

private struct PanelPointerHoverEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var panelPointerHoverEnabled: Bool {
        get { self[PanelPointerHoverEnabledKey.self] }
        set { self[PanelPointerHoverEnabledKey.self] = newValue }
    }
}
