import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

// MARK: - Embedded Touch ID Host (AppKit Bridge)

@MainActor
private final class TouchIDGlyphHostView: NSView {
    private let authView: LAAuthenticationView
    private let requiredSize: NSSize
    private var didReportMount = false
    var onMount: (() -> Void)?
    var onUnmount: (() -> Void)?

    init(context: LAContext, controlSize: NSControl.ControlSize) {
        let view = LAAuthenticationView(context: context, controlSize: controlSize)
        let fitting = view.fittingSize
        let resolvedSize = (fitting.width > 0 && fitting.height > 0)
            ? fitting
            : NSSize(width: 32, height: 32)
        self.authView = view
        self.requiredSize = resolvedSize
        super.init(frame: NSRect(origin: .zero, size: resolvedSize))
        self.wantsLayer = true
        self.layer?.backgroundColor = NSColor.clear.cgColor
        self.authView.frame = NSRect(origin: .zero, size: resolvedSize)
        addSubview(self.authView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize { requiredSize }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        let x = floor((bounds.width - requiredSize.width) / 2.0)
        let y = floor((bounds.height - requiredSize.height) / 2.0)
        let targetFrame = NSRect(x: x, y: y, width: requiredSize.width, height: requiredSize.height)
        if authView.frame != targetFrame {
            authView.frame = targetFrame
        }
        reportMountIfReady()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            reportMountIfReady()
        } else if didReportMount {
            didReportMount = false
            onUnmount?()
        }
    }

    private func reportMountIfReady() {
        guard !didReportMount,
              window != nil,
              bounds.width >= requiredSize.width - 0.5,
              bounds.height >= requiredSize.height - 0.5 else { return }
        didReportMount = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let win = self.window, self.didReportMount else { return }
            if win.canBecomeKey {
                if !NSApp.isActive {
                    NSApp.activate()
                }
                if !win.isKeyWindow {
                    win.makeKeyAndOrderFront(nil)
                }
            }
            self.onMount?()
        }
    }
}

private struct EmbeddedTouchIDGlyph: NSViewRepresentable {
    let laContext: LAContext
    let controlSize: NSControl.ControlSize
    let onMount: () -> Void
    let onUnmount: () -> Void

    func makeNSView(context: Context) -> TouchIDGlyphHostView {
        let host = TouchIDGlyphHostView(context: laContext, controlSize: controlSize)
        host.onMount = onMount
        host.onUnmount = onUnmount
        return host
    }

    func updateNSView(_ nsView: TouchIDGlyphHostView, context: Context) {
        nsView.onMount = onMount
        nsView.onUnmount = onUnmount
    }
}

// MARK: - Breathing Halo & Failure Shake

private struct TouchIDBreathingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let size: CGFloat
    @State private var expanded = false

    var body: some View {
        if !reduceMotion {
            Circle()
                .strokeBorder(
                    Color.accentColor.opacity(expanded ? 0.16 : 0.45),
                    lineWidth: 1.25
                )
                .frame(width: size, height: size)
                .scaleEffect(expanded ? 1.13 : 1.0)
                .onAppear {
                    expanded = false
                    withAnimation(.easeInOut(duration: 1.35).repeatForever(autoreverses: true)) {
                        expanded = true
                    }
                }
                .allowsHitTesting(false)
        }
    }
}

private struct AuthShakeEffect: GeometryEffect {
    var travel: CGFloat = 6
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        let offset = travel * sin(animatableData * .pi * 4)
        return ProjectionTransform(CGAffineTransform(translationX: offset, y: 0))
    }
}

// MARK: - Inline Touch ID Card View (Never Apply .scaleEffect to Ancestors!)

public struct TouchIDAuthCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let auth: BiometricAuthService
    public let surface: BiometricAuthSurface

    @State private var shakes: CGFloat = 0

    public init(auth: BiometricAuthService, surface: BiometricAuthSurface) {
        self.auth = auth
        self.surface = surface
    }

    private var activeSession: BiometricAuthSession? {
        auth.session(for: surface)
    }

    private var stage: BiometricAuthStage {
        activeSession?.stage ?? .awaitingTouch
    }

    private var titleText: String {
        guard let session = activeSession else { return "" }
        switch session.stage {
        case .awaitingTouch:
            let method = session.biometryType == .touchID ? "触控 ID" : "Apple Watch"
            return "使用\(method)\(session.verb)"
        case .systemPrompt:
            return "请在系统弹窗中完成验证"
        case .succeeded:
            return "验证通过"
        case .failed:
            return "未能验证身份"
        }
    }

    private var detailText: String {
        guard let session = activeSession else { return "" }
        switch session.stage {
        case .awaitingTouch:
            return session.detail
        case .systemPrompt:
            return "可使用触控 ID、Apple Watch 或登录密码"
        case .succeeded:
            return "正在执行删除…"
        case .failed(let msg):
            return msg
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                medallionView

                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(detailText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                if stage == .awaitingTouch {
                    Button("使用密码…") {
                        auth.usePasswordInstead()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }

                Spacer(minLength: 4)

                switch stage {
                case .awaitingTouch, .systemPrompt:
                    Button("取消") {
                        auth.cancel()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .keyboardShortcut(.cancelAction)

                case .succeeded:
                    Color.clear.frame(width: 1, height: 24)

                case .failed:
                    Button("好") {
                        auth.cancel()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: contrast == .increased ? 1 : 0.75)
        )
        .clipElevation(.floating, scheme: colorScheme)
        .accessibilityElement(children: .contain)
        // The system biometric glyph must receive a 1:1 layout — only a horizontal
        // translate (the failure shake) is ever applied, never scale/3D transforms.
        .modifier(AuthShakeEffect(animatableData: reduceMotion ? 0 : shakes))
        .onAppear {
            if stage == .awaitingTouch {
                AccessibilityNotification.Announcement(titleText).post()
            }
        }
        .onChange(of: stage) { _, newStage in
            switch newStage {
            case .awaitingTouch:
                AccessibilityNotification.Announcement(titleText).post()
            case .failed:
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 0.42)) {
                    shakes += 1
                }
            default:
                break
            }
        }
    }

    private var cardFill: Color {
        if reduceTransparency {
            return Color(nsColor: .windowBackgroundColor)
        }
        return colorScheme == .dark
            ? Color(nsColor: .windowBackgroundColor).opacity(0.92)
            : Color.white.opacity(0.94)
    }

    private var cardBorder: Color {
        if contrast == .increased {
            return Color.primary.opacity(0.45)
        }
        return colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08)
    }

    private var medallionView: some View {
        ZStack {
            if stage == .awaitingTouch {
                TouchIDBreathingRing(size: 44)
            }

            Circle()
                .fill(colorScheme == .dark ? Color.white.opacity(0.12) : Color.white)
                .frame(width: 44, height: 44)
                .overlay(
                    Circle()
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.10), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.08), radius: 3, y: 1)

            switch stage {
            case .awaitingTouch:
                if let session = activeSession, let laContext = session.context {
                    EmbeddedTouchIDGlyph(
                        laContext: laContext,
                        controlSize: .small,
                        onMount: { auth.embeddedHostDidMount(sessionID: session.id) },
                        onUnmount: { auth.embeddedHostDidUnmount(sessionID: session.id) }
                    )
                    .id(session.id)
                    .frame(width: 32, height: 32)
                } else {
                    Image(systemName: (activeSession?.biometryType ?? .touchID) == .touchID ? "touchid" : "applewatch")
                        .font(.system(size: 22, weight: .regular))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color(nsColor: .systemRed))
                }

            case .systemPrompt:
                Image(systemName: "lock.fill")
                    .font(.system(size: 18, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .symbolEffect(.pulse, isActive: true)

            case .succeeded:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 22, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color(nsColor: .systemGreen))
                    .symbolEffect(.bounce, value: stage)

            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 22, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color(nsColor: .systemOrange))
            }
        }
        .frame(width: 44, height: 44)
    }
}
