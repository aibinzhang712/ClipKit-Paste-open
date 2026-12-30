import AppKit
import Carbon.HIToolbox
import QuickLookUI
import SwiftUI

@MainActor
public final class SettingsWindowController {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?
    private var keyMonitor: Any?
    private let viewModel: ClipStoreViewModel
    private let onHotkeyChanged: (HotkeyBinding) -> Bool
    private let onPreviewNotch: (() -> Bool)?

    public init(
        viewModel: ClipStoreViewModel,
        onHotkeyChanged: @escaping (HotkeyBinding) -> Bool,
        onPreviewNotch: (() -> Bool)? = nil
    ) {
        self.viewModel = viewModel
        self.onHotkeyChanged = onHotkeyChanged
        self.onPreviewNotch = onPreviewNotch
    }

    isolated deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
    }

    public func show() {
        if let window {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }

        let root = SettingsRootView(
            viewModel: viewModel,
            onHotkeyChanged: onHotkeyChanged,
            onPreviewNotch: onPreviewNotch
        )
        let hosting = NSHostingView(rootView: root)
        let available = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size ?? NSSize(width: 1150, height: 800)
        let defaultSize = NSSize(
            width: max(640, min(900, available.width - 40)),
            height: max(440, min(680, available.height - 60))
        )
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "设置"
        win.contentMinSize = NSSize(width: 640, height: 440)
        win.toolbarStyle = .unified
        win.standardWindowButton(.zoomButton)?.isEnabled = false
        win.contentView = hosting
        win.center()
        win.setFrameAutosaveName("ClipKitPasteSettingsWindow.v2")
        win.isReleasedWhenClosed = false
        self.window = win
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak win] event in
            guard let win, event.window === win, win.isKeyWindow,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return event }
            switch Int(event.keyCode) {
            case kVK_ANSI_Q:
                NSApp.terminate(nil)
                return nil
            case kVK_ANSI_W:
                win.performClose(nil)
                return nil
            default:
                return event
            }
        }

        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Finish any active numeric edit before tearing down the SwiftUI tree.
                self.window?.makeFirstResponder(nil)
                if let monitor = self.keyMonitor {
                    NSEvent.removeMonitor(monitor)
                    self.keyMonitor = nil
                }
                self.window?.contentView = nil
                self.window = nil
                if let obs = self.closeObserver {
                    NotificationCenter.default.removeObserver(obs)
                    self.closeObserver = nil
                }
            }
        }

        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }

    fileprivate func finishEditing() {
        window?.makeFirstResponder(nil)
    }
}

@MainActor
public final class ClipAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var openPanelMenuItem: NSMenuItem?
    private var hotkeyWarningMenuItem: NSMenuItem?
    private var pauseMenuItem: NSMenuItem?
    private var ocrMenuItem: NSMenuItem?
    private var queueStatusItem: NSMenuItem?
    private var queueNextItem: NSMenuItem?
    private var queueStopItem: NSMenuItem?
    private var viewModel: ClipStoreViewModel?
    private var panelCoordinator: PanelCoordinator?
    private var settingsController: SettingsWindowController?
    private var notchNotifications: ClipboardNotchController?

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installStandardHiddenMainMenu()
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let appIcon = NSImage(byReferencing: iconURL) as NSImage? {
            NSApp.applicationIconImage = appIcon
        }

        do {
            let store = try SQLiteStore()
            let assetStore = AssetStore()
            let vm = ClipStoreViewModel(store: store, assetStore: assetStore, settings: .shared, asynchronousUI: true)
            self.viewModel = vm

            let coordinator = PanelCoordinator(viewModel: vm)
            self.panelCoordinator = coordinator
            let notch = ClipboardNotchController(settings: vm.settings)
            self.notchNotifications = notch
            coordinator.attachNotchController(notch)
            vm.onClipboardNotice = { [weak notch] notice in notch?.present(notice) }
            notch.onRevealError = { [weak coordinator, weak vm] in
                guard let coordinator, let vm else { return }
                if coordinator.isMainPanelVisible {
                    coordinator.mainPanel.makeKeyAndOrderFront(nil)
                    vm.revealNextUnavailablePasteItem()
                } else {
                    coordinator.showMainPanelAtCursor()
                }
            }

            let settingsCtrl = SettingsWindowController(
                viewModel: vm,
                onHotkeyChanged: { [weak coordinator] binding in
                    return GlobalHotkeyManager.shared.register(binding: binding) { [weak coordinator] in
                        coordinator?.toggleMainPanel()
                    }
                },
                onPreviewNotch: { [weak notch] in
                    notch?.previewNotification() ?? false
                }
            )
            self.settingsController = settingsCtrl

            vm.onOpenSettings = { [weak vm, weak coordinator, weak settingsCtrl] in
                if let coordinator, let vm, !vm.isWindowPinned {
                    coordinator.hideAllPanels(restorePreviousApp: false)
                }
                settingsCtrl?.show()
            }

            if !GlobalHotkeyManager.shared.register(binding: vm.settings.hotkey, onToggle: { [weak coordinator] in
                coordinator?.toggleMainPanel()
            }) {
                vm.hotkeyRegistrationError = "快捷键 \(vm.settings.hotkey.displayString) 注册失败（可能被其他应用占用），原设置已保留。可从菜单栏打开设置重试。"
            }

            setupStatusBarItem()
            vm.onPasteStatusChanged = { [weak self] status, active in
                guard let self else { return }
                let badge: String
                let hasIssue = self.viewModel?.hasUnresolvedPasteIssue == true
                if active {
                    badge = " …"
                } else if let progress = self.viewModel?.pasteQueueBadge {
                    badge = " \(progress)"
                } else if hasIssue {
                    badge = " !"
                } else {
                    badge = ""
                }
                self.statusItem?.button?.attributedTitle = NSAttributedString(string: badge, attributes: [
                    .foregroundColor: hasIssue && !active ? NSColor.systemRed : NSColor.labelColor,
                    .font: NSFont.systemFont(ofSize: 12, weight: .semibold)
                ])
                self.statusItem?.button?.toolTip = status ?? "ClipKit Paste · 点击打开，右键显示菜单"
            }
            vm.onPauseStateChanged = { [weak self] paused, _ in
                self?.syncStatusItemPauseIcon(paused: paused)
            }
            vm.pasteService.access.checkAtLaunch()
        } catch {
            let alert = NSAlert()
            alert.messageText = "ClipKit Paste 初始化失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        viewModel?.pasteService.access.refresh()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        viewModel?.pasteService.access.dismissReminder()
        HapticService.shutdown()
        panelCoordinator?.stopRelay()
        PinnedImageController.shared.closeAll()
        QuickSlotManager.shared.stop()
        notchNotifications?.stop()
        settingsController?.finishEditing()
        GlobalHotkeyManager.shared.unregisterCurrentHotKey()
        GlobalHotkeyManager.shared.setPreviewEscapeIntercept(enabled: false)
        viewModel?.monitor.stop()
        viewModel?.purgeScheduler.stop()
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "ClipKit Paste")
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(handleStatusItemClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "ClipKit Paste · 点击打开，右键显示菜单"
        }
        self.statusItem = item
        item.isVisible = viewModel?.settings.showMenuBarIcon ?? false
        observeMenuBarIconPreference()
    }

    /// Mirrors the preference onto the live status item and keeps watching it, so
    /// toggling in Settings takes effect immediately instead of on next launch.
    ///
    /// `withObservationTracking` fires on the property's willSet, so the re-arm is
    /// hopped to the main actor first — reading the value inline would see the old one.
    private func observeMenuBarIconPreference() {
        withObservationTracking {
            _ = viewModel?.settings.showMenuBarIcon
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.statusItem?.isVisible = self.viewModel?.settings.showMenuBarIcon ?? false
                self.observeMenuBarIconPreference()
            }
        }
    }

    private var statusButtonAnchor: CGRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    @objc private func handleStatusItemClick() {
        guard let button = statusItem?.button else { return }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            buildStatusMenu().popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.minY), in: button)
        } else {
            panelCoordinator?.toggleMainPanel(menuBarAnchor: statusButtonAnchor)
        }
    }

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        let openItem = NSMenuItem(
            title: "打开主面板 (\(viewModel?.settings.hotkey.displayString ?? "⌘~"))",
            action: #selector(handleTogglePanel),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)
        openPanelMenuItem = openItem

        let hotkeyWarning = NSMenuItem(
            title: "快捷键未生效，前往设置重试…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ""
        )
        hotkeyWarning.target = self
        hotkeyWarning.isHidden = true
        menu.addItem(hotkeyWarning)
        hotkeyWarningMenuItem = hotkeyWarning
        let queueStatus = NSMenuItem(title: "逐项粘贴", action: nil, keyEquivalent: "")
        queueStatus.isEnabled = false
        menu.addItem(queueStatus)
        queueStatusItem = queueStatus
        let queueNext = NSMenuItem(title: "准备下一项", action: #selector(handleQueueNext), keyEquivalent: "")
        queueNext.target = self
        menu.addItem(queueNext)
        queueNextItem = queueNext
        let queueStop = NSMenuItem(title: "停止逐项粘贴", action: #selector(handleQueueStop), keyEquivalent: "")
        queueStop.target = self
        menu.addItem(queueStop)
        queueStopItem = queueStop

        let pauseItem = NSMenuItem(
            title: "暂停剪贴板监听",
            action: nil,
            keyEquivalent: ""
        )
        let pauseSubmenu = NSMenu()
        let pause15Item = NSMenuItem(title: "暂停 15 分钟", action: #selector(handlePause15Minutes), keyEquivalent: "")
        pause15Item.target = self
        pauseSubmenu.addItem(pause15Item)
        let pause60Item = NSMenuItem(title: "暂停 1 小时", action: #selector(handlePause60Minutes), keyEquivalent: "")
        pause60Item.target = self
        pauseSubmenu.addItem(pause60Item)
        let pauseForeverItem = NSMenuItem(title: "暂停直到手动恢复", action: #selector(handlePauseIndefinitely), keyEquivalent: "")
        pauseForeverItem.target = self
        pauseSubmenu.addItem(pauseForeverItem)
        pauseSubmenu.addItem(.separator())
        let resumeItem = NSMenuItem(title: "恢复剪贴板监听", action: #selector(handleResumeCapture), keyEquivalent: "")
        resumeItem.target = self
        pauseSubmenu.addItem(resumeItem)
        pauseItem.submenu = pauseSubmenu
        menu.addItem(pauseItem)
        self.pauseMenuItem = pauseItem

        let ocrItem = NSMenuItem(
            title: "图片 OCR 文字识别",
            action: #selector(handleToggleOCR),
            keyEquivalent: ""
        )
        ocrItem.target = self
        menu.addItem(ocrItem)
        self.ocrMenuItem = ocrItem

        let syncItem = NSMenuItem(
            title: "立即同步 iCloud 云盘",
            action: #selector(handleSyncNow),
            keyEquivalent: ""
        )
        syncItem.target = self
        menu.addItem(syncItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "设置…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 ClipKit Paste",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func handleTogglePanel() {
        panelCoordinator?.toggleMainPanel(menuBarAnchor: statusButtonAnchor)
    }

    @objc private func handlePause15Minutes() {
        viewModel?.pauseCapture(forMinutes: 15)
    }

    @objc private func handlePause60Minutes() {
        viewModel?.pauseCapture(forMinutes: 60)
    }

    @objc private func handlePauseIndefinitely() {
        viewModel?.pauseCapture(forMinutes: nil)
    }

    @objc private func handleResumeCapture() {
        viewModel?.resumeCapture()
    }

    private func syncStatusItemPauseIcon(paused: Bool) {
        if let button = statusItem?.button {
            let symbol = paused ? "pause.circle" : "doc.on.clipboard"
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "ClipKit Paste")
            button.image?.isTemplate = true
        }
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        let hotkeyDisplay = viewModel?.settings.hotkey.displayString ?? "⌘~"
        let hasHotkeyError = viewModel?.hotkeyRegistrationError != nil
        openPanelMenuItem?.title = hasHotkeyError
            ? "打开主面板（\(hotkeyDisplay) 未生效）"
            : "打开主面板 (\(hotkeyDisplay))"
        hotkeyWarningMenuItem?.isHidden = !hasHotkeyError

        let progress = viewModel?.activePasteStatusSummary
        queueStatusItem?.title = progress ?? "粘贴"
        queueStatusItem?.isHidden = progress == nil
        queueNextItem?.isHidden = viewModel?.pasteQueueProgress == nil
        queueStopItem?.isHidden = !(viewModel?.isAutomaticPasteActive == true || viewModel?.pasteQueueProgress != nil)
        queueStopItem?.title = viewModel?.isAutomaticPasteActive == true ? "停止粘贴操作" : "停止逐项粘贴"
        let isPaused = viewModel?.isCapturePaused == true
        pauseMenuItem?.title = isPaused ? "剪贴板监听（已暂停）" : "暂停剪贴板监听"
        pauseMenuItem?.state = isPaused ? .on : .off
        ocrMenuItem?.state = (viewModel?.settings.enableOCR == true) ? .on : .off
    }

    @objc private func handleQueueNext() { viewModel?.onConfirmPasteQueue?() }
    @objc private func handleQueueStop() { viewModel?.stopPasteOperations() }

    @objc private func handleToggleOCR() {
        guard let viewModel else { return }
        viewModel.settings.enableOCR.toggle()
        ocrMenuItem?.state = viewModel.settings.enableOCR ? .on : .off
    }

    @objc private func handleSyncNow() {
        viewModel?.triggerSyncNow(silent: false)
    }

    @objc private func handleOpenSettings() {
        QuickSlotManager.shared.refreshTapPermissionState()
        settingsController?.show()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }

    /// Accessory apps have no visible menu bar, but installing a standard hidden Edit menu
    /// enables native Cmd+C / Cmd+A / Cmd+V / Cmd+Z responder-chain routing inside
    /// QLPreviewPanel (Live Text copy, Markup) as well as Settings and popover editors.
    private func installStandardHiddenMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 ClipKit Paste", action: #selector(handleQuit), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - App-Level Quick Look Responder Fallback

    public nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated {
            panelCoordinator?.quickLookController.isSessionActive == true
        }
    }

    public nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            guard let ql = panelCoordinator?.quickLookController else { return }
            panel.dataSource = ql
            panel.delegate = ql
        }
    }

    public nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }
}
