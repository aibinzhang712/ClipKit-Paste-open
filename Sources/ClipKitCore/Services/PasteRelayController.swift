import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import SwiftUI

public struct PasteRelayStep: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let stepNumber: Int
    public let label: String
    public let text: String
    public let isSensitive: Bool
    public var isCompleted: Bool
    public let clipItem: ClipItem?

    public init(
        id: UUID = UUID(),
        stepNumber: Int,
        label: String,
        text: String,
        isSensitive: Bool,
        isCompleted: Bool = false,
        clipItem: ClipItem? = nil
    ) {
        self.id = id
        self.stepNumber = stepNumber
        self.label = label
        self.text = text
        self.isSensitive = isSensitive
        self.isCompleted = isCompleted
        self.clipItem = clipItem
    }
}

public enum RelayPhase: Equatable, Sendable {
    case active
    case completed(clearedSensitive: Bool)
}

@MainActor
private final class PasteRelayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class PasteRelayHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Manages multi-step follow-up paste relay sessions with a non-activating floating HUD.
/// Advances strictly on explicit user `⌘V` keystrokes or direct chip clicks—never on background clipboard reads.
@MainActor
@Observable
public final class PasteRelayController {
    public private(set) var isVisible: Bool = false
    public private(set) var sourceTitle: String = ""
    public private(set) var steps: [PasteRelayStep] = []
    public private(set) var activeStepIndex: Int = 0
    public private(set) var preloadedStepIndex: Int? = nil
    public private(set) var phase: RelayPhase = .active
    public private(set) var isExpanded: Bool = false
    public private(set) var remainingSeconds: Int? = nil
    public var revealedStepIds: Set<UUID> = []

    public var showsSensitiveAutoClearHint: Bool {
        settings.relayAutoClearSensitive && steps.contains(where: \.isSensitive)
    }

    public var showsDrawerFooter: Bool {
        showsSensitiveAutoClearHint || remainingSeconds != nil
    }

    private static let elevationInset: CGFloat = 14
    private static let cornerRadius: CGFloat = 14

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let pasteService: PasteService
    @ObservationIgnored private let monitor: ClipboardMonitor
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let presentsHUDWindow: Bool
    @ObservationIgnored private let installGlobalKeyMonitor: Bool
    @ObservationIgnored private let isSecureInputEnabled: @MainActor () -> Bool
    @ObservationIgnored private let isCommandKeyPressed: @MainActor () -> Bool
    @ObservationIgnored private let pasteCommandSender: @MainActor () -> Bool
    @ObservationIgnored private let step1SettleDelay: Duration
    @ObservationIgnored private let postPasteSettleDelay: Duration
    @ObservationIgnored private let secureReadSettleDelay: Duration
    @ObservationIgnored private let sensitiveClearDelay: Duration
    @ObservationIgnored private let completedHideDelay: Duration
    @ObservationIgnored private let idleTimeoutOverride: Duration?

    @ObservationIgnored var notchHostAvailable: (@MainActor () -> Bool)?
    @ObservationIgnored var onNotchRelayStateChanged: (@MainActor () -> Void)?

    private var usesNotchHUD: Bool {
        presentsHUDWindow && (notchHostAvailable?() == true)
    }

    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var activePublication: PublishedPaste?
    @ObservationIgnored private var expectedChangeCount: Int?
    @ObservationIgnored private var lastSensitiveChangeCount: Int?
    @ObservationIgnored private var usedSensitiveStep: Bool = false
    @ObservationIgnored private var isQueueSession: Bool = false
    @ObservationIgnored private var lastEscapePressedInstant: ContinuousClock.Instant? = nil
    @ObservationIgnored private var ignoreGlobalPasteUntil: ContinuousClock.Instant = ContinuousClock.now
    @ObservationIgnored private var globalKeyMonitor: Any?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    @ObservationIgnored private var panel: PasteRelayPanel?
    @ObservationIgnored private var hostingView: PasteRelayHostingView<PasteRelayPillView>?
    @ObservationIgnored private var materialContentView: PanelMaterialContentView?
    @ObservationIgnored private var windowMoveObserver: NSObjectProtocol?
    @ObservationIgnored private var isProgrammaticFrameUpdate: Bool = false

    init(
        settings: AppSettings,
        pasteService: PasteService,
        monitor: ClipboardMonitor,
        pasteboard: NSPasteboard = .general,
        presentsHUDWindow: Bool = true,
        installGlobalKeyMonitor: Bool? = nil,
        isSecureInputEnabled: (@MainActor () -> Bool)? = nil,
        isCommandKeyPressed: (@MainActor () -> Bool)? = nil,
        pasteCommandSender: (@MainActor () -> Bool)? = nil,
        step1SettleDelay: Duration = .milliseconds(320),
        postPasteSettleDelay: Duration = .milliseconds(280),
        secureReadSettleDelay: Duration = .milliseconds(650),
        sensitiveClearDelay: Duration = .milliseconds(1400),
        completedHideDelay: Duration = .milliseconds(1000),
        idleTimeout: Duration? = nil
    ) {
        self.settings = settings
        self.pasteService = pasteService
        self.monitor = monitor
        self.pasteboard = pasteboard
        self.presentsHUDWindow = presentsHUDWindow
        self.installGlobalKeyMonitor = installGlobalKeyMonitor ?? presentsHUDWindow
        self.isSecureInputEnabled = isSecureInputEnabled ?? { IsSecureEventInputEnabled() }
        self.isCommandKeyPressed = isCommandKeyPressed ?? {
            CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
        }
        self.pasteCommandSender = pasteCommandSender ?? {
            let target = NSWorkspace.shared.frontmostApplication
            return pasteService.access.check(for: target, showReminder: true) && PasteService.sendCommandV()
        }
        self.step1SettleDelay = step1SettleDelay
        self.postPasteSettleDelay = postPasteSettleDelay
        self.secureReadSettleDelay = secureReadSettleDelay
        self.sensitiveClearDelay = sensitiveClearDelay
        self.completedHideDelay = completedHideDelay
        self.idleTimeoutOverride = idleTimeout
    }

    isolated deinit {
        watchTask?.cancel()
        idleTask?.cancel()
        dismissTask?.cancel()
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
        }
        if let windowMoveObserver {
            NotificationCenter.default.removeObserver(windowMoveObserver)
        }
        panel?.orderOut(nil)
    }

    public func startRelay(
        for item: ClipItem,
        step1Completed: Bool,
        step1ChangeCount: Int?,
        anchorPoint: CGPoint
    ) {
        guard item.hasFollowUpSteps else { return }
        resetStateForNewRelay()

        let titleTrimmed = item.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = CardPresentationMetrics.analyzeText(item.plainText, maxPreviewChars: 24).previewText
        self.sourceTitle = (titleTrimmed?.isEmpty == false ? titleTrimmed! : fallbackTitle)

        var built: [PasteRelayStep] = [
            PasteRelayStep(
                id: item.id,
                stepNumber: 1,
                label: step1Completed ? "第 1 步" : "点回原输入框",
                text: item.plainText,
                isSensitive: false,
                isCompleted: step1Completed
            )
        ]
        for (idx, step) in item.followUpSteps.enumerated() {
            built.append(
                PasteRelayStep(
                    id: step.id,
                    stepNumber: idx + 2,
                    label: step.displayLabel(stepNumber: idx + 2),
                    text: step.text,
                    isSensitive: step.isSensitive,
                    isCompleted: false
                )
            )
        }

        self.steps = built
        self.isQueueSession = false
        self.phase = .active
        self.isExpanded = !settings.relayDefaultCollapsed
        self.revealedStepIds = []
        self.usedSensitiveStep = false
        self.lastSensitiveChangeCount = nil
        self.expectedChangeCount = step1ChangeCount
        self.activeStepIndex = step1Completed ? 1 : 0
        self.preloadedStepIndex = step1Completed ? nil : 0
        self.isVisible = true

        installPasteKeyMonitorIfNeeded()
        resetIdleTimer()
        if usesNotchHUD {
            onNotchRelayStateChanged?()
        } else if presentsHUDWindow {
            presentPanel(near: anchorPoint)
        }

        let token = generation
        if step1Completed {
            watchTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.waitForStep1SettleAndPreloadNext(expectedStep1ChangeCount: step1ChangeCount, token: token)
            }
        } else if let step1ChangeCount {
            watchClipboardOwnership(expectedChangeCount: step1ChangeCount, token: token)
        }
    }

    /// Starts an interactive multi-item paste queue (unified into the Relay HUD & Notch pipeline).
    /// Preloads item 1 immediately so the user simply presses `⌘V` repeatedly in the target app (`⇧⌘V` skips, `Esc×2` cancels).
    public func startItemQueue(items: [ClipItem], anchorPoint: CGPoint) {
        guard !items.isEmpty else { return }
        resetStateForNewRelay()

        self.isQueueSession = true
        self.sourceTitle = "排队粘贴 · \(items.count) 项"
        self.steps = items.enumerated().map { idx, item in
            let titleText = item.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = item.cardPreviewText.isEmpty
                ? item.contentType.displayName
                : CardPresentationMetrics.analyzeText(item.cardPreviewText, maxPreviewChars: 24).previewText
            let label = (titleText?.isEmpty == false) ? titleText! : fallback
            return PasteRelayStep(
                id: item.id,
                stepNumber: idx + 1,
                label: label,
                text: item.plainText,
                isSensitive: false,
                isCompleted: false,
                clipItem: item
            )
        }
        self.phase = .active
        self.isExpanded = !settings.relayDefaultCollapsed
        self.revealedStepIds = []
        self.usedSensitiveStep = false
        self.lastSensitiveChangeCount = nil
        self.activeStepIndex = 0
        self.preloadedStepIndex = nil
        self.isVisible = true

        installPasteKeyMonitorIfNeeded()
        resetIdleTimer()
        if usesNotchHUD {
            onNotchRelayStateChanged?()
        } else if presentsHUDWindow {
            presentPanel(near: anchorPoint)
        }
        preloadStep(at: 0)
        HapticService.levelChange()
    }

    /// Skips the currently preloaded step (`⇧⌘V`) and advances immediately to the next item/step.
    public func skipCurrentStep() {
        guard isVisible, case .active = phase else { return }
        let idx = preloadedStepIndex ?? activeStepIndex
        guard steps.indices.contains(idx) else { return }
        watchTask?.cancel()
        watchTask = nil
        activePublication = nil
        preloadedStepIndex = nil
        steps[idx].isCompleted = true
        advanceAfterCompleting(index: idx)
    }

    public func handleUserCommandVPressed() {
        guard isVisible, case .active = phase, let index = preloadedStepIndex else { return }
        guard ContinuousClock.now >= ignoreGlobalPasteUntil else { return }
        if let expected = expectedChangeCount, pasteboard.changeCount != expected {
            dismiss(clearSensitiveIfOwned: false)
            return
        }
        consumePreloadedStep(at: index, expectedChangeCount: expectedChangeCount)
    }

    private func consumePreloadedStep(at index: Int, expectedChangeCount expected: Int?) {
        guard isVisible, case .active = phase, steps.indices.contains(index) else { return }
        guard preloadedStepIndex == index else { return }

        preloadedStepIndex = nil
        activePublication = nil
        resetIdleTimer()
        syncHUDLayout(preserveOrigin: true)

        let token = generation
        watchTask?.cancel()
        watchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do { try await Task.sleep(for: self.postPasteSettleDelay) } catch { return }
            guard !Task.isCancelled, self.generation == token else { return }
            if let expected, self.pasteboard.changeCount != expected {
                self.dismiss(clearSensitiveIfOwned: false)
                return
            }
            if self.steps.indices.contains(index) {
                self.steps[index].isCompleted = true
                if self.steps[index].isSensitive {
                    self.usedSensitiveStep = true
                }
            }
            self.advanceAfterCompleting(index: index)
        }
    }

    public func triggerDirectPaste(stepIndex: Int) {
        guard isVisible, case .active = phase, steps.indices.contains(stepIndex) else { return }
        generation &+= 1
        let token = generation
        watchTask?.cancel()
        watchTask = nil
        dismissTask?.cancel()
        dismissTask = nil
        activePublication = nil
        resetIdleTimer()

        let step = steps[stepIndex]
        let previousChangeCount = pasteboard.changeCount
        let changeCount: Int
        if let clipItem = step.clipItem {
            changeCount = pasteService.writeToPasteboard(item: clipItem, plainTextOnly: false)
        } else {
            changeCount = pasteService.writePlainText(step.text, sensitive: step.isSensitive, to: pasteboard)
        }
        guard changeCount != previousChangeCount else { return }

        monitor.suppressNextChange(changeCount: changeCount)
        expectedChangeCount = changeCount
        activeStepIndex = stepIndex
        preloadedStepIndex = nil
        if step.isSensitive {
            lastSensitiveChangeCount = changeCount
            usedSensitiveStep = true
        }
        ignoreGlobalPasteUntil = ContinuousClock.now + .milliseconds(450)
        syncHUDLayout(preserveOrigin: true)

        if pasteCommandSender() {
            watchTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do { try await Task.sleep(for: self.postPasteSettleDelay) } catch { return }
                guard !Task.isCancelled, self.generation == token else { return }
                if self.pasteboard.changeCount != changeCount {
                    self.dismiss(clearSensitiveIfOwned: false)
                    return
                }
                if self.steps.indices.contains(stepIndex) {
                    self.steps[stepIndex].isCompleted = true
                }
                self.advanceAfterCompleting(index: stepIndex)
            }
        } else {
            preloadedStepIndex = stepIndex
            syncHUDLayout(preserveOrigin: true)
            watchClipboardOwnership(expectedChangeCount: changeCount, token: token)
        }
    }

    public func toggleExpanded() {
        isExpanded.toggle()
        resetIdleTimer()
        syncHUDLayout(preserveOrigin: true)
        HapticService.alignment()
    }

    public func toggleReveal(stepId: UUID) {
        if revealedStepIds.contains(stepId) {
            revealedStepIds.remove(stepId)
        } else {
            revealedStepIds.insert(stepId)
        }
        resetIdleTimer()
        syncHUDLayout(preserveOrigin: true)
    }

    public func dismiss(clearSensitiveIfOwned: Bool = true, clearPreloadedSubStepIfOwned: Bool = false) {
        generation &+= 1
        watchTask?.cancel(); watchTask = nil
        idleTask?.cancel(); idleTask = nil
        dismissTask?.cancel(); dismissTask = nil
        removePasteKeyMonitor()

        if clearPreloadedSubStepIfOwned,
           let preloaded = preloadedStepIndex, preloaded > 0,
           let expected = expectedChangeCount {
            _ = pasteService.clearPasteboardIfOwned(expectedChangeCount: expected, monitor: monitor, on: pasteboard)
        }
        if clearSensitiveIfOwned, settings.relayAutoClearSensitive, let expected = lastSensitiveChangeCount {
            _ = pasteService.clearPasteboardIfOwned(expectedChangeCount: expected, monitor: monitor, on: pasteboard)
        }
        hideAndReleasePanel()
    }

    // MARK: - Internal Relay State Machine

    private func resetStateForNewRelay() {
        generation &+= 1
        watchTask?.cancel(); watchTask = nil
        idleTask?.cancel(); idleTask = nil
        dismissTask?.cancel(); dismissTask = nil
        removePasteKeyMonitor()
        activePublication = nil
        expectedChangeCount = nil
        lastSensitiveChangeCount = nil
        usedSensitiveStep = false
        isQueueSession = false
        lastEscapePressedInstant = nil
        remainingSeconds = nil
        ignoreGlobalPasteUntil = ContinuousClock.now
    }

    private func installPasteKeyMonitorIfNeeded() {
        guard installGlobalKeyMonitor, globalKeyMonitor == nil else { return }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard !event.isARepeat else { return }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let code = Int(event.keyCode)
            if code == kVK_ANSI_V && mods == .command {
                MainActor.assumeIsolated {
                    self?.handleUserCommandVPressed()
                }
            } else if code == kVK_ANSI_V && mods == [.command, .shift] {
                MainActor.assumeIsolated {
                    self?.skipCurrentStep()
                }
            } else if code == kVK_Escape && mods.isEmpty {
                MainActor.assumeIsolated {
                    self?.handleGlobalEscapePressed()
                }
            }
        }
    }

    private func handleGlobalEscapePressed() {
        guard isVisible, case .active = phase else { return }
        let now = ContinuousClock.now
        if let prev = lastEscapePressedInstant, (now - prev) <= .milliseconds(450) {
            lastEscapePressedInstant = nil
            HapticService.generic()
            dismiss(clearSensitiveIfOwned: true, clearPreloadedSubStepIfOwned: true)
        } else {
            lastEscapePressedInstant = now
        }
    }

    private func removePasteKeyMonitor() {
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
    }

    private func waitForStep1SettleAndPreloadNext(expectedStep1ChangeCount: Int?, token: UInt64) async {
        do { try await Task.sleep(for: step1SettleDelay) } catch { return }
        guard !Task.isCancelled, generation == token else { return }
        if let expectedStep1ChangeCount, pasteboard.changeCount != expectedStep1ChangeCount {
            dismiss(clearSensitiveIfOwned: false)
            return
        }
        if settings.relayAutoPreloadNext, steps.indices.contains(1) {
            preloadStep(at: 1)
        } else if let expectedStep1ChangeCount {
            watchClipboardOwnership(expectedChangeCount: expectedStep1ChangeCount, token: token)
        }
    }

    private func preloadStep(at index: Int) {
        guard steps.indices.contains(index), (isQueueSession || settings.relayAutoPreloadNext) else { return }
        let step = steps[index]
        let pub: PublishedPaste?
        if let clipItem = step.clipItem {
            pub = pasteService.writeReadTrackedItem(clipItem, to: pasteboard)
        } else {
            pub = pasteService.writeReadTrackedPlainText(step.text, sensitive: step.isSensitive, to: pasteboard)
        }
        guard let pub else {
            return
        }

        monitor.suppressNextChange(changeCount: pub.changeCount)
        activePublication = pub
        expectedChangeCount = pub.changeCount
        activeStepIndex = index
        preloadedStepIndex = index
        if step.isSensitive {
            lastSensitiveChangeCount = pub.changeCount
        }
        syncHUDLayout(preserveOrigin: true)
        watchPreloadedStep(at: index, initialPublication: pub, token: generation)
    }

    private func watchPreloadedStep(at index: Int, initialPublication: PublishedPaste, token: UInt64) {
        watchTask?.cancel()
        watchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let settleDeadline = ContinuousClock.now + self.secureReadSettleDelay
            var observedNonSecureInput = !self.isSecureInputEnabled()
            var readReceiptTainted = false
            var armedForSecurePaste = false
            var lastCommandKeyInstant: ContinuousClock.Instant? = nil

            while !Task.isCancelled && self.generation == token {
                if self.pasteboard.changeCount != initialPublication.changeCount {
                    self.dismiss(clearSensitiveIfOwned: false)
                    return
                }

                let now = ContinuousClock.now
                let inSecureInput = self.isSecureInputEnabled()
                let hasRead = initialPublication.receipt.hasBeenRead

                if self.isCommandKeyPressed() {
                    lastCommandKeyInstant = now
                }

                if !inSecureInput {
                    observedNonSecureInput = true
                    armedForSecurePaste = false
                }

                if hasRead && !armedForSecurePaste {
                    readReceiptTainted = true
                }

                if !readReceiptTainted && !hasRead && !armedForSecurePaste
                    && observedNonSecureInput && inSecureInput && now >= settleDeadline {
                    armedForSecurePaste = true
                }

                if armedForSecurePaste && hasRead {
                    let commandRecentlyHeld = lastCommandKeyInstant.map { now <= $0 + .milliseconds(500) } ?? false
                    if commandRecentlyHeld {
                        self.consumePreloadedStep(at: index, expectedChangeCount: initialPublication.changeCount)
                        return
                    } else {
                        readReceiptTainted = true
                        armedForSecurePaste = false
                    }
                }

                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
        }
    }

    private func watchClipboardOwnership(expectedChangeCount expected: Int, token: UInt64) {
        watchTask?.cancel()
        watchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.generation == token {
                if self.pasteboard.changeCount != expected {
                    self.dismiss(clearSensitiveIfOwned: false)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
        }
    }

    private func advanceAfterCompleting(index: Int) {
        if let nextIndex = steps.indices.first(where: { $0 > index && !steps[$0].isCompleted }) {
            activeStepIndex = nextIndex
            resetIdleTimer()
            HapticService.levelChange()
            if isQueueSession || settings.relayAutoPreloadNext {
                preloadStep(at: nextIndex)
            } else {
                preloadedStepIndex = nil
                syncHUDLayout(preserveOrigin: true)
            }
        } else {
            completeRelay()
        }
    }

    private func completeRelay() {
        HapticService.levelChange()
        watchTask?.cancel(); watchTask = nil
        idleTask?.cancel(); idleTask = nil
        removePasteKeyMonitor()
        activePublication = nil
        preloadedStepIndex = nil
        remainingSeconds = nil
        let expectedSensitive = (settings.relayAutoClearSensitive && usedSensitiveStep) ? lastSensitiveChangeCount : nil
        phase = .completed(clearedSensitive: false)
        syncHUDLayout(preserveOrigin: true)

        let token = generation
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if let expectedSensitive {
                do { try await Task.sleep(for: self.sensitiveClearDelay) } catch { return }
                guard !Task.isCancelled, self.generation == token else { return }
                let cleared = self.pasteService.clearPasteboardIfOwned(
                    expectedChangeCount: expectedSensitive,
                    monitor: self.monitor,
                    on: self.pasteboard
                )
                self.phase = .completed(clearedSensitive: cleared)
                self.syncHUDLayout(preserveOrigin: true)
            }
            do { try await Task.sleep(for: self.completedHideDelay) } catch { return }
            guard !Task.isCancelled, self.generation == token else { return }
            self.hideAndReleasePanel()
        }
    }

    private func resetIdleTimer() {
        idleTask?.cancel()
        idleTask = nil
        let token = generation

        if let override = idleTimeoutOverride {
            let secs = max(1, Int(ceil(Double(override.components.seconds) + Double(override.components.attoseconds) / 1e18)))
            remainingSeconds = secs
            idleTask = Task { @MainActor [weak self] in
                guard let self else { return }
                if override < .seconds(1) {
                    do { try await Task.sleep(for: override) } catch { return }
                    guard !Task.isCancelled, self.generation == token else { return }
                    self.dismiss(clearSensitiveIfOwned: true, clearPreloadedSubStepIfOwned: true)
                    return
                }
                var remaining = secs
                while remaining > 0 {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard !Task.isCancelled, self.generation == token else { return }
                    remaining -= 1
                    self.remainingSeconds = remaining > 0 ? remaining : nil
                }
                self.dismiss(clearSensitiveIfOwned: true, clearPreloadedSubStepIfOwned: true)
            }
            return
        }

        let totalSeconds = settings.relayIdleTimeoutSeconds
        guard totalSeconds > 0 else {
            remainingSeconds = nil
            return
        }
        remainingSeconds = totalSeconds
        idleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var remaining = totalSeconds
            while remaining > 0 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled, self.generation == token else { return }
                remaining -= 1
                self.remainingSeconds = remaining > 0 ? remaining : nil
            }
            self.dismiss(clearSensitiveIfOwned: true, clearPreloadedSubStepIfOwned: true)
        }
    }

    private func syncHUDLayout(preserveOrigin: Bool) {
        if usesNotchHUD {
            onNotchRelayStateChanged?()
        } else if presentsHUDWindow {
            updatePanelLayout(preserveOrigin: preserveOrigin)
        }
    }

    private func hideAndReleasePanel() {
        let notifyNotch = usesNotchHUD
        removePasteKeyMonitor()
        if let windowMoveObserver {
            NotificationCenter.default.removeObserver(windowMoveObserver)
            self.windowMoveObserver = nil
        }
        isVisible = false
        steps = []
        preloadedStepIndex = nil
        activePublication = nil
        expectedChangeCount = nil
        lastSensitiveChangeCount = nil
        usedSensitiveStep = false
        remainingSeconds = nil
        revealedStepIds = []
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        hostingView = nil
        materialContentView = nil
        if notifyNotch {
            onNotchRelayStateChanged?()
        }
    }

    // MARK: - Floating Non-Activating Glass HUD

    private func presentPanel(near anchorPoint: CGPoint) {
        ensurePanel()
        guard let panel else { return }
        let visualSize = measureVisualSize()
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(anchorPoint) }
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let constrainedVisual: CGRect
        if let saved = settings.savedRelayPosition {
            let screen = NSScreen.screens.first { $0.panelPositionID == saved.screenID } ?? pointerScreen
            let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            constrainedVisual = saved.frame(size: visualSize, visibleFrame: visibleFrame)
        } else {
            let visibleFrame = pointerScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let x = visibleFrame.midX - visualSize.width / 2
            let y = visibleFrame.maxY - visualSize.height - 12
            constrainedVisual = WindowAnchorCalculator.constrainPanelFrame(
                CGRect(origin: CGPoint(x: x, y: y), size: visualSize),
                visibleFrame: visibleFrame
            )
        }

        setVisualFrame(constrainedVisual, on: panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    private func handlePanelDidMove() {
        guard !isProgrammaticFrameUpdate,
              let panel, panel.isVisible, isVisible else { return }
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let visual = panel.frame.insetBy(dx: Self.elevationInset, dy: Self.elevationInset)
        settings.savedRelayPosition = SavedPanelPosition(
            screenID: screen.panelPositionID,
            frame: visual,
            visibleFrame: screen.visibleFrame
        )
        resetIdleTimer()
    }

    private func updatePanelLayout(preserveOrigin: Bool) {
        guard let panel, let hostingView else { return }
        hostingView.rootView = PasteRelayPillView(controller: self)
        let visualSize = measureVisualSize()
        let currentVisual = panel.frame.insetBy(dx: Self.elevationInset, dy: Self.elevationInset)
        let origin = preserveOrigin
            ? CGPoint(x: currentVisual.minX, y: currentVisual.maxY - visualSize.height)
            : currentVisual.origin
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let constrainedVisual = WindowAnchorCalculator.constrainPanelFrame(
            CGRect(origin: origin, size: visualSize),
            visibleFrame: visibleFrame
        )
        setVisualFrame(constrainedVisual, on: panel)
    }

    private func measureVisualSize() -> CGSize {
        guard let hostingView else { return CGSize(width: 268, height: 36) }
        hostingView.invalidateIntrinsicContentSize()
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        return CGSize(
            width: min(max(fitting.width, 224), 280).rounded(),
            height: min(max(fitting.height, 34), 360).rounded()
        )
    }

    private func setVisualFrame(_ visual: CGRect, on panel: NSPanel) {
        isProgrammaticFrameUpdate = true
        defer { isProgrammaticFrameUpdate = false }
        let inset = Self.elevationInset
        panel.setFrame(visual.insetBy(dx: -inset, dy: -inset), display: true)
    }

    private func ensurePanel() {
        if panel != nil {
            materialContentView?.glassTransparency = settings.glassTransparency
            hostingView?.rootView = PasteRelayPillView(controller: self)
            return
        }
        let inset = Self.elevationInset
        let cornerRadius = Self.cornerRadius
        let initialVisualSize = CGSize(width: 268, height: 36)
        let windowSize = CGSize(
            width: initialVisualSize.width + inset * 2,
            height: initialVisualSize.height + inset * 2
        )
        let panel = PasteRelayPanel(
            contentRect: NSRect(origin: .zero, size: windowSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .utilityWindow

        let visualBounds = NSRect(origin: .zero, size: initialVisualSize)
        let canvas = PanelElevationView(
            frame: NSRect(origin: .zero, size: windowSize),
            inset: inset,
            cornerRadius: cornerRadius
        )
        let surface = PanelSurfaceView(
            frame: visualBounds.offsetBy(dx: inset, dy: inset),
            cornerRadius: cornerRadius
        )

        let glass = NSGlassEffectView(frame: visualBounds)
        glass.autoresizingMask = [.width, .height]
        glass.style = .regular
        glass.cornerRadius = cornerRadius
        glass.effectIsInteractive = false
        glass.tintColor = nil

        let material = PanelMaterialContentView(
            frame: visualBounds,
            cornerRadius: cornerRadius,
            glassTransparency: settings.glassTransparency
        )
        let hosting = PasteRelayHostingView(rootView: PasteRelayPillView(controller: self))
        hosting.safeAreaRegions = []
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.frame = material.bounds
        hosting.autoresizingMask = [.width, .height]

        material.addSubview(hosting)
        glass.contentView = material
        surface.addSubview(glass)
        surface.addSubview(PanelContourView(frame: visualBounds, cornerRadius: cornerRadius))
        canvas.addSubview(surface)
        panel.contentView = canvas

        windowMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handlePanelDidMove()
            }
        }

        self.panel = panel
        self.hostingView = hosting
        self.materialContentView = material
    }
}
