import AppKit
import Observation
import SwiftUI

@MainActor
private final class ClipboardNotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class ClipboardNotchHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Transient two-wing MacBook notch notifications and interactive Dynamic Island drawers.
/// No idle window, polling, global input monitor, or activation is required.
@MainActor
@Observable
final class ClipboardNotchController {
    private struct CachedGeometry: Codable, Equatable {
        let screenWidth: CGFloat
        let screenHeight: CGFloat
        let offsetX: CGFloat
        let width: CGFloat
        let height: CGFloat

        func rect(on screen: NSScreen) -> CGRect {
            CGRect(x: screen.frame.minX + offsetX, y: screen.frame.maxY - height, width: width, height: height)
        }
    }

    private(set) var notice: ClipboardNotice?
    private(set) var isExpanded = false
    private(set) var notchSize = CGSize(width: 220, height: 38)
    private(set) var wingWidth: CGFloat = 150
    private(set) var relayDrawerHeight: CGFloat = 0
    private(set) var relayController: PasteRelayController?
    private(set) weak var viewModel: ClipStoreViewModel?
    @ObservationIgnored var onRevealError: (() -> Void)?
    @ObservationIgnored var isMainPanelVisible: (() -> Bool)?
    @ObservationIgnored var onBlindPasteSlot: ((Int) -> Void)?
    @ObservationIgnored var onPasteTranslatedText: ((String, ClipItem, Bool) -> Void)?
    @ObservationIgnored var onResumeCapture: (() -> Void)?
    @ObservationIgnored var onAvailabilityChanged: ((Bool) -> Void)?

    var isNotchAvailable: Bool {
        if geometry == nil { refreshGeometry() }
        return geometry != nil
    }

    var isQuickSlotDialActive: Bool {
        isNotchAvailable && viewModel?.showQuickSlotDial == true
    }

    var activeTranslationItem: ClipItem? {
        guard isNotchAvailable,
              let id = viewModel?.translatingItemId else { return nil }
        return viewModel?.allItems.first(where: { $0.id == id })
    }

    var isRelayActive: Bool {
        relayController?.isVisible == true
    }

    var hasInteractiveNotchMode: Bool {
        isQuickSlotDialActive || activeTranslationItem != nil || isRelayActive
    }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var panel: ClipboardNotchPanel?
    @ObservationIgnored private var geometry: CGRect?
    @ObservationIgnored private var screenFrame: CGRect?
    @ObservationIgnored private var pendingNotice: ClipboardNotice?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var collapseTask: Task<Void, Never>?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var spaceObserver: NSObjectProtocol?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var cachedGeometry: [String: CachedGeometry] = [:]
    private static let cacheKey = "clipkit.notchNotificationGeometry.v1"

    init(settings: AppSettings) {
        self.settings = settings
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cache = try? JSONDecoder().decode([String: CachedGeometry].self, from: data) {
            cachedGeometry = cache
        }
        refreshGeometry()
        settings.onNotchNotificationSettingsChanged = { [weak self] in self?.preferencesChanged() }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshGeometry() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshGeometry() }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isExpanded else { return }
                self.refreshGeometry()
                self.panel?.orderFrontRegardless()
            }
        }
    }

    isolated deinit {
        dismissTask?.cancel()
        collapseTask?.cancel()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        panel?.orderOut(nil)
    }

    func attachRelayController(_ relay: PasteRelayController) {
        self.relayController = relay
    }

    func attachWorkspace(
        viewModel: ClipStoreViewModel,
        isMainPanelVisible: @escaping () -> Bool,
        onBlindPasteSlot: @escaping (Int) -> Void,
        onPasteTranslatedText: @escaping (String, ClipItem, Bool) -> Void,
        onResumeCapture: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.isMainPanelVisible = isMainPanelVisible
        self.onBlindPasteSlot = onBlindPasteSlot
        self.onPasteTranslatedText = onPasteTranslatedText
        self.onResumeCapture = onResumeCapture
    }

    func syncRelayPresentation() {
        syncInteractivePresentation()
    }

    func syncInteractivePresentation() {
        guard hasInteractiveNotchMode else {
            relayDrawerHeight = 0
            if notice == nil && panel != nil {
                hide()
            }
            return
        }
        refreshGeometry()
        guard geometry != nil else { return }
        dismissTask?.cancel(); dismissTask = nil
        collapseTask?.cancel(); collapseTask = nil
        pendingNotice = nil
        notice = nil
        generation &+= 1
        let token = generation
        ensurePanel()
        layoutPanel()
        panel?.ignoresMouseEvents = false
        panel?.orderFrontRegardless()
        if !isExpanded {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token, self.hasInteractiveNotchMode else { return }
                self.isExpanded = true
            }
        }
    }

    func resumeCaptureFromNotch() {
        pendingNotice = nil
        hide(immediately: true)
        onResumeCapture?()
    }

    func present(_ notice: ClipboardNotice) {
        if hasInteractiveNotchMode && notice.kind != .pasteError && notice.kind != .capturePaused && notice.kind != .captureResumed {
            return
        }
        guard settings.allowsNotchNotification(notice.kind) else { return }
        // Let an error remain readable; coalesce later successes into one slot.
        if self.notice?.kind == .pasteError && isExpanded && notice.kind != .pasteError {
            pendingNotice = notice
            return
        }
        pendingNotice = nil
        show(notice)
    }

    /// Trigger an immediate visual preview on the built-in notch display from Settings.
    @discardableResult
    func previewNotification() -> Bool {
        refreshGeometry()
        guard geometry != nil else { return false }
        let sample = ClipboardNotice(kind: .copySuccess, count: 1, detail: "⌘~ 粘贴")
        pendingNotice = nil
        show(sample, bypassPreference: true)
        return true
    }

    func revealError() {
        guard notice?.kind == .pasteError, isExpanded else { return }
        pendingNotice = nil
        hide(immediately: true)
        onRevealError?()
    }

    func stop() {
        pendingNotice = nil
        hide(immediately: true)
    }

    private func show(_ notice: ClipboardNotice, bypassPreference: Bool = false) {
        guard bypassPreference || settings.allowsNotchNotification(notice.kind) else { return }
        refreshGeometry()
        guard geometry != nil else { return }
        dismissTask?.cancel()
        collapseTask?.cancel()
        generation &+= 1
        let token = generation
        self.notice = notice
        ensurePanel()
        layoutPanel()
        panel?.ignoresMouseEvents = !(notice.kind == .pasteError || notice.kind == .capturePaused)
        panel?.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token,
                  bypassPreference || self.settings.allowsNotchNotification(notice.kind) else { return }
            self.isExpanded = true
        }
        dismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: notice.kind == .pasteError ? .seconds(4) : .milliseconds(2600)) }
            catch { return }
            guard let self, self.generation == token else { return }
            if let pending = self.pendingNotice, self.settings.allowsNotchNotification(pending.kind) {
                self.pendingNotice = nil
                self.show(pending)
            } else {
                self.pendingNotice = nil
                self.hide()
            }
        }
    }

    private func preferencesChanged() {
        if let pendingNotice, !settings.allowsNotchNotification(pendingNotice.kind) { self.pendingNotice = nil }
        guard let notice, !settings.allowsNotchNotification(notice.kind) else { return }
        if let pendingNotice {
            self.pendingNotice = nil
            show(pendingNotice)
        } else {
            hide()
        }
    }

    private func hide(immediately: Bool = false) {
        dismissTask?.cancel()
        collapseTask?.cancel()
        generation &+= 1
        let token = generation
        isExpanded = false
        panel?.ignoresMouseEvents = true
        if immediately || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            releasePanel()
            return
        }
        collapseTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self, self.generation == token else { return }
            self.releasePanel()
        }
    }

    private func releasePanel() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        notice = nil
        relayDrawerHeight = 0
        dismissTask = nil
        collapseTask = nil
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let panel = ClipboardNotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .stationary, .fullScreenAuxiliary, .ignoresCycle, .fullScreenDisallowsTiling]
        panel.appearance = NSAppearance(named: .darkAqua)
        let hosting = ClipboardNotchHostingView(rootView: ClipboardNotchView(controller: self))
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.panel = panel
    }

    private func refreshGeometry() {
        var resolved: (NSScreen, CGRect)?
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  CGDisplayIsBuiltin(number.uint32Value) != 0 else { continue }
            if screen.safeAreaInsets.top >= 24, let left = screen.auxiliaryTopLeftArea,
               let right = screen.auxiliaryTopRightArea, right.minX > left.maxX {
                let spec = CachedGeometry(screenWidth: screen.frame.width, screenHeight: screen.frame.height,
                                          offsetX: left.maxX - screen.frame.minX,
                                          width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
                let id = screen.panelPositionID
                if cachedGeometry[id] != spec {
                    cachedGeometry[id] = spec
                    if let data = try? JSONEncoder().encode(cachedGeometry) { UserDefaults.standard.set(data, forKey: Self.cacheKey) }
                }
                resolved = (screen, spec.rect(on: screen))
                break
            }
            // Fullscreen can temporarily zero the safe area; only reuse geometry
            // captured from this exact built-in display at the current resolution.
            if let spec = cachedGeometry[screen.panelPositionID], spec.screenWidth == screen.frame.width,
               spec.screenHeight == screen.frame.height, spec.width > 0, spec.height >= 24 {
                resolved = (screen, spec.rect(on: screen))
            }
        }
        guard let (screen, rect) = resolved else {
            geometry = nil
            screenFrame = nil
            pendingNotice = nil
            hide(immediately: true)
            onAvailabilityChanged?(false)
            return
        }
        geometry = rect
        screenFrame = screen.frame
        if notchSize != rect.size { notchSize = rect.size }
        let width = min(150, max(0, (screen.frame.width - rect.width - 24) / 2))
        if wingWidth != width { wingWidth = width }
        onAvailabilityChanged?(true)
        layoutPanel()
    }

    private func layoutPanel() {
        if isQuickSlotDialActive {
            relayDrawerHeight = 166
        } else if activeTranslationItem != nil {
            relayDrawerHeight = 204
        } else if let relay = relayController, relay.isVisible,
                  case .active = relay.phase, relay.isExpanded {
            let visibleCount = (relay.steps.first?.isCompleted == true)
                ? max(0, relay.steps.count - 1)
                : relay.steps.count
            let footerHeight: CGFloat = relay.showsDrawerFooter ? 26 : 0
            relayDrawerHeight = CGFloat(visibleCount) * 40 + 16 + footerHeight
        } else {
            relayDrawerHeight = 0
        }
        guard let panel, let geometry, let screenFrame else { return }
        let width = min(screenFrame.width, notchSize.width + wingWidth * 2 + 24)
        let height = notchSize.height + relayDrawerHeight + (relayDrawerHeight > 0 ? 12 : 8)
        let frame = CGRect(x: geometry.midX - width / 2, y: screenFrame.maxY - height, width: width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }
}
