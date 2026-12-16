import QuickLookUI
import XCTest
@testable import ClipKitCore

final class ClipKitCoreTests: XCTestCase {

    // MARK: - Pinyin Fuzzy Search Engine Tests

    func testPinyinCharacterLevelNoStickingWithDigitsAndAscii() {
        let idx1 = PinyinFuzzySearchEngine.buildIndex(for: "集团ID")
        XCTAssertTrue(idx1.full.contains("jituanid"), "Expected jituanid, got \(idx1.full)")
        XCTAssertTrue(idx1.initials.contains("jtid"), "Expected jtid, got \(idx1.initials)")

        let idx2 = PinyinFuzzySearchEngine.buildIndex(for: "清风1903旗舰店")
        XCTAssertTrue(idx2.full.contains("qingfeng1903qijiandian"), "Got \(idx2.full)")
        XCTAssertTrue(idx2.initials.contains("qf1903qjd"), "Got \(idx2.initials)")
        XCTAssertTrue(idx2.initials.contains("qfqjd"), "Got \(idx2.initials)")
    }

    func testPolyphoneMatching() {
        let item = ClipItem(
            title: "重庆调拨单模板",
            contentType: .text,
            plainText: "门店间调拨操作说明",
            contentHash: AssetStore.sha256Hex(of: "门店间调拨操作说明")
        )
        XCTAssertNotNil(PinyinFuzzySearchEngine.score(item: item, group: nil, query: "cqdbd"))
        XCTAssertNotNil(PinyinFuzzySearchEngine.score(item: item, group: nil, query: "cqtbd"))
        XCTAssertNotNil(PinyinFuzzySearchEngine.score(item: item, group: nil, query: "zqdbd"))
        XCTAssertNotNil(PinyinFuzzySearchEngine.score(item: item, group: nil, query: "tbd"))
        XCTAssertNotNil(PinyinFuzzySearchEngine.score(item: item, group: nil, query: "dbd"))
    }

    func testTitlePriorityWeightOverBody() {
        let group = ClipGroup(name: "集团ID")
        let titleHitItem = ClipItem(
            groupId: group.id,
            title: "清风1903集团ID",
            contentType: .text,
            plainText: "88001903",
            contentHash: AssetStore.sha256Hex(of: "88001903")
        )
        let bodyHitItem = ClipItem(
            contentType: .text,
            plainText: "今天去清风1903门店巡检",
            contentHash: AssetStore.sha256Hex(of: "今天去清风1903门店巡检")
        )

        let sTitle = PinyinFuzzySearchEngine.score(item: titleHitItem, group: group, query: "qf1903") ?? 0
        let sBody = PinyinFuzzySearchEngine.score(item: bodyHitItem, group: nil, query: "qf1903") ?? 0
        XCTAssertGreaterThan(sTitle, sBody * 3.0, "Title match should strongly outrank body match")
        XCTAssertNotNil(PinyinFuzzySearchEngine.score(item: titleHitItem, group: group, query: "jtid 8800"))
        XCTAssertNotNil(PinyinFuzzySearchEngine.score(item: titleHitItem, group: group, query: "清风 1903"))
    }

    // MARK: - SQLite Deduplication & Auto-Purge Protection Tests

    @MainActor
    func testDeduplicationAndAutoPurgeProtectsPersistentGroupsAndPinned() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("test.sqlite"))
        let assetStore = AssetStore(baseDirectory: tmpDir)
        let scheduler = AutoPurgeScheduler(store: store, assetStore: assetStore)

        let group = ClipGroup(name: "集团ID")
        try store.upsertGroup(group)

        let now = Date()
        let tenDaysAgoMs = Int64((now.timeIntervalSince1970 - 10 * 86_400) * 1000)
        let oneDayAgoMs = Int64((now.timeIntervalSince1970 - 1 * 86_400) * 1000)

        let expiredTemp = ClipItem(
            contentType: .text,
            plainText: "过期临时日志",
            contentHash: AssetStore.sha256Hex(of: "过期临时日志"),
            createdAt: tenDaysAgoMs,
            lastCopiedAt: tenDaysAgoMs,
            updatedAt: tenDaysAgoMs
        )
        let freshTemp = ClipItem(
            contentType: .text,
            plainText: "昨天复制的文本",
            contentHash: AssetStore.sha256Hex(of: "昨天复制的文本"),
            createdAt: oneDayAgoMs,
            lastCopiedAt: oneDayAgoMs,
            updatedAt: oneDayAgoMs
        )
        let oldGrouped = ClipItem(
            groupId: group.id,
            title: "长期集团ID",
            contentType: .text,
            plainText: "GRP-10086",
            contentHash: AssetStore.sha256Hex(of: "GRP-10086"),
            createdAt: tenDaysAgoMs,
            lastCopiedAt: tenDaysAgoMs,
            updatedAt: tenDaysAgoMs
        )
        let oldPinned = ClipItem(
            isPinned: true,
            title: "置顶条目",
            contentType: .text,
            plainText: "置顶不删",
            contentHash: AssetStore.sha256Hex(of: "置顶不删"),
            createdAt: tenDaysAgoMs,
            lastCopiedAt: tenDaysAgoMs,
            updatedAt: tenDaysAgoMs
        )

        try store.insertOrBumpItem(expiredTemp)
        try store.insertOrBumpItem(freshTemp)
        try store.insertOrBumpItem(oldGrouped)
        try store.insertOrBumpItem(oldPinned)

        // Duplicate insert bumps copyCount instead of creating a new row
        let bumped = try store.insertOrBumpItem(freshTemp)
        XCTAssertEqual(bumped.copyCount, 2)
        XCTAssertEqual(store.fetchAllItems().count, 4)

        // Auto-purge with custom 5 days should ONLY delete expiredTemp
        let deleted = scheduler.runOnce(option: .customDays(5), maxTemporaryCount: nil, now: now)
        XCTAssertEqual(deleted, [expiredTemp.id])

        let remainingIds = Set(store.fetchAllItems().map(\.id))
        XCTAssertFalse(remainingIds.contains(expiredTemp.id))
        XCTAssertTrue(remainingIds.contains(freshTemp.id))
        XCTAssertTrue(remainingIds.contains(oldGrouped.id), "Persistent group item MUST survive auto-purge")
        XCTAssertTrue(remainingIds.contains(oldPinned.id), "Pinned item MUST survive auto-purge")
    }

    @MainActor
    func testPurgePresetsPersistAndPreserveExistingDurations() throws {
        let suite = "clipkit-purge-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (preset, seconds) in [("1h", 3600.0), ("24h", 86400.0), ("3d", 259200.0), ("7d", 604800.0), ("14d", 1209600.0), ("30d", 2592000.0), ("90d", 7776000.0)] {
            defaults.set(preset, forKey: "clipkit.autoPurgePreset")
            XCTAssertEqual(AppSettings(defaults: defaults).autoPurgeOption.durationSeconds, seconds, preset)
        }
        defaults.set("never", forKey: "clipkit.autoPurgePreset")
        XCTAssertNil(AppSettings(defaults: defaults).autoPurgeOption.durationSeconds)
        let settings = AppSettings(defaults: defaults)
        settings.customPurgeHours = 13
        settings.autoPurgePreset = "customHours"
        XCTAssertEqual(AppSettings(defaults: defaults).autoPurgeOption.durationSeconds, 13 * 3600)
        settings.customPurgeDays = 42
        settings.autoPurgePreset = "custom"
        XCTAssertEqual(AppSettings(defaults: defaults).autoPurgeOption.durationSeconds, 42 * 86400)
    }

    @MainActor
    func testScheduledPurgeRunsAfterItemsExpire() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-timer-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("test.sqlite"))
        let scheduler = AutoPurgeScheduler(store: store, assetStore: AssetStore(baseDirectory: tmpDir))
        defer { scheduler.stop() }
        scheduler.start(optionProvider: { .customHours(1) }, maxCountProvider: { nil }, checkInterval: 0.1, onPurged: { _ in })
        let old = Int64((Date().timeIntervalSince1970 - 3601) * 1000)
        let item = ClipItem(contentType: .text, plainText: "expired", contentHash: "expired-timer", createdAt: old, lastCopiedAt: old, updatedAt: old)
        try store.insertOrBumpItem(item)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(store.fetchAllItems().contains { $0.id == item.id })
    }

    @MainActor
    func testHourlyPurgeRespectsThresholdAndProtectedItems() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-hours-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("test.sqlite"))
        let scheduler = AutoPurgeScheduler(store: store, assetStore: AssetStore(baseDirectory: tmpDir))
        let group = ClipGroup(name: "永久")
        try store.upsertGroup(group)
        let now = Date()
        let old = Int64((now.timeIntervalSince1970 - 4 * 3600) * 1000)
        let recent = Int64((now.timeIntervalSince1970 - 2 * 3600) * 1000)
        let expired = ClipItem(contentType: .text, plainText: "expired", contentHash: "expired", createdAt: old, lastCopiedAt: old, updatedAt: old)
        let fresh = ClipItem(contentType: .text, plainText: "fresh", contentHash: "fresh", createdAt: recent, lastCopiedAt: recent, updatedAt: recent)
        let pinned = ClipItem(isPinned: true, contentType: .text, plainText: "pinned", contentHash: "pinned", createdAt: old, lastCopiedAt: old, updatedAt: old)
        let grouped = ClipItem(groupId: group.id, contentType: .text, plainText: "grouped", contentHash: "grouped", createdAt: old, lastCopiedAt: old, updatedAt: old)
        for item in [expired, fresh, pinned, grouped] { try store.insertOrBumpItem(item) }
        XCTAssertEqual(scheduler.runOnce(option: .customHours(3), maxTemporaryCount: nil, now: now), [expired.id])
        XCTAssertEqual(Set(store.fetchAllItems().map(\.id)), Set([fresh.id, pinned.id, grouped.id]))
    }

    // MARK: - Window Anchor Calculator Tests

    func testErgonomicRedBoxMouseAnchorAndEdgeFlip() {
        let screen = CGRect(x: 0, y: 40, width: 1728, height: 1040)

        // Normal middle position: panel sits 16pt to right of mouse, top = mouse.y + 140
        let normalOrigin = WindowAnchorCalculator.computeMainPanelOrigin(
            mouseLocation: CGPoint(x: 600, y: 700),
            visibleFrame: screen
        )
        XCTAssertEqual(normalOrigin.x, 616)
        XCTAssertEqual(normalOrigin.y, 700 + 140 - 620) // 220

        // Near right edge: flips to left of mouse (mouse.x - 360 - 16)
        let rightEdgeOrigin = WindowAnchorCalculator.computeMainPanelOrigin(
            mouseLocation: CGPoint(x: 1600, y: 700),
            visibleFrame: screen
        )
        XCTAssertEqual(rightEdgeOrigin.x, 1600 - 360 - 16)

        // Preview panel flips left when main panel is on the right side
        let mainRightFrame = CGRect(origin: rightEdgeOrigin, size: WindowAnchorCalculator.mainPanelSize)
        let previewOrigin = WindowAnchorCalculator.computePreviewPanelOrigin(
            mainFrame: mainRightFrame,
            visibleFrame: screen
        )
        XCTAssertEqual(previewOrigin.x, mainRightFrame.minX - WindowAnchorCalculator.previewPanelSize.width - 10)
    }

    // MARK: - iCloud Drive Atomic Sync Engine Tests

    func testICloudSyncDefaultPersistentGroupsOnlyAndLWWConflictMerge() throws {
        let rootTmp = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-sync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootTmp) }

        let cloudDir = rootTmp.appendingPathComponent("CloudDocs/ClipKitPaste/v1", isDirectory: true)
        try FileManager.default.createDirectory(at: cloudDir, withIntermediateDirectories: true)

        let devADir = rootTmp.appendingPathComponent("DeviceA", isDirectory: true)
        let devBDir = rootTmp.appendingPathComponent("DeviceB", isDirectory: true)

        let storeA = try SQLiteStore(dbURL: devADir.appendingPathComponent("a.sqlite"))
        let assetsA = AssetStore(baseDirectory: devADir)
        let syncA = iCloudDriveSyncEngine(rootURL: cloudDir, store: storeA, assetStore: assetsA)

        let storeB = try SQLiteStore(dbURL: devBDir.appendingPathComponent("b.sqlite"))
        let assetsB = AssetStore(baseDirectory: devBDir)
        let syncB = iCloudDriveSyncEngine(rootURL: cloudDir, store: storeB, assetStore: assetsB)

        // Device A creates a persistent group + 1 grouped item + 1 temporary ungrouped item
        let group = ClipGroup(name: "集团ID", icon: "building.2.fill", colorHex: "#007AFF")
        try storeA.upsertGroup(group)

        let persistentItem = ClipItem(
            groupId: group.id,
            title: "清风集团ID",
            contentType: .text,
            plainText: "88001903",
            contentHash: AssetStore.sha256Hex(of: "88001903"),
            updatedAt: 1000
        )
        let tempItem = ClipItem(
            groupId: nil,
            contentType: .text,
            plainText: "临时密码日志不同步",
            contentHash: AssetStore.sha256Hex(of: "临时密码日志不同步"),
            updatedAt: 1000
        )
        try storeA.upsertItem(persistentItem)
        try storeA.upsertItem(tempItem)

        // Sync Device A with default `.persistentGroupsOnly`
        let sumA = try syncA.syncNow(scope: .persistentGroupsOnly, maxImageMB: 10, deviceId: "DEV-A")
        XCTAssertEqual(sumA.uploadedGroups, 1)
        XCTAssertEqual(sumA.uploadedItems, 1, "Temporary ungrouped item MUST NOT be uploaded in persistentGroupsOnly mode")
        XCTAssertTrue(syncA.syncedItemIds().contains(persistentItem.id))
        XCTAssertFalse(syncA.syncedItemIds().contains(tempItem.id))

        // Device B syncs down
        let sumB = try syncB.syncNow(scope: .persistentGroupsOnly, maxImageMB: 10, deviceId: "DEV-B")
        XCTAssertEqual(sumB.downloadedGroups, 1)
        XCTAssertEqual(sumB.downloadedItems, 1)

        let itemsOnB = storeB.fetchAllItems()
        XCTAssertEqual(itemsOnB.count, 1)
        XCTAssertEqual(itemsOnB.first?.title, "清风集团ID")
        XCTAssertEqual(itemsOnB.first?.plainText, "88001903")

        // Device B updates title with newer timestamp -> LWW propagates back to Device A
        var updatedOnB = itemsOnB[0]
        updatedOnB.title = "清风1903正式集团ID"
        updatedOnB.updatedAt = 2000
        try storeB.upsertItem(updatedOnB)
        _ = try syncB.syncNow(scope: .persistentGroupsOnly, maxImageMB: 10, deviceId: "DEV-B")

        let sumA2 = try syncA.syncNow(scope: .persistentGroupsOnly, maxImageMB: 10, deviceId: "DEV-A")
        XCTAssertEqual(sumA2.downloadedItems, 1)
        let mergedOnA = storeA.fetchAllItems().first(where: { $0.id == persistentItem.id })
        XCTAssertEqual(mergedOnA?.title, "清风1903正式集团ID")

        // Device A deletes item -> Tombstone deletes it on Device B
        try storeA.deleteItem(id: persistentItem.id)
        syncA.recordDeletion(entityId: persistentItem.id, kind: "item", deviceId: "DEV-A")
        let sumB2 = try syncB.syncNow(scope: .persistentGroupsOnly, maxImageMB: 10, deviceId: "DEV-B")
        XCTAssertEqual(sumB2.appliedTombstones, 1)
        XCTAssertTrue(storeB.fetchAllItems().isEmpty)
    }

    // MARK: - Batch Multi-Select, Dual-Order Paste, Select All, Batch Delete & Undo Tests

    @MainActor
    func testBatchMultiSelectDualOrderPasteSelectAllDeleteAndUndo() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-batch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let suite = "com.aibinzhang.ClipKitPaste.batchTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.enableOCR, "Image OCR should default to off to avoid background Vision/Espresso memory")
        settings.iCloudSyncEnabled = false
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("batch.sqlite"))
        let assets = AssetStore(baseDirectory: tmpDir)
        let vm = ClipStoreViewModel(store: store, assetStore: assets, settings: settings, syncRootURL: tmpDir)
        vm.monitor.stop()
        vm.purgeScheduler.stop()

        let itemA = ClipItem(title: "标题A", contentType: .text, plainText: "内容A", contentHash: "hA", lastCopiedAt: 3000)
        let itemB = ClipItem(title: "标题B", contentType: .text, plainText: "内容B", contentHash: "hB", lastCopiedAt: 2000)
        let itemC = ClipItem(title: "标题C", contentType: .text, plainText: "内容C", contentHash: "hC", lastCopiedAt: 1000)
        try store.upsertItem(itemA)
        try store.upsertItem(itemB)
        try store.upsertItem(itemC)
        vm.reloadFromDisk()

        // Page order is [A, B, C]; user sweeps/clicks in custom order [C, A, B]
        vm.applyDragSweepSelection(orderedIds: [itemC.id, itemA.id, itemB.id], additive: false)
        XCTAssertEqual(vm.selectedItemIds.count, 3)

        // Selection order mode -> [C, A, B]
        vm.batchPasteOrder = .selectionOrder
        XCTAssertEqual(vm.orderedSelectedItems().map(\.id), [itemC.id, itemA.id, itemB.id])
        XCTAssertEqual(vm.selectionOrderBadge(for: itemC.id), 1)
        XCTAssertEqual(vm.selectionOrderBadge(for: itemA.id), 2)
        XCTAssertEqual(vm.selectionOrderBadge(for: itemB.id), 3)

        let mergedBySelection = PasteService.mergedPlainText(for: vm.orderedSelectedItems(), separator: .newline)
        XCTAssertEqual(mergedBySelection, "内容C\n内容A\n内容B", "Pure content must never include custom titles")

        // Page order mode -> [A, B, C]
        vm.batchPasteOrder = .pageOrder
        XCTAssertEqual(vm.orderedSelectedItems().map(\.id), [itemA.id, itemB.id, itemC.id])
        XCTAssertEqual(vm.selectionOrderBadge(for: itemA.id), 1)
        XCTAssertEqual(vm.selectionOrderBadge(for: itemB.id), 2)
        XCTAssertEqual(vm.selectionOrderBadge(for: itemC.id), 3)

        let mergedByTab = PasteService.mergedPlainText(for: vm.orderedSelectedItems(), separator: .tab)
        XCTAssertEqual(mergedByTab, "内容A\t内容B\t内容C")

        // Select All + Batch Delete + Undo (⌘Z)
        vm.selectAllVisible()
        XCTAssertTrue(vm.isAllVisibleSelected)
        vm.deleteSelectedItems()
        XCTAssertTrue(vm.allItems.isEmpty)

        vm.undoLastDelete()
        XCTAssertEqual(vm.allItems.count, 3)
    }

    func testTextTransformsAndSplitIntoClips() throws {
        XCTAssertEqual(TextTransformAction.trimAndCleanLines.apply(to: "  hello  \n\n  world \n "), "hello\nworld")
        XCTAssertEqual(TextTransformAction.joinSingleLine.apply(to: "line1\nline2\nline3"), "line1 line2 line3")
        XCTAssertEqual(TextTransformAction.extractNumbers.apply(to: "订单号: 20261204, 金额 8800 元"), "20261204\n8800")
        let prettyJSON = TextTransformAction.formatJSON.apply(to: "{\"b\":2,\"a\":1}")
        XCTAssertTrue(prettyJSON.contains("\n"))
    }

    func testCardPresentationMetricsAndImageViewportClassification() {
        // Collapses leading/consecutive blank lines & caps huge text preview length safely
        let hugeLog = "\n\n\n   " + Array(repeating: "SELECT * FROM orders WHERE status = 'PAID';", count: 50).joined(separator: "\n\n")
        let metrics = CardPresentationMetrics.analyzeText(hugeLog)
        XCTAssertTrue(metrics.isLongText)
        XCTAssertTrue(metrics.looksLikeCode)
        XCTAssertLessThanOrEqual(metrics.previewText.count, 321)
        XCTAssertFalse(metrics.previewText.hasPrefix("\n"))
        XCTAssertNotNil(metrics.overflowBadge)
        XCTAssertTrue(metrics.overflowBadge?.contains("代码") == true)

        // Image aspect-ratio classification
        XCTAssertEqual(ImageViewportKind.classify(width: 1170, height: 2532), .tallTopCrop)
        XCTAssertEqual(ImageViewportKind.classify(width: 1280, height: 720), .standardFit)
        XCTAssertEqual(ImageViewportKind.classify(width: 2400, height: 200), .wideBanner)
    }

    @MainActor
    func testFourCornerWindowResizeOppositeAnchorAndPersistence() {
        let initial = CGRect(x: 400, y: 200, width: 360, height: 620)

        // 1. Drag Top-Left corner (-60, +40) -> Bottom-Right (maxX=760, minY=200) MUST stay pinned
        let tl = WindowAnchorCalculator.computeResizedFrame(initialFrame: initial, deltaX: -60, deltaY: 40, edge: .topLeft)
        XCTAssertEqual(tl.maxX, initial.maxX)
        XCTAssertEqual(tl.minY, initial.minY)
        XCTAssertEqual(tl.width, 420)
        XCTAssertEqual(tl.height, 660)

        // 2. Drag Top-Right corner (+80, +50) -> Bottom-Left (minX=400, minY=200) MUST stay pinned
        let tr = WindowAnchorCalculator.computeResizedFrame(initialFrame: initial, deltaX: 80, deltaY: 50, edge: .topRight)
        XCTAssertEqual(tr.minX, initial.minX)
        XCTAssertEqual(tr.minY, initial.minY)
        XCTAssertEqual(tr.width, 440)
        XCTAssertEqual(tr.height, 670)

        // 3. Drag Bottom-Left corner (-50, -30) -> Top-Right (maxX=760, maxY=820) MUST stay pinned
        let bl = WindowAnchorCalculator.computeResizedFrame(initialFrame: initial, deltaX: -50, deltaY: -30, edge: .bottomLeft)
        XCTAssertEqual(bl.maxX, initial.maxX)
        XCTAssertEqual(bl.maxY, initial.maxY)
        XCTAssertEqual(bl.width, 410)
        XCTAssertEqual(bl.height, 650)

        // 4. Drag Bottom-Right corner (+100, -40) -> Top-Left (minX=400, maxY=820) MUST stay pinned
        let br = WindowAnchorCalculator.computeResizedFrame(initialFrame: initial, deltaX: 100, deltaY: -40, edge: .bottomRight)
        XCTAssertEqual(br.minX, initial.minX)
        XCTAssertEqual(br.maxY, initial.maxY)
        XCTAssertEqual(br.width, 460)
        XCTAssertEqual(br.height, 660)

        // 5. Persistence in AppSettings
        let suite = "com.aibinzhang.ClipKitPaste.resizeTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let s1 = AppSettings(defaults: defaults)
        s1.savePanelSize(CGSize(width: 480, height: 700))

        let s2 = AppSettings(defaults: defaults)
        XCTAssertEqual(s2.panelWidth, 480)
        XCTAssertEqual(s2.panelHeight, 700)

        s2.resetPanelSizeToDefault()
        XCTAssertEqual(s2.panelWidth, 360)
        XCTAssertEqual(s2.panelHeight, 620)
    }

    @MainActor
    func testResetToCleanInitialStateAndFinderImageDetection() throws {
        // Finder image file detection
        XCTAssertTrue(ClipboardMonitor.isImageFileURL(URL(fileURLWithPath: "/tmp/iShot_2026-12-04.png")))
        XCTAssertTrue(ClipboardMonitor.isImageFileURL(URL(fileURLWithPath: "/tmp/photo.HEIC")))
        XCTAssertTrue(ClipboardMonitor.isImageFileURL(URL(fileURLWithPath: "/tmp/banner.webp")))
        XCTAssertFalse(ClipboardMonitor.isImageFileURL(URL(fileURLWithPath: "/tmp/report.pdf")))
        XCTAssertFalse(ClipboardMonitor.isImageFileURL(URL(fileURLWithPath: "/tmp/archive.zip")))

        // Reset session state clears search, group filter, type filter, and multi-selection
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-reset-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let suite = "com.aibinzhang.ClipKitPaste.resetTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.enableOCR, "Image OCR should default to off to avoid background Vision/Espresso memory")
        settings.iCloudSyncEnabled = false
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("reset.sqlite"))
        let assets = AssetStore(baseDirectory: tmpDir)
        let vm = ClipStoreViewModel(store: store, assetStore: assets, settings: settings, syncRootURL: tmpDir)
        vm.monitor.stop()
        vm.purgeScheduler.stop()

        vm.createGroup(name: "集团ID")
        let grpId = vm.groups[0].id
        let item1 = ClipItem(groupId: grpId, title: "A", contentType: .text, plainText: "111", contentHash: "h1", lastCopiedAt: 2000)
        let item2 = ClipItem(contentType: .text, plainText: "222", contentHash: "h2", lastCopiedAt: 1000)
        try store.upsertItem(item1)
        try store.upsertItem(item2)
        vm.reloadFromDisk()

        vm.searchText = "111"
        vm.selectedGroupId = grpId
        vm.contentFilter = .text
        vm.selectAllVisible()
        vm.batchPasteOrder = .pageOrder

        vm.resetToCleanInitialState()
        XCTAssertEqual(vm.searchText, "")
        XCTAssertNil(vm.selectedGroupId)
        XCTAssertEqual(vm.contentFilter, .all)
        XCTAssertEqual(vm.batchPasteOrder, .selectionOrder)
        XCTAssertEqual(vm.selectedItemIds, [item1.id])
        XCTAssertEqual(vm.selectedItemId, item1.id)
    }

    @MainActor
    func testPermanentGroupIsolationInAllTabDragArchiveAndGroupRename() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-v15-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let suite = "com.aibinzhang.ClipKitPaste.v15Test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.enableOCR, "Image OCR should default to off to avoid background Vision/Espresso memory")
        settings.iCloudSyncEnabled = false
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("v15.sqlite"))
        let assets = AssetStore(baseDirectory: tmpDir)
        let vm = ClipStoreViewModel(store: store, assetStore: assets, settings: settings, syncRootURL: tmpDir)
        vm.monitor.stop()
        vm.purgeScheduler.stop()
        vm.customAuthHandler = { _, _, _, _ in .authenticated }

        // 1. Create a permanent group & a copied temporary item
        let grp = try XCTUnwrap(vm.createGroup(name: "集团ID"))
        vm.selectedGroupId = nil

        let copied = ClipItem(title: "清风集团号", contentType: .text, plainText: "88001903", contentHash: "h_qf", lastCopiedAt: 3000)
        let temp = ClipItem(contentType: .text, plainText: "临时文本", contentHash: "h_tmp", lastCopiedAt: 2000)
        try store.upsertItem(copied)
        try store.upsertItem(temp)
        vm.reloadFromDisk()

        // 2. Drag/archive copied item into permanent group -> still visible in "全部" AND in group
        vm.archiveItems([copied.id], toGroupId: grp.id)
        XCTAssertEqual(vm.filteredItems.count, 2)
        XCTAssertEqual(vm.allItems.first(where: { $0.id == copied.id })?.groupId, grp.id)

        // 3. Select All + Delete in "全部" -> temp is physically deleted, grouped item only leaves "全部" timeline
        vm.selectAllVisible()
        vm.deleteSelectedItems()
        XCTAssertTrue(vm.filteredItems.isEmpty, "All tab should now be clean")
        XCTAssertEqual(vm.allItems.count, 1, "Permanent group item MUST NOT be deleted from All tab")
        XCTAssertEqual(vm.allItems.first?.id, copied.id)
        XCTAssertEqual(vm.allItems.first?.isInHistory, false)

        // 4. Global search in "全部" still finds permanent group item, and deleting in All search is blocked
        vm.searchText = "qf"
        XCTAssertEqual(vm.filteredItems.map(\.id), [copied.id])
        vm.deleteItem(copied.id)
        XCTAssertEqual(vm.allItems.count, 1, "Permanent group item MUST stay protected even when matched in All search")
        vm.searchText = ""

        // 5. Undo restores both the physically deleted temp item AND the hidden grouped item back to "全部"
        vm.undoLastDelete()
        XCTAssertEqual(vm.filteredItems.count, 2)
        XCTAssertEqual(vm.allItems.first(where: { $0.id == copied.id })?.isInHistory, true)

        // 6. Switch into the permanent group -> deleting physically removes it after Touch ID, and undo restores it
        vm.selectedGroupId = grp.id
        XCTAssertEqual(vm.filteredItems.map(\.id), [copied.id])
        vm.deleteItem(copied.id)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(vm.filteredItems.isEmpty)
        XCTAssertFalse(vm.allItems.contains(where: { $0.id == copied.id }))

        vm.undoLastDelete()
        XCTAssertEqual(vm.filteredItems.map(\.id), [copied.id])

        // 7. Renaming permanent group updates Pinyin index and persists to SQLite
        var renamed = grp
        renamed.name = "大客户编号"
        vm.updateGroup(renamed)
        let persisted = store.fetchGroups().first(where: { $0.id == grp.id })
        XCTAssertEqual(persisted?.name, "大客户编号")
        XCTAssertTrue(persisted?.namePinyinInitials.contains("dkhbh") == true)
    }

    @MainActor
    func testTitleFirstSearchPriorityNoGarbageSubsequenceAndTopSelectionOnQuery() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-v16-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let suite = "com.aibinzhang.ClipKitPaste.v16Test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.enableOCR, "Image OCR should default to off to avoid background Vision/Espresso memory")
        settings.iCloudSyncEnabled = false
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("v16.sqlite"))
        let assets = AssetStore(baseDirectory: tmpDir)
        let vm = ClipStoreViewModel(store: store, assetStore: assets, settings: settings, syncRootURL: tmpDir)
        vm.monitor.stop()
        vm.purgeScheduler.stop()

        let grp = try XCTUnwrap(vm.createGroup(name: "集团ID"))
        vm.selectedGroupId = nil

        // Newest item (selected before search) is a screenshot whose OCR happens to contain "qp"
        let recentScreenshot = ClipItem(
            contentType: .image,
            plainText: "",
            ocrText: "搜索剪贴板 qf 截图记录",
            contentHash: "h_img_recent",
            lastCopiedAt: 5000
        )
        // Unrelated Chinese paragraphs that previously matched "qf" via loose cross-paragraph subsequence
        let unrelated1 = ClipItem(
            contentType: .text,
            plainText: "已完成前期调研，三份方案和反馈意见均已整理归档。",
            contentHash: "h_unrel1",
            lastCopiedAt: 4000
        )
        let unrelated2 = ClipItem(
            contentType: .text,
            plainText: "这一版偏离了主题。封面只放了几个装饰图标，没讲清产品核心功能与使用场景。",
            contentHash: "h_unrel2",
            lastCopiedAt: 3500
        )
        // Older item with custom title "QF清风示例"
        let titledQF = ClipItem(
            groupId: grp.id,
            title: "QF清风示例",
            contentType: .text,
            plainText: "900101",
            contentHash: "h_qf_titled",
            lastCopiedAt: 2000
        )

        try store.upsertItem(recentScreenshot)
        try store.upsertItem(unrelated1)
        try store.upsertItem(unrelated2)
        try store.upsertItem(titledQF)
        vm.reloadFromDisk()

        // Before search, newest screenshot is selected at Row #1
        vm.resetToCleanInitialState()
        XCTAssertEqual(vm.selectedItemId, recentScreenshot.id)

        // User types "qf" -> titled "QF清风示例" MUST rank #1 AND automatically become selected!
        vm.searchText = "qf"
        XCTAssertEqual(vm.filteredItems.first?.id, titledQF.id, "Titled match must strictly rank #1")
        XCTAssertEqual(vm.selectedItemId, titledQF.id, "Search query change must snap selection to top #1 match")
        XCTAssertEqual(vm.selectedItemIds, [titledQF.id])

        // Unrelated paragraphs MUST NOT match "qf"
        XCTAssertFalse(vm.filteredItems.contains(where: { $0.id == unrelated1.id }))
        XCTAssertFalse(vm.filteredItems.contains(where: { $0.id == unrelated2.id }))
    }

    @MainActor
    func testPermanentGroupDeleteRequiresTouchIDAndNativeQuickLookPrep() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-v17-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let suite = "com.aibinzhang.ClipKitPaste.v17Test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.enableOCR, "Image OCR should default to off to avoid background Vision/Espresso memory")
        settings.iCloudSyncEnabled = false
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("v17.sqlite"))
        let assets = AssetStore(baseDirectory: tmpDir)
        let vm = ClipStoreViewModel(store: store, assetStore: assets, settings: settings, syncRootURL: tmpDir)
        vm.monitor.stop()
        vm.purgeScheduler.stop()

        let grp = try XCTUnwrap(vm.createGroup(name: "集团ID"))
        let item = ClipItem(groupId: grp.id, title: "QF清风示例", contentType: .text, plainText: "{\"id\":900101}", contentHash: "h_v17")
        try store.upsertItem(item)
        vm.reloadFromDisk()
        vm.selectedGroupId = grp.id

        // 1. Touch ID cancelled -> permanent item & group MUST remain untouched
        var authCalls = 0
        vm.customAuthHandler = { _, _, _, _ in
            authCalls += 1
            return .cancelled
        }
        vm.deleteItem(item.id)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(authCalls, 1)
        XCTAssertEqual(vm.allItems.count, 1, "Cancelled Touch ID MUST NOT delete permanent item")

        vm.deleteGroup(id: grp.id)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(authCalls, 2)
        XCTAssertEqual(vm.groups.count, 1, "Cancelled Touch ID MUST NOT delete permanent group")

        // 2. Touch ID authenticated -> permanent item & group delete cleanly
        vm.customAuthHandler = { _, _, _, _ in
            authCalls += 1
            return .authenticated
        }
        vm.deleteItem(item.id)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(authCalls, 3)
        XCTAssertTrue(vm.allItems.isEmpty)

        vm.deleteGroup(id: grp.id)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(authCalls, 4)
        XCTAssertTrue(vm.groups.isEmpty)

        // 3. NativeQuickLookController materializes .json preview file for JSON text with title
        let ql = NativeQuickLookController()
        let qlItems = ql.preparePreview(for: [item], assetStore: assets)
        XCTAssertEqual(qlItems.count, 1)
        XCTAssertEqual(qlItems.first?.previewItemTitle, "QF清风示例")
        XCTAssertEqual(qlItems.first?.previewItemURL?.pathExtension, "json")
    }

    @MainActor
    func testQuickLookPreviewEscapeClosesPreviewFirstAndKeepsMainPanelOpen() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-ql-esc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let suite = "com.aibinzhang.ClipKitPaste.qlEscTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.enableOCR, "Image OCR should default to off to avoid background Vision/Espresso memory")
        settings.iCloudSyncEnabled = false
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("qlesc.sqlite"))
        let assets = AssetStore(baseDirectory: tmpDir)
        let vm = ClipStoreViewModel(store: store, assetStore: assets, settings: settings, syncRootURL: tmpDir)
        vm.monitor.stop()
        vm.purgeScheduler.stop()

        let item = ClipItem(title: "VIP 测试集团", contentType: .text, plainText: "900202", contentHash: "h_ql_esc")
        try store.upsertItem(item)
        vm.reloadFromDisk()

        let coordinator = PanelCoordinator(viewModel: vm)
        defer {
            coordinator.hideAllPanels(restorePreviousApp: false)
        }

        coordinator.showMainPanelAtCursor()
        coordinator.openPreview()

        try await Task.sleep(for: .milliseconds(350))

        XCTAssertTrue(coordinator.quickLookController.isVisible, "Quick Look preview should be visible after openPreview()")
        XCTAssertTrue(vm.isPreviewOpen, "isPreviewOpen should be true while preview is open")
        XCTAssertTrue(coordinator.quickLookController.isSessionActive, "Quick Look session must be active while preview is open")
        XCTAssertTrue(coordinator.mainPanel.canBecomeMain, "Main panel anchors Quick Look responder chain while preview is open")
        XCTAssertFalse(QLPreviewPanel.shared().styleMask.contains(.nonactivatingPanel), "QLPreviewPanel must stay a genuine activating panel for full pinch-zoom, Live Text, and Markup")
        XCTAssertTrue(GlobalHotkeyManager.shared.isPreviewEscapeInterceptActive, "Scoped Escape intercept must be active while preview is visible")

        // 1st Esc: closes ONLY Quick Look preview and keeps main panel visible
        coordinator.handleEscapeKeyAction()
        XCTAssertFalse(coordinator.quickLookController.isVisible, "1st Esc must close Quick Look preview")
        XCTAssertFalse(coordinator.quickLookController.isSessionActive, "Quick Look session must end after close")
        XCTAssertFalse(coordinator.mainPanel.canBecomeMain, "Main panel returns to non-main floating behavior after preview closes")
        XCTAssertFalse(vm.isPreviewOpen, "isPreviewOpen must reset to false")
        XCTAssertFalse(GlobalHotkeyManager.shared.isPreviewEscapeInterceptActive, "Scoped Escape intercept must unregister on preview close")
        XCTAssertTrue(coordinator.isMainPanelVisible, "Main panel must stay open after 1st Esc closes preview")

        // Immediate duplicate Esc (<80ms): debounced, must NOT dismiss main panel
        coordinator.handleEscapeKeyAction()
        XCTAssertTrue(coordinator.isMainPanelVisible, "Duplicate Esc within 80ms must not dismiss main panel")

        // 2nd real Esc (>80ms later): dismisses main panel cleanly
        try await Task.sleep(for: .milliseconds(100))
        coordinator.handleEscapeKeyAction()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(coordinator.isMainPanelVisible, "2nd Esc after debounce window should close main panel")
        XCTAssertFalse(coordinator.mainPanel.isContentMounted, "SwiftUI content must unmount after the exit animation")
    }

    @MainActor
    func testLazyPanelMountUnmountAndBoundedThumbnailFallback() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-perf-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let suite = "com.aibinzhang.ClipKitPaste.perfTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.enableOCR, "Image OCR should default to off to avoid background Vision/Espresso memory")
        settings.iCloudSyncEnabled = false
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("perf.sqlite"))
        let assets = AssetStore(baseDirectory: tmpDir)
        let vm = ClipStoreViewModel(store: store, assetStore: assets, settings: settings, syncRootURL: tmpDir)
        vm.monitor.stop()
        vm.purgeScheduler.stop()

        // 1. Panel starts unmounted at launch (zero ViewGraph / AutoFill overhead while hidden)
        let coordinator = PanelCoordinator(viewModel: vm)
        defer { coordinator.hideAllPanels(restorePreviousApp: false) }
        XCTAssertFalse(coordinator.mainPanel.isContentMounted, "Panel must NOT mount SwiftUI ViewGraph before first open")

        coordinator.showMainPanelAtCursor()
        XCTAssertTrue(coordinator.mainPanel.isContentMounted, "Panel must mount SwiftUI ViewGraph on show")

        coordinator.hideAllPanels(restorePreviousApp: false)
        XCTAssertFalse(coordinator.mainPanel.isContentMounted, "Panel must tear down SwiftUI ViewGraph on hide")

        // 2. Missing thumbnail file must regenerate bounded <=320px thumb instead of caching full-res original
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1600,
            pixelsHigh: 1000,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let saved = try XCTUnwrap(assets.saveImage(pngData: pngData))
        XCTAssertEqual(saved.width, 1600)
        XCTAssertEqual(saved.height, 1000)

        // Delete thumbnail on disk to simulate missing thumb fallback
        let thumbURL = assets.thumbURL(filename: saved.thumbFilename)
        try FileManager.default.removeItem(at: thumbURL)
        assets.clearMemoryCaches()

        let loadedThumb = try XCTUnwrap(assets.loadThumbnail(filename: saved.thumbFilename, fallbackSha: saved.sha256, ext: saved.ext))
        XCTAssertLessThanOrEqual(max(loadedThumb.size.width, loadedThumb.size.height), CGFloat(AssetStore.thumbnailMaxPixelSize))
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumbURL.path), "Regenerated bounded thumbnail should be persisted to Thumbs/")
    }

    @MainActor
    func testUndoDeletePreservesImageAndRichTextAssetsOnDisk() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-undo-assets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let suite = "com.aibinzhang.ClipKitPaste.undoAssetTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.iCloudSyncEnabled = false
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("undo.sqlite"))
        let assets = AssetStore(baseDirectory: tmpDir)
        let vm = ClipStoreViewModel(store: store, assetStore: assets, settings: settings, syncRootURL: tmpDir)
        vm.monitor.stop()
        vm.purgeScheduler.stop()

        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 200,
            pixelsHigh: 120,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let saved = try XCTUnwrap(assets.saveImage(pngData: pngData))
        let imgItem = ClipItem(
            contentType: .image,
            plainText: "图片 200×120",
            assetSha256: saved.sha256,
            assetExt: saved.ext,
            thumbFilename: saved.thumbFilename,
            imageWidth: saved.width,
            imageHeight: saved.height,
            contentHash: "img:\(saved.sha256)",
            byteSize: saved.byteSize
        )

        let rtfPayload = Data("{\\rtf1\\ansi Hello Rich}".utf8)
        let richFilename = try XCTUnwrap(assets.saveRichData(rtfPayload, ext: "rtf"))
        let rtfItem = ClipItem(
            contentType: .rtf,
            plainText: "Hello Rich",
            richDataFilename: richFilename,
            contentHash: AssetStore.sha256Hex(of: "txt:Hello Rich"),
            byteSize: rtfPayload.count
        )

        try store.upsertItem(imgItem)
        try store.upsertItem(rtfItem)
        vm.reloadFromDisk()

        // Delete both items; original image, thumbnail, and RTF files MUST survive for Undo
        vm.deleteItems(ids: [imgItem.id, rtfItem.id])
        XCTAssertTrue(vm.allItems.isEmpty)
        XCTAssertTrue(vm.canUndoLastDelete)
        XCTAssertTrue(FileManager.default.fileExists(atPath: assets.assetURL(sha256: saved.sha256, ext: saved.ext).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: assets.thumbURL(filename: saved.thumbFilename).path))
        XCTAssertEqual(assets.loadRichData(filename: richFilename), rtfPayload)

        // Undo restores both items with intact binary payloads
        vm.undoLastDelete()
        XCTAssertEqual(vm.allItems.count, 2)
        XCTAssertEqual(assets.loadOriginalData(sha256: saved.sha256, ext: saved.ext), pngData)
        XCTAssertEqual(assets.loadRichData(filename: richFilename), rtfPayload)
    }

    func testSQLiteNulByteFidelityAndGroupDeleteRetainsHiddenMembers() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-sqlite-hardening-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = try SQLiteStore(dbURL: tmpDir.appendingPathComponent("hardening.sqlite"))

        // 1. Embedded NUL byte must round-trip without truncation
        let nulText = "Prefix\0Suffix"
        let nulItem = ClipItem(
            contentType: .text,
            plainText: nulText,
            contentHash: AssetStore.sha256Hex(of: nulText)
        )
        try store.upsertItem(nulItem)
        let fetchedNul = try XCTUnwrap(store.fetchAllItems().first(where: { $0.id == nulItem.id }))
        XCTAssertEqual(fetchedNul.plainText, nulText, "Embedded NUL byte must not be truncated by SQLite binding")

        // 2. Deleting a permanent group must surface previously hidden group members back to visible history
        let group = ClipGroup(name: "归档组")
        try store.upsertGroup(group)
        let hiddenMember = ClipItem(
            groupId: group.id,
            isInHistory: false,
            title: "历史外隐藏成员",
            contentType: .text,
            plainText: "MEMBER-001",
            contentHash: AssetStore.sha256Hex(of: "MEMBER-001")
        )
        try store.upsertItem(hiddenMember)
        try store.deleteGroup(id: group.id)

        let detached = try XCTUnwrap(store.fetchAllItems().first(where: { $0.id == hiddenMember.id }))
        XCTAssertNil(detached.groupId)
        XCTAssertTrue(detached.isInHistory, "Detached members from a deleted group must resurface in history")
    }

    @MainActor
    func testICloudIncrementalZeroReadWhenUnchangedAndMoveOutKeepsLocalHistory() throws {
        let rootTmp = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-sync-inc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootTmp) }
        let cloudDir = rootTmp.appendingPathComponent("CloudDocs/ClipKitPaste/v1", isDirectory: true)
        try FileManager.default.createDirectory(at: cloudDir, withIntermediateDirectories: true)

        let devDir = rootTmp.appendingPathComponent("DevA", isDirectory: true)
        let store = try SQLiteStore(dbURL: devDir.appendingPathComponent("a.sqlite"))
        let assets = AssetStore(baseDirectory: devDir)
        let sync = iCloudDriveSyncEngine(rootURL: cloudDir, store: store, assetStore: assets)

        let group = ClipGroup(name: "集团ID")
        try store.upsertGroup(group)
        let item = ClipItem(
            groupId: group.id,
            title: "测试条目",
            contentType: .text,
            plainText: "900202",
            contentHash: AssetStore.sha256Hex(of: "900202"),
            updatedAt: 1000
        )
        try store.upsertItem(item)

        // First sync uploads both packets
        let s1 = try sync.syncNow(scope: .persistentGroupsOnly, maxImageMB: 10, deviceId: "devA")
        XCTAssertEqual(s1.uploadedGroups, 1)
        XCTAssertEqual(s1.uploadedItems, 1)

        // Second sync with zero disk changes MUST decode 0 JSON packets from disk
        let decodesBefore = sync.diskPacketDecodeCount
        let s2 = try sync.syncNow(scope: .persistentGroupsOnly, maxImageMB: 10, deviceId: "devA")
        XCTAssertEqual(sync.diskPacketDecodeCount, decodesBefore, "Unchanged iCloud packets must hit incremental (mtime,size) cache with 0 disk decodes")
        XCTAssertEqual(s2.uploadedItems, 0)
        XCTAssertEqual(s2.downloadedItems, 0)

        // Retracting item from cloud when moved out of permanent group must NOT delete local ungrouped item on next sync
        var movedOut = item
        movedOut.groupId = nil
        movedOut.updatedAt = 2000
        try store.upsertItem(movedOut)
        sync.retractItemFromCloud(itemId: item.id)

        _ = try sync.syncNow(scope: .persistentGroupsOnly, maxImageMB: 10, deviceId: "devA")
        XCTAssertNotNil(store.fetchAllItems().first(where: { $0.id == item.id }), "Retracting from cloud under persistentGroupsOnly must keep local ungrouped history intact")
        XCTAssertFalse(sync.syncedItemIds().contains(item.id))
    }

    func testSearchSubsequenceBacktrackingAndPreparedQueryEquivalence() {
        let item = ClipItem(
            title: "a012345ab",
            contentType: .text,
            plainText: "body text",
            contentHash: AssetStore.sha256Hex(of: "body text")
        )
        // Previously greedy first-'a' lock aborted on gap > 3 and missed the valid "ab" at index 7
        let prepared = PinyinFuzzySearchEngine.prepare("ab")
        XCTAssertNotNil(prepared)
        let sDirect = PinyinFuzzySearchEngine.score(item: item, group: nil, query: "ab")
        let sPrepared = PinyinFuzzySearchEngine.score(item: item, group: nil, prepared: prepared!)
        XCTAssertNotNil(sDirect, "Tight subsequence must backtrack past wide-gap first match to find valid later match")
        XCTAssertEqual(sDirect, sPrepared)
    }

    @MainActor
    func testAllCopySoundStylesResolveAndLoadAudio() throws {
        XCTAssertEqual(CopySoundStyle.allCases.count, 12)

        let curatedStyles: [CopySoundStyle] = [
            .minimalCopy,
            .glassCopy,
            .softCopy,
            .mechanicalCopy,
            .organicCopy,
            .zenCopy,
            .studioCopy,
            .magneticSnap,
            .bubblePop
        ]

        for style in curatedStyles {
            let url = try XCTUnwrap(
                SoundService.shared.resolveBundledSoundURL(for: style),
                "Expected bundled WAV URL for \(style.rawValue)"
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Missing sound file at \(url.path)")
            XCTAssertEqual(url.pathExtension.lowercased(), "wav")
            let sound = NSSound(contentsOf: url, byReference: true)
            XCTAssertNotNil(sound, "NSSound failed to load \(style.rawValue)")
        }

        let suite = "com.aibinzhang.ClipKitPaste.soundTest.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let s1 = AppSettings(defaults: defaults)
        s1.copySoundStyle = CopySoundStyle.minimalCopy.rawValue

        let s2 = AppSettings(defaults: defaults)
        XCTAssertEqual(s2.copySoundStyle, CopySoundStyle.minimalCopy.rawValue)
    }

    func testPanelCollectionBehaviorNeverCombinesMutuallyExclusiveFlags() {
        let combinations: [(isPinned: Bool, tempJoin: Bool)] = [
            (false, false),
            (false, true),
            (true, false),
            (true, true)
        ]

        for combo in combinations {
            let behavior = FloatingGlassPanel.panelCollectionBehavior(
                isPinned: combo.isPinned,
                joinAllSpacesTemporarily: combo.tempJoin
            )
            XCTAssertTrue(behavior.contains(.fullScreenAuxiliary))
            XCTAssertTrue(behavior.contains(.ignoresCycle))
            XCTAssertFalse(
                behavior.contains(.canJoinAllSpaces) && behavior.contains(.moveToActiveSpace),
                "canJoinAllSpaces and moveToActiveSpace are mutually exclusive in AppKit"
            )
            XCTAssertFalse(
                behavior.contains(.transient) && behavior.contains(.stationary),
                "transient and stationary are mutually exclusive in AppKit"
            )

            if combo.isPinned {
                XCTAssertTrue(behavior.contains(.canJoinAllSpaces))
                XCTAssertTrue(behavior.contains(.stationary))
            } else if combo.tempJoin {
                XCTAssertTrue(behavior.contains(.canJoinAllSpaces))
                XCTAssertTrue(behavior.contains(.transient))
            } else {
                XCTAssertTrue(behavior.contains(.moveToActiveSpace))
                XCTAssertTrue(behavior.contains(.transient))
            }
        }
    }

    func testPanelSpaceTransitionGuardAbsorbsMomentumTailAndDismissesRealAppSwitch() {
        // Scenario A: Opening in a settled window dismisses immediately on real app switch
        var settledGuard = PanelSpaceTransitionGuard()
        let openSettled = settledGuard.recordPanelOpened(
            uptime: 100.0,
            frontmostPID: 100,
            visibleWindowPID: 100
        )
        XCTAssertEqual(openSettled.effectiveTargetPID, 100)
        XCTAssertFalse(openSettled.needsTemporaryJoinAllSpaces)

        let dupDisposition = settledGuard.evaluateApplicationActivation(
            activatedPID: 100,
            activatedBundleId: "com.google.Chrome",
            previousActivePID: 100,
            nowUptime: 100.05,
            currentVisibleWindowPID: 100
        )
        XCTAssertEqual(dupDisposition, .ignoreDuplicate)

        let realSwitchDisposition = settledGuard.evaluateApplicationActivation(
            activatedPID: 200,
            activatedBundleId: "com.tencent.xinWeChat",
            previousActivePID: 100,
            nowUptime: 100.15,
            currentVisibleWindowPID: 200
        )
        XCTAssertEqual(realSwitchDisposition, .dismissImmediately)

        // Scenario B: Opening during full-screen Space momentum tail absorbs delayed settle + restores key focus
        var momentumGuard = PanelSpaceTransitionGuard()
        let openMomentum = momentumGuard.recordPanelOpened(
            uptime: 200.0,
            frontmostPID: 100,
            visibleWindowPID: 200
        )
        XCTAssertEqual(openMomentum.effectiveTargetPID, 200)
        XCTAssertTrue(openMomentum.needsTemporaryJoinAllSpaces)

        // Space change settles 120ms later, followed closely by delayed didActivateApplicationNotification
        XCTAssertTrue(
            momentumGuard.shouldAbsorbActiveSpaceChange(
                nowUptime: 200.12,
                currentVisibleWindowPID: 200
            )
        )
        let settleDisposition = momentumGuard.evaluateApplicationActivation(
            activatedPID: 200,
            activatedBundleId: "com.google.antigravity",
            previousActivePID: 200,
            nowUptime: 200.13,
            currentVisibleWindowPID: 200
        )
        XCTAssertEqual(settleDisposition, .absorbSpaceSettleAndRestoreKeyFocus)

        // Subsequent real Cmd-Tab to a third app dismisses immediately
        let thirdAppDisposition = momentumGuard.evaluateApplicationActivation(
            activatedPID: 300,
            activatedBundleId: "com.apple.Terminal",
            previousActivePID: 200,
            nowUptime: 200.50,
            currentVisibleWindowPID: 300
        )
        XCTAssertEqual(thirdAppDisposition, .dismissImmediately)

        // Late Space change after leaving an older panel open is NOT absorbed
        var staleGuard = PanelSpaceTransitionGuard()
        _ = staleGuard.recordPanelOpened(uptime: 300.0, frontmostPID: 100, visibleWindowPID: 200)
        XCTAssertFalse(
            staleGuard.shouldAbsorbActiveSpaceChange(
                nowUptime: 301.5,
                currentVisibleWindowPID: 300
            )
        )

        // Scenario C: Empty desktop transition (no visible layer-0 window) absorbs Finder activation within grace window
        var emptyDesktopGuard = PanelSpaceTransitionGuard()
        let openEmpty = emptyDesktopGuard.recordPanelOpened(
            uptime: 400.0,
            frontmostPID: 100,
            visibleWindowPID: nil
        )
        XCTAssertEqual(openEmpty.effectiveTargetPID, 100)
        XCTAssertTrue(openEmpty.needsTemporaryJoinAllSpaces)

        let finderDisposition = emptyDesktopGuard.evaluateApplicationActivation(
            activatedPID: 50,
            activatedBundleId: "com.apple.finder",
            previousActivePID: 100,
            nowUptime: 400.30,
            currentVisibleWindowPID: nil
        )
        XCTAssertEqual(finderDisposition, .absorbSpaceSettleAndRestoreKeyFocus)
    }
}
