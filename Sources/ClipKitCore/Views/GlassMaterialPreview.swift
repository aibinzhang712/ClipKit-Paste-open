import AppKit
import SwiftUI

/// Split light/dark backdrop with a centered miniature ClipKit Liquid Glass preview card,
/// rendering the exact native `NSGlassEffectView` + `PanelMaterialContentView` treatment.
struct GlassMaterialPreview: NSViewRepresentable {
    let transparency: Double

    func makeNSView(context: Context) -> GlassMaterialPreviewView {
        GlassMaterialPreviewView(transparency: transparency)
    }

    func updateNSView(_ view: GlassMaterialPreviewView, context: Context) {
        view.update(transparency: transparency)
    }
}

@MainActor
final class GlassMaterialPreviewView: NSView {
    let material: PanelMaterialContentView
    private let glass = NSGlassEffectView()
    private let leftBackdrop = CAGradientLayer()
    private let rightBackdrop = CAGradientLayer()
    private let splitDivider = CALayer()
    private let iconBadge = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "ClipKit 预览")
    private let percentLabel = NSTextField(labelWithString: "70%")
    private let skeletonLine1 = CALayer()
    private let skeletonLine2 = CALayer()
    private let cardOutline = CALayer()

    init(transparency: Double) {
        material = PanelMaterialContentView(frame: .zero, cornerRadius: 12, glassTransparency: transparency)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

        // Left: airy light-mode desktop tint; Right: cool slate-blue contrast tint
        leftBackdrop.colors = [
            NSColor(srgbRed: 0.93, green: 0.95, blue: 0.99, alpha: 1).cgColor,
            NSColor(srgbRed: 0.87, green: 0.91, blue: 0.97, alpha: 1).cgColor
        ]
        leftBackdrop.startPoint = CGPoint(x: 0, y: 1)
        leftBackdrop.endPoint = CGPoint(x: 1, y: 0)

        rightBackdrop.colors = [
            NSColor(srgbRed: 0.79, green: 0.84, blue: 0.95, alpha: 1).cgColor,
            NSColor(srgbRed: 0.65, green: 0.73, blue: 0.90, alpha: 1).cgColor
        ]
        rightBackdrop.startPoint = CGPoint(x: 0, y: 1)
        rightBackdrop.endPoint = CGPoint(x: 1, y: 0)

        splitDivider.backgroundColor = NSColor.white.withAlphaComponent(0.45).cgColor

        layer?.addSublayer(leftBackdrop)
        layer?.addSublayer(rightBackdrop)
        layer?.addSublayer(splitDivider)

        glass.style = .regular
        glass.cornerRadius = 12
        glass.effectIsInteractive = false
        glass.contentView = material

        if let symbol = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            iconBadge.image = symbol.withSymbolConfiguration(config)
            iconBadge.contentTintColor = .controlAccentColor
        }

        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .labelColor

        percentLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        percentLabel.textColor = .secondaryLabelColor
        percentLabel.alignment = .right

        skeletonLine1.cornerRadius = 3
        skeletonLine2.cornerRadius = 3
        cardOutline.cornerRadius = 12
        cardOutline.borderWidth = 0.75

        material.wantsLayer = true
        material.layer?.addSublayer(skeletonLine1)
        material.layer?.addSublayer(skeletonLine2)
        material.layer?.addSublayer(cardOutline)
        material.addSubview(iconBadge)
        material.addSubview(titleLabel)
        material.addSubview(percentLabel)

        addSubview(glass)
        update(transparency: transparency)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(transparency: Double) {
        material.glassTransparency = transparency
        let clamped = transparency.isFinite ? min(max(transparency, 0), 1) : AppSettings.defaultGlassTransparency
        percentLabel.stringValue = "\(Int((clamped * 100).rounded()))%"
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshDynamicColors()
    }

    private func refreshDynamicColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(isDark ? 0.42 : 0.30).cgColor
        if isDark {
            leftBackdrop.colors = [
                NSColor(srgbRed: 0.16, green: 0.19, blue: 0.25, alpha: 1).cgColor,
                NSColor(srgbRed: 0.12, green: 0.15, blue: 0.21, alpha: 1).cgColor
            ]
            rightBackdrop.colors = [
                NSColor(srgbRed: 0.22, green: 0.28, blue: 0.42, alpha: 1).cgColor,
                NSColor(srgbRed: 0.16, green: 0.21, blue: 0.34, alpha: 1).cgColor
            ]
        } else {
            leftBackdrop.colors = [
                NSColor(srgbRed: 0.94, green: 0.96, blue: 0.99, alpha: 1).cgColor,
                NSColor(srgbRed: 0.89, green: 0.92, blue: 0.97, alpha: 1).cgColor
            ]
            rightBackdrop.colors = [
                NSColor(srgbRed: 0.82, green: 0.87, blue: 0.96, alpha: 1).cgColor,
                NSColor(srgbRed: 0.72, green: 0.79, blue: 0.93, alpha: 1).cgColor
            ]
        }
        skeletonLine1.backgroundColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.15 : 0.12).cgColor
        skeletonLine2.backgroundColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.09 : 0.07).cgColor
        cardOutline.borderColor = NSColor.white.withAlphaComponent(isDark ? 0.16 : 0.72).cgColor
    }

    override func layout() {
        super.layout()
        refreshDynamicColors()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let halfW = bounds.width * 0.5
        leftBackdrop.frame = CGRect(x: 0, y: 0, width: halfW, height: bounds.height)
        rightBackdrop.frame = CGRect(x: halfW, y: 0, width: bounds.width - halfW, height: bounds.height)
        splitDivider.frame = CGRect(x: halfW - 0.5, y: 0, width: 1, height: bounds.height)

        let cardW = min(max(200, bounds.width * 0.54), 264)
        let cardH = min(max(62, bounds.height - 28), 72)
        let cardFrame = CGRect(
            x: round((bounds.width - cardW) / 2),
            y: round((bounds.height - cardH) / 2),
            width: round(cardW),
            height: round(cardH)
        )
        glass.frame = cardFrame
        glass.layoutSubtreeIfNeeded()

        let inner = material.bounds
        cardOutline.frame = inner
        iconBadge.frame = CGRect(x: 14, y: inner.height - 28, width: 14, height: 14)
        percentLabel.frame = CGRect(x: inner.width - 52, y: inner.height - 29, width: 38, height: 16)
        titleLabel.frame = CGRect(x: 34, y: inner.height - 29, width: max(60, inner.width - 92), height: 16)
        skeletonLine1.frame = CGRect(x: 14, y: 24, width: max(40, inner.width - 42), height: 6)
        skeletonLine2.frame = CGRect(x: 14, y: 12, width: max(30, (inner.width - 42) * 0.68), height: 6)

        CATransaction.commit()
    }
}
