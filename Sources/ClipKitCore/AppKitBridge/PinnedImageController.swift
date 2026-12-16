@preconcurrency import AppKit
@preconcurrency import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Pure-pointer floating pinned image windows (`⌘P` 钉图) with outer-edge 16pt ear docking,
/// hover peek, multi-layer trackpad two-finger pinch-to-zoom, smart double-tap zoom, mouse wheel / `⌘`+scroll zoom (with 100% haptic detent),
/// `⌥+drag` file export, and multi-display support.
@MainActor
public final class PinnedImageController {
    public static let shared = PinnedImageController()

    private var entries: [UUID: PinnedImageWindowEntry] = [:]
    private var edgeHighlightWindow: EdgeDropHighlightWindow?
    private var screenObserver: NSObjectProtocol?
    private var localMagnifyMonitor: Any?
    private var globalMagnifyMonitor: Any?
    private var gestureEventTap: CFMachPort?
    private var gestureTapRunLoopSource: CFRunLoopSource?

    private init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcileAllWindowsAfterDisplayChange()
            }
        }
    }

    public func pin(item: ClipItem, assetStore: AssetStore, anchorRect: CGRect? = nil) {
        guard item.contentType == .image, let sha = item.assetSha256 else { return }

        // If already pinned, highlight & undock if currently tucked to edge
        if let existing = entries[item.id] {
            existing.undockIfNeeded(animated: true)
            existing.panel.orderFrontRegardless()
            HapticService.levelChange()
            return
        }

        let ext = item.assetExt ?? "png"
        guard let image = assetStore.loadOriginalImage(sha256: sha, ext: ext) else { return }
        let rawData = (ext.lowercased() == "png") ? assetStore.loadOriginalData(sha256: sha, ext: ext) : nil

        let entry = PinnedImageWindowEntry(
            itemId: item.id,
            title: item.title,
            image: image,
            pngData: rawData,
            anchorRect: anchorRect,
            controller: self
        )
        entries[item.id] = entry
        ensureGestureMonitors()
        entry.show()
        HapticService.levelChange()
    }

    public func close(itemId: UUID) {
        guard let entry = entries.removeValue(forKey: itemId) else { return }
        let dockedEdge = entry.dockedEdge
        let dockedDisplayID = entry.dockedDisplayID
        entry.teardown()
        teardownGestureMonitorsIfEmpty()
        HapticService.generic()
        if let dockedEdge, let dockedDisplayID {
            relayoutDockedEars(on: dockedDisplayID, edge: dockedEdge)
        }
    }

    public func closeAll() {
        let all = Array(entries.values)
        entries.removeAll()
        for entry in all {
            entry.teardown()
        }
        teardownGestureMonitorsIfEmpty()
        hideEdgeHighlight()
        if !all.isEmpty {
            HapticService.generic()
        }
    }

    private func ensureGestureMonitors() {
        // Layer 1: Session CGEventTap for kCGEventGesture (29) — intercepts and swallows pinch when hovering pinned images
        // so underlying windows (Chrome/Finder/etc.) do not zoom at the same time.
        if gestureEventTap == nil, PasteService.isAccessibilityTrusted(prompt: false) {
            let gestureMask = CGEventMask(1 << 29) // kCGEventGesture
            let userInfo = Unmanaged.passUnretained(self).toOpaque()
            if let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: gestureMask,
                callback: { _, type, event, refcon in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let controller = Unmanaged<PinnedImageController>.fromOpaque(refcon).takeUnretainedValue()
                    let unsafeEvent = Unmanaged.passUnretained(event)
                    return MainActor.assumeIsolated {
                        controller.handleGestureCGEvent(type: type, event: unsafeEvent.takeUnretainedValue())
                    }
                },
                userInfo: userInfo
            ) {
                let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
                self.gestureEventTap = tap
                self.gestureTapRunLoopSource = source
            }
        } else if let tap = gestureEventTap, !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
        }

        // Layer 2: Local monitor (zero permissions needed when WindowServer routes gesture to ClipKit Paste)
        if localMagnifyMonitor == nil {
            localMagnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .smartMagnify]) { [weak self] event in
                guard let self, !self.entries.isEmpty else { return event }
                let mouse = NSEvent.mouseLocation
                guard let entry = self.topmostVisibleEntry(at: mouse) else { return event }
                switch event.type {
                case .magnify:
                    entry.handleMagnifyZoom(magnification: event.magnification, eventTimestamp: event.timestamp)
                    return nil
                case .smartMagnify:
                    entry.handleSmartMagnify(eventTimestamp: event.timestamp)
                    return nil
                default:
                    return event
                }
            }
        }

        // Layer 3: Global monitor fallback (zero-permission fallback when another app owns WindowServer gesture routing)
        if globalMagnifyMonitor == nil {
            globalMagnifyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.magnify, .smartMagnify]) { [weak self] event in
                let eventType = event.type
                // CRITICAL: only access event.magnification when eventType == .magnify (.smartMagnify throws ObjC exception!)
                let magnification: CGFloat = (eventType == .magnify) ? event.magnification : 0
                let timestamp = event.timestamp
                MainActor.assumeIsolated {
                    self?.handleGlobalMagnifyEvent(type: eventType, magnification: magnification, timestamp: timestamp)
                }
            }
        }
    }

    private func teardownGestureMonitorsIfEmpty() {
        guard entries.isEmpty else { return }
        if let localMagnifyMonitor {
            NSEvent.removeMonitor(localMagnifyMonitor)
            self.localMagnifyMonitor = nil
        }
        if let globalMagnifyMonitor {
            NSEvent.removeMonitor(globalMagnifyMonitor)
            self.globalMagnifyMonitor = nil
        }
        if let gestureTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), gestureTapRunLoopSource, .commonModes)
            self.gestureTapRunLoopSource = nil
        }
        if let gestureEventTap {
            CFMachPortInvalidate(gestureEventTap)
            self.gestureEventTap = nil
        }
    }

    private func handleGestureCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let gestureEventTap {
                CGEvent.tapEnable(tap: gestureEventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard !entries.isEmpty,
              let targetEntry = topmostVisibleEntry(at: NSEvent.mouseLocation),
              let nsEvent = NSEvent(cgEvent: event) else {
            return Unmanaged.passUnretained(event)
        }

        switch nsEvent.type {
        case .magnify:
            targetEntry.handleMagnifyZoom(magnification: nsEvent.magnification, eventTimestamp: nsEvent.timestamp)
            return nil
        case .smartMagnify:
            targetEntry.handleSmartMagnify(eventTimestamp: nsEvent.timestamp)
            return nil
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleGlobalMagnifyEvent(type: NSEvent.EventType, magnification: CGFloat, timestamp: TimeInterval) {
        guard !entries.isEmpty else { return }
        guard let targetEntry = topmostVisibleEntry(at: NSEvent.mouseLocation) else { return }
        switch type {
        case .magnify:
            targetEntry.handleMagnifyZoom(magnification: magnification, eventTimestamp: timestamp)
        case .smartMagnify:
            targetEntry.handleSmartMagnify(eventTimestamp: timestamp)
        default:
            break
        }
    }

    private func topmostVisibleEntry(at point: CGPoint) -> PinnedImageWindowEntry? {
        let visibleEntries = entries.values.filter { $0.panel.isVisible && $0.dockedEdge == nil && $0.panel.frame.contains(point) }
        guard !visibleEntries.isEmpty else { return nil }
        for window in NSApp.orderedWindows {
            if let match = visibleEntries.first(where: { $0.panel === window }) {
                return match
            }
        }
        return visibleEntries.first
    }

    fileprivate func updateEdgeDropPreview(nearEdge: DockEdge?, screen: NSScreen?) {
        guard let nearEdge, let screen else {
            hideEdgeHighlight()
            return
        }
        let vf = screen.visibleFrame
        let barRect: CGRect
        switch nearEdge {
        case .left:
            barRect = CGRect(x: vf.minX + 2, y: vf.minY + 40, width: 6, height: max(80, vf.height - 80))
        case .right:
            barRect = CGRect(x: vf.maxX - 8, y: vf.minY + 40, width: 6, height: max(80, vf.height - 80))
        }
        if edgeHighlightWindow == nil {
            edgeHighlightWindow = EdgeDropHighlightWindow()
        }
        edgeHighlightWindow?.show(at: barRect)
    }

    fileprivate func hideEdgeHighlight() {
        edgeHighlightWindow?.hide()
    }

    /// Computes non-overlapping vertical slot on the outer screen edge (`16pt` ear width).
    fileprivate func relayoutDockedEars(on displayID: CGDirectDisplayID, edge: DockEdge) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) else { return }
        let vf = screen.visibleFrame
        let docked = entries.values
            .filter { $0.dockedEdge == edge && $0.dockedDisplayID == displayID }
            .sorted { $0.dockedOrderY > $1.dockedOrderY }
        guard !docked.isEmpty else { return }

        var cursorMaxY = vf.maxY - 24
        let gap: CGFloat = 8
        for entry in docked {
            let panelSize = entry.panel.frame.size
            let earH = panelSize.height
            let minAllowedY = vf.minY + 12
            let targetY = max(minAllowedY, min(cursorMaxY - earH, entry.dockedOrderY - earH / 2))
            let targetX: CGFloat = (edge == .right)
                ? (vf.maxX - PinnedImageWindowEntry.earWidth)
                : (vf.minX - panelSize.width + PinnedImageWindowEntry.earWidth)
            let frame = CGRect(x: round(targetX), y: round(targetY), width: panelSize.width, height: panelSize.height)
            entry.applyDockedFrame(frame)
            cursorMaxY = targetY - gap
        }
    }

    private func reconcileAllWindowsAfterDisplayChange() {
        for entry in entries.values {
            entry.reconcileWithCurrentScreens()
        }
    }
}

fileprivate enum DockEdge: Equatable {
    case left
    case right
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// Outer edges only: excludes shared boundary edges between two adjacent displays.
    func isOuterEdge(_ edge: DockEdge) -> Bool {
        let mine = frame
        for other in NSScreen.screens where other.displayID != displayID {
            let otherFrame = other.frame
            let verticalOverlap = min(mine.maxY, otherFrame.maxY) > max(mine.minY, otherFrame.minY)
            guard verticalOverlap else { continue }
            switch edge {
            case .left:
                if abs(mine.minX - otherFrame.maxX) <= 2 { return false }
            case .right:
                if abs(mine.maxX - otherFrame.minX) <= 2 { return false }
            }
        }
        return true
    }
}

@MainActor
private final class NonActivatingPinPanel: NSPanel {
    var onMagnifyEvent: ((NSEvent) -> Void)?
    var onSmartMagnifyEvent: ((NSEvent) -> Void)?

    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .magnify:
            onMagnifyEvent?(event)
            return
        case .smartMagnify:
            onSmartMagnifyEvent?(event)
            return
        default:
            super.sendEvent(event)
        }
    }
}

@MainActor
private final class EdgeDropHighlightWindow {
    private let panel: NonActivatingPinPanel

    init() {
        let p = NonActivatingPinPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true

        let view = NSView(frame: .zero)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.72).cgColor
        view.layer?.cornerRadius = 3
        p.contentView = view
        self.panel = p
    }

    func show(at rect: CGRect) {
        panel.setFrame(rect, display: true)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }
}

@MainActor
private final class PinnedImageWindowEntry: NSObject, NSDraggingSource {
    static let earWidth: CGFloat = 16
    static let minShortEdge: CGFloat = 56
    static let cornerRadius: CGFloat = 10

    let itemId: UUID
    let title: String?
    let image: NSImage
    let pngData: Data?
    weak var controller: PinnedImageController?

    let panel: NonActivatingPinPanel
    private let containerView: PinContentView
    private var naturalPixelSize: CGSize
    private var fitSize: CGSize
    private var currentScale: CGFloat = 1.0
    private var dragExportTempURL: URL?

    private(set) var dockedEdge: DockEdge? = nil
    private(set) var dockedDisplayID: CGDirectDisplayID? = nil
    private(set) var dockedOrderY: CGFloat = 0
    private var isPeeking: Bool = false
    private var lastEventMagnifyTimestamp: TimeInterval = -1
    private var lastEventMagnifyUptime: TimeInterval = 0
    private var lastSmartMagnifyTimestamp: TimeInterval = -1

    init(
        itemId: UUID,
        title: String?,
        image: NSImage,
        pngData: Data?,
        anchorRect: CGRect?,
        controller: PinnedImageController
    ) {
        self.itemId = itemId
        self.title = title
        self.image = image
        self.pngData = pngData
        self.controller = controller

        let repSize: CGSize = {
            if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
                return CGSize(width: CGFloat(rep.pixelsWide), height: CGFloat(rep.pixelsHigh))
            }
            return image.size
        }()
        let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
        let logicalW = max(80, repSize.width / backingScale)
        let logicalH = max(80, repSize.height / backingScale)
        self.naturalPixelSize = CGSize(width: logicalW, height: logicalH)

        let screen = NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let maxW = vf.width * 0.42
        let maxH = vf.height * 0.42
        let ratio = min(1.0, min(maxW / logicalW, maxH / logicalH))
        let initialW = max(120, round(logicalW * ratio))
        let initialH = max(100, round(logicalH * ratio))
        self.fitSize = CGSize(width: initialW, height: initialH)
        self.currentScale = initialW / logicalW

        let origin: CGPoint = {
            if let anchorRect {
                return CGPoint(
                    x: anchorRect.midX - initialW / 2,
                    y: anchorRect.midY - initialH / 2
                )
            }
            return CGPoint(x: vf.midX - initialW / 2, y: vf.midY - initialH / 2)
        }()
        let initialFrame = Self.clampedFrame(CGRect(origin: origin, size: fitSize), in: vf)

        let p = NonActivatingPinPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.becomesKeyOnlyIfNeeded = true
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false

        let content = PinContentView(frame: NSRect(origin: .zero, size: initialFrame.size), image: image)
        p.contentView = content

        self.panel = p
        self.containerView = content
        super.init()

        content.entry = self
        p.onMagnifyEvent = { [weak self] event in
            self?.handleMagnifyZoom(magnification: event.magnification, eventTimestamp: event.timestamp)
        }
        p.onSmartMagnifyEvent = { [weak self] event in
            self?.handleSmartMagnify(eventTimestamp: event.timestamp)
        }
    }

    func show() {
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func teardown() {
        containerView.invalidateTracking()
        panel.orderOut(nil)
        panel.contentView = nil
        if let dragExportTempURL {
            try? FileManager.default.removeItem(at: dragExportTempURL)
        }
    }

    func applyDockedFrame(_ frame: CGRect) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    func undockIfNeeded(animated: Bool = true) {
        guard let edge = dockedEdge else { return }
        let oldDisplay = dockedDisplayID
        dockedEdge = nil
        dockedDisplayID = nil
        isPeeking = false
        containerView.setEarAppearance(edge: nil)

        let screen = (oldDisplay.flatMap { id in NSScreen.screens.first(where: { $0.displayID == id }) })
            ?? panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var target = panel.frame
        if edge == .right {
            target.origin.x = vf.maxX - target.width - 18
        } else {
            target.origin.x = vf.minX + 18
        }
        target = Self.clampedFrame(target, in: vf)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
        } else {
            panel.setFrame(target, display: true)
        }
        HapticService.alignment()
        if containerView.isMouseInsideBounds() {
            containerView.setToolbarVisible(true)
        }
        if let oldDisplay {
            controller?.relayoutDockedEars(on: oldDisplay, edge: edge)
        }
    }

    func dockToNearestOuterEdge() {
        let screen = bestScreenForPanel()
        guard let screen else { return }
        let vf = screen.visibleFrame
        let midX = panel.frame.midX
        let edge: DockEdge = (midX >= vf.midX) ? .right : .left
        guard screen.isOuterEdge(edge) else {
            let other: DockEdge = (edge == .right) ? .left : .right
            if screen.isOuterEdge(other) {
                dock(to: other, on: screen)
            }
            return
        }
        dock(to: edge, on: screen)
    }

    private func dock(to edge: DockEdge, on screen: NSScreen) {
        dockedEdge = edge
        dockedDisplayID = screen.displayID
        dockedOrderY = panel.frame.midY
        isPeeking = false
        containerView.setEarAppearance(edge: edge)
        HapticService.alignment()
        controller?.relayoutDockedEars(on: screen.displayID, edge: edge)
    }

    func handleHoverChanged(_ inside: Bool) {
        if dockedEdge != nil {
            if inside && !isPeeking {
                setPeeking(true)
            } else if !inside && isPeeking {
                setPeeking(false)
            }
        }
        containerView.setToolbarVisible(inside && dockedEdge == nil)
    }

    private func setPeeking(_ peek: Bool) {
        guard let edge = dockedEdge,
              let screen = dockedDisplayID.flatMap({ id in NSScreen.screens.first(where: { $0.displayID == id }) }) ?? bestScreenForPanel() else {
            return
        }
        isPeeking = peek
        let vf = screen.visibleFrame
        var frame = panel.frame
        if peek {
            frame.origin.x = (edge == .right) ? (vf.maxX - frame.width) : vf.minX
            HapticService.alignment()
        } else {
            frame.origin.x = (edge == .right) ? (vf.maxX - Self.earWidth) : (vf.minX - frame.width + Self.earWidth)
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    func handleDoubleClick() {
        if dockedEdge != nil {
            undockIfNeeded(animated: true)
            return
        }
        let targetSize: CGSize
        if abs(currentScale - 1.0) < 0.08 {
            targetSize = fitSize
            currentScale = fitSize.width / naturalPixelSize.width
        } else {
            let screen = bestScreenForPanel()
            let vf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let w = min(naturalPixelSize.width, vf.width * 0.9)
            let h = w * (naturalPixelSize.height / naturalPixelSize.width)
            targetSize = CGSize(width: round(w), height: round(h))
            currentScale = w / naturalPixelSize.width
        }
        let old = panel.frame
        let newOrigin = CGPoint(x: old.midX - targetSize.width / 2, y: old.midY - targetSize.height / 2)
        let vf = bestScreenForPanel()?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let clamped = Self.clampedFrame(CGRect(origin: newOrigin, size: targetSize), in: vf)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(clamped, display: true)
        }
        containerView.showZoomBadge(percent: Int(round(currentScale * 100)))
        HapticService.alignment()
    }

    func handleMagnifyZoom(magnification: CGFloat, eventTimestamp: TimeInterval) {
        guard dockedEdge == nil, abs(magnification) > 0.0005 else { return }
        if eventTimestamp > 0, abs(eventTimestamp - lastEventMagnifyTimestamp) < 0.0005 {
            return
        }
        if eventTimestamp > 0 {
            lastEventMagnifyTimestamp = eventTimestamp
        }
        lastEventMagnifyUptime = ProcessInfo.processInfo.systemUptime
        let factor = max(0.5, min(2.0, 1.0 + magnification))
        applyZoomFactor(factor)
    }

    func handleRecognizerMagnify(magnification: CGFloat) {
        // Yield to NSEvent-based layers when they are actively driving the same gesture
        guard (ProcessInfo.processInfo.systemUptime - lastEventMagnifyUptime) > 0.08 else { return }
        handleMagnifyZoom(magnification: magnification, eventTimestamp: 0)
    }

    func handleSmartMagnify(eventTimestamp: TimeInterval) {
        if eventTimestamp > 0, abs(eventTimestamp - lastSmartMagnifyTimestamp) < 0.0005 {
            return
        }
        if eventTimestamp > 0 {
            lastSmartMagnifyTimestamp = eventTimestamp
        }
        handleDoubleClick()
    }

    func handleScrollZoom(deltaY: CGFloat, isPreciseTrackpad: Bool) {
        guard dockedEdge == nil, abs(deltaY) > 0.01 else { return }
        let multiplier: CGFloat = isPreciseTrackpad ? 0.012 : 0.05
        let factor = max(0.5, min(2.0, 1.0 + (deltaY * multiplier)))
        applyZoomFactor(factor)
    }

    private func applyZoomFactor(_ factor: CGFloat) {
        let screen = bestScreenForPanel()
        let vf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let oldScale = currentScale
        let minScale = max(Self.minShortEdge / min(naturalPixelSize.width, naturalPixelSize.height), 0.12)
        let fitScreenMaxScale = min((vf.width - 12) / naturalPixelSize.width, (vf.height - 12) / naturalPixelSize.height)
        let maxScale = max(minScale, min(fitScreenMaxScale, 4.0))
        var newScale = min(max(oldScale * factor, minScale), maxScale)

        // Snap detent at 100% scale
        let crossedOne = (oldScale < 1.0 && newScale >= 1.0) || (oldScale > 1.0 && newScale <= 1.0)
        if crossedOne {
            newScale = 1.0
            HapticService.alignment()
        }
        currentScale = newScale

        let newSize = CGSize(
            width: round(naturalPixelSize.width * newScale),
            height: round(naturalPixelSize.height * newScale)
        )
        let old = panel.frame
        let origin = CGPoint(x: old.midX - newSize.width / 2, y: old.midY - newSize.height / 2)
        let clamped = Self.clampedFrame(CGRect(origin: origin, size: newSize), in: vf)
        panel.setFrame(clamped, display: true)
        containerView.showZoomBadge(percent: Int(round(newScale * 100)))
    }

    func handleWindowDragMoved(initialFrame: CGRect, delta: CGPoint, currentMouse: CGPoint) {
        if let edge = dockedEdge {
            // Dragging inward > 40pt undocks immediately back to floating
            let inwardPull = (edge == .right) ? -delta.x : delta.x
            if inwardPull > 40 {
                undockIfNeeded(animated: false)
            }
            return
        }
        let targetOrigin = CGPoint(x: initialFrame.origin.x + delta.x, y: initialFrame.origin.y + delta.y)
        panel.setFrameOrigin(targetOrigin)

        let screen = screenContaining(point: currentMouse) ?? bestScreenForPanel()
        if let screen, let near = detectOuterEdge(mouse: currentMouse, frame: panel.frame, on: screen) {
            controller?.updateEdgeDropPreview(nearEdge: near, screen: screen)
        } else {
            controller?.updateEdgeDropPreview(nearEdge: nil, screen: nil)
        }
    }

    func handleWindowDragEnded(currentMouse: CGPoint) {
        controller?.hideEdgeHighlight()
        guard dockedEdge == nil else { return }
        let screen = screenContaining(point: currentMouse) ?? bestScreenForPanel()
        guard let screen else { return }
        if let dockEdge = detectDropDockEdge(mouse: currentMouse, frame: panel.frame, on: screen) {
            dock(to: dockEdge, on: screen)
            return
        }
        let clamped = Self.clampedFrame(panel.frame, in: screen.visibleFrame)
        if clamped != panel.frame {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                panel.animator().setFrame(clamped, display: true)
            }
        }
    }

    func beginOptionDragExport(with event: NSEvent) {
        guard let url = prepareTempPNGFile() else { return }
        let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
        draggingItem.setDraggingFrame(containerView.bounds, contents: image)
        containerView.beginDraggingSession(with: [draggingItem], event: event, source: self)
        HapticService.generic()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func copyImageToPasteboard() {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let pngData {
            pb.setData(pngData, forType: .png)
        } else {
            pb.writeObjects([image])
        }
        HapticService.generic()
    }

    func saveImageToDisk() {
        let savePanel = NSSavePanel()
        savePanel.title = "保存钉图"
        savePanel.allowedContentTypes = [.png, .jpeg]
        let base = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "ClipKit-Pin"
        savePanel.nameFieldStringValue = "\(base.replacingOccurrences(of: "/", with: "-")).png"
        savePanel.begin { [weak self] response in
            guard let self, response == .OK, let dest = savePanel.url else { return }
            let ext = dest.pathExtension.lowercased()
            if ext == "jpg" || ext == "jpeg",
               let tiff = self.image.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) {
                try? jpg.write(to: dest, options: .atomic)
            } else if let pngData = self.pngData {
                try? pngData.write(to: dest, options: .atomic)
            } else if let tiff = self.image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dest, options: .atomic)
            }
            HapticService.generic()
        }
    }

    func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: "复制图片", action: #selector(menuCopyImage), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        let saveItem = NSMenuItem(title: "另存为…", action: #selector(menuSaveImage), keyEquivalent: "")
        saveItem.target = self
        menu.addItem(saveItem)

        menu.addItem(.separator())

        if dockedEdge != nil {
            let undockItem = NSMenuItem(title: "取消贴边", action: #selector(menuUndock), keyEquivalent: "")
            undockItem.target = self
            menu.addItem(undockItem)
        } else {
            let dockItem = NSMenuItem(title: "贴边收起", action: #selector(menuDock), keyEquivalent: "")
            dockItem.target = self
            menu.addItem(dockItem)
        }

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "关闭钉图", action: #selector(menuCloseSelf), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        let closeAllItem = NSMenuItem(title: "关闭全部钉图", action: #selector(menuCloseAll), keyEquivalent: "")
        closeAllItem.target = self
        menu.addItem(closeAllItem)
        return menu
    }

    @objc private func menuCopyImage() { copyImageToPasteboard() }
    @objc private func menuSaveImage() { saveImageToDisk() }
    @objc private func menuDock() { dockToNearestOuterEdge() }
    @objc private func menuUndock() { undockIfNeeded(animated: true) }
    @objc private func menuCloseSelf() { controller?.close(itemId: itemId) }
    @objc private func menuCloseAll() { controller?.closeAll() }

    func reconcileWithCurrentScreens() {
        if let edge = dockedEdge {
            if let displayID = dockedDisplayID,
               let screen = NSScreen.screens.first(where: { $0.displayID == displayID }),
               screen.isOuterEdge(edge) {
                controller?.relayoutDockedEars(on: displayID, edge: edge)
            } else {
                undockIfNeeded(animated: false)
            }
            return
        }
        guard let screen = bestScreenForPanel() else { return }
        panel.setFrame(Self.clampedFrame(panel.frame, in: screen.visibleFrame), display: true)
    }

    private func detectOuterEdge(mouse: CGPoint, frame: CGRect, on screen: NSScreen) -> DockEdge? {
        let vf = screen.visibleFrame
        if screen.isOuterEdge(.left) && (mouse.x - vf.minX <= 80 || frame.minX - vf.minX <= 12) {
            return .left
        }
        if screen.isOuterEdge(.right) && (vf.maxX - mouse.x <= 80 || vf.maxX - frame.maxX <= 12) {
            return .right
        }
        return nil
    }

    private func detectDropDockEdge(mouse: CGPoint, frame: CGRect, on screen: NSScreen) -> DockEdge? {
        let vf = screen.visibleFrame
        if screen.isOuterEdge(.left) && (mouse.x - vf.minX <= 24 || frame.minX - vf.minX <= 4) {
            return .left
        }
        if screen.isOuterEdge(.right) && (vf.maxX - mouse.x <= 24 || vf.maxX - frame.maxX <= 4) {
            return .right
        }
        return nil
    }

    private func prepareTempPNGFile() -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ClipKitPaste/PinDrag", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Lazily prune stale temp drag files older than 1 hour
        if let contents = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let cutoff = Date().addingTimeInterval(-3600)
            for fileURL in contents {
                if let mtime = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                   mtime < cutoff {
                    try? FileManager.default.removeItem(at: fileURL)
                }
            }
        }
        let url = dir.appendingPathComponent("\(itemId.uuidString).png")
        if let pngData {
            guard (try? pngData.write(to: url, options: .atomic)) != nil else { return nil }
        } else if let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) {
            guard (try? png.write(to: url, options: .atomic)) != nil else { return nil }
        } else {
            return nil
        }
        dragExportTempURL = url
        return url
    }

    private func bestScreenForPanel() -> NSScreen? {
        let f = panel.frame
        return NSScreen.screens.max { lhs, rhs in
            let la = lhs.visibleFrame.intersection(f)
            let ra = rhs.visibleFrame.intersection(f)
            let lArea = la.isNull ? 0 : la.width * la.height
            let rArea = ra.isNull ? 0 : ra.width * ra.height
            return lArea < rArea
        } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func screenContaining(point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    private static func clampedFrame(_ frame: CGRect, in vf: CGRect) -> CGRect {
        let w = min(frame.width, vf.width)
        let h = min(frame.height, vf.height)
        let x = min(max(frame.minX, vf.minX + 6), max(vf.minX + 6, vf.maxX - w - 6))
        let y = min(max(frame.minY, vf.minY + 6), max(vf.minY + 6, vf.maxY - h - 6))
        return CGRect(x: round(x), y: round(y), width: round(w), height: round(h))
    }
}

@MainActor
private final class PinContentView: NSView {
    weak var entry: PinnedImageWindowEntry?

    private let imageView = NSImageView()
    private let borderLayer = CAShapeLayer()
    private let earGripView = NSView()
    private let toolbarStack = NSStackView()
    private let zoomBadgeLabel = NSTextField(labelWithString: "")

    private var trackingArea: NSTrackingArea?
    private var earEdge: DockEdge? = nil
    private var dragInitialFrame: CGRect = .zero
    private var dragInitialMouse: CGPoint = .zero
    private var didMoveDuringDrag: Bool = false
    private var zoomBadgeFadeTask: Task<Void, Never>?

    init(frame: NSRect, image: NSImage) {
        super.init(frame: frame)
        wantsLayer = true
        allowedTouchTypes = [.indirect]
        layer?.cornerRadius = PinnedImageWindowEntry.cornerRadius
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor

        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        addSubview(imageView)

        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.strokeColor = NSColor.white.withAlphaComponent(0.28).cgColor
        borderLayer.lineWidth = 1
        layer?.addSublayer(borderLayer)

        earGripView.wantsLayer = true
        earGripView.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        earGripView.layer?.cornerRadius = 1.5
        earGripView.isHidden = true
        addSubview(earGripView)

        setupToolbar()
        setupZoomBadge()

        let pinchRecognizer = NSMagnificationGestureRecognizer(target: self, action: #selector(handleMagnifyRecognizer(_:)))
        addGestureRecognizer(pinchRecognizer)

        refreshAppearanceColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearanceColors()
    }

    private func refreshAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
            borderLayer.strokeColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
        }
    }

    func isMouseInsideBounds() -> Bool {
        guard let window else { return false }
        let pt = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = convert(pt, from: nil)
        return bounds.contains(local)
    }

    override func layout() {
        super.layout()
        borderLayer.frame = bounds
        borderLayer.path = CGPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            cornerWidth: PinnedImageWindowEntry.cornerRadius,
            cornerHeight: PinnedImageWindowEntry.cornerRadius,
            transform: nil
        )
        let gripHeight = min(40, max(18, bounds.height * 0.35))
        let gripY = (bounds.height - gripHeight) / 2
        if earEdge == .left { // left ear -> grip near right visible strip
            earGripView.frame = CGRect(x: bounds.width - 7, y: gripY, width: 3, height: gripHeight)
        } else if earEdge == .right { // right ear -> grip near left visible strip
            earGripView.frame = CGRect(x: 4, y: gripY, width: 3, height: gripHeight)
        }
        toolbarStack.frame.origin = CGPoint(x: bounds.width - toolbarStack.fittingSize.width - 8, y: bounds.height - 32)
        toolbarStack.frame.size = toolbarStack.fittingSize
        let badgeSize = zoomBadgeLabel.fittingSize
        let badgeW = max(44, badgeSize.width + 14)
        let badgeH: CGFloat = 20
        zoomBadgeLabel.frame = CGRect(
            x: round((bounds.width - badgeW) / 2),
            y: 8,
            width: badgeW,
            height: badgeH
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func invalidateTracking() {
        zoomBadgeFadeTask?.cancel()
        zoomBadgeFadeTask = nil
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
    }

    func showZoomBadge(percent: Int) {
        guard earEdge == nil, bounds.width >= 72, bounds.height >= 48 else { return }
        zoomBadgeLabel.stringValue = "\(percent)%"
        needsLayout = true
        zoomBadgeFadeTask?.cancel()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.08
            zoomBadgeLabel.animator().alphaValue = 1
        }
        zoomBadgeFadeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            self?.fadeOutZoomBadge()
        }
    }

    private func fadeOutZoomBadge() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            zoomBadgeLabel.animator().alphaValue = 0
        }
    }

    func setToolbarVisible(_ visible: Bool) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            toolbarStack.animator().alphaValue = visible ? 1 : 0
        }
    }

    func setEarAppearance(edge: DockEdge?) {
        earEdge = edge
        switch edge {
        case .left, .right:
            earGripView.isHidden = false
            toolbarStack.alphaValue = 0
        case nil:
            earGripView.isHidden = true
        }
        needsLayout = true
    }

    override func mouseEntered(with event: NSEvent) {
        entry?.handleHoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        entry?.handleHoverChanged(false)
    }

    override func magnify(with event: NSEvent) {
        entry?.handleMagnifyZoom(magnification: event.magnification, eventTimestamp: event.timestamp)
    }

    override func smartMagnify(with event: NSEvent) {
        entry?.handleSmartMagnify(eventTimestamp: event.timestamp)
    }

    @objc private func handleMagnifyRecognizer(_ recognizer: NSMagnificationGestureRecognizer) {
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        let delta = recognizer.magnification
        guard abs(delta) > 0.0005 else { return }
        recognizer.magnification = 0
        entry?.handleRecognizerMagnify(magnification: delta)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            // Ignore plain two-finger trackpad scroll; allow zoom only with ⌘/⌥ modifier or trackpad pinch
            guard event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) else {
                return
            }
            entry?.handleScrollZoom(deltaY: event.scrollingDeltaY, isPreciseTrackpad: true)
            return
        }
        let delta = abs(event.scrollingDeltaY) > 0.05 ? event.scrollingDeltaY : event.deltaY
        entry?.handleScrollZoom(deltaY: delta, isPreciseTrackpad: false)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            entry?.beginOptionDragExport(with: event)
            return
        }
        if event.clickCount >= 2 {
            entry?.handleDoubleClick()
            return
        }
        dragInitialFrame = window?.frame ?? .zero
        dragInitialMouse = NSEvent.mouseLocation
        didMoveDuringDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragInitialFrame != .zero else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - dragInitialMouse.x
        let dy = current.y - dragInitialMouse.y
        if abs(dx) > 2 || abs(dy) > 2 {
            didMoveDuringDrag = true
        }
        entry?.handleWindowDragMoved(initialFrame: dragInitialFrame, delta: CGPoint(x: dx, y: dy), currentMouse: current)
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragInitialFrame = .zero }
        if didMoveDuringDrag {
            entry?.handleWindowDragEnded(currentMouse: NSEvent.mouseLocation)
        } else if entry?.dockedEdge != nil {
            entry?.undockIfNeeded(animated: true)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = entry?.buildContextMenu() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func setupToolbar() {
        toolbarStack.orientation = .horizontal
        toolbarStack.spacing = 4
        toolbarStack.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
        toolbarStack.wantsLayer = true
        toolbarStack.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        toolbarStack.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        toolbarStack.layer?.borderWidth = 0.75
        toolbarStack.layer?.cornerRadius = 12
        toolbarStack.alphaValue = 0

        let buttons: [(symbol: String, help: String, action: Selector)] = [
            ("doc.on.doc", "复制图片", #selector(actionCopy)),
            ("square.and.arrow.down", "另存为…", #selector(actionSave)),
            ("sidebar.right", "贴边收起", #selector(actionDock)),
            ("xmark", "关闭钉图", #selector(actionClose))
        ]
        for cfg in buttons {
            let btn = NSButton()
            btn.bezelStyle = .shadowlessSquare
            btn.isBordered = false
            btn.image = NSImage(systemSymbolName: cfg.symbol, accessibilityDescription: cfg.help)
            btn.contentTintColor = .white
            btn.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
            btn.toolTip = cfg.help
            btn.target = self
            btn.action = cfg.action
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.widthAnchor.constraint(equalToConstant: 20).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 20).isActive = true
            toolbarStack.addArrangedSubview(btn)
        }
        addSubview(toolbarStack)
    }

    private func setupZoomBadge() {
        zoomBadgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        zoomBadgeLabel.textColor = .white
        zoomBadgeLabel.alignment = .center
        zoomBadgeLabel.wantsLayer = true
        zoomBadgeLabel.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.66).cgColor
        zoomBadgeLabel.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        zoomBadgeLabel.layer?.borderWidth = 0.75
        zoomBadgeLabel.layer?.cornerRadius = 10
        zoomBadgeLabel.alphaValue = 0
        addSubview(zoomBadgeLabel)
    }

    @objc private func actionCopy() { entry?.copyImageToPasteboard() }
    @objc private func actionSave() { entry?.saveImageToDisk() }
    @objc private func actionDock() { entry?.dockToNearestOuterEdge() }
    @objc private func actionClose() {
        guard let entry else { return }
        entry.controller?.close(itemId: entry.itemId)
    }
}
