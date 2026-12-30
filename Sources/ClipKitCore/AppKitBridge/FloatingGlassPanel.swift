import AppKit
import Carbon.HIToolbox
import Darwin
import QuickLookUI
import SwiftUI

/// Transparent AppKit overlay providing 4-corner (16x16pt) and 4-edge (5pt) live window resizing
/// on borderless Liquid Glass panels without intercepting inner clicks, search typing, or drag gestures.
@MainActor
final class PanelResizeOverlayView: NSView {
    private let cornerHitSize: CGFloat = 10
    private let edgeHitSize: CGFloat = 5
    private let minSize: CGSize
    private let maxSize: CGSize
    private let onFrameChanged: ((CGRect) -> Void)?
    private let onSizeCommitted: ((CGSize) -> Void)?

    private var activeEdge: ResizeCornerOrEdge?
    private var initialMouse: CGPoint = .zero
    private var initialFrame: CGRect = .zero

    init(
        frame: NSRect,
        minSize: CGSize = WindowAnchorCalculator.minMainPanelSize,
        maxSize: CGSize = WindowAnchorCalculator.maxMainPanelSize,
        onFrameChanged: ((CGRect) -> Void)? = nil,
        onSizeCommitted: ((CGSize) -> Void)? = nil
    ) {
        self.minSize = minSize
        self.maxSize = maxSize
        self.onFrameChanged = onFrameChanged
        self.onSizeCommitted = onSizeCommitted
        super.init(frame: frame)
        self.autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func detectEdge(at point: NSPoint) -> ResizeCornerOrEdge? {
        let w = bounds.width
        let h = bounds.height
        let nearLeft = point.x <= cornerHitSize
        let nearRight = point.x >= w - cornerHitSize
        let nearBottom = point.y <= cornerHitSize
        let nearTop = point.y >= h - cornerHitSize

        if nearTop && nearLeft { return .topLeft }
        if nearTop && nearRight { return .topRight }
        if nearBottom && nearLeft { return .bottomLeft }
        if nearBottom && nearRight { return .bottomRight }

        if point.x <= edgeHitSize { return .left }
        if point.x >= w - edgeHitSize { return .right }
        if point.y <= edgeHitSize { return .bottom }
        if point.y >= h - edgeHitSize { return .top }
        return nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return detectEdge(at: local) != nil ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let w = bounds.width
        let h = bounds.height
        let c = cornerHitSize
        let e = edgeHitSize

        addCursorRect(NSRect(x: 0, y: 0, width: c, height: c), cursor: .frameResize(position: .bottomLeft, directions: .all))
        addCursorRect(NSRect(x: w - c, y: 0, width: c, height: c), cursor: .frameResize(position: .bottomRight, directions: .all))
        addCursorRect(NSRect(x: 0, y: h - c, width: c, height: c), cursor: .frameResize(position: .topLeft, directions: .all))
        addCursorRect(NSRect(x: w - c, y: h - c, width: c, height: c), cursor: .frameResize(position: .topRight, directions: .all))

        addCursorRect(NSRect(x: 0, y: c, width: e, height: max(0, h - 2 * c)), cursor: .frameResize(position: .left, directions: .all))
        addCursorRect(NSRect(x: w - e, y: c, width: e, height: max(0, h - 2 * c)), cursor: .frameResize(position: .right, directions: .all))
        addCursorRect(NSRect(x: c, y: 0, width: max(0, w - 2 * c), height: e), cursor: .frameResize(position: .bottom, directions: .all))
        addCursorRect(NSRect(x: c, y: h - e, width: max(0, w - 2 * c), height: e), cursor: .frameResize(position: .top, directions: .all))
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard let edge = detectEdge(at: local) else {
            super.mouseDown(with: event)
            return
        }
        activeEdge = edge
        initialMouse = NSEvent.mouseLocation
        initialFrame = (window as? FloatingGlassPanel)?.visualFrame ?? window.frame
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let edge = activeEdge else {
            super.mouseDragged(with: event)
            return
        }
        let currentMouse = NSEvent.mouseLocation
        let dx = currentMouse.x - initialMouse.x
        let dy = currentMouse.y - initialMouse.y
        let screenBounds = window.screen?.visibleFrame
        let allowedMax = screenBounds.map { WindowAnchorCalculator.fittedPanelSize(maxSize, visibleFrame: $0) } ?? maxSize
        let allowedMin = CGSize(width: min(minSize.width, allowedMax.width), height: min(minSize.height, allowedMax.height))
        var newFrame = WindowAnchorCalculator.computeResizedFrame(
            initialFrame: initialFrame,
            deltaX: dx,
            deltaY: dy,
            edge: edge,
            minSize: allowedMin,
            maxSize: allowedMax
        )
        if let screenBounds { newFrame = WindowAnchorCalculator.constrainPanelFrame(newFrame, visibleFrame: screenBounds) }
        if let glassPanel = window as? FloatingGlassPanel {
            glassPanel.setVisualFrame(newFrame, display: true)
        } else {
            window.setFrame(newFrame, display: true)
        }
        onFrameChanged?(newFrame)
    }

    override func mouseUp(with event: NSEvent) {
        if activeEdge != nil, let window {
            let committedSize = (window as? FloatingGlassPanel)?.visualFrame.size ?? window.frame.size
            onSizeCommitted?(committedSize)
            activeEdge = nil
        } else {
            super.mouseUp(with: event)
        }
    }
}

/// Non-opaque `NSHostingView` subclass so SwiftUI content never paints an opaque backing rect behind rounded corners.
@MainActor
private final class ClearHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
}

/// Clips the complete native glass surface, including its optical effects, to the
/// visible rounded panel so glass bloom cannot spill into the window shadow.
@MainActor
final class PanelSurfaceView: NSView {
    init(frame: NSRect, cornerRadius: CGFloat) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
}

/// A single device-pixel contour keeps light glass legible over white windows.
/// It sits above the native optical rim without tinting the glass or intercepting input.
@MainActor
final class PanelContourView: NSView {
    init(frame: NSRect, cornerRadius: CGFloat) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateContour()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContour()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateContour()
    }

    private func updateContour() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let highContrast = effectiveAppearance.bestMatch(from: [
            .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua
        ]) == .accessibilityHighContrastAqua
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = scale
        layer?.borderWidth = isDark ? 0 : 1 / scale
        layer?.borderColor = NSColor.black.withAlphaComponent(highContrast ? 0.32 : 0.20).cgColor
        CATransaction.commit()
    }
}

/// A separate shadow canvas avoids the WindowServer contact rim on borderless
/// glass windows. The shadow is blurred, directional and masked out of the surface.
@MainActor
final class PanelElevationView: NSView {
    private let inset: CGFloat
    private let cornerRadius: CGFloat
    private let elevation = CALayer()
    private let outsideSurface = CAShapeLayer()

    init(frame: NSRect, inset: CGFloat, cornerRadius: CGFloat) {
        self.inset = inset
        self.cornerRadius = cornerRadius
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        elevation.shadowColor = NSColor.black.cgColor
        elevation.shadowRadius = 6
        elevation.shadowOffset = CGSize(width: 0, height: -4)
        outsideSurface.fillRule = .evenOdd
        elevation.mask = outsideSurface
        layer?.addSublayer(elevation)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }

    private var surfaceBounds: CGRect { bounds.insetBy(dx: inset, dy: inset) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard surfaceBounds.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        updateElevation()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateElevation()
    }

    private func updateElevation() {
        let shape = CGPath(roundedRect: surfaceBounds, cornerWidth: cornerRadius,
                           cornerHeight: cornerRadius, transform: nil)
        let mask = CGMutablePath()
        mask.addRect(bounds)
        mask.addPath(shape)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        elevation.frame = bounds
        elevation.shadowPath = shape
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        elevation.shadowRadius = isDark ? 6 : 8
        elevation.shadowOpacity = isDark ? 0.28 : 0.16
        elevation.shadowOffset = CGSize(width: 0, height: isDark ? -4 : -3)
        outsideSurface.frame = bounds
        outsideSurface.path = mask
        CATransaction.commit()
    }
}

/// Authentic macOS 27 Liquid Glass floating panel:
/// - Soft directional elevation without a window rim; glass stays inside the rounded surface.
/// - `isMovableByWindowBackground = false` so dragging between list items NEVER moves the window (top strip only)
@MainActor
public final class FloatingGlassPanel: NSPanel {
    static let elevationInset: CGFloat = 16
    public weak var quickLookController: NativeQuickLookController?
    var onUserMoved: (() -> Void)?

    private let makeHostingView: () -> NSView
    private var hostingView: NSView?
    private weak var clippedContentView: NSView?
    private weak var materialContentView: PanelMaterialContentView?
    private weak var resizeOverlayView: NSView?

    public func setGlassTransparency(_ value: Double) {
        materialContentView?.glassTransparency = value
    }

    public var isContentMounted: Bool {
        hostingView != nil
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { quickLookController?.isSessionActive == true }
    public override var acceptsFirstResponder: Bool { true }

    public var visualFrame: CGRect {
        frame.insetBy(dx: Self.elevationInset, dy: Self.elevationInset)
    }

    public func setVisualFrame(_ visual: CGRect, display: Bool) {
        setFrame(visual.insetBy(dx: -Self.elevationInset, dy: -Self.elevationInset), display: display)
    }

    public func mountContentIfNeeded() {
        guard hostingView == nil, let clipped = clippedContentView else { return }
        let hosting = makeHostingView()
        hosting.frame = clipped.bounds
        if let overlay = resizeOverlayView {
            clipped.addSubview(hosting, positioned: .below, relativeTo: overlay)
        } else {
            clipped.addSubview(hosting)
        }
        self.hostingView = hosting
    }

    func firstRowCenterFromTop() -> CGFloat? {
        func findAnchor(in view: NSView) -> FirstPanelRowAnchorView? {
            if let anchor = view as? FirstPanelRowAnchorView { return anchor }
            for child in view.subviews {
                if let anchor = findAnchor(in: child) { return anchor }
            }
            return nil
        }
        guard let hostingView, let anchor = findAnchor(in: hostingView), anchor.bounds.height > 0 else { return nil }
        let rowOnScreen = convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let distance = visualFrame.maxY - rowOnScreen.midY
        return distance > 0 && distance < visualFrame.height ? distance : nil
    }

    public func unmountContent() {
        guard let hosting = hostingView else { return }
        hosting.removeFromSuperview()
        self.hostingView = nil
    }

    public init<Content: View>(
        size: CGSize,
        cornerRadius: CGFloat = 18,
        resizableByCorners: Bool = false,
        glassTransparency: Double = AppSettings.defaultGlassTransparency,
        onFrameChanged: ((CGRect) -> Void)? = nil,
        onSizeCommitted: ((CGSize) -> Void)? = nil,
        rootView: Content
    ) {
        self.makeHostingView = {
            let hosting = ClearHostingView(rootView: rootView)
            hosting.safeAreaRegions = []
            hosting.sizingOptions = []
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            hosting.autoresizingMask = [.width, .height]
            return hosting
        }
        let inset = Self.elevationInset
        let windowSize = CGSize(width: size.width + inset * 2, height: size.height + inset * 2)
        super.init(
            contentRect: NSRect(origin: .zero, size: windowSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isFloatingPanel = true
        self.level = .popUpMenu
        self.collectionBehavior = Self.panelCollectionBehavior(isPinned: false, joinAllSpacesTemporarily: false)
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.hidesOnDeactivate = false
        self.isMovableByWindowBackground = false
        self.animationBehavior = .utilityWindow

        let visualBounds = NSRect(origin: .zero, size: size)
        let canvas = PanelElevationView(frame: NSRect(origin: .zero, size: windowSize),
                                        inset: inset, cornerRadius: cornerRadius)
        let surface = PanelSurfaceView(frame: visualBounds.offsetBy(dx: inset, dy: inset), cornerRadius: cornerRadius)

        let glass = NSGlassEffectView(frame: visualBounds)
        glass.autoresizingMask = [.width, .height]
        glass.style = .regular
        glass.cornerRadius = cornerRadius
        glass.effectIsInteractive = false
        // Leave glass untinted and content transparent so AppKit can adapt the
        // material and text treatment to the background and accessibility settings.
        glass.tintColor = nil

        let clippedContent = PanelMaterialContentView(frame: visualBounds, cornerRadius: cornerRadius, glassTransparency: glassTransparency)
        self.materialContentView = clippedContent
        self.clippedContentView = clippedContent

        if resizableByCorners {
            let resizeOverlay = PanelResizeOverlayView(
                frame: clippedContent.bounds,
                onFrameChanged: onFrameChanged,
                onSizeCommitted: onSizeCommitted
            )
            clippedContent.addSubview(resizeOverlay)
            self.resizeOverlayView = resizeOverlay
        }

        glass.contentView = clippedContent
        surface.addSubview(glass)
        surface.addSubview(PanelContourView(frame: visualBounds, cornerRadius: cornerRadius))
        canvas.addSubview(surface)
        self.contentView = canvas
    }

    public nonisolated static func panelCollectionBehavior(
        isPinned: Bool,
        joinAllSpacesTemporarily: Bool
    ) -> NSWindow.CollectionBehavior {
        if isPinned {
            return [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        }
        if joinAllSpacesTemporarily {
            return [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        }
        return [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    // MARK: - Native Quick Look Responder Control

    public nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated {
            quickLookController?.isSessionActive == true
        }
    }

    public nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = quickLookController
            panel.delegate = quickLookController
        }
    }

    public nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }
}

public enum PanelExternalActivationDisposition: Equatable, Sendable {
    case ignoreDuplicate
    case absorbSpaceSettleAndRestoreKeyFocus
    case dismissImmediately
}

/// Tracks Space momentum-tail transitions when the floating panel is opened just after
/// swiping between full-screen Spaces, preventing delayed WindowServer activation events
/// from dismissing the freshly opened panel while preserving instant dismissal on real app switches.
public struct PanelSpaceTransitionGuard: Sendable {
    public static let settleGraceWindow: TimeInterval = 1.1
    public static let postSettleEchoWindow: TimeInterval = 0.25

    public private(set) var openedUptime: TimeInterval = -.infinity
    public private(set) var frontmostPIDAtOpen: pid_t? = nil
    public private(set) var visibleWindowPIDAtOpen: pid_t? = nil
    public private(set) var pendingSettlePID: pid_t? = nil
    public private(set) var isAwaitingUncertainSpaceSettle: Bool = false
    public private(set) var settledPID: pid_t? = nil
    public private(set) var settledAtUptime: TimeInterval = -.infinity

    public init() {}

    public mutating func reset() {
        pendingSettlePID = nil
        isAwaitingUncertainSpaceSettle = false
        settledPID = nil
        settledAtUptime = -.infinity
    }

    public mutating func recordPanelOpened(
        uptime: TimeInterval,
        frontmostPID: pid_t?,
        visibleWindowPID: pid_t?
    ) -> (effectiveTargetPID: pid_t?, needsTemporaryJoinAllSpaces: Bool) {
        openedUptime = uptime
        frontmostPIDAtOpen = frontmostPID
        visibleWindowPIDAtOpen = visibleWindowPID
        settledPID = nil
        settledAtUptime = -.infinity

        if let visiblePID = visibleWindowPID {
            if visiblePID != frontmostPID {
                pendingSettlePID = visiblePID
                isAwaitingUncertainSpaceSettle = false
                return (visiblePID, true)
            } else {
                pendingSettlePID = nil
                isAwaitingUncertainSpaceSettle = false
                return (frontmostPID, false)
            }
        } else {
            pendingSettlePID = nil
            isAwaitingUncertainSpaceSettle = true
            return (frontmostPID, true)
        }
    }

    public mutating func evaluateApplicationActivation(
        activatedPID: pid_t,
        activatedBundleId: String?,
        previousActivePID: pid_t?,
        nowUptime: TimeInterval,
        currentVisibleWindowPID: pid_t?
    ) -> PanelExternalActivationDisposition {
        let withinOpenGrace = (nowUptime - openedUptime) <= Self.settleGraceWindow

        if withinOpenGrace {
            if let pending = pendingSettlePID, activatedPID == pending {
                pendingSettlePID = nil
                isAwaitingUncertainSpaceSettle = false
                settledPID = activatedPID
                settledAtUptime = nowUptime
                return .absorbSpaceSettleAndRestoreKeyFocus
            }
            if isAwaitingUncertainSpaceSettle,
               (activatedBundleId == "com.apple.finder" || activatedPID == currentVisibleWindowPID) {
                isAwaitingUncertainSpaceSettle = false
                settledPID = activatedPID
                settledAtUptime = nowUptime
                return .absorbSpaceSettleAndRestoreKeyFocus
            }
        }

        if let settled = settledPID,
           activatedPID == settled,
           (nowUptime - settledAtUptime) <= Self.postSettleEchoWindow {
            return .absorbSpaceSettleAndRestoreKeyFocus
        }

        if previousActivePID == activatedPID {
            return .ignoreDuplicate
        }

        reset()
        return .dismissImmediately
    }

    public mutating func shouldAbsorbActiveSpaceChange(
        nowUptime: TimeInterval,
        currentVisibleWindowPID: pid_t?
    ) -> Bool {
        let withinOpenGrace = (nowUptime - openedUptime) <= Self.settleGraceWindow
        if withinOpenGrace {
            if let pending = pendingSettlePID,
               (currentVisibleWindowPID == nil || currentVisibleWindowPID == pending) {
                settledPID = pending
                settledAtUptime = nowUptime
                return true
            }
            if isAwaitingUncertainSpaceSettle {
                isAwaitingUncertainSpaceSettle = false
                settledAtUptime = nowUptime
                return true
            }
        }
        if settledPID != nil && (nowUptime - settledAtUptime) <= Self.postSettleEchoWindow {
            return true
        }
        reset()
        return false
    }
}

@MainActor
public final class PanelCoordinator {
    public let viewModel: ClipStoreViewModel
    public private(set) var mainPanel: FloatingGlassPanel!
    public let quickLookController = NativeQuickLookController()

    private var lastActiveApp: NSRunningApplication? {
        didSet {
            if oldValue?.processIdentifier != lastActiveApp?.processIdentifier {
                pendingReturn = nil
                if viewModel.isWindowPinned { panelPasteTarget = nil }
            }
            viewModel.targetApplicationName = lastActiveApp?.localizedName
        }
    }
    private var panelPasteTarget: PasteTargetWitness?
    private var presentationTask: Task<Void, Never>?
    private var pendingReturn: (keyCode: UInt16, flags: NSEvent.ModifierFlags)?
    private var localKeyMonitor: Any?
    private var localScrollMonitor: Any?
    private var globalClickMonitor: Any?
    private var lastSwipeSwitchUptime: TimeInterval = 0
    private var swipeAccumulatedX: CGFloat = 0
    private var activeSharingPicker: NSSharingServicePicker?
    private var pasteQueueGeneration: UInt64 = 0
    private var queueTask: Task<Void, Never>?
    private let queuePasteboard: NSPasteboard
    private var queuePublication: PublishedPaste?
    private var queueCurrentItem: ClipItem?
    private var queuePosition = 0
    private var queueTotal = 0
    private var queueSessionSnapshot: ClipStoreViewModel.PanelSessionSnapshot?
    private let relayController: PasteRelayController
    private var singleStepClearTask: Task<Void, Never>?
    private var pendingInterruptedSnapshot: ClipStoreViewModel.PanelSessionSnapshot?
    private var pendingInterruptedNotice: String?
    private var workspaceActivateObserver: NSObjectProtocol?
    private var workspaceSpaceObserver: NSObjectProtocol?
    private var screenParametersObserver: NSObjectProtocol?
    private var spaceTransitionGuard = PanelSpaceTransitionGuard()
    private var windowKeyObservers: [NSObjectProtocol] = []
    private var lastPreviewEscapeClosedUptime: TimeInterval = 0
    /// Bumped on every show/hide so a late fade-out completion can never tear down
    /// a panel the user has just re-opened.
    private var visibilityToken: Int = 0
    private var isHiding = false
    private var isPresenting = false
    private var hasPresentedPanel = false
    private var isMenuBarPresentation = false

    public init(viewModel: ClipStoreViewModel, queuePasteboard: NSPasteboard = .general) {
        self.queuePasteboard = queuePasteboard
        self.viewModel = viewModel
        self.relayController = PasteRelayController(
            settings: viewModel.settings,
            pasteService: viewModel.pasteService,
            monitor: viewModel.monitor,
            pasteboard: queuePasteboard
        )

        let rememberedSize = viewModel.settings.rememberedPanelSize
        self.mainPanel = FloatingGlassPanel(
            size: rememberedSize,
            cornerRadius: 18,
            resizableByCorners: true,
            glassTransparency: viewModel.settings.glassTransparency,
            onFrameChanged: nil,
            onSizeCommitted: { [weak self] newSize in
                self?.viewModel.settings.savePanelSize(newSize)
                self?.savePanelPosition(userInitiated: true)
            },
            rootView: ClipMainPanelView(viewModel: viewModel)
        )
        self.mainPanel.quickLookController = quickLookController
        self.mainPanel.onUserMoved = { [weak self] in self?.savePanelPosition(userInitiated: true) }
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitVisiblePanelToScreen() }
        }
        viewModel.settings.onGlassTransparencyChanged = { [weak self] value in
            self?.mainPanel.setGlassTransparency(value)
        }

        quickLookController.onUnhandledKeyEvent = { [weak self] event in
            guard let self else { return false }
            return self.handleLocalKeyDown(event) == nil
        }
        quickLookController.onPanelDidClose = { [weak self] in
            guard let self else { return }
            let restoreKey = self.viewModel.isPreviewOpen && self.isMainPanelVisible
            self.viewModel.isPreviewOpen = false
            self.syncPreviewEscapeIntercept()
            if restoreKey && !self.mainPanel.isKeyWindow {
                self.mainPanel.makeKey()
            }
        }

        viewModel.onRequestBatchPasteClose = { [weak self] items, separator, plainTextOnly, copyOnly in
            self?.performBatchPasteAndClose(items: items, separator: separator, plainTextOnly: plainTextOnly, copyOnly: copyOnly)
        }
        viewModel.onRequestZipPasteClose = { [weak self] item in
            self?.performZipPasteAndClose(item: item)
        }
        viewModel.onRequestSingleStepPaste = { [weak self] step in
            self?.performSingleStepPasteAndClose(step: step)
        }
        viewModel.onStartPasteQueue = { [weak self] items in
            self?.startSequentialPasteQueue(items: items)
        }
        viewModel.onPinImage = { [weak self] item in
            guard let self else { return }
            let panelAnchor = self.mainPanel.isVisible ? self.mainPanel.visualFrame : nil
            PinnedImageController.shared.pin(item: item, assetStore: self.viewModel.assetStore, anchorRect: panelAnchor)
        }
        viewModel.onShareItem = { [weak self] item in
            self?.presentSharePicker(for: item)
        }
        viewModel.onConfirmPasteQueue = { [weak self] in self?.advancePasteQueue() }
        viewModel.onStopPasteQueue = { [weak self] in self?.stopSequentialPasteQueue() }
        viewModel.onTogglePreview = { [weak self] in
            self?.togglePreview()
        }
        viewModel.onOpenInSystemPreview = { [weak self] in
            self?.openSelectedInSystemPreview()
        }
        viewModel.onRequestPanelKeyForAuth = { [weak self] in
            guard let self else { return }
            NSApp.activate()
            self.mainPanel.makeKeyAndOrderFront(nil)
        }
        viewModel.onWindowPinnedChanged = { [weak self] isPinned in
            guard let self else { return }
            self.mainPanel.collectionBehavior = FloatingGlassPanel.panelCollectionBehavior(
                isPinned: isPinned,
                joinAllSpacesTemporarily: false
            )
        }

        // Continuously track the user's active external application so paste always returns to their cursor
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastActiveApp = front
        }
        workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated {
                guard let self,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return }
                let previousApp = self.lastActiveApp
                guard self.mainPanel.isVisible && !self.isHiding else {
                    self.lastActiveApp = app
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                let visiblePID = self.topVisibleExternalAppPID(atAppKitPoint: NSEvent.mouseLocation)
                let disposition = self.spaceTransitionGuard.evaluateApplicationActivation(
                    activatedPID: app.processIdentifier,
                    activatedBundleId: app.bundleIdentifier,
                    previousActivePID: previousApp?.processIdentifier,
                    nowUptime: now,
                    currentVisibleWindowPID: visiblePID
                )
                self.lastActiveApp = app
                switch disposition {
                case .ignoreDuplicate:
                    return
                case .absorbSpaceSettleAndRestoreKeyFocus:
                    self.captureChangedSpaceTarget()
                    self.restorePanelKeyFocusIfVisible()
                    return
                case .dismissImmediately:
                    guard !self.viewModel.isWindowPinned,
                          !self.viewModel.authService.isAuthenticating,
                          !self.viewModel.isModalDialogActive,
                          !self.quickLookController.openedRecently else { return }
                    self.mainPanel.alphaValue = 0
                    self.hideAllPanels(restorePreviousApp: false, animated: false)
                }
            }
        }
        workspaceSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mainPanel.isVisible && !self.isHiding else { return }
                self.pendingReturn = nil
                let now = ProcessInfo.processInfo.systemUptime
                let visiblePID = self.topVisibleExternalAppPID(atAppKitPoint: NSEvent.mouseLocation)
                if self.spaceTransitionGuard.shouldAbsorbActiveSpaceChange(
                    nowUptime: now,
                    currentVisibleWindowPID: visiblePID
                ) {
                    if let front = NSWorkspace.shared.frontmostApplication,
                       front.bundleIdentifier != Bundle.main.bundleIdentifier {
                        self.lastActiveApp = front
                        self.captureChangedSpaceTarget()
                    }
                    self.restorePanelKeyFocusIfVisible()
                    return
                }
                guard !self.viewModel.isWindowPinned,
                      !self.viewModel.authService.isAuthenticating,
                      !self.viewModel.isModalDialogActive,
                      !self.viewModel.isPreviewOpen else { return }
                self.mainPanel.alphaValue = 0
                self.hideAllPanels(restorePreviousApp: false, animated: false)
            }
        }
        QuickSlotManager.shared.start(
            viewModel: viewModel,
            isMainPanelVisible: { [weak self] in
                self?.isMainPanelVisible ?? false
            },
            onBlindPasteSlot: { [weak self] slot in
                self?.blindPasteQuickSlot(slot)
            }
        )
    }

    isolated deinit {
        presentationTask?.cancel()
        GlobalHotkeyManager.shared.setPreviewEscapeIntercept(enabled: false)
        QuickSlotManager.shared.stop()
        removePanelActiveMonitors()
        queueTask?.cancel()
        singleStepClearTask?.cancel()
        if let workspaceActivateObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivateObserver) }
        if let workspaceSpaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceSpaceObserver) }
        if let screenParametersObserver { NotificationCenter.default.removeObserver(screenParametersObserver) }
    }

    public var isMainPanelVisible: Bool {
        mainPanel.isVisible && !isHiding
    }

    func attachNotchController(_ notch: ClipboardNotchController) {
        notch.attachRelayController(relayController)
        notch.attachWorkspace(
            viewModel: viewModel,
            isMainPanelVisible: { [weak self] in
                self?.isMainPanelVisible ?? false
            },
            onBlindPasteSlot: { [weak self] slot in
                self?.blindPasteQuickSlot(slot)
            },
            onPasteTranslatedText: { [weak self] text, sourceItem, copyOnly in
                self?.handleNotchTranslatedAction(text: text, sourceItem: sourceItem, copyOnly: copyOnly)
            },
            onResumeCapture: { [weak self] in
                self?.viewModel.resumeCapture()
            }
        )
        viewModel.isNotchIslandAvailable = notch.isNotchAvailable
        notch.onAvailabilityChanged = { [weak self] available in
            self?.viewModel.isNotchIslandAvailable = available
        }
        viewModel.onNotchTranslationChanged = { [weak notch] in
            notch?.syncInteractivePresentation()
        }
        viewModel.onNotchQuickSlotDialChanged = { [weak notch] in
            notch?.syncInteractivePresentation()
        }
        relayController.notchHostAvailable = { [weak notch] in
            notch?.isNotchAvailable == true
        }
        relayController.onNotchRelayStateChanged = { [weak notch] in
            notch?.syncRelayPresentation()
        }
    }

    private func handleNotchTranslatedAction(text: String, sourceItem: ClipItem, copyOnly: Bool) {
        viewModel.translatingItemId = nil
        if isMainPanelVisible {
            viewModel.dispatchSynthesizedPlainText(text, sourceItem: sourceItem, copyOnly: copyOnly, haptic: .levelChange)
            return
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let previous = queuePasteboard.changeCount
        let changeCount = viewModel.pasteService.writePlainText(clean, sensitive: false, to: queuePasteboard)
        guard changeCount != previous else { return }
        viewModel.monitor.suppressNextChange(changeCount: changeCount)
        HapticService.levelChange()
        if copyOnly {
            viewModel.onClipboardNotice?(ClipboardNotice(kind: .copySuccess, count: 1, detail: "已复制译文"))
        } else {
            let front = NSWorkspace.shared.frontmostApplication
            let target = (front?.bundleIdentifier == Bundle.main.bundleIdentifier) ? lastActiveApp : front
            submitBackgroundPaste(into: target, success: "已粘贴译文")
        }
    }

    public func applyRememberedPanelSize() {
        let size = viewModel.settings.rememberedPanelSize
        var frame = mainPanel.visualFrame
        let topY = frame.maxY
        frame.size = size
        frame.origin.y = topY - size.height
        if let screen = screenForPanel() {
            frame = WindowAnchorCalculator.constrainPanelFrame(frame, visibleFrame: screen.visibleFrame)
        }
        mainPanel.setVisualFrame(frame, display: true)
    }

    public func toggleMainPanel(menuBarAnchor: CGRect? = nil) {
        if isPresenting || (mainPanel.isVisible && !isHiding && !viewModel.isWindowPinned) {
            hideAllPanels(restorePreviousApp: true, animated: true)
        } else {
            showMainPanelAtCursor(menuBarAnchor: menuBarAnchor)
        }
    }

    public func showMainPanelAtCursor(menuBarAnchor: CGRect? = nil) {
        presentationTask?.cancel()
        pendingReturn = nil
        QuickSlotManager.shared.refreshTapPermissionState()
        relayController.dismiss(clearSensitiveIfOwned: true)
        let pinnedAlreadyVisible = viewModel.isWindowPinned && mainPanel.isVisible && !isHiding
        viewModel.pasteService.cancelPendingPaste()
        visibilityToken &+= 1
        let token = visibilityToken
        isHiding = false

        let mouse = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        let front = NSWorkspace.shared.frontmostApplication
        let externalFront = (front?.bundleIdentifier != Bundle.main.bundleIdentifier) ? front : nil
        let visiblePID = topVisibleExternalAppPID(atAppKitPoint: mouse)
        let transition = spaceTransitionGuard.recordPanelOpened(
            uptime: now,
            frontmostPID: externalFront?.processIdentifier,
            visibleWindowPID: visiblePID
        )

        if let targetPID = transition.effectiveTargetPID,
           let targetApp = NSRunningApplication(processIdentifier: targetPID),
           targetApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastActiveApp = targetApp
        } else if let externalFront {
            lastActiveApp = externalFront
        }
        // Capture before either the main panel or its search field takes the keyboard.
        capturePanelTarget()

        mainPanel.collectionBehavior = FloatingGlassPanel.panelCollectionBehavior(
            isPinned: viewModel.isWindowPinned,
            joinAllSpacesTemporarily: transition.needsTemporaryJoinAllSpaces
        )

        // A pinned panel is a persistent workspace: summoning it refreshes the
        // paste target but must not reset its query, selection, size, or position.
        if pinnedAlreadyVisible {
            presentationTask = Task { @MainActor [weak self, target = panelPasteTarget] in
                await target?.finishCaptureBeforePresentation()
                guard let self, !Task.isCancelled, self.visibilityToken == token,
                      self.isMainPanelVisible, self.panelPasteTarget === target else { return }
                self.mainPanel.makeKeyAndOrderFront(nil)
            }
            return
        }
        isPresenting = true

        // Restore pre-paste search/group/selection if the previous paste was interrupted;
        // otherwise open in a 100% clean, reset state BEFORE mounting SwiftUI.
        if let interruptedSnapshot = pendingInterruptedSnapshot {
            pendingInterruptedSnapshot = nil
            viewModel.restoreSessionSnapshot(interruptedSnapshot)
            if let notice = pendingInterruptedNotice {
                pendingInterruptedNotice = nil
                viewModel.reportPasteIssue(notice, notify: false)
            }
        } else {
            pendingInterruptedNotice = nil
            viewModel.resetToCleanInitialState()
        }
        let anchorPoint = menuBarAnchor.map { CGPoint(x: $0.midX, y: $0.midY) } ?? mouse
        let pointerScreen = NSScreen.screens.first(where: { NSMouseInRect(anchorPoint, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let savedPosition = viewModel.settings.savedPanelPosition
        let keepPinnedFrame = viewModel.isWindowPinned && hasPresentedPanel
        let restorePosition = menuBarAnchor == nil && viewModel.settings.panelPositionMode == .lastPosition
        isMenuBarPresentation = menuBarAnchor != nil && !keepPinnedFrame
        let screen: NSScreen?
        if keepPinnedFrame {
            screen = screenForPanel() ?? pointerScreen
        } else if restorePosition, let savedPosition {
            screen = NSScreen.screens.first { $0.panelPositionID == savedPosition.screenID } ?? pointerScreen
        } else {
            screen = pointerScreen
        }
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = WindowAnchorCalculator.fittedPanelSize(viewModel.settings.rememberedPanelSize, visibleFrame: visibleFrame)
        let oldFrame = mainPanel.visualFrame
        let caretAnchorRect = (menuBarAnchor == nil && !keepPinnedFrame && viewModel.settings.panelPositionMode == .caret
                               && viewModel.pasteService.access.warning == nil)
            ? CaretAnchorLocator.locateCaretScreenRect(in: lastActiveApp?.processIdentifier)
            : nil

        // Lay out the real list at its final width while hidden. A single main-loop
        // turn lets SwiftUI install the first-row marker; no polling or image load
        // is required and no geometry change after presentation can reposition it.
        mainPanel.alphaValue = 0
        mainPanel.setVisualFrame(CGRect(origin: oldFrame.origin, size: size), display: false)
        mainPanel.mountContentIfNeeded()
        mainPanel.contentView?.layoutSubtreeIfNeeded()

        presentationTask = Task { @MainActor [weak self, target = panelPasteTarget] in
            await target?.finishCaptureBeforePresentation()
            guard let self, !Task.isCancelled, self.visibilityToken == token,
                  self.isPresenting, !self.isHiding else { return }
            self.mainPanel.contentView?.layoutSubtreeIfNeeded()
            let frame: CGRect
            if keepPinnedFrame {
                frame = WindowAnchorCalculator.constrainPanelFrame(
                    CGRect(x: oldFrame.minX, y: oldFrame.maxY - size.height, width: size.width, height: size.height),
                    visibleFrame: visibleFrame)
            } else if let menuBarAnchor {
                frame = WindowAnchorCalculator.menuBarPanelFrame(anchor: menuBarAnchor, panelSize: size, visibleFrame: visibleFrame)
            } else if restorePosition, let savedPosition {
                frame = savedPosition.frame(size: size, visibleFrame: visibleFrame)
            } else {
                let headerHeight = ClipMetric.headerTopInset + ClipMetric.headerHeight + ClipMetric.groupBarHeight + ClipMetric.listVerticalInset
                let fallbackRowCenter = headerHeight + ClipCardRowView.minimumRowHeight(
                    density: self.viewModel.settings.cardDensity,
                    isImage: self.viewModel.filteredItems.first?.contentType == .image) / 2
                let targetAnchorPoint: CGPoint = {
                    if let caretRect = caretAnchorRect {
                        return CGPoint(x: caretRect.maxX, y: caretRect.minY)
                    }
                    return mouse
                }()
                let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(targetAnchorPoint) }) ?? screen
                let targetVisibleFrame = targetScreen?.visibleFrame ?? visibleFrame
                let origin = WindowAnchorCalculator.computeMainPanelOrigin(
                    mouseLocation: targetAnchorPoint, panelSize: size, visibleFrame: targetVisibleFrame,
                    firstRowCenterFromTop: self.mainPanel.firstRowCenterFromTop() ?? fallbackRowCenter)
                frame = CGRect(origin: origin, size: size)
            }
            self.mainPanel.setVisualFrame(frame, display: true)
            self.isPresenting = false
            self.hasPresentedPanel = true
            self.installPanelActiveMonitors()
            // Nonactivating NSPanel preserves the external application's insertion point.
            self.mainPanel.makeKeyAndOrderFront(nil)
            self.viewModel.isSearchFocusedDesired = true
            self.viewModel.searchFocusToken &+= 1
            self.savePanelPosition()
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            self.applyEntranceTransform(reduceMotion: reduceMotion)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduceMotion ? 0 : ClipMotion.entranceDuration
                ctx.timingFunction = reduceMotion
                    ? CAMediaTimingFunction(name: .linear)
                    : ClipMotion.heroTimingFunction()
                self.mainPanel.animator().alphaValue = 1
            }, completionHandler: nil)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.visibilityToken == token, self.isMainPanelVisible,
                      self.viewModel.isSearchFocusedDesired else { return }
                self.viewModel.searchFocusToken &+= 1
                if self.viewModel.pasteFailureNotice != nil { self.viewModel.revealNextUnavailablePasteItem() }
                if let searchField = self.findEditableTextField(in: self.mainPanel.contentView) {
                    if !(self.mainPanel.firstResponder is NSTextView) {
                        self.mainPanel.makeFirstResponder(searchField)
                    }
                    self.styleNeutralSearchFieldEditor(searchField)
                }
            }
        }
    }

    /// A pure opacity cross-fade carries no spatial information, so the panel reads
    /// as "something switched on" instead of "a window arrived". Scaling from 96.5%
    /// while rising 10pt gives the eye a direction and a resting place.
    ///
    /// Layer transforms ignore NSView implicit animation, so the motion is an explicit
    /// `CABasicAnimation`; the window's alpha stays on `NSAnimationContext` because
    /// `alphaValue` is a window property, not a layer one.
    private func applyEntranceTransform(reduceMotion: Bool) {
        guard !reduceMotion else { return }
        guard let host = mainPanel.contentView else { return }
        host.wantsLayer = true
        guard let layer = host.layer else { return }

        let from = CATransform3DConcat(
            CATransform3DMakeScale(0.965, 0.965, 1),
            CATransform3DMakeTranslation(0, -10, 0)
        )

        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: from)
        animation.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        animation.duration = ClipMotion.entranceDuration
        animation.timingFunction = ClipMotion.heroTimingFunction()
        animation.fillMode = .backwards
        layer.transform = CATransform3DIdentity
        layer.add(animation, forKey: "clipkit.entrance")
    }

    private func screenForPanel() -> NSScreen? {
        let frame = mainPanel.visualFrame
        return NSScreen.screens.max { lhs, rhs in
            let left = lhs.visibleFrame.intersection(frame)
            let right = rhs.visibleFrame.intersection(frame)
            let leftArea = left.isNull ? 0 : left.width * left.height
            let rightArea = right.isNull ? 0 : right.width * right.height
            if leftArea != rightArea { return leftArea < rightArea }
            let leftDistance = pow(lhs.visibleFrame.midX - frame.midX, 2) + pow(lhs.visibleFrame.midY - frame.midY, 2)
            let rightDistance = pow(rhs.visibleFrame.midX - frame.midX, 2) + pow(rhs.visibleFrame.midY - frame.midY, 2)
            return leftDistance > rightDistance
        }
    }

    private func savePanelPosition(userInitiated: Bool = false) {
        guard hasPresentedPanel, mainPanel.isVisible, !isHiding, let screen = screenForPanel() else { return }
        // A menu-bar invocation is temporary; only an explicit drag/resize should
        // replace the user's remembered workspace location with that position.
        if userInitiated { isMenuBarPresentation = false }
        guard !isMenuBarPresentation else { return }
        let position = SavedPanelPosition(screenID: screen.panelPositionID, frame: mainPanel.visualFrame, visibleFrame: screen.visibleFrame)
        if viewModel.settings.savedPanelPosition != position { viewModel.settings.savedPanelPosition = position }
    }

    private func fitVisiblePanelToScreen() {
        guard mainPanel.isVisible, !isHiding, let screen = screenForPanel() else { return }
        var frame = mainPanel.visualFrame
        let size = WindowAnchorCalculator.fittedPanelSize(viewModel.settings.rememberedPanelSize, visibleFrame: screen.visibleFrame)
        frame.origin.y = frame.maxY - size.height
        frame.size = size
        let fitted = WindowAnchorCalculator.constrainPanelFrame(frame, visibleFrame: screen.visibleFrame)
        if fitted != mainPanel.visualFrame { mainPanel.setVisualFrame(fitted, display: true) }
    }

    private func findEditableTextField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let tf = view as? NSTextField, tf.isEditable, !tf.isHidden {
            return tf
        }
        for sub in view.subviews {
            if let found = findEditableTextField(in: sub) {
                return found
            }
        }
        return nil
    }

    private func styleNeutralSearchFieldEditor(_ searchField: NSTextField) {
        searchField.isAutomaticTextCompletionEnabled = false
        let caretColor = NSColor.secondaryLabelColor
        if let editor = searchField.currentEditor() as? NSTextView {
            editor.insertionPointColor = caretColor
            editor.selectedTextAttributes = [
                .backgroundColor: NSColor.labelColor.withAlphaComponent(0.14)
            ]
            editor.isAutomaticTextCompletionEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
            editor.isGrammarCheckingEnabled = false
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
        }
        applyInsertionIndicatorColor(caretColor, in: searchField)
    }

    private func applyInsertionIndicatorColor(_ color: NSColor, in view: NSView) {
        if let indicator = view as? NSTextInsertionIndicator {
            indicator.color = color
        }
        for sub in view.subviews {
            applyInsertionIndicatorColor(color, in: sub)
        }
    }

    private func captureChangedSpaceTarget() {
        guard panelPasteTarget?.app.processIdentifier != lastActiveApp?.processIdentifier else { return }
        capturePanelTarget()
    }

    private func capturePanelTarget() {
        viewModel.pasteService.access.pickerWillOpen(for: lastActiveApp)
        panelPasteTarget = lastActiveApp.map(PasteTargetWitness.init(app:))
    }

    private func restorePanelKeyFocusIfVisible() {
        let applyFocus: @MainActor () -> Void = { [weak self] in
            guard let self, self.mainPanel.isVisible, !self.isHiding else { return }
            self.mainPanel.makeKeyAndOrderFront(nil)
            if self.viewModel.isSearchFocusedDesired {
                self.viewModel.searchFocusToken &+= 1
                if let searchField = self.findEditableTextField(in: self.mainPanel.contentView) {
                    if !(self.mainPanel.firstResponder is NSTextView) {
                        self.mainPanel.makeFirstResponder(searchField)
                    }
                    self.styleNeutralSearchFieldEditor(searchField)
                }
            }
        }
        applyFocus()
        DispatchQueue.main.async {
            applyFocus()
        }
    }

    private func topVisibleExternalAppPID(atAppKitPoint appKitPoint: NSPoint) -> pid_t? {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return nil }
        let cgPoint = CGPoint(x: appKitPoint.x, y: primaryHeight - appKitPoint.y)
        let activeScreen = screens.first(where: { NSMouseInRect(appKitPoint, $0.frame, false) })
            ?? NSScreen.main
            ?? screens.first
        let cgScreenRect: CGRect? = activeScreen.map { screen in
            CGRect(
                x: screen.frame.origin.x,
                y: primaryHeight - screen.frame.maxY,
                width: screen.frame.width,
                height: screen.frame.height
            )
        }

        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let selfBundleId = Bundle.main.bundleIdentifier
        var screenFallbackPID: pid_t? = nil

        for info in windowList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            guard let rawPID = info[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let ownerPID = pid_t(rawPID.int32Value)
            guard ownerPID != selfPID else { continue }
            if let app = NSRunningApplication(processIdentifier: ownerPID),
               app.bundleIdentifier == selfBundleId {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 80, bounds.height >= 80 else { continue }

            if bounds.contains(cgPoint) {
                return ownerPID
            }
            if screenFallbackPID == nil,
               let cgScreenRect,
               bounds.intersects(cgScreenRect) {
                screenFallbackPID = ownerPID
            }
        }

        return screenFallbackPID
    }

    public func hideAllPanels(restorePreviousApp: Bool, animated: Bool = false) {
        presentationTask?.cancel()
        presentationTask = nil
        pendingReturn = nil
        panelPasteTarget = nil
        savePanelPosition()
        isPresenting = false
        spaceTransitionGuard.reset()
        viewModel.cancelPendingSelectionActions()
        if viewModel.authService.isAuthenticating {
            viewModel.authService.cancel()
        }
        closePreview(restorePanelFocus: false)
        removePanelActiveMonitors()
        viewModel.isSearchFocusedDesired = false
        mainPanel.makeFirstResponder(nil)

        visibilityToken &+= 1
        let token = visibilityToken
        isHiding = true

        let finish: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.visibilityToken == token else { return }
            self.isHiding = false
            self.mainPanel.orderOut(nil)
            self.mainPanel.unmountContent()
            self.viewModel.releaseUICaches()
            malloc_zone_pressure_relief(nil, 0)
            self.viewModel.resetToCleanInitialState()
            self.viewModel.isSearchFocusedDesired = false
            if restorePreviousApp, let targetApp = self.lastActiveApp {
                NSApp.yieldActivation(to: targetApp)
                targetApp.activate()
            }
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated, mainPanel.isVisible, !reduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = ClipMotion.exitDuration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                mainPanel.animator().alphaValue = 0
            } completionHandler: {
                MainActor.assumeIsolated { finish() }
            }
        } else {
            finish()
        }
    }

    public func togglePreview() {
        if quickLookController.isVisible {
            closePreview()
        } else {
            openPreview()
        }
    }

    public func openPreview() {
        let targets = viewModel.isMultiSelecting
            ? viewModel.orderedSelectedItems()
            : (viewModel.selectedItem.map { [$0] } ?? [])
        guard !targets.isEmpty else { return }
        viewModel.isPreviewOpen = true
        quickLookController.open(for: targets, assetStore: viewModel.assetStore, hostWindow: mainPanel)
        syncPreviewEscapeIntercept()
    }

    public func closePreview(restorePanelFocus: Bool = true) {
        if !restorePanelFocus { viewModel.isPreviewOpen = false }
        GlobalHotkeyManager.shared.setPreviewEscapeIntercept(enabled: false)
        quickLookController.close()
        viewModel.isPreviewOpen = false
    }

    /// Opens the selected item(s) directly in macOS Preview.app (for images/PDFs)
    /// or the default macOS application (for Office/video/text files).
    public func openSelectedInSystemPreview() {
        let targets = viewModel.isMultiSelecting
            ? viewModel.orderedSelectedItems()
            : (viewModel.selectedItem.map { [$0] } ?? [])
        guard !targets.isEmpty else { return }

        let previewAppURL = URL(fileURLWithPath: "/System/Applications/Preview.app")
        let hasPreviewApp = FileManager.default.fileExists(atPath: previewAppURL.path)
        let exportRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipKitSystemPreview", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: exportRoot, withIntermediateDirectories: true)

        var previewAppURLs: [URL] = []
        var defaultAppURLs: [URL] = []
        let previewFriendlyExts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "bmp", "webp", "pdf"]

        for item in targets {
            let baseName = NativeQuickLookController.sanitizedFilenameBase(
                item.title?.isEmpty == false ? item.title! : (item.sourceAppName ?? item.contentType.displayName),
                fallback: "ClipKit内容"
            )
            let shortId = String(item.id.uuidString.prefix(6))
            switch item.contentType {
            case .image:
                if let sha = item.assetSha256 {
                    let ext = item.assetExt ?? "png"
                    let src = viewModel.assetStore.assetURL(sha256: sha, ext: ext)
                    if FileManager.default.fileExists(atPath: src.path) {
                        let dst = exportRoot.appendingPathComponent("\(baseName)-\(shortId).\(ext)")
                        if (try? FileManager.default.copyItem(at: src, to: dst)) != nil {
                            previewAppURLs.append(dst)
                        }
                    }
                }
            case .file:
                for url in viewModel.assetStore.resolvedFileURLs(for: item) where FileManager.default.fileExists(atPath: url.path) {
                    if previewFriendlyExts.contains(url.pathExtension.lowercased()) {
                        previewAppURLs.append(url)
                    } else {
                        defaultAppURLs.append(url)
                    }
                }
            case .rtf:
                if let rf = item.richDataFilename, let data = viewModel.assetStore.loadRichData(filename: rf) {
                    let dst = exportRoot.appendingPathComponent("\(baseName)-\(shortId).rtf")
                    if (try? data.write(to: dst, options: .atomic)) != nil {
                        defaultAppURLs.append(dst)
                    }
                }
            case .text, .html, .url, .color:
                let dst = exportRoot.appendingPathComponent("\(baseName)-\(shortId).txt")
                if let data = item.plainText.data(using: .utf8),
                   (try? data.write(to: dst, options: .atomic)) != nil {
                    defaultAppURLs.append(dst)
                }
            }
        }

        guard !previewAppURLs.isEmpty || !defaultAppURLs.isEmpty else {
            viewModel.showToast("当前条目没有可打开的原始内容")
            return
        }

        if !viewModel.isWindowPinned {
            hideAllPanels(restorePreviousApp: false, animated: true)
        } else {
            closePreview()
        }

        if !previewAppURLs.isEmpty {
            if hasPreviewApp {
                NSWorkspace.shared.open(previewAppURLs, withApplicationAt: previewAppURL, configuration: NSWorkspace.OpenConfiguration())
            } else {
                for url in previewAppURLs { NSWorkspace.shared.open(url) }
            }
        }
        for url in defaultAppURLs {
            NSWorkspace.shared.open(url)
        }
    }

    public func syncPreviewEscapeIntercept() {
        let shouldIntercept = mainPanel.isVisible
            && viewModel.isPreviewOpen
            && quickLookController.isVisible
            && (mainPanel.isKeyWindow || mainPanel.isMainWindow || quickLookController.isKeyWindow || quickLookController.isSessionActive)
        if shouldIntercept {
            GlobalHotkeyManager.shared.setPreviewEscapeIntercept(enabled: true) { [weak self] in
                _ = self?.handleEscapeKeyAction()
            }
        } else {
            GlobalHotkeyManager.shared.setPreviewEscapeIntercept(enabled: false)
        }
    }

    @discardableResult
    public func handleEscapeKeyAction() -> Bool {
        pendingReturn = nil
        guard mainPanel.isVisible else { return false }

        if viewModel.authService.isAuthenticating {
            viewModel.authService.cancel()
            return true
        }

        if viewModel.translatingItemId != nil {
            viewModel.translatingItemId = nil
            restorePanelKeyFocusIfVisible()
            return true
        }

        if viewModel.editingTitleItemId != nil {
            viewModel.editingTitleItemId = nil
            restorePanelKeyFocusIfVisible()
            return true
        }

        if viewModel.editingContentItemId != nil {
            viewModel.editingContentItemId = nil
            restorePanelKeyFocusIfVisible()
            return true
        }

        if viewModel.inspectingItemId != nil {
            viewModel.inspectingItemId = nil
            restorePanelKeyFocusIfVisible()
            return true
        }

        if viewModel.showBatchSelectionPopover {
            viewModel.showBatchSelectionPopover = false
            restorePanelKeyFocusIfVisible()
            return true
        }

        if viewModel.showGroupPickerPopover {
            viewModel.showGroupPickerPopover = false
            restorePanelKeyFocusIfVisible()
            return true
        }

        if quickLookController.isVisible || viewModel.isPreviewOpen {
            lastPreviewEscapeClosedUptime = ProcessInfo.processInfo.systemUptime
            closePreview()
            mainPanel.makeKeyAndOrderFront(nil)
            return true
        }

        // Guard against duplicate Escape delivery within 80ms of closing Quick Look preview
        if ProcessInfo.processInfo.systemUptime - lastPreviewEscapeClosedUptime < 0.08 {
            return true
        }

        if viewModel.isMultiSelecting {
            viewModel.deselectToSingle()
            return true
        }

        if !viewModel.searchText.isEmpty {
            viewModel.searchText = ""
            return true
        }

        if viewModel.hasActiveStructuredFilter {
            viewModel.resetStructuredFilters()
            return true
        }

        hideAllPanels(restorePreviousApp: true, animated: true)
        return true
    }

    private func refreshPreviewIfOpen() {
        guard quickLookController.isVisible else { return }
        let targets = viewModel.selectedItem.map { [$0] } ?? []
        quickLookController.refreshIfVisible(for: targets, assetStore: viewModel.assetStore)
    }

    private func releasePanelForPaste(copyOnly: Bool = false) {
        pendingReturn = nil
        viewModel.isSearchFocusedDesired = false
        mainPanel.makeFirstResponder(nil)
        if viewModel.isWindowPinned {
            closePreview(restorePanelFocus: false)
            // The next interaction with a pinned panel starts a new paste.
            panelPasteTarget = nil
        }
        mainPanel.resignKey()
        if !viewModel.isWindowPinned { hideAllPanels(restorePreviousApp: copyOnly) }
    }

    // Check before releasing the keyboard or changing clipboard ownership.
    // The user can still choose Option-Return without granting access.
    private func canAutoPasteFromPanel() -> Bool {
        viewModel.pasteService.access.check(for: panelPasteTarget?.app ?? lastActiveApp)
    }

    private func performZipPasteAndClose(item: ClipItem) {
        guard viewModel.zippingItemId == nil, canAutoPasteFromPanel() else { return }
        let target = panelPasteTarget
        let token = visibilityToken
        viewModel.zippingItemId = item.id

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let zipURL = try await self.viewModel.pasteService.createFolderZip(for: item)
                self.viewModel.zippingItemId = nil
                guard self.visibilityToken == token, self.panelPasteTarget === target,
                      self.canAutoPasteFromPanel() else { return }
                self.releasePanelForPaste()

                let submitted = self.viewModel.pasteService.publishZipAndPaste(
                    zipURL: zipURL,
                    into: target?.app,
                    monitor: self.viewModel.monitor,
                    target: target,
                    onInterruption: { [weak self] message in
                        self?.viewModel.showToast(message)
                    }
                )
                if !submitted {
                    self.viewModel.showToast("已压缩为 \(zipURL.lastPathComponent) 并复制到剪贴板，可按 ⌘V 粘贴")
                }
            } catch {
                self.viewModel.zippingItemId = nil
                self.viewModel.showToast(error.localizedDescription)
            }
        }
    }

    public func stopRelay() {
        singleStepClearTask?.cancel()
        singleStepClearTask = nil
        relayController.dismiss(clearSensitiveIfOwned: true)
    }

    private func performSingleStepPasteAndClose(step: ClipFollowUpStep) {
        guard canAutoPasteFromPanel() else { return }
        viewModel.cancelPendingSelectionActions()
        stopSequentialPasteQueue()
        relayController.dismiss(clearSensitiveIfOwned: true)
        singleStepClearTask?.cancel()
        singleStepClearTask = nil

        let target = panelPasteTarget
        releasePanelForPaste()

        let previousChangeCount = queuePasteboard.changeCount
        let changeCount = viewModel.pasteService.writePlainText(
            step.text,
            sensitive: step.isSensitive,
            to: queuePasteboard
        )
        guard changeCount != previousChangeCount else {
            viewModel.showToast("无法准备粘贴内容")
            return
        }
        viewModel.monitor.suppressNextChange(changeCount: changeCount)
        let clearsSensitive = step.isSensitive && viewModel.settings.relayAutoClearSensitive
        let started = viewModel.pasteService.submitAutoPaste(into: target?.app, target: target) { [weak self] result in
            self?.viewModel.pasteService.onBatchStateChange?(
                result.state(count: 1, attachments: false, clearsSensitive: clearsSensitive)
            )
        }
        if !started {
            viewModel.pasteService.onBatchStateChange?(.copied(1, false))
        }
        if clearsSensitive {
            singleStepClearTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                _ = self.viewModel.pasteService.clearPasteboardIfOwned(
                    expectedChangeCount: changeCount,
                    monitor: self.viewModel.monitor,
                    on: self.queuePasteboard
                )
            }
        }
    }

    private func performBatchPasteAndClose(
        items: [ClipItem],
        separator: BatchJoinSeparator,
        plainTextOnly: Bool,
        copyOnly: Bool
    ) {
        guard !items.isEmpty, copyOnly || canAutoPasteFromPanel() else { return }
        viewModel.cancelPendingSelectionActions()
        stopSequentialPasteQueue()
        relayController.dismiss(clearSensitiveIfOwned: true)
        singleStepClearTask?.cancel()
        singleStepClearTask = nil
        pendingInterruptedSnapshot = nil
        pendingInterruptedNotice = nil
        let target = panelPasteTarget
        viewModel.beginPasteAttempt(items: items)

        // Validate single-item originals BEFORE hiding/resetting the panel.
        if items.count == 1, let single = items.first,
           !viewModel.pasteService.canWriteSingleItem(single, plainTextOnly: plainTextOnly) {
            let issues = viewModel.pasteService.unavailableItems([single], plainTextOnly: plainTextOnly)
            viewModel.reportUnavailablePasteItems(issues.isEmpty
                ? [PasteItemIssue(itemID: single.id, reasons: ["原始内容不可用，请重新复制"])] : issues)
            viewModel.revealNextUnavailablePasteItem()
            return
        }

        let prePasteSnapshot = viewModel.captureSessionSnapshot()
        let shouldHidePanel = !viewModel.isWindowPinned
        let cursorAnchor = NSEvent.mouseLocation
        releasePanelForPaste(copyOnly: copyOnly)

        if items.count == 1, let single = items.first, single.hasFollowUpSteps, !copyOnly {
            let previous = NSPasteboard.general.changeCount
            let changeCount = viewModel.pasteService.writeToPasteboard(item: single, plainTextOnly: plainTextOnly)
            guard changeCount != previous else {
                let issues = viewModel.pasteService.unavailableItems([single], plainTextOnly: plainTextOnly)
                viewModel.pasteService.onBatchStateChange?(.unavailable(issues.isEmpty
                    ? [PasteItemIssue(itemID: single.id, reasons: ["无法读取原始内容，请重新复制"])] : issues))
                return
            }
            viewModel.pasteService.onBatchStateChange?(.validated([single.id]))
            viewModel.monitor.suppressNextChange(changeCount: changeCount)
            let hasAttachment = single.contentType == .image || single.contentType == .file
            let started = viewModel.pasteService.submitAutoPaste(into: target?.app, target: target) { [weak self] result in
                guard let self else { return }
                self.viewModel.pasteService.onBatchStateChange?(result.state(count: 1, attachments: hasAttachment))
                guard result != .interrupted else { return }
                self.relayController.startRelay(
                    for: single,
                    step1Completed: result == .submitted,
                    step1ChangeCount: changeCount,
                    anchorPoint: cursorAnchor
                )
            }
            if !started {
                viewModel.pasteService.onBatchStateChange?(.copied(1, hasAttachment))
                relayController.startRelay(
                    for: single,
                    step1Completed: false,
                    step1ChangeCount: changeCount,
                    anchorPoint: cursorAnchor
                )
            }
            return
        }

        _ = viewModel.pasteService.pasteBatch(
            items: items, separator: separator, plainTextOnly: plainTextOnly, copyOnly: copyOnly,
            into: target?.app, monitor: viewModel.monitor, target: target,
            onInterruption: { [weak self] _, detail in
                guard let self else { return }
                // Report in place and in the status menu; never reopen a panel
                // or steal the editor's focus. Preserve search/group/selection
                // so the next manual open resumes right where the user left off.
                let notice = self.viewModel.pasteFailureNotice ?? detail
                if shouldHidePanel && !self.mainPanel.isVisible {
                    self.pendingInterruptedSnapshot = prePasteSnapshot
                    self.pendingInterruptedNotice = notice
                }
                if self.viewModel.pasteFailureNotice == nil { self.viewModel.reportPasteIssue(notice) }
                if self.mainPanel.isVisible && !self.isHiding { self.viewModel.revealNextUnavailablePasteItem() }
            }
        )
    }

    /// Unified sequential queue: hands off multi-selected items directly to `PasteRelayController`
    /// so user can repeatedly press native `⌘V` (`⇧⌘V` skip, `Esc×2` cancel) with Notch / HUD progress.
    private func startSequentialPasteQueue(items: [ClipItem]) {
        guard !items.isEmpty else { return }
        viewModel.pasteService.cancelPendingPaste()
        stopSequentialPasteQueue()
        viewModel.beginPasteAttempt(items: items)
        let target = lastActiveApp
        let anchor = mainPanel.isVisible ? CGPoint(x: mainPanel.visualFrame.midX, y: mainPanel.visualFrame.maxY) : NSEvent.mouseLocation
        releasePanelForPaste(copyOnly: true)
        if viewModel.isWindowPinned { target?.activate() }
        relayController.startItemQueue(items: items, anchorPoint: anchor)
    }

    private func prepareQueueItem(_ item: ClipItem) {
        guard let publication = viewModel.pasteService.writeReadTrackedItem(item, to: queuePasteboard) else {
            let snapshot = queueSessionSnapshot
            let position = queuePosition
            stopSequentialPasteQueue()
            let detail = "第 \(position) 项无法准备，逐项粘贴已停止"
            if !mainPanel.isVisible {
                pendingInterruptedSnapshot = snapshot
                pendingInterruptedNotice = detail
            }
            let issues = viewModel.pasteService.unavailableItems([item])
            viewModel.reportUnavailablePasteItems(issues.isEmpty
                ? [PasteItemIssue(itemID: item.id, reasons: ["无法准备原始内容，请重新复制"])] : issues, detail: detail)
            return
        }
        queueCurrentItem = item
        viewModel.clearPasteItemIssues(for: [item.id])
        viewModel.onClipboardNotice?(ClipboardNotice(kind: .copySuccess, detail: "逐项内容已准备好"))
        queuePublication = publication
        viewModel.monitor.suppressNextChange(changeCount: publication.changeCount)
        viewModel.pasteQueueBadge = "\(queuePosition)/\(queueTotal)"
        viewModel.pasteQueueProgress = "已准备第 \(queuePosition)/\(queueTotal) 项 · ⌘V 粘贴；菜单栏可准备下一项"
    }

    private func advancePasteQueue() {
        guard let publication = queuePublication else { return }
        guard queuePasteboard.changeCount == publication.changeCount else {
            stopSequentialPasteQueue()
            viewModel.showToast("剪贴板已更改，逐项队列已停止")
            return
        }
        queueTask?.cancel()
        queueTask = nil
        // Invalidates a pending observation before it can advance a second time.
        pasteQueueGeneration &+= 1
        guard !viewModel.pasteQueue.isEmpty else {
            stopSequentialPasteQueue()
            viewModel.showToast("逐项粘贴已结束")
            return
        }
        let next = viewModel.pasteQueue.removeFirst()
        queuePosition += 1
        prepareQueueItem(next)
    }

    private func stopSequentialPasteQueue() {
        pasteQueueGeneration &+= 1
        queueTask?.cancel()
        queueTask = nil
        viewModel.pasteQueue = []
        viewModel.pasteQueueBadge = nil
        viewModel.pasteQueueProgress = nil
        queuePublication = nil
        queueCurrentItem = nil
        queueSessionSnapshot = nil
    }

    private func installPanelActiveMonitors() {
        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                guard let self, self.isMainPanelVisible else { return event }
                if event.type == .keyUp { return self.handleReturnRelease(event) }
                if self.viewModel.isWindowPinned, self.panelPasteTarget == nil, event.window == self.mainPanel {
                    self.capturePanelTarget()
                }
                if event.type == .keyDown {
                    if !event.isARepeat { self.pendingReturn = nil }
                    return self.handleLocalKeyDown(event)
                }
                self.pendingReturn = nil
                return event
            }
        }

        if localScrollMonitor == nil {
            localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handleLocalScrollWheel(event)
            }
        }

        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isMainPanelVisible,
                          !self.viewModel.isModalDialogActive,
                          !self.viewModel.authService.isAuthenticating else { return }
                    let mouse = NSEvent.mouseLocation
                    let inMain = self.mainPanel.visualFrame.contains(mouse)
                    let inQuickLook = self.quickLookController.currentPanelFrame?.contains(mouse) ?? false
                    if !inMain && !inQuickLook {
                        self.pendingReturn = nil
                        if self.viewModel.isWindowPinned {
                            // The next click back into the panel can target another
                            // field even if the application did not change.
                            self.panelPasteTarget = nil
                            self.viewModel.cancelPendingSelectionActions()
                            return
                        }
                        self.hideAllPanels(restorePreviousApp: false, animated: true)
                    }
                }
            }
        }

        if windowKeyObservers.isEmpty {
            let keyNotificationNames: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification
            ]
            windowKeyObservers = keyNotificationNames.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    if name == NSWindow.didResignKeyNotification {
                        MainActor.assumeIsolated { self?.pendingReturn = nil }
                    }
                    DispatchQueue.main.async { [weak self] in
                        self?.syncPreviewEscapeIntercept()
                    }
                }
            }
        }
    }

    private func removePanelActiveMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localScrollMonitor {
            NSEvent.removeMonitor(localScrollMonitor)
            self.localScrollMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if !windowKeyObservers.isEmpty {
            for observer in windowKeyObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            windowKeyObservers.removeAll()
        }
    }

    // Consume the down event and all its repeats in ClipKit. Only hand the
    // keyboard back after the matching Return / keypad Enter has been released.
    private func handleReturnRelease(_ event: NSEvent) -> NSEvent? {
        guard let pendingReturn, pendingReturn.keyCode == event.keyCode else { return event }
        self.pendingReturn = nil
        guard mainPanel.isKeyWindow || quickLookController.isKeyWindow else { return nil }
        let flags = pendingReturn.flags
        if flags.contains([.command, .shift]) {
            if queueCurrentItem != nil { advancePasteQueue() }
            else { viewModel.startSequentialPasteQueue() }
        } else {
            viewModel.pasteSelectedItems(plainTextOnly: flags.contains(.shift), copyOnly: flags.contains(.option))
        }
        return nil
    }

    private func handleLocalKeyDown(_ event: NSEvent) -> NSEvent? {
        guard mainPanel.isVisible else { return event }
        let isQuickLookWin = quickLookController.isQuickLookWindow(event.window)
        guard event.window == mainPanel || isQuickLookWin || (event.window == nil && quickLookController.isVisible) else { return event }

        let keyCode = Int(event.keyCode)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // The status-item menu is not the application's main menu, so handle quit here.
        if flags == .command && keyCode == kVK_ANSI_Q {
            NSApp.terminate(nil)
            return nil
        }

        // While Touch ID confirmation card is active, only Esc cancels auth
        if viewModel.authService.isAuthenticating {
            if keyCode == kVK_Escape {
                handleEscapeKeyAction()
                return nil
            }
            return event
        }

        // If user is actively composing Chinese IME text (marked text), NEVER intercept!
        if let textView = event.window?.firstResponder as? NSTextView, textView.hasMarkedText() {
            return event
        }

        let isEditingSearchField = (event.window == mainPanel) && (mainPanel.firstResponder is NSTextView)

        // Do not hijack typing inside popovers / title / content / translation overlays
        if viewModel.editingTitleItemId != nil || viewModel.editingContentItemId != nil || viewModel.showGroupPickerPopover || viewModel.translatingItemId != nil {
            if keyCode == kVK_Escape {
                handleEscapeKeyAction()
                return nil
            }
            return event
        }

        if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
            if !event.isARepeat { pendingReturn = (event.keyCode, flags) }
            return nil
        }

        // When QLPreviewPanel is the key window, pass native Quick Look shortcuts
        // (Cmd+/Cmd-/Cmd0 zoom, Cmd+C Live Text copy, Cmd+A select, Cmd+F find, Markup typing)
        // straight through, intercepting only clipboard-navigation & close/paste/open keys.
        if isQuickLookWin {
            if flags == .command && keyCode == kVK_ANSI_Comma {
                viewModel.onOpenSettings?()
                return nil
            }
            if flags == .command && keyCode == kVK_ANSI_O {
                openSelectedInSystemPreview()
                return nil
            }
            if flags == .command && (keyCode == kVK_ANSI_Y || keyCode == kVK_ANSI_W) {
                handleEscapeKeyAction()
                return nil
            }
            switch keyCode {
            case kVK_Escape:
                handleEscapeKeyAction()
                return nil
            case kVK_Space where flags.isEmpty:
                togglePreview()
                return nil
            case kVK_UpArrow where flags.isEmpty || flags == .shift:
                viewModel.moveSelection(delta: -1, extendSelection: flags.contains(.shift))
                refreshPreviewIfOpen()
                return nil
            case kVK_DownArrow where flags.isEmpty || flags == .shift:
                viewModel.moveSelection(delta: 1, extendSelection: flags.contains(.shift))
                refreshPreviewIfOpen()
                return nil
            default:
                return event
            }
        }

        // ⌘, -> Open Settings
        if flags == .command && keyCode == kVK_ANSI_Comma {
            viewModel.onOpenSettings?()
            return nil
        }

        // ⌘Y -> Always toggle native Quick Look
        if flags == .command && keyCode == kVK_ANSI_Y {
            togglePreview()
            return nil
        }

        // ⌘O -> Open selected item directly in macOS Preview.app / default app
        if flags == .command && keyCode == kVK_ANSI_O {
            openSelectedInSystemPreview()
            return nil
        }

        // ⌘I -> Toggle item details inspector popover
        if flags == .command && keyCode == kVK_ANSI_I {
            if viewModel.inspectingItemId != nil {
                viewModel.inspectingItemId = nil
            } else if let item = viewModel.selectedItem {
                viewModel.inspectingItemId = item.id
            }
            return nil
        }

        // ⌥⌘E -> Edit text content of selected item
        if flags == [.command, .option] && keyCode == kVK_ANSI_E {
            if let item = viewModel.selectedItem,
               item.contentType == .text || item.contentType == .rtf || item.contentType == .html || item.contentType == .url || item.contentType == .color {
                viewModel.editingContentItemId = item.id
            }
            return nil
        }

        // ⌘E -> Edit custom title of selected item
        if flags == .command && keyCode == kVK_ANSI_E {
            if let item = viewModel.selectedItem {
                viewModel.editingTitleItemId = item.id
            }
            return nil
        }

        // ⌘T -> Toggle inline offline translation for selected item
        if flags == .command && keyCode == kVK_ANSI_T {
            if let item = viewModel.selectedItem,
               item.contentType != .file {
                viewModel.translatingItemId = (viewModel.translatingItemId == item.id) ? nil : item.id
                HapticService.alignment()
            }
            return nil
        }

        // ⌘P -> Pin selected image item onto screen
        if flags == .command && keyCode == kVK_ANSI_P {
            if let item = viewModel.selectedItem, item.contentType == .image {
                viewModel.onPinImage?(item)
            }
            return nil
        }

        // ⌘S -> Move selected item to Permanent Group
        if flags == .command && keyCode == kVK_ANSI_S {
            if let item = viewModel.selectedItem {
                viewModel.movingGroupItemId = item.id
            }
            return nil
        }

        // ⌘A -> Select All visible items (unless editing non-empty search text)
        if flags == .command && keyCode == kVK_ANSI_A {
            if !isEditingSearchField || viewModel.searchText.isEmpty {
                mainPanel.makeFirstResponder(nil)
                viewModel.selectAllVisible()
                return nil
            }
            return event
        }

        // ⌘N -> Create new manual snippet in permanent group
        if flags == .command && keyCode == kVK_ANSI_N {
            viewModel.requestNewSnippetPopover = true
            return nil
        }

        // ⌘Z -> Undo last batch/single delete
        if flags == .command && keyCode == kVK_ANSI_Z {
            if (!isEditingSearchField || viewModel.searchText.isEmpty) && viewModel.canUndoLastDelete {
                viewModel.undoLastDelete()
                return nil
            }
            return event
        }

        // ⌘⌫ -> Always delete selected item(s)
        if flags == .command && keyCode == kVK_Delete {
            viewModel.deleteSelectedItems()
            return nil
        }

        // ⌫ (plain Delete key when not editing search field, or when multi-selecting) -> Delete selected item(s)
        if flags.isEmpty && keyCode == kVK_Delete && (!isEditingSearchField || viewModel.isMultiSelecting) {
            viewModel.deleteSelectedItems()
            return nil
        }

        // ⌘1 ~ ⌘9 -> Quick paste top 9 items
        if flags == .command {
            let numberKeys = [
                kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
            ]
            if let index = numberKeys.firstIndex(of: keyCode) {
                viewModel.pasteItemAtVisibleIndex(index)
                return nil
            }
        }

        switch keyCode {
        case kVK_UpArrow:
            viewModel.moveSelection(delta: -1, extendSelection: flags.contains(.shift))
            refreshPreviewIfOpen()
            return nil

        case kVK_DownArrow:
            viewModel.moveSelection(delta: 1, extendSelection: flags.contains(.shift))
            refreshPreviewIfOpen()
            return nil

        case kVK_Space:
            if !flags.contains(.option) && (!isEditingSearchField || viewModel.searchText.isEmpty || isQuickLookWin) {
                togglePreview()
                return nil
            }
            return event

        case kVK_Escape:
            handleEscapeKeyAction()
            return nil

        default:
            return event
        }
    }

    // MARK: - 2-Finger Trackpad Swipe, Native Share Picker & Quick Slot Blind Paste

    private func handleLocalScrollWheel(_ event: NSEvent) -> NSEvent? {
        guard mainPanel.isVisible,
              event.window == mainPanel,
              viewModel.editingTitleItemId == nil,
              viewModel.editingContentItemId == nil,
              viewModel.translatingItemId == nil,
              viewModel.groups.count > 0 else {
            return event
        }
        // Ignore mouse-wheel or momentum tail; only react to deliberate 2-finger trackpad swipes in the list area
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else {
            if event.phase == .ended || event.phase == .cancelled {
                swipeAccumulatedX = 0
            }
            return event
        }
        let locInContent = mainPanel.contentView?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        // Skip the top group-tab horizontal ScrollView band (~86pt from top)
        if let contentH = mainPanel.contentView?.bounds.height, locInContent.y >= contentH - 96 {
            return event
        }

        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        if abs(dx) > abs(dy) * 1.6 && abs(dx) > 1.5 {
            swipeAccumulatedX += dx
            let now = ProcessInfo.processInfo.systemUptime
            if abs(swipeAccumulatedX) >= 34 && (now - lastSwipeSwitchUptime) >= 0.28 {
                let delta = swipeAccumulatedX < 0 ? 1 : -1
                swipeAccumulatedX = 0
                lastSwipeSwitchUptime = now
                viewModel.switchGroupRelative(delta: delta)
            }
        } else if event.phase == .ended || event.phase == .cancelled {
            swipeAccumulatedX = 0
        }
        return event
    }

    private func presentSharePicker(for item: ClipItem) {
        guard let contentView = mainPanel.contentView else { return }
        var shareObjects: [Any] = []
        switch item.contentType {
        case .image:
            if let sha = item.assetSha256,
               let img = viewModel.assetStore.loadOriginalImage(sha256: sha, ext: item.assetExt ?? "png") {
                shareObjects = [img]
            }
        case .file:
            let urls = viewModel.assetStore.resolvedFileURLs(for: item)
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            shareObjects = urls
        case .url:
            let trimmed = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: trimmed) {
                shareObjects = [url]
            } else {
                shareObjects = [item.plainText]
            }
        default:
            shareObjects = [item.plainText]
        }
        guard !shareObjects.isEmpty else {
            viewModel.showToast("当前内容不可共享")
            return
        }

        let picker = NSSharingServicePicker(items: shareObjects)
        activeSharingPicker = picker
        let mouseScreen = NSEvent.mouseLocation
        let mouseWindow = mainPanel.convertPoint(fromScreen: mouseScreen)
        let localPoint = contentView.convert(mouseWindow, from: nil)
        let anchorRect = NSRect(x: localPoint.x - 1, y: localPoint.y - 1, width: 2, height: 2)
        viewModel.isModalDialogActive = true
        HapticService.generic()
        picker.show(relativeTo: anchorRect, of: contentView, preferredEdge: .minY)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.viewModel.isModalDialogActive = false
        }
    }

    private func blindPasteQuickSlot(_ slot: Int) {
        guard let item = viewModel.itemForQuickSlot(slot) else {
            viewModel.onClipboardNotice?(ClipboardNotice(kind: .pasteError, detail: "槽位 右⌘+\(slot) 尚未绑定"))
            return
        }
        let targetApp = NSWorkspace.shared.frontmostApplication
        let effectiveTarget = (targetApp?.bundleIdentifier == Bundle.main.bundleIdentifier) ? lastActiveApp : targetApp
        let previousChangeCount = NSPasteboard.general.changeCount
        let changeCount = viewModel.pasteService.writeToPasteboard(item: item, plainTextOnly: false)
        guard changeCount != previousChangeCount else {
            viewModel.onClipboardNotice?(ClipboardNotice(kind: .pasteError, detail: "槽位 \(slot) 原内容不可用"))
            return
        }
        viewModel.monitor.suppressNextChange(changeCount: changeCount)
        HapticService.levelChange()
        let titleText = (item.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? CardPresentationMetrics.analyzeText(item.cardPreviewText, maxPreviewChars: 18).previewText
        submitBackgroundPaste(into: effectiveTarget, success: "槽位 \(slot) · \(titleText)")
    }

    private func submitBackgroundPaste(into target: NSRunningApplication?, success: String) {
        guard let target else {
            viewModel.onClipboardNotice?(ClipboardNotice(kind: .copySuccess, count: 1, detail: "已仅复制，请按 ⌘V 粘贴"))
            return
        }
        viewModel.pasteService.submitAutoPaste(into: target, target: nil) { [weak self] result in
            guard let self else { return }
            if case .failed(let message) = result.state(count: 1, attachments: false) {
                self.viewModel.onClipboardNotice?(ClipboardNotice(kind: .pasteError, detail: message))
            } else {
                self.viewModel.onClipboardNotice?(ClipboardNotice(kind: .pasteSuccess, count: 1, detail: success))
            }
        }
    }
}
