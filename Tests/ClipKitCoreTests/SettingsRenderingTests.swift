import AppKit
import SwiftUI
import XCTest
@testable import ClipKitCore

final class SettingsRenderingTests: XCTestCase {
    @MainActor
    func testAllSettingsPanesRenderAtCompactAndRegularWindowSizes() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-settings-render-\(UUID().uuidString)")
        let suite = "clipkit-render-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        defaults.set(false, forKey: "clipkit.iCloudSyncEnabled")
        defaults.set("never", forKey: "clipkit.autoPurgePreset")
        defaults.set(0, forKey: "clipkit.maxTemporaryItems")
        let settings = AppSettings(defaults: defaults)
        let vm = ClipStoreViewModel(store: try SQLiteStore(dbURL: directory.appendingPathComponent("test.sqlite")),
                                    assetStore: AssetStore(baseDirectory: directory), settings: settings)
        vm.monitor.stop()
        vm.purgeScheduler.stop()
        // An isolated fixture also exercises existing groups and long labels.
        _ = vm.createGroup(name: "常用话术与项目交付资料")
        settings.autoPurgePreset = "customHours"
        settings.customPurgeHours = 13
        settings.maxTemporaryItems = 2345
        let panes = ["general", "appearance", "notifications", "history", "groups", "iCloud", "privacy", "about"]
        let snapshotDirectory = ProcessInfo.processInfo.environment["CLIPKIT_SETTINGS_SNAPSHOTS"]
        if let snapshotDirectory { try FileManager.default.createDirectory(atPath: snapshotDirectory, withIntermediateDirectories: true) }
        for width in [640, 1060] {
            for pane in panes {
                defaults.set(pane, forKey: "clipkit.settings.selectedPane")
                let root = SettingsRootView(viewModel: vm, onHotkeyChanged: { _ in true })
                    .defaultAppStorage(defaults)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 760),
                                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: .aqua)
                let hosting = NSHostingView(rootView: root)
                window.contentView = hosting
                window.orderFront(nil)
                try await Task.sleep(for: .milliseconds(80))
                hosting.layoutSubtreeIfNeeded()
                XCTAssertEqual(hosting.frame.width, CGFloat(width), accuracy: 1, pane)
                func findSplit(_ view: NSView) -> NSSplitView? {
                    if let split = view as? NSSplitView { return split }
                    return view.subviews.lazy.compactMap { findSplit($0) }.first
                }
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(findSplit(hosting)?.arrangedSubviews.first).frame.width, 188, pane)
                if let snapshotDirectory {
                    let image = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                    hosting.cacheDisplay(in: hosting.bounds, to: image)
                    let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: snapshotDirectory).appendingPathComponent("\(pane)-\(width).png"))
                }
                window.close()
                window.contentView = nil
            }
        }
        XCTAssertEqual(settings.customPurgeHours, 13)
        XCTAssertEqual(settings.maxTemporaryItems, 2345)
    }

    @MainActor
    func testRenderDocsPreviewsWhenRequested() async throws {
        guard let outputPath = ProcessInfo.processInfo.environment["CLIPKIT_RENDER_DOCS_PREVIEWS"],
              !outputPath.isEmpty else {
            return
        }

        _ = NSApplication.shared
        let outURL = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-docs-preview-\(UUID().uuidString)")
        let suite = "clipkit-docs-preview-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        defaults.set(false, forKey: "clipkit.iCloudSyncEnabled")
        defaults.set("7d", forKey: "clipkit.autoPurgePreset")
        defaults.set("appearance", forKey: "clipkit.settings.selectedPane")

        let settings = AppSettings(defaults: defaults)
        settings.enableHaptics = true
        settings.hapticStrength = .strong
        settings.showMenuBarIcon = false

        let store = try SQLiteStore(dbURL: directory.appendingPathComponent("preview.sqlite"))
        let assetStore = AssetStore(baseDirectory: directory)
        let vm = ClipStoreViewModel(store: store, assetStore: assetStore, settings: settings, syncRootURL: directory, asynchronousUI: false)
        vm.monitor.stop()
        vm.purgeScheduler.stop()

        let codeGroup = try XCTUnwrap(vm.createGroup(name: "常用代码", icon: "terminal.fill", colorHex: "#007AFF"))
        let relayGroup = try XCTUnwrap(vm.createGroup(name: "账号接力", icon: "key.fill", colorHex: "#34C759"))
        let noteGroup = try XCTUnwrap(vm.createGroup(name: "常用话术", icon: "text.bubble.fill", colorHex: "#FF9500"))

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let sampleItems: [ClipItem] = [
            ClipItem(
                groupId: relayGroup.id,
                isPinned: true,
                title: "测试环境登录",
                contentType: .text,
                plainText: "demo_admin@example.com",
                contentHash: AssetStore.sha256Hex(of: "demo_admin@example.com"),
                sourceAppBundleId: "com.apple.Safari",
                sourceAppName: "Safari",
                createdAt: nowMs - 60_000,
                lastCopiedAt: nowMs - 60_000,
                updatedAt: nowMs - 60_000,
                followUpSteps: [
                    ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true),
                    ClipFollowUpStep(label: "环境码", text: "STAGE-2026", isSensitive: false)
                ]
            ),
            ClipItem(
                groupId: codeGroup.id,
                title: "Release 打包命令",
                contentType: .text,
                plainText: "xcrun swift build -c release && ./scripts/build_dmg.sh",
                contentHash: AssetStore.sha256Hex(of: "xcrun swift build -c release && ./scripts/build_dmg.sh"),
                sourceAppBundleId: "com.apple.Terminal",
                sourceAppName: "终端",
                createdAt: nowMs - 180_000,
                lastCopiedAt: nowMs - 180_000,
                updatedAt: nowMs - 180_000
            ),
            ClipItem(
                contentType: .color,
                plainText: "#2563EB",
                contentHash: AssetStore.sha256Hex(of: "#2563EB"),
                sourceAppBundleId: "com.apple.Preview",
                sourceAppName: "预览",
                createdAt: nowMs - 420_000,
                lastCopiedAt: nowMs - 420_000,
                updatedAt: nowMs - 420_000
            ),
            ClipItem(
                contentType: .url,
                plainText: "https://github.com/aibinzhang712/ClipKit-Paste-open",
                contentHash: AssetStore.sha256Hex(of: "https://github.com/aibinzhang712/ClipKit-Paste-open"),
                sourceAppBundleId: "com.apple.Safari",
                sourceAppName: "Safari",
                createdAt: nowMs - 900_000,
                lastCopiedAt: nowMs - 900_000,
                updatedAt: nowMs - 900_000
            ),
            ClipItem(
                groupId: noteGroup.id,
                title: "发版前自检清单",
                contentType: .text,
                plainText: "1. 核对版本号、签名与 SHA-256 校验和\n2. 更新中英文 README 与 CHANGELOG",
                contentHash: AssetStore.sha256Hex(of: "发版前自检清单"),
                sourceAppBundleId: "com.apple.Notes",
                sourceAppName: "备忘录",
                createdAt: nowMs - 1_500_000,
                lastCopiedAt: nowMs - 1_500_000,
                updatedAt: nowMs - 1_500_000
            ),
            ClipItem(
                contentType: .text,
                plainText: "let summary = try syncEngine.syncNow(scope: .persistentGroupsOnly, maxImageMB: 10)",
                contentHash: AssetStore.sha256Hex(of: "syncEngine.syncNow"),
                sourceAppBundleId: "com.apple.dt.Xcode",
                sourceAppName: "Xcode",
                createdAt: nowMs - 2_400_000,
                lastCopiedAt: nowMs - 2_400_000,
                updatedAt: nowMs - 2_400_000
            ),
            ClipItem(
                contentType: .text,
                plainText: "ClipKit Paste — Native macOS 27 Liquid Glass clipboard history & permanent snippets.",
                contentHash: AssetStore.sha256Hex(of: "ClipKit Paste tagline"),
                sourceAppBundleId: "com.apple.Notes",
                sourceAppName: "备忘录",
                createdAt: nowMs - 3_600_000,
                lastCopiedAt: nowMs - 3_600_000,
                updatedAt: nowMs - 3_600_000
            )
        ]

        for item in sampleItems {
            try store.upsertItem(item)
        }
        vm.selectedGroupId = nil
        vm.reloadFromDisk()
        vm.selectedItemId = sampleItems[0].id
        vm.selectedItemIds = [sampleItems[0].id]

        func renderToPNG<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name, filename: String) async throws {
            let nsAppearance = NSAppearance(named: appearance)
            let window = NSWindow(
                contentRect: NSRect(x: -16000, y: -16000, width: size.width, height: size.height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isReleasedWhenClosed = false
            window.appearance = nsAppearance
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = nsAppearance
            window.contentView = hosting
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(160))
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))

            let scale: CGFloat = 2.0
            let pxW = Int(size.width * scale)
            let pxH = Int(size.height * scale)
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pxW,
                pixelsHigh: pxH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                XCTFail("Failed to allocate bitmap rep for \(filename)")
                return
            }
            rep.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: outURL.appendingPathComponent(filename))
            window.close()
            window.contentView = nil
        }

        func makePanelCard(isDark: Bool) -> some View {
            ZStack {
                if isDark {
                    LinearGradient(
                        colors: [
                            Color(red: 0.07, green: 0.10, blue: 0.17),
                            Color(red: 0.10, green: 0.16, blue: 0.27),
                            Color(red: 0.06, green: 0.08, blue: 0.14)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [Color(red: 0.18, green: 0.45, blue: 0.96).opacity(0.32), .clear],
                        center: UnitPoint(x: 0.18, y: 0.16),
                        startRadius: 10,
                        endRadius: 240
                    )
                    RadialGradient(
                        colors: [Color(red: 0.15, green: 0.68, blue: 0.85).opacity(0.22), .clear],
                        center: UnitPoint(x: 0.85, y: 0.84),
                        startRadius: 10,
                        endRadius: 220
                    )
                } else {
                    LinearGradient(
                        colors: [
                            Color(red: 0.87, green: 0.91, blue: 0.98),
                            Color(red: 0.93, green: 0.95, blue: 0.99),
                            Color(red: 0.84, green: 0.89, blue: 0.97)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [Color(red: 0.25, green: 0.56, blue: 0.98).opacity(0.24), .clear],
                        center: UnitPoint(x: 0.16, y: 0.16),
                        startRadius: 10,
                        endRadius: 240
                    )
                    RadialGradient(
                        colors: [Color(red: 0.44, green: 0.72, blue: 0.96).opacity(0.24), .clear],
                        center: UnitPoint(x: 0.86, y: 0.85),
                        startRadius: 10,
                        endRadius: 220
                    )
                }

                ClipMainPanelView(viewModel: vm)
                    .frame(width: 360, height: 600)
                    .background(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(isDark
                                  ? Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.86)
                                  : Color.white.opacity(0.84))
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.08), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(isDark ? 0.45 : 0.14), radius: isDark ? 26 : 22, x: 0, y: 12)
            }
            .frame(width: 424, height: 664)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .environment(\.colorScheme, isDark ? .dark : .light)
        }

        // 1. Dark Mode Main Panel Preview (All 7 items)
        try await renderToPNG(makePanelCard(isDark: true), size: CGSize(width: 424, height: 664), appearance: .darkAqua, filename: "panel-dark.png")

        // 2. Light Mode Main Panel Preview (All 7 items)
        try await renderToPNG(makePanelCard(isDark: false), size: CGSize(width: 424, height: 664), appearance: .aqua, filename: "panel-light.png")

        // 3. Batch Multi-Select + Compact Dual-Row Paste Bar Preview (Light)
        vm.targetApplicationName = "Xcode"
        vm.selectedItemIds = [sampleItems[1].id, sampleItems[3].id, sampleItems[4].id]
        vm.selectedItemId = sampleItems[4].id
        try await renderToPNG(makePanelCard(isDark: false), size: CGSize(width: 424, height: 664), appearance: .aqua, filename: "panel-batch.png")

        // 4. Pinyin Initials Search Highlight Preview (Dark: "fbq" -> "发版前自检清单")
        vm.selectedItemIds = []
        vm.searchText = "fbq"
        try await renderToPNG(makePanelCard(isDark: true), size: CGSize(width: 424, height: 664), appearance: .darkAqua, filename: "panel-search.png")
    }
}
