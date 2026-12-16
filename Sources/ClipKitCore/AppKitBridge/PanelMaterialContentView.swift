import AppKit

/// Controls only the background's legibility layer. Text, icons and controls
/// retain their normal opacity, and AppKit retains ownership of the glass blur.
@MainActor
final class PanelMaterialContentView: NSView {
    var glassTransparency: Double {
        didSet { updateMaterial() }
    }
    private var accessibilityObserver: NSObjectProtocol?

    init(frame: NSRect, cornerRadius: CGFloat, glassTransparency: Double) {
        self.glassTransparency = glassTransparency
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.updateMaterial() } }
        updateMaterial()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        if let accessibilityObserver { NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver) }
    }

    override var isOpaque: Bool { false }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateMaterial() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateMaterial() }

    private func updateMaterial() {
        let value = glassTransparency.isFinite ? min(max(glassTransparency, 0), 1) : AppSettings.defaultGlassTransparency
        let coverage = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 1 - value
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(coverage).cgColor
            CATransaction.commit()
        }
    }
}
