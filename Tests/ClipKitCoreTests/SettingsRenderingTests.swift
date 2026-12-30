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
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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
        settings.enableQuickSlots = true
        settings.playCopySound = true
        settings.copySoundStyle = CopySoundStyle.minimalCopy.rawValue
        settings.relayAutoPreloadNext = true
        settings.relayAutoClearSensitive = true
        settings.relayDefaultCollapsed = false
        settings.relayIdleTimeoutSeconds = 30
        settings.panelPositionMode = .caret
        settings.ignoredBundleIds = ["com.apple.Passwords", "com.apple.keychainaccess"]

        let store = try SQLiteStore(dbURL: directory.appendingPathComponent("preview.sqlite"))
        let assetStore = AssetStore(baseDirectory: directory)
        let vm = ClipStoreViewModel(store: store, assetStore: assetStore, settings: settings, syncRootURL: directory, asynchronousUI: false)
        vm.monitor.stop()
        vm.purgeScheduler.stop()

        let codeGroup = try XCTUnwrap(vm.createGroup(name: "常用代码", icon: "terminal.fill", colorHex: "#007AFF"))
        let relayGroup = try XCTUnwrap(vm.createGroup(name: "账号接力", icon: "key.fill", colorHex: "#34C759"))
        let noteGroup = try XCTUnwrap(vm.createGroup(name: "常用话术", icon: "text.bubble.fill", colorHex: "#FF9500"))

        // Load real app icon so About pane and window previews use the official Liquid Glass icon
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let icnsURL = repoRoot.appendingPathComponent("Resources/AppIcon.icns")
        if let appIcon = NSImage(contentsOf: icnsURL) {
            NSApp.applicationIconImage = appIcon
        }

        // Synthesize a crisp 1280x800 sample screenshot PNG (zero personal data)
        func makeSyntheticSampleScreenshotPNG() -> Data {
            let width: CGFloat = 1280
            let height: CGFloat = 800
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(width),
                pixelsHigh: Int(height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )!
            rep.size = NSSize(width: width, height: height)
            let ctx = NSGraphicsContext(bitmapImageRep: rep)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            let cg = ctx.cgContext
            let cs = CGColorSpaceCreateDeviceRGB()

            // Deep midnight cobalt backdrop
            let bgGrad = CGGradient(
                colorsSpace: cs,
                colors: [
                    CGColor(colorSpace: cs, components: [0.07, 0.11, 0.21, 1.0])!,
                    CGColor(colorSpace: cs, components: [0.09, 0.18, 0.34, 1.0])!,
                    CGColor(colorSpace: cs, components: [0.05, 0.08, 0.15, 1.0])!
                ] as CFArray,
                locations: [0.0, 0.55, 1.0]
            )!
            cg.drawLinearGradient(bgGrad, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])

            // Ambient blue glow
            let glow = CGGradient(
                colorsSpace: cs,
                colors: [
                    CGColor(colorSpace: cs, components: [0.16, 0.52, 1.0, 0.35])!,
                    CGColor(colorSpace: cs, components: [0.16, 0.52, 1.0, 0.0])!
                ] as CFArray,
                locations: [0.0, 1.0]
            )!
            cg.drawRadialGradient(glow, startCenter: CGPoint(x: 320, y: 560), startRadius: 20, endCenter: CGPoint(x: 320, y: 560), endRadius: 520, options: [])

            // Glass window card
            let cardRect = CGRect(x: 88, y: 88, width: width - 176, height: height - 176)
            let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 34, cornerHeight: 34, transform: nil)
            cg.setFillColor(CGColor(colorSpace: cs, components: [0.11, 0.14, 0.21, 0.88])!)
            cg.addPath(cardPath)
            cg.fillPath()
            cg.setStrokeColor(CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.16])!)
            cg.setLineWidth(3)
            cg.addPath(cardPath)
            cg.strokePath()

            // Traffic lights
            let dotColors: [[CGFloat]] = [
                [1.0, 0.37, 0.34, 1.0],
                [1.0, 0.74, 0.18, 1.0],
                [0.16, 0.79, 0.25, 1.0]
            ]
            for (i, c) in dotColors.enumerated() {
                cg.setFillColor(CGColor(colorSpace: cs, components: c)!)
                cg.fillEllipse(in: CGRect(x: 138 + CGFloat(i) * 38, y: height - 156, width: 22, height: 22))
            }

            // Title & status badges
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 44, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            ("ClipKit Paste · Release v1.17.6" as NSString).draw(at: CGPoint(x: 140, y: height - 258), withAttributes: titleAttrs)

            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 26, weight: .medium),
                .foregroundColor: NSColor(calibratedRed: 0.62, green: 0.80, blue: 1.0, alpha: 0.95)
            ]
            ("ARM64 Native · SHA-256 Verified · Zero Dependencies" as NSString).draw(at: CGPoint(x: 140, y: height - 306), withAttributes: subAttrs)

            // Metric bar chart
            let barHeights: [CGFloat] = [120, 185, 150, 235, 290, 250, 325, 280]
            for (idx, bh) in barHeights.enumerated() {
                let bx = 148 + CGFloat(idx) * 124
                let rect = CGRect(x: bx, y: 148, width: 76, height: bh)
                let path = CGPath(roundedRect: rect, cornerWidth: 16, cornerHeight: 16, transform: nil)
                let accentAlpha: CGFloat = idx == 6 ? 0.95 : 0.45 + CGFloat(idx) * 0.05
                cg.setFillColor(CGColor(colorSpace: cs, components: [0.18, 0.56, 1.0, accentAlpha])!)
                cg.addPath(path)
                cg.fillPath()
            }

            NSGraphicsContext.restoreGraphicsState()
            return rep.representation(using: .png, properties: [:])!
        }

        let samplePNG = makeSyntheticSampleScreenshotPNG()
        let savedImage = try XCTUnwrap(assetStore.saveImage(pngData: samplePNG))

        // Synthesize a clean temporary folder inside "Downloads" so the subtitle reads "文件夹 · Downloads"
        let sampleFolder = directory
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent("ClipKit-Release-v1.17.6", isDirectory: true)
        try FileManager.default.createDirectory(at: sampleFolder, withIntermediateDirectories: true)
        try Data("ClipKit Paste v1.17.6 release notes".utf8).write(to: sampleFolder.appendingPathComponent("RELEASE-NOTES.md"))
        try Data("SHA-256 checksums".utf8).write(to: sampleFolder.appendingPathComponent("SHA256SUMS.txt"))

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let loginItem = ClipItem(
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
                ClipFollowUpStep(label: "密码", text: "demo-pass-2026", isSensitive: true),
                ClipFollowUpStep(label: "环境码", text: "STAGE-2026", isSensitive: false)
            ]
        )
        let imageItem = ClipItem(
            contentType: .image,
            plainText: "Release 构建报告",
            assetSha256: savedImage.sha256,
            assetExt: savedImage.ext,
            thumbFilename: savedImage.thumbFilename,
            imageWidth: savedImage.width,
            imageHeight: savedImage.height,
            ocrText: "ClipKit Paste v1.17.6 发版前验证报告\nARM64 原生签名 · SHA-256 校验通过 · 零第三方依赖",
            contentHash: savedImage.sha256,
            sourceAppBundleId: "com.apple.Preview",
            sourceAppName: "预览",
            byteSize: savedImage.byteSize,
            createdAt: nowMs - 120_000,
            lastCopiedAt: nowMs - 120_000,
            updatedAt: nowMs - 120_000
        )
        let cmdItem = ClipItem(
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
        )
        let folderItem = ClipItem(
            contentType: .file,
            plainText: sampleFolder.path,
            filePaths: [sampleFolder.path],
            contentHash: AssetStore.sha256Hex(of: sampleFolder.path),
            sourceAppBundleId: "com.apple.finder",
            sourceAppName: "访达",
            createdAt: nowMs - 240_000,
            lastCopiedAt: nowMs - 240_000,
            updatedAt: nowMs - 240_000
        )
        let colorItem = ClipItem(
            contentType: .color,
            plainText: "#2563EB",
            colorHex: "#2563EB",
            contentHash: AssetStore.sha256Hex(of: "#2563EB"),
            sourceAppBundleId: "com.apple.Preview",
            sourceAppName: "预览",
            createdAt: nowMs - 420_000,
            lastCopiedAt: nowMs - 420_000,
            updatedAt: nowMs - 420_000
        )
        let urlItem = ClipItem(
            contentType: .url,
            plainText: "https://github.com/aibinzhang712/ClipKit-Paste-open",
            contentHash: AssetStore.sha256Hex(of: "https://github.com/aibinzhang712/ClipKit-Paste-open"),
            sourceAppBundleId: "com.apple.Safari",
            sourceAppName: "Safari",
            createdAt: nowMs - 900_000,
            lastCopiedAt: nowMs - 900_000,
            updatedAt: nowMs - 900_000
        )
        let checklistItem = ClipItem(
            groupId: noteGroup.id,
            title: "发版前自检清单",
            contentType: .text,
            plainText: "1. 核对版本号与 SHA-256 校验和\n2. 更新中英文 README 与 CHANGELOG",
            contentHash: AssetStore.sha256Hex(of: "发版前自检清单"),
            sourceAppBundleId: "com.apple.Notes",
            sourceAppName: "备忘录",
            createdAt: nowMs - 1_500_000,
            lastCopiedAt: nowMs - 1_500_000,
            updatedAt: nowMs - 1_500_000
        )
        let shaCmdItem = ClipItem(
            groupId: codeGroup.id,
            title: "SHA-256 完整性校验",
            contentType: .text,
            plainText: "shasum -a 256 -c SHA256SUMS.txt",
            contentHash: AssetStore.sha256Hex(of: "shasum -a 256 -c SHA256SUMS.txt"),
            sourceAppBundleId: "com.apple.Terminal",
            sourceAppName: "终端",
            createdAt: nowMs - 2_000_000,
            lastCopiedAt: nowMs - 2_000_000,
            updatedAt: nowMs - 2_000_000
        )
        let perfItem = ClipItem(
            groupId: codeGroup.id,
            title: "发布前压测配置",
            contentType: .text,
            plainText: "let summary = try syncEngine.syncNow(scope: .persistentGroupsOnly, maxImageMB: 10)",
            contentHash: AssetStore.sha256Hex(of: "syncEngine.syncNow"),
            sourceAppBundleId: "com.apple.dt.Xcode",
            sourceAppName: "Xcode",
            createdAt: nowMs - 2_400_000,
            lastCopiedAt: nowMs - 2_400_000,
            updatedAt: nowMs - 2_400_000
        )

        let sampleItems = [loginItem, imageItem, cmdItem, folderItem, colorItem, urlItem, checklistItem, shaCmdItem, perfItem]
        for item in sampleItems {
            try store.upsertItem(item)
        }

        // Bind quick slots (leave loginItem un-slotted for main panel clarity, then add slot 1 for quick-slot & notch showcases)
        settings.quickSlotBindings = [
            2: cmdItem.id,
            3: checklistItem.id,
            4: imageItem.id,
            5: shaCmdItem.id,
            6: perfItem.id
        ]

        vm.selectedGroupId = nil
        vm.reloadFromDisk()
        vm.selectedItemId = loginItem.id
        vm.selectedItemIds = [loginItem.id]

        func captureViewImage<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name, delayMs: Int = 180) async throws -> NSImage {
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
            try await Task.sleep(for: .milliseconds(delayMs))
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))

            let scale: CGFloat = 2.0
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width * scale),
                pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let image = NSImage(size: size)
            image.addRepresentation(rep)
            window.close()
            window.contentView = nil
            return image
        }

        func renderToPNG<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name, filename: String, delayMs: Int = 180) async throws {
            let image = try await captureViewImage(view, size: size, appearance: appearance, delayMs: delayMs)
            guard let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(filename)")
                return
            }
            try png.write(to: outURL.appendingPathComponent(filename))
        }

        @ViewBuilder
        func wallpaperBackdrop(isDark: Bool) -> some View {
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
                        endRadius: 340
                    )
                    RadialGradient(
                        colors: [Color(red: 0.15, green: 0.68, blue: 0.85).opacity(0.22), .clear],
                        center: UnitPoint(x: 0.85, y: 0.84),
                        startRadius: 10,
                        endRadius: 320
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
                        endRadius: 340
                    )
                    RadialGradient(
                        colors: [Color(red: 0.44, green: 0.72, blue: 0.96).opacity(0.24), .clear],
                        center: UnitPoint(x: 0.86, y: 0.85),
                        startRadius: 10,
                        endRadius: 320
                    )
                }
            }
        }

        func makePanelCard(isDark: Bool) -> some View {
            ZStack {
                wallpaperBackdrop(isDark: isDark)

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

        // 1. Dark Mode Main Panel Preview (Multimodal: Relay + Image + Folder ZIP + Code + Color + URL)
        try await renderToPNG(makePanelCard(isDark: true), size: CGSize(width: 424, height: 664), appearance: .darkAqua, filename: "panel-dark.png", delayMs: 260)

        // 2. Light Mode Main Panel Preview (Multimodal)
        try await renderToPNG(makePanelCard(isDark: false), size: CGSize(width: 424, height: 664), appearance: .aqua, filename: "panel-light.png", delayMs: 260)

        // 3. Batch Multi-Select + Compact Dual-Row Atomic Paste Bar Preview (Light)
        vm.targetApplicationName = "Xcode"
        vm.selectedItemIds = [cmdItem.id, urlItem.id, checklistItem.id]
        vm.selectedItemId = checklistItem.id
        try await renderToPNG(makePanelCard(isDark: false), size: CGSize(width: 424, height: 664), appearance: .aqua, filename: "panel-batch.png", delayMs: 220)

        // 4. Pinyin Initials Search Preview (Dark: "fbq" -> hits Title + Code + Image OCR)
        vm.selectedItemIds = []
        vm.searchText = "fbq"
        vm.selectedItemId = checklistItem.id
        try await renderToPNG(makePanelCard(isDark: true), size: CGSize(width: 424, height: 664), appearance: .darkAqua, filename: "panel-search.png", delayMs: 240)

        // 5. Vision OCR 2-Line Native Yellow Find-Highlight Search Preview (Light: "SHA-256")
        vm.searchText = "SHA-256"
        vm.selectedItemId = imageItem.id
        try await renderToPNG(makePanelCard(isDark: false), size: CGSize(width: 424, height: 664), appearance: .aqua, filename: "panel-ocr-search.png", delayMs: 240)

        // 6. Right-⌘ 3×3 Quick Slot Dial Overlay inside Main Panel (Dark, non-notch fallback view)
        settings.quickSlotBindings[1] = loginItem.id
        vm.searchText = ""
        vm.selectedItemId = loginItem.id
        vm.selectedItemIds = [loginItem.id]
        vm.isNotchIslandAvailable = false
        vm.showQuickSlotDial = true
        try await renderToPNG(makePanelCard(isDark: true), size: CGSize(width: 424, height: 664), appearance: .darkAqua, filename: "panel-quick-slots.png", delayMs: 240)
        vm.showQuickSlotDial = false

        // 7. Follow-Up Relay Editor + Non-Notch Floating Relay Pill Showcase (Wide)
        let isolatedPB = NSPasteboard(name: .init("clipkit-docs-relay-\(UUID().uuidString)"))
        let relayExpanded = PasteRelayController(
            settings: settings,
            pasteService: vm.pasteService,
            monitor: vm.monitor,
            pasteboard: isolatedPB,
            presentsHUDWindow: false,
            installGlobalKeyMonitor: false,
            step1SettleDelay: .milliseconds(10),
            idleTimeout: .seconds(30)
        )
        relayExpanded.startRelay(for: loginItem, step1Completed: true, step1ChangeCount: nil, anchorPoint: .zero)
        try await Task.sleep(for: .milliseconds(120))

        settings.relayDefaultCollapsed = true
        settings.relayIdleTimeoutSeconds = 0
        let relayMini = PasteRelayController(
            settings: settings,
            pasteService: vm.pasteService,
            monitor: vm.monitor,
            pasteboard: NSPasteboard(name: .init("clipkit-docs-relay-mini-\(UUID().uuidString)")),
            presentsHUDWindow: false,
            installGlobalKeyMonitor: false,
            step1SettleDelay: .milliseconds(10),
            idleTimeout: nil
        )
        relayMini.startRelay(for: loginItem, step1Completed: true, step1ChangeCount: nil, anchorPoint: .zero)
        try await Task.sleep(for: .milliseconds(120))
        settings.relayDefaultCollapsed = false
        settings.relayIdleTimeoutSeconds = 30

        let relayWorkflowView = ZStack {
            wallpaperBackdrop(isDark: true)

            HStack(alignment: .center, spacing: 26) {
                // Left: Real Follow-Up Steps Editor
                ClipContentEditorPopoverView(
                    mode: .edit(item: loginItem),
                    groups: vm.groups,
                    onCancel: {},
                    onSaveNew: { _, _, _, _ in },
                    onUpdateCurrent: { _, _, _, _, _ in }
                )
                .frame(width: 390)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(red: 0.12, green: 0.13, blue: 0.17).opacity(0.92))
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.45), radius: 22, x: 0, y: 12)

                // Right: Real Floating Relay Pill (Mini-Capsule + Expanded Card)
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("迷你接力胶囊（默认收起）")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.68))
                        PasteRelayPillView(controller: relayMini)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color(red: 0.12, green: 0.13, blue: 0.17).opacity(0.92))
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9)
                            )
                            .shadow(color: Color.black.opacity(0.38), radius: 14, x: 0, y: 8)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("展开多步接力浮窗（脱敏遮罩 + 自动清空）")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.68))
                        PasteRelayPillView(controller: relayExpanded)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color(red: 0.12, green: 0.13, blue: 0.17).opacity(0.92))
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9)
                            )
                            .shadow(color: Color.black.opacity(0.42), radius: 18, x: 0, y: 10)
                    }
                }
            }
            .padding(28)
        }
        .frame(width: 784, height: 500)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .environment(\.colorScheme, .dark)

        try await renderToPNG(relayWorkflowView, size: CGSize(width: 784, height: 500), appearance: .darkAqua, filename: "panel-relay-workflow.png", delayMs: 220)

        // 8. MacBook Notch Dynamic Island 4-Mode Panorama (Rendered with real ClipboardNotchView)
        let notch = ClipboardNotchController(settings: settings)
        if notch.isNotchAvailable {
            notch.attachWorkspace(
                viewModel: vm,
                isMainPanelVisible: { true },
                onBlindPasteSlot: { _ in },
                onPasteTranslatedText: { _, _, _ in },
                onResumeCapture: {}
            )

            func captureNotchSnapshot(height: CGFloat) async throws -> NSImage {
                let w = notch.notchSize.width + notch.wingWidth * 2 + 16
                let view = ClipboardNotchView(controller: notch)
                    .frame(width: w, height: height, alignment: .top)
                return try await captureViewImage(view, size: CGSize(width: w, height: height), appearance: .darkAqua, delayMs: 140)
            }

            // State A: Copy Success Two-Wing Notice
            notch.present(ClipboardNotice(kind: .copySuccess, count: 1, detail: "⌘~ 粘贴"))
            try await Task.sleep(for: .milliseconds(260))
            let notchCopyImg = try await captureNotchSnapshot(height: 44)
            notch.stop()

            // State B: Capture Paused Alert with Instant Resume Button
            notch.present(ClipboardNotice(kind: .capturePaused, count: 0, detail: "暂停记录剪贴板"))
            try await Task.sleep(for: .milliseconds(260))
            let notchPausedImg = try await captureNotchSnapshot(height: 44)
            notch.stop()

            // State C: Multi-Step Follow-Up Relay Expanded Drawer in Notch
            notch.attachRelayController(relayExpanded)
            notch.syncInteractivePresentation()
            try await Task.sleep(for: .milliseconds(260))
            let notchRelayImg = try await captureNotchSnapshot(height: 168)
            notch.stop()

            // State D: Right-⌘ 3×3 Quick Slot Dial in Notch
            vm.isNotchIslandAvailable = true
            vm.showQuickSlotDial = true
            notch.syncInteractivePresentation()
            try await Task.sleep(for: .milliseconds(260))
            let notchSlotsImg = try await captureNotchSnapshot(height: 212)
            vm.showQuickSlotDial = false
            notch.stop()

            @ViewBuilder
            func notchShowcaseStrip(label: String, image: NSImage, stripHeight: CGFloat) -> some View {
                VStack(alignment: .leading, spacing: 8) {
                    Text(label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.leading, 4)

                    ZStack(alignment: .top) {
                        // Simulated MacBook top bezel + menu bar backdrop
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.14, green: 0.24, blue: 0.44),
                                        Color(red: 0.10, green: 0.17, blue: 0.31)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .overlay(alignment: .top) {
                                HStack {
                                    HStack(spacing: 10) {
                                        Image(systemName: "apple.logo")
                                            .font(.system(size: 12))
                                        Text("ClipKit")
                                            .font(.system(size: 11.5, weight: .semibold))
                                    }
                                    .foregroundStyle(.white.opacity(0.76))
                                    Spacer()
                                    HStack(spacing: 10) {
                                        Image(systemName: "wifi")
                                        Image(systemName: "battery.100percent")
                                        Text("16:30")
                                            .monospacedDigit()
                                    }
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.76))
                                }
                                .padding(.horizontal, 18)
                                .frame(height: 36)
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                            )

                        Image(nsImage: image)
                            .interpolation(.high)
                    }
                    .frame(width: 780, height: stripHeight, alignment: .top)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: Color.black.opacity(0.32), radius: 14, x: 0, y: 6)
                }
            }

            let notchPanorama = ZStack {
                wallpaperBackdrop(isDark: true)

                VStack(alignment: .leading, spacing: 18) {
                    notchShowcaseStrip(label: "① 复制 / 粘贴双翼提示（不抢占前台输入焦点）", image: notchCopyImg, stripHeight: 62)
                    notchShowcaseStrip(label: "② 暂停监听提醒 + 一键立即恢复", image: notchPausedImg, stripHeight: 62)
                    notchShowcaseStrip(label: "③ 多步跟进接力灵动岛抽屉（密码脱敏遮罩 · ⌘V 自动推进 · 超时清空）", image: notchRelayImg, stripHeight: 184)
                    notchShowcaseStrip(label: "④ 右 ⌘ + 1~9 灵动岛快捷盲打槽位盘", image: notchSlotsImg, stripHeight: 226)
                }
                .padding(28)
            }
            .frame(width: 836, height: 730)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .environment(\.colorScheme, .dark)

            try await renderToPNG(notchPanorama, size: CGSize(width: 836, height: 730), appearance: .darkAqua, filename: "notch-dynamic-island.png", delayMs: 200)
        }

        relayExpanded.dismiss(clearSensitiveIfOwned: true)
        relayMini.dismiss(clearSensitiveIfOwned: true)

        // 9–15. Native macOS 27 8-Pane Settings Hub Previews (live GPU compositor capture via screencapture)
        let originalBundleVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        _ = originalBundleVersion
        let versionOverrideScope = PreviewBundleVersionOverride(shortVersion: "1.17.6", buildVersion: "79")
        defer { versionOverrideScope.restore() }

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        func renderSettingsPane(
            pane: String,
            windowSize: CGSize,
            isDark: Bool,
            filename: String,
            setup: (() -> Void)? = nil
        ) async throws {
            setup?()
            defaults.set(pane, forKey: "clipkit.settings.selectedPane")
            let nsAppearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            let root = SettingsRootView(viewModel: vm, onHotkeyChanged: { _ in true })
                .defaultAppStorage(defaults)
                .environment(\.colorScheme, isDark ? .dark : .light)
            let window = NSWindow(
                contentRect: NSRect(x: 160, y: 120, width: windowSize.width, height: windowSize.height),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "ClipKit Paste 设置"
            window.isReleasedWhenClosed = false
            window.appearance = nsAppearance
            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(origin: .zero, size: windowSize)
            hosting.appearance = nsAppearance
            window.contentView = hosting
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await Task.sleep(for: .milliseconds(420))
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(160))

            let rawCaptureURL = directory.appendingPathComponent("raw-\(filename)")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-l", "\(window.windowNumber)", "-o", "-x", rawCaptureURL.path]
            try proc.run()
            proc.waitUntilExit()
            window.close()
            window.contentView = nil

            let captured = try XCTUnwrap(NSImage(contentsOf: rawCaptureURL))
            let imgSize = captured.size

            let outerW = imgSize.width + 72
            let outerH = imgSize.height + 72
            let framed = ZStack {
                wallpaperBackdrop(isDark: isDark)

                Image(nsImage: captured)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: imgSize.width, height: imgSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: Color.black.opacity(isDark ? 0.52 : 0.18), radius: 26, x: 0, y: 14)
            }
            .frame(width: outerW, height: outerH)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .environment(\.colorScheme, isDark ? .dark : .light)

            try await renderToPNG(framed, size: CGSize(width: outerW, height: outerH), appearance: isDark ? .darkAqua : .aqua, filename: filename, delayMs: 140)
        }

        try await renderSettingsPane(
            pane: "appearance",
            windowSize: CGSize(width: 820, height: 610),
            isDark: false,
            filename: "settings-appearance.png"
        )
        try await renderSettingsPane(
            pane: "notifications",
            windowSize: CGSize(width: 820, height: 590),
            isDark: true,
            filename: "settings-notifications.png"
        )
        try await renderSettingsPane(
            pane: "general",
            windowSize: CGSize(width: 820, height: 730),
            isDark: false,
            filename: "settings-general.png"
        )
        try await renderSettingsPane(
            pane: "groups",
            windowSize: CGSize(width: 820, height: 660),
            isDark: false,
            filename: "settings-groups.png"
        )
        try await renderSettingsPane(
            pane: "iCloud",
            windowSize: CGSize(width: 820, height: 600),
            isDark: true,
            filename: "settings-icloud.png",
            setup: {
                settings.iCloudSyncEnabled = true
                settings.syncScope = .persistentGroupsOnly
            }
        )
        settings.iCloudSyncEnabled = false

        try await renderSettingsPane(
            pane: "privacy",
            windowSize: CGSize(width: 820, height: 740),
            isDark: false,
            filename: "settings-privacy.png"
        )
        try await renderSettingsPane(
            pane: "about",
            windowSize: CGSize(width: 780, height: 520),
            isDark: true,
            filename: "settings-about.png"
        )
    }
}

private final class PreviewBundleVersionOverride {
    nonisolated(unsafe) private static var activeShortVersion: String?
    nonisolated(unsafe) private static var activeBuildVersion: String?
    nonisolated(unsafe) private static var isSwizzled = false

    init(shortVersion: String, buildVersion: String) {
        Self.activeShortVersion = shortVersion
        Self.activeBuildVersion = buildVersion
        if !Self.isSwizzled {
            Self.swapImplementations()
            Self.isSwizzled = true
        }
    }

    func restore() {
        Self.activeShortVersion = nil
        Self.activeBuildVersion = nil
    }

    private static func swapImplementations() {
        guard let original = class_getInstanceMethod(Bundle.self, #selector(Bundle.object(forInfoDictionaryKey:))),
              let replacement = class_getInstanceMethod(Bundle.self, #selector(Bundle.clipkitPreview_object(forInfoDictionaryKey:))) else {
            return
        }
        method_exchangeImplementations(original, replacement)
    }

    fileprivate static func overrideValue(for key: String, bundle: Bundle) -> Any? {
        guard bundle === Bundle.main else { return nil }
        if key == "CFBundleShortVersionString" { return activeShortVersion }
        if key == "CFBundleVersion" { return activeBuildVersion }
        return nil
    }
}

private extension Bundle {
    @objc func clipkitPreview_object(forInfoDictionaryKey key: String) -> Any? {
        if let override = PreviewBundleVersionOverride.overrideValue(for: key, bundle: self) {
            return override
        }
        return clipkitPreview_object(forInfoDictionaryKey: key)
    }
}
