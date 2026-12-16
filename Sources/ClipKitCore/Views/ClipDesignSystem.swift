import AppKit
import SwiftUI

// MARK: - ClipKit Design Tokens
//
// The panel is built from exactly ONE content surface. Rows are not cards:
// they are quiet bands on the glass that light up with a single hover/selection
// wash. Colour is reserved for two things only — the group dot and the active
// selection. Everything else is type, spacing and a single motion curve.

enum ClipPalette {

    static let accent = Color.accentColor
    static let destructive = Color(nsColor: .systemRed)
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)

    // MARK: Row states — one wash, no cards

    static func rowHover(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.060)
    }

    /// Always tracks the user's accent colour. The previous light-mode value was a
    /// hard-coded blue, so switching the system accent recoloured dark mode only.
    static func rowSelected(_ scheme: ColorScheme) -> Color {
        Color.accentColor.opacity(scheme == .dark ? 0.30 : 0.22)
    }

    static func rowMultiSelected(_ scheme: ColorScheme, focused: Bool) -> Color {
        let opacity = focused ? (scheme == .dark ? 0.30 : 0.22) : (scheme == .dark ? 0.17 : 0.13)
        return Color.accentColor.opacity(opacity)
    }

    @MainActor
    static func listContentBacking(_ scheme: ColorScheme, glassTransparency: Double, reduceTransparency: Bool) -> Color {
        if reduceTransparency { return .clear }
        let value = glassTransparency.isFinite ? min(max(glassTransparency, 0), 1) : AppSettings.defaultGlassTransparency
        if value <= 0.05 { return .clear }
        return Color(nsColor: .windowBackgroundColor).opacity((scheme == .dark ? 0.14 : 0.22) * value)
    }

    static func rowUnavailable(_ scheme: ColorScheme, selected: Bool, contrast: ColorSchemeContrast) -> Color {
        let opacity: Double = contrast == .increased ? 0.27 : (scheme == .dark ? (selected ? 0.25 : 0.17) : (selected ? 0.16 : 0.09))
        return destructive.opacity(opacity)
    }

    /// Hairline separator between rows — rendered only when neither row is hovered or selected.
    static func rowSeparator(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.08)
    }

    /// Chip background for the group badge in trailing position.
    static func groupChip(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.07)
    }

    /// Soft neutral lift under borderless image thumbnails.
    static func thumbnailElevation(_ scheme: ColorScheme) -> Color {
        Color.black.opacity(scheme == .dark ? 0.28 : 0.10)
    }

    // MARK: Quiet controls on the shared glass surface

    static func wellFill(_ scheme: ColorScheme, focused: Bool) -> Color {
        if scheme == .dark {
            return Color.white.opacity(focused ? 0.075 : 0.055)
        }
        return Color.black.opacity(focused ? 0.048 : 0.034)
    }

    static func searchWellFill(_ scheme: ColorScheme, hovered: Bool) -> Color {
        if scheme == .dark {
            return Color.black.opacity(hovered ? 0.28 : 0.20)
        }
        return Color.black.opacity(hovered ? 0.078 : 0.055)
    }

    static func searchWellStroke(
        _ scheme: ColorScheme,
        contrast: ColorSchemeContrast
    ) -> Color {
        if contrast == .increased {
            return Color.primary.opacity(0.30)
        }
        return Color.primary.opacity(scheme == .dark ? 0.13 : 0.09)
    }

    static func searchWellInnerHighlight(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.72)
    }

    static func batchBarTopHighlight(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.85)
    }

    static func batchBarStroke(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    // MARK: Group strip

    static func tabFill(_ scheme: ColorScheme, active: Bool, hovered: Bool) -> Color {
        if active {
            return Color.primary.opacity(scheme == .dark ? 0.100 : 0.088)
        }
        if hovered {
            return Color.primary.opacity(scheme == .dark ? 0.055 : 0.052)
        }
        return .clear
    }

    // MARK: Small inline chips

    static func chipFill(_ scheme: ColorScheme) -> Color {
        Color.primary.opacity(scheme == .dark ? 0.070 : 0.064)
    }

    static func chipStroke(_ scheme: ColorScheme) -> Color {
        Color.primary.opacity(scheme == .dark ? 0.08 : 0.09)
    }
}

// MARK: - Typography
//
// Two visual levels: 13pt for readable content, 11pt for metadata.
// All clipboard content uses the same system font, size and regular weight.
// Metadata remains smaller so time and app labels do not compete with content.

enum ClipType {
    static let searchField = Font.system(size: 13.5, weight: .regular)
    static let searchIcon = Font.system(size: 12.5, weight: .medium)
    /// Clipboard content matches the standard text preview: system 13pt,
    /// regular weight, regardless of source format or code-like syntax.
    static let clipboardText = Font.system(size: 13, weight: .regular)
    static let rowTitle = Font.system(size: 13, weight: .medium)
    static let rowBody = clipboardText
    /// Collapsed onto the 13pt content level — a 12.5pt body beside a 13pt body is
    /// a difference nobody can see, only feel as misalignment.
    static let rowBodyTitled = clipboardText
    static let code = clipboardText
    static let hex = Font.system(size: 13, weight: .medium).monospacedDigit()
    static let meta = Font.system(size: 11, weight: .regular)
    static let metaMedium = Font.system(size: 11, weight: .medium)
    static let timestamp = Font.system(size: 11, weight: .regular).monospacedDigit()
    static let badge = Font.system(size: 10, weight: .semibold)
    static let chip = Font.system(size: 11, weight: .regular)
    static let popoverTitle = Font.system(size: 13, weight: .semibold)
    static let popoverCaption = Font.system(size: 11, weight: .regular)
    static let toast = Font.system(size: 12, weight: .medium)
    static let sectionLabel = Font.system(size: 11, weight: .semibold)
    static let emptyTitle = Font.system(size: 13, weight: .medium)
}

// MARK: - Metrics

enum ClipMetric {
    /// Concentric corner hierarchy: Panel 18pt → Batch bar 14pt → Search box 12pt → Row card 8pt.
    static let panelCornerRadius: CGFloat = 18
    /// Keep adjacent hover/selection washes distinct, including during sweep selection.
    static let cardSpacing: CGFloat = 6
    static let cardRadius: CGFloat = 8
    static let cardHorizontalInset: CGFloat = 10
    static let cardContentInset: CGFloat = 10
    static let listVerticalInset: CGFloat = 6

    static let headerTopInset: CGFloat = 10
    static let headerInset: CGFloat = 12
    static let headerHeight: CGFloat = 34
    static let searchWellHeight: CGFloat = 32
    static let searchWellRadius: CGFloat = 12
    static let groupBarHeight: CGFloat = 34
    static let groupTabHeight: CGFloat = 24
    static let toolbarButton: CGFloat = 30
    static let toolbarRadius: CGFloat = 6

    /// Source-app icon slot — fixed width so text columns never shift.
    static let iconSlot: CGFloat = 24
    static let iconRadius: CGFloat = 6

    static let thumbnailRadius: CGFloat = 5
    static let popoverWidth: CGFloat = 268
    static let toastRadius: CGFloat = 11
    static let batchBarRadius: CGFloat = 14
}

// MARK: - Motion
//
// One spring for state, one short ease for hover. Nothing bounces.

enum ClipMotion {
    // MARK: Scale
    //
    // Four deliberate tiers instead of one speed for everything. `quick` is the
    // only tier short enough to read as subliminal; `hero` is reserved for the
    // moments a user actually judges the app by — the panel arriving, a pin landing.

    /// Pointer hover and press-down settle. Barely perceptible, but never zero.
    static let quick = Animation.easeOut(duration: 0.10)
    /// Selection, badges, hairline fades.
    static let snappy = Animation.spring(response: 0.26, dampingFraction: 0.86)
    /// The active-capsule indicator in the group strip.
    static let capsuleSlide = Animation.spring(response: 0.30, dampingFraction: 0.80)
    /// Floating bars (batch bar, toast, dial).
    static let present = Animation.spring(response: 0.30, dampingFraction: 0.82)
    /// Panel entrance, pin-to-screen — anything that should feel *placed*.
    static let hero = Animation.spring(response: 0.34, dampingFraction: 0.78)
    /// Exit is always faster than entry; patience for disappearance is shorter.
    static let leave = Animation.easeIn(duration: 0.13)

    /// Panel entrance, driven by Core Animation rather than SwiftUI.
    static let entranceDuration: TimeInterval = 0.24
    /// Panel exit.
    static let exitDuration: TimeInterval = 0.13

    /// Apple's ease-out-expo curve. Lands crisper than `.easeOut`, whose tail
    /// drags and reads as sluggish on a panel this small.
    static func heroTimingFunction() -> CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
    }

    /// Collapses to a near-instant cross-fade when Reduce Motion is on.
    static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.10) : animation
    }
}

// MARK: - Elevation
//
// One blurred `shadow()` reads as a grey halo around the shape. Real light leaves
// two: a tight contact shadow where the object meets the surface, and a wide
// ambient one that says how far it has been lifted.

enum ClipElevation {
    /// Toasts, dials, inline overlays — close to the panel, sitting on it.
    case floating
    /// Batch bars and status strips that span the panel width.
    case bar

    func contact(_ scheme: ColorScheme) -> (opacity: Double, radius: CGFloat, y: CGFloat) {
        switch self {
        case .floating: return (scheme == .dark ? 0.30 : 0.16, 1.5, 1)
        case .bar: return (scheme == .dark ? 0.26 : 0.14, 2, 1)
        }
    }

    func ambient(_ scheme: ColorScheme) -> (opacity: Double, radius: CGFloat, y: CGFloat) {
        switch self {
        case .floating: return (scheme == .dark ? 0.32 : 0.10, 12, 6)
        case .bar: return (scheme == .dark ? 0.24 : 0.08, 10, 5)
        }
    }
}

extension View {
    func clipElevation(_ level: ClipElevation, scheme: ColorScheme) -> some View {
        let contact = level.contact(scheme)
        let ambient = level.ambient(scheme)
        return self
            .shadow(color: .black.opacity(contact.opacity), radius: contact.radius, y: contact.y)
            .shadow(color: .black.opacity(ambient.opacity), radius: ambient.radius, y: ambient.y)
    }
}

// MARK: - Reusable popover pickers

/// Compact 26×26 icon chooser used by the new/edit group popovers.
struct ClipIconPicker: View {
    let choices: [String]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(choices, id: \.self) { icon in
                ClipIconChoice(icon: icon, isSelected: selection == icon) {
                    selection = icon
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("分组图标")
    }
}

private struct ClipIconChoice: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: ClipMetric.toolbarRadius, style: .continuous)
                        .fill(fill)
                )
                .contentShape(RoundedRectangle(cornerRadius: ClipMetric.toolbarRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isHovered)
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isSelected)
        .help(iconLabel)
        .accessibilityLabel(iconLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var fill: Color {
        if isSelected { return Color.accentColor.opacity(0.14) }
        if isHovered { return Color.primary.opacity(0.06) }
        return .clear
    }

    private var iconLabel: String {
        switch icon {
        case "folder.fill": return "文件夹"
        case "building.2.fill": return "建筑"
        case "star.fill": return "星标"
        case "terminal.fill": return "终端"
        case "text.bubble.fill": return "话术"
        case "key.fill": return "密钥"
        case "photo.fill": return "图片"
        case "bookmark.fill": return "书签"
        default: return "图标"
        }
    }
}

/// Compact color chooser with a crisp selection ring.
struct ClipColorSwatchPicker: View {
    let choices: [String]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 9) {
            ForEach(choices, id: \.self) { hex in
                ClipColorSwatch(hex: hex, isSelected: selection == hex) {
                    selection = hex
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("分组颜色")
    }
}

private struct ClipColorSwatch: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let hex: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    private let diameter: CGFloat = 18

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Color(hex: hex))
                .frame(width: diameter, height: diameter)
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(isSelected ? 0.9 : 0), lineWidth: 1.5)
                        .padding(2.5)
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isSelected ? Color.primary.opacity(0.55) : Color.primary.opacity(isHovered ? 0.20 : 0.09),
                            lineWidth: isSelected ? 1.5 : 0.75
                        )
                )
                .scaleEffect(isHovered && !isSelected ? 1.05 : 1.0)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isHovered)
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isSelected)
        .accessibilityLabel("颜色 \(hex)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Popover chrome

/// Shared header for the small panel popovers: a title with a tightened caption.
struct ClipPopoverHeader: View {
    let title: String
    var caption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(ClipType.popoverTitle)
                .foregroundStyle(.primary)

            if let caption {
                Text(caption)
                    .font(ClipType.popoverCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A plain text field styled to the panel's recessed well language.
struct ClipPopoverTextField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .focused($isFocused)
            .onSubmit { onSubmit?() }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(ClipPalette.wellFill(colorScheme, focused: isFocused))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isFocused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                        lineWidth: isFocused ? 1 : 0.75
                    )
            )
            .onAppear { isFocused = true }
    }
}

/// Hoverable row used inside the "move to group" popover.
struct ClipPopoverRow: View {
    let icon: String
    var iconColor: Color = .secondary
    let title: String
    var isChecked: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(iconColor)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.06) : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.09), value: isHovered)
    }
}

// MARK: - Hex color

public extension Color {
    init(hex: String) {
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&int)
        let r, g, b, a: UInt64
        switch clean.count {
        case 6:
            (r, g, b, a) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF, 255)
        case 8:
            (r, g, b, a) = ((int >> 24) & 0xFF, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b, a) = (0, 122, 255, 255)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: Double(a) / 255.0
        )
    }
}
