import AppKit
import Observation
import SwiftUI

/// Permission state is for display only. Each paste checks the live grant.
@MainActor
@Observable
final class PasteAccessController {
    private(set) var warning: String?
    @ObservationIgnored private var target: NSRunningApplication?
    @ObservationIgnored private var reminder: NSPanel?
    @ObservationIgnored private var recheckTask: Task<Void, Never>?

    func checkAtLaunch() {
        guard !check(for: nil) else { return }
        // Give a login launch time to settle. If the picker has already opened,
        // its inline warning takes over and no extra window is needed.
        recheckTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            guard let self, !self.refresh() else { return }
            self.presentReminder()
        }
    }

    func pickerWillOpen(for app: NSRunningApplication?) {
        dismissReminder()
        check(for: app)
    }

    @discardableResult
    func check(for app: NSRunningApplication?, showReminder: Bool = false) -> Bool {
        target = app
        if PasteService.isAccessibilityTrusted(for: app) {
            let recovered = warning != nil
            warning = nil
            dismissReminder()
            if recovered { QuickSlotManager.shared.refreshTapPermissionState() }
            return true
        }
        if let name = app?.localizedName, PasteService.isAccessibilityTrusted() {
            warning = "缺少向「\(name)」自动粘贴的辅助功能权限"
        } else {
            warning = "未开启辅助功能，无法自动粘贴"
        }
        if showReminder { presentReminder() }
        return false
    }

    @discardableResult
    func refresh() -> Bool {
        check(for: target?.isTerminated == false ? target : nil)
    }

    func openSettings() {
        dismissReminder()
        _ = PasteService.isAccessibilityTrusted(prompt: true, for: target)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        if !refresh() { watchForGrant() }
    }

    // The picker is nonactivating, so returning from System Settings need not
    // activate ClipKit. Poll only for a bounded time while permission is missing.
    private func watchForGrant() {
        recheckTask?.cancel()
        recheckTask = Task { @MainActor [weak self] in
            for _ in 0..<60 {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, !self.refresh() else { return }
            }
        }
    }

    func dismissReminder() {
        recheckTask?.cancel()
        recheckTask = nil
        reminder?.orderOut(nil)
        reminder = nil
    }

    private func presentReminder() {
        guard reminder == nil, let warning else { return }
        let view = NSHostingView(rootView: VStack(alignment: .leading, spacing: 12) {
            Label(warning, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("请在系统设置的“隐私与安全性 → 辅助功能”中允许 ClipKit Paste。授权前可在面板按 ⌥↩ 仅复制，再到目标位置按 ⌘V。")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("稍后") { [weak self] in self?.dismissReminder() }
                Button("打开系统设置") { [weak self] in self?.openSettings() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 380))
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: view.fittingSize),
            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.title = "ClipKit Paste"
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.contentView = view
        panel.center()
        reminder = panel
        panel.orderFrontRegardless()
        watchForGrant()
    }
}
