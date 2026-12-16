import AppKit
import XCTest
@testable import ClipKitCore

@MainActor
final class OptimizationFeaturesTests: XCTestCase {
    private func makeFixture() throws -> (URL, ClipStoreViewModel, UserDefaults, String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-opt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = "clipkit-opt-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: "clipkit.iCloudSyncEnabled")
        defaults.set("never", forKey: "clipkit.autoPurgePreset")
        let settings = AppSettings(defaults: defaults)
        let store = try SQLiteStore(dbURL: dir.appendingPathComponent("test.sqlite"))
        let assets = AssetStore(baseDirectory: dir)
        let vm = ClipStoreViewModel(store: store, assetStore: assets, settings: settings, syncRootURL: dir.appendingPathComponent("icloud"))
        vm.monitor.stop()
        vm.purgeScheduler.stop()
        return (dir, vm, defaults, suite)
    }

    func testBatchSelectionSummaryCompositionAndDeliveryModes() throws {
        let (dir, vm, defaults, suite) = try makeFixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        let t1 = ClipItem(contentType: .text, plainText: "第一段文字", contentHash: "t1", lastCopiedAt: 3000)
        let t2 = ClipItem(contentType: .url, plainText: "https://example.com", contentHash: "t2", lastCopiedAt: 2000)
        let img = ClipItem(contentType: .image, plainText: "图片", assetSha256: "abc", contentHash: "img1", lastCopiedAt: 1500)
        let f1 = ClipItem(contentType: .file, plainText: "a.txt", filePaths: ["/tmp/a.txt"], contentHash: "f1", lastCopiedAt: 1000)
        for item in [t1, t2, img, f1] { try vm.store.upsertItem(item) }
        vm.reloadFromDisk()
        vm.targetApplicationName = "微信"

        // Pure text batch
        vm.selectedItemIds = [t1.id, t2.id]
        vm.selectedItemId = t1.id
        var summary = vm.batchSelectionSummary
        XCTAssertEqual(summary.totalCount, 2)
        XCTAssertEqual(summary.compositionText, "2 段文本")
        XCTAssertEqual(summary.deliveryModeText, "换行拼接")
        XCTAssertEqual(summary.targetLabel, "→ 微信")
        XCTAssertTrue(summary.hasTextItems)

        // Pure image + file batch
        vm.selectedItemIds = [img.id, f1.id]
        vm.selectedItemId = img.id
        summary = vm.batchSelectionSummary
        XCTAssertEqual(summary.compositionText, "1 图 · 1 文件")
        XCTAssertEqual(summary.deliveryModeText, "原文件批量")
        XCTAssertFalse(summary.hasTextItems)

        // Mixed text + image + file batch
        vm.selectedItemIds = [t1.id, img.id, f1.id]
        vm.selectedItemId = f1.id
        summary = vm.batchSelectionSummary
        XCTAssertEqual(summary.compositionText, "1 文 · 1 图 · 1 文件")
        XCTAssertEqual(summary.deliveryModeText, "图文混合")
        XCTAssertEqual(vm.selectedItem?.id, f1.id, "Keyboard focus must remain independently tracked in multi-select")
    }

    func testMultiFileDiagnosticsRelinkAndLocalCopyFallback() throws {
        let (dir, vm, defaults, suite) = try makeFixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        let fileA = dir.appendingPathComponent("报价单.xlsx")
        let fileB = dir.appendingPathComponent("说明.pdf")
        let fileC = dir.appendingPathComponent("新报价单.xlsx")
        try Data("AAA".utf8).write(to: fileA)
        try Data("BBB".utf8).write(to: fileB)
        try Data("CCC".utf8).write(to: fileC)

        let group = try XCTUnwrap(vm.createGroup(name: "交付资料"))
        let item = ClipItem(
            title: "项目附件包",
            contentType: .file,
            plainText: "报价单.xlsx\n说明.pdf",
            filePaths: [fileA.path, fileB.path],
            contentHash: "multi-file-1"
        )
        try vm.store.upsertItem(item)
        vm.reloadFromDisk()

        // 1. Delete fileA before archiving -> multi-file issue names missing file specifically
        try FileManager.default.removeItem(at: fileA)
        let issues = vm.pasteService.unavailableItems([item])
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].missingPaths, [fileA.path])
        XCTAssertEqual(issues[0].existingPaths, [fileB.path])
        XCTAssertTrue(issues[0].summary.contains("共 2 个文件，1 个缺失：报价单.xlsx"))

        // 2. Relink to [fileC, fileB] -> preserves title & clears issue
        vm.reportUnavailablePasteItems(issues)
        XCTAssertNotNil(vm.pasteItemIssues[item.id])
        XCTAssertTrue(vm.relinkFiles(for: item.id, newURLs: [fileC, fileB]))
        XCTAssertNil(vm.pasteItemIssues[item.id])
        let relinked = try XCTUnwrap(vm.allItems.first(where: { $0.id == item.id }))
        XCTAssertEqual(relinked.title, "项目附件包")
        XCTAssertEqual(relinked.filePaths.count, 2)

        // 3. Archive into group -> auto-preserves local copy in FileCopies; deleting originals still allows paste!
        vm.archiveItems([item.id], toGroupId: group.id)
        let archived = try XCTUnwrap(vm.allItems.first(where: { $0.id == item.id }))
        XCTAssertTrue(vm.assetStore.hasLocalFileCopy(for: archived))
        try FileManager.default.removeItem(at: fileC)
        try FileManager.default.removeItem(at: fileB)
        XCTAssertTrue(vm.pasteService.canWriteSingleItem(archived), "Local FileCopies fallback must keep grouped files pasteable after source deletion")
        XCTAssertTrue(vm.pasteService.unavailableItems([archived]).isEmpty)
    }

    func testCombinedStructuredFiltersAndSearchMatchReasons() throws {
        let (dir, vm, defaults, suite) = try makeFixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        let nowMs = ClipTimestamp.nowMs()
        let tenDaysAgoMs = nowMs - Int64(10 * 86_400 * 1000)

        let wechatImgToday = ClipItem(
            contentType: .image,
            plainText: "图片 100×100",
            ocrText: "电子发票号码 202612060088",
            contentHash: "h1",
            sourceAppBundleId: "com.tencent.xinWeChat",
            sourceAppName: "微信",
            lastCopiedAt: nowMs
        )
        let wechatTextOld = ClipItem(
            contentType: .text,
            plainText: "历史聊天记录",
            contentHash: "h2",
            sourceAppBundleId: "com.tencent.xinWeChat",
            sourceAppName: "微信",
            lastCopiedAt: tenDaysAgoMs
        )
        let safariTextToday = ClipItem(
            contentType: .text,
            plainText: "Safari 今日网页摘要",
            contentHash: "h3",
            sourceAppBundleId: "com.apple.Safari",
            sourceAppName: "Safari",
            lastCopiedAt: nowMs - 1000
        )

        for item in [wechatImgToday, wechatTextOld, safariTextToday] { try vm.store.upsertItem(item) }
        vm.reloadFromDisk()

        // Combined filter: WeChat + Today + Image
        vm.sourceAppBundleIdFilter = "com.tencent.xinWeChat"
        vm.timeFilter = .today
        vm.contentFilter = .image
        XCTAssertEqual(vm.filteredItems.map(\.id), [wechatImgToday.id])
        XCTAssertEqual(vm.activeFilterSummaryChip, "图片·微信·今天")

        // Reset filters and search by OCR text -> reason must be .ocrSnippet
        vm.resetStructuredFilters()
        vm.searchText = "202612060088"
        XCTAssertEqual(vm.filteredItems.map(\.id), [wechatImgToday.id])
        if case .ocrSnippet(let snippet) = vm.searchMatchReasons[wechatImgToday.id] {
            XCTAssertTrue(snippet.contains("202612060088"))
        } else {
            XCTFail("Expected OCR match reason, got \(String(describing: vm.searchMatchReasons[wechatImgToday.id]))")
        }

        // Search by source app name -> reason must be .sourceApp
        vm.searchText = "Safari"
        XCTAssertEqual(vm.filteredItems.map(\.id), [safariTextToday.id])
        // PlainText also contains "Safari", so primaryContent wins there; test WeChat image via "微信"
        vm.searchText = "微信"
        XCTAssertTrue(vm.filteredItems.contains(where: { $0.id == wechatImgToday.id }))
        XCTAssertEqual(vm.searchMatchReasons[wechatImgToday.id], .sourceApp("微信"))
    }

    func testSnippetEditingInPlaceAndBackupArchiveRoundTrip() throws {
        let (dir, vm, defaults, suite) = try makeFixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        let group = try XCTUnwrap(vm.createGroup(name: "常用话术"))
        let orig = ClipItem(
            groupId: group.id,
            title: "旧标题",
            contentType: .text,
            plainText: "原始文本内容",
            contentHash: "orig-1"
        )
        try vm.store.upsertItem(orig)
        vm.reloadFromDisk()

        // Update in-place
        XCTAssertTrue(vm.updateItemTextContent(for: orig.id, newTitle: "新标题", newText: "修改后的话术正文", groupId: group.id))
        let edited = try XCTUnwrap(vm.allItems.first(where: { $0.id == orig.id }))
        XCTAssertEqual(edited.title, "新标题")
        XCTAssertEqual(edited.plainText, "修改后的话术正文")

        // Add an image item to test asset backup & restore
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let savedImg = try XCTUnwrap(vm.assetStore.saveImage(pngData: png))
        let imgItem = ClipItem(
            groupId: group.id,
            title: "二维码",
            contentType: .image,
            plainText: "图片 4×4",
            assetSha256: savedImg.sha256,
            assetExt: savedImg.ext,
            thumbFilename: savedImg.thumbFilename,
            imageWidth: 4,
            imageHeight: 4,
            contentHash: "img-backup-1"
        )
        try vm.store.upsertItem(imgItem)
        vm.reloadFromDisk()

        // Export group backup
        let backupURL = dir.appendingPathComponent("group.\(BackupArchiveService.fileExtension)")
        let exportSummary = try BackupArchiveService.exportBackup(
            to: backupURL,
            groupId: group.id,
            store: vm.store,
            assetStore: vm.assetStore
        )
        XCTAssertEqual(exportSummary.groupCount, 1)
        XCTAssertEqual(exportSummary.itemCount, 2)
        XCTAssertEqual(exportSummary.assetCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))

        // Restore into a brand-new store that already has 1 existing unrelated record
        let dir2 = dir.appendingPathComponent("restore-target")
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        let store2 = try SQLiteStore(dbURL: dir2.appendingPathComponent("restored.sqlite"))
        let assets2 = AssetStore(baseDirectory: dir2)
        let localExisting = ClipItem(contentType: .text, plainText: "本机原有记录必须保留", contentHash: "local-keep")
        try store2.upsertItem(localExisting)

        let firstImport = try BackupArchiveService.importBackup(from: backupURL, store: store2, assetStore: assets2)
        XCTAssertEqual(firstImport.importedGroups, 1)
        XCTAssertEqual(firstImport.importedItems, 2)
        XCTAssertEqual(firstImport.skippedDuplicates, 0)
        XCTAssertEqual(store2.fetchAllItems().count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: assets2.assetURL(sha256: savedImg.sha256, ext: savedImg.ext).path))

        // Second import of same backup must be 100% idempotent (skips duplicates, preserves everything)
        let secondImport = try BackupArchiveService.importBackup(from: backupURL, store: store2, assetStore: assets2)
        XCTAssertEqual(secondImport.importedGroups, 0)
        XCTAssertEqual(secondImport.importedItems, 0)
        XCTAssertEqual(secondImport.skippedDuplicates, 2)
        XCTAssertEqual(store2.fetchAllItems().count, 3)
    }

    func testCloudSyncRecordsPerItemIssueAndClearsOnRetry() throws {
        let (dir, vm, defaults, suite) = try makeFixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        let missingFile = dir.appendingPathComponent("missing-doc.txt")
        let group = try XCTUnwrap(vm.createGroup(name: "云同步组"))
        let fileItem = ClipItem(
            groupId: group.id,
            title: "待同步文档",
            contentType: .file,
            plainText: "missing-doc.txt",
            filePaths: [missingFile.path],
            contentHash: "cloud-file-1"
        )
        try vm.store.upsertItem(fileItem)
        vm.reloadFromDisk()

        // First push fails because source file does not exist -> issue recorded with concrete reason
        XCTAssertFalse(vm.syncEngine.pushItem(fileItem, scope: .persistentGroupsOnly, maxImageMB: 10, deviceId: "dev-1"))
        let issues = vm.syncEngine.syncIssues()
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].id, fileItem.id)
        XCTAssertTrue(issues[0].reason.contains("missing-doc.txt"))

        // Restore the missing file and retry -> issue cleared
        try Data("recovered".utf8).write(to: missingFile)
        XCTAssertTrue(vm.syncEngine.pushItem(fileItem, scope: .persistentGroupsOnly, maxImageMB: 10, deviceId: "dev-1"))
        XCTAssertTrue(vm.syncEngine.syncIssues().isEmpty)
        XCTAssertNil(vm.syncEngine.itemError(fileItem.id))
    }

    func testQuickLookClonesImageWithReadableFilenameWithoutExposingAssetStore() throws {
        let (dir, vm, defaults, suite) = try makeFixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let saved = try XCTUnwrap(vm.assetStore.saveImage(pngData: png))
        let item = ClipItem(
            title: "微信/报错截图",
            contentType: .image,
            plainText: "图片 8×8",
            assetSha256: saved.sha256,
            assetExt: saved.ext,
            thumbFilename: saved.thumbFilename,
            imageWidth: 8,
            imageHeight: 8,
            contentHash: "ql-img-1"
        )

        let ql = NativeQuickLookController()
        let items = ql.preparePreview(for: [item], assetStore: vm.assetStore)
        let previewURL = try XCTUnwrap(items.first?.previewItemURL)
        let originalAssetURL = vm.assetStore.assetURL(sha256: saved.sha256, ext: saved.ext)

        XCTAssertNotEqual(previewURL.standardizedFileURL, originalAssetURL.standardizedFileURL,
                          "Quick Look must clone image so Markup/Preview edits never corrupt content-addressed Assets/<sha>.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: previewURL.path))
        XCTAssertTrue(previewURL.lastPathComponent.hasPrefix("微信-报错截图-"))
        XCTAssertEqual(previewURL.pathExtension, "png")
    }
}
