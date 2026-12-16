import AppKit
import XCTest
@testable import ClipKitCore

@MainActor
final class PasteServiceTests: XCTestCase {
    private func fixture() throws -> (URL, PasteService, [ClipItem], [Data]) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("paste-regression-\(UUID())")
        let assets = AssetStore(baseDirectory: directory)
        let images = try [NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1),
                          NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)].map { color in
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            for x in 0..<4 { for y in 0..<4 { rep.setColor(color, atX: x, y: y) } }
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        let saved = try images.map { try XCTUnwrap(assets.saveImage(pngData: $0)) }
        XCTAssertNotEqual(saved[0].sha256, saved[1].sha256)
        let items = [
            ClipItem(contentType: .image, plainText: "图片 A", assetSha256: saved[0].sha256, assetExt: "png", contentHash: "a"),
            ClipItem(title: "不要粘贴标题", contentType: .text, plainText: "这段选中的文字必须保留", contentHash: "text"),
            ClipItem(contentType: .image, plainText: "图片 B", assetSha256: saved[1].sha256, assetExt: "png", contentHash: "b")
        ]
        return (directory, PasteService(assetStore: assets), items, images)
    }

    func testDelayedMixedPasteRetainsTextAndDistinctImagesInSelectionOrder() async throws {
        let (directory, service, items, images) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        var received: [Data] = []
        var readers: [Task<Void, Never>] = []
        var events = 0
        let delays: [Duration] = [.milliseconds(320), .milliseconds(600), .milliseconds(240)]
        let result = await ReadAcknowledgedPasteSequence.run(
            items: items, minimumHold: .milliseconds(40), readSettle: .milliseconds(30), readTimeout: .seconds(2),
            isCancelled: { false }, isTargetActive: { true },
            publish: { service.writeReadTrackedItem($0, to: pb) },
            ownsClipboard: { pb.changeCount == $0 },
            sendPaste: {
                let index = events
                events += 1
                readers.append(Task { @MainActor in
                    try? await Task.sleep(for: delays[index])
                    let type: NSPasteboard.PasteboardType = index == 1 ? .string : .png
                    if let bytes = pb.data(forType: type) { received.append(bytes) }
                })
                return true
            }, confirmInsertion: { item in
                let index = items.firstIndex(where: { $0.id == item.id })!
                return received.count > index ? .accepted : .waiting
            })
        for reader in readers { await reader.value }
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(events, 3)
        XCTAssertEqual(received, [images[0], Data(items[1].plainText.utf8), images[1]],
                       "Slow clipboard readers must get image A, the original text, then image B exactly once")
    }

    func testUnreadPasteStopsWithoutOverwritingCurrentItem() async throws {
        let (directory, service, items, images) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        var events = 0
        let result = await ReadAcknowledgedPasteSequence.run(
            items: items, readTimeout: .milliseconds(100),
            isCancelled: { false }, isTargetActive: { true },
            publish: { service.writeReadTrackedItem($0, to: pb) },
            ownsClipboard: { pb.changeCount == $0 }, sendPaste: { events += 1; return true })
        XCTAssertEqual(result, .stopped(completed: 0, reason: .unread))
        XCTAssertEqual(events, 1)
        XCTAssertEqual(pb.data(forType: .png), images[0])
    }

    func testClipboardReplacementCancelsBeforeNextPaste() async throws {
        let (directory, service, items, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        var events = 0
        let result = await ReadAcknowledgedPasteSequence.run(
            items: items, isCancelled: { false }, isTargetActive: { true },
            publish: { service.writeReadTrackedItem($0, to: pb) },
            ownsClipboard: { pb.changeCount == $0 }, sendPaste: {
                events += 1
                pb.clearContents()
                pb.setString("用户刚复制的新内容", forType: .string)
                return true
            })
        XCTAssertEqual(result, .stopped(completed: 0, reason: .clipboardChanged))
        XCTAssertEqual(events, 1)
        XCTAssertEqual(pb.string(forType: .string), "用户刚复制的新内容")
    }

    func testCancelledOrUnfocusedBatchNeverPublishesOrSends() async {
        let items = [ClipItem(contentType: .text, plainText: "不应写入", contentHash: "test")]
        for cancelled in [true, false] {
            let result = await ReadAcknowledgedPasteSequence.run(
                items: items, isCancelled: { cancelled }, isTargetActive: { false },
                publish: { _ in XCTFail("Must retain the existing clipboard"); return nil },
                ownsClipboard: { _ in true }, sendPaste: { XCTFail("Must not send a key event"); return false })
            XCTAssertEqual(result, .stopped(completed: 0, reason: cancelled ? .cancelled : .focusChanged))
        }
    }

    func testMissingImageDoesNotPasteItsPreviewOrOverwriteClipboard() throws {
        let (directory, service, _, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.setString("保留原剪贴板", forType: .string)
        let missing = ClipItem(contentType: .image, plainText: "图片 100×100", assetSha256: "missing", contentHash: "missing")
        XCTAssertNil(service.writeReadTrackedItem(missing, to: pb))
        XCTAssertEqual(pb.string(forType: .string), "保留原剪贴板")
    }

    func testCancellationAndFocusLossWhileWaitingDoNotAdvance() async throws {
        let (directory, service, items, images) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        for cancelling in [true, false] {
            let pb = NSPasteboard.withUniqueName()
            defer { pb.releaseGlobally() }
            var interrupted = false
            var events = 0
            let result = await ReadAcknowledgedPasteSequence.run(
                items: items, isCancelled: { cancelling && interrupted },
                isTargetActive: { cancelling || !interrupted },
                publish: { service.writeReadTrackedItem($0, to: pb) },
                ownsClipboard: { pb.changeCount == $0 }, sendPaste: {
                    events += 1
                    interrupted = true
                    return true
                })
            XCTAssertEqual(result, .stopped(completed: 0, reason: cancelling ? .cancelled : .focusChanged))
            XCTAssertEqual(events, 1)
            XCTAssertEqual(pb.data(forType: .png), images[0])
        }
    }

    func testNativeTextViewReceivesTwoImagesAndOriginalText() async throws {
        let (directory, service, items, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        editor.isRichText = true
        editor.importsGraphics = true
        var readers: [Task<Void, Never>] = []
        var inserted = 0
        let result = await ReadAcknowledgedPasteSequence.run(
            items: items, minimumHold: .milliseconds(40), readSettle: .milliseconds(30), readTimeout: .seconds(2),
            isCancelled: { false }, isTargetActive: { true },
            publish: { service.writeReadTrackedItem($0, to: pb) },
            ownsClipboard: { pb.changeCount == $0 }, sendPaste: {
                readers.append(Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(220))
                    XCTAssertTrue(editor.readSelection(from: pb))
                    inserted += 1
                })
                return true
            }, confirmInsertion: { item in
                inserted > items.firstIndex(where: { $0.id == item.id })! ? .accepted : .waiting
            })
        for reader in readers { await reader.value }
        XCTAssertEqual(result, .completed)
        XCTAssertTrue(editor.string.contains(items[1].plainText))
        var attachmentLocations: [Int] = []
        editor.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: editor.textStorage!.length)) { value, range, _ in
            if value is NSTextAttachment { attachmentLocations.append(range.location) }
        }
        XCTAssertEqual(attachmentLocations.count, 2)
        XCTAssertEqual(editor.string, "\u{FFFC}" + items[1].plainText + "\u{FFFC}")
    }
    func testBackgroundClipboardReaderCannotAdvanceBatch() async throws {
        let (directory, service, items, images) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        var events = 0
        let result = await ReadAcknowledgedPasteSequence.run(items: items,
            minimumHold: .milliseconds(10), readSettle: .milliseconds(10), readTimeout: .milliseconds(100),
            isCancelled: { false }, isTargetActive: { true },
            publish: { service.writeReadTrackedItem($0, to: board) }, ownsClipboard: { board.changeCount == $0 },
            sendPaste: { events += 1; _ = board.data(forType: .png); return true }, confirmInsertion: { _ in .waiting })
        XCTAssertEqual(result, .stopped(completed: 0, reason: .unconfirmed))
        XCTAssertEqual(events, 1)
        XCTAssertEqual(board.data(forType: .png), images[0])
    }

    func testFileBatchWritesURLsAndMissingFilePreservesClipboard() throws {
        let (directory, service, _, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = [directory.appendingPathComponent("one.txt"), directory.appendingPathComponent("two.txt")]
        for url in urls { try Data(url.lastPathComponent.utf8).write(to: url) }
        let items = urls.map { ClipItem(contentType: .file, plainText: "preview", filePaths: [$0.path], contentHash: $0.path) }
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        XCTAssertNotNil(service.writeFileBatch(items, to: board))
        let received = board.readObjects(forClasses: [NSURL.self]) as? [URL]
        XCTAssertEqual(received?.map(\.standardizedFileURL), urls.map(\.standardizedFileURL))
        try FileManager.default.removeItem(at: urls[1])
        let count = board.changeCount
        XCTAssertNil(service.writeFileBatch(items, to: board))
        XCTAssertEqual(board.changeCount, count)
    }

    func testManualQueueNeverAdvancesOnElapsedTimeOrClipboardRead() async throws {
        let (directory, _, items, images) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "clipkit-manual-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "clipkit.iCloudSyncEnabled")
        defaults.set("never", forKey: "clipkit.autoPurgePreset")
        let store = try SQLiteStore(dbURL: directory.appendingPathComponent("queue.sqlite"))
        let vm = ClipStoreViewModel(store: store, assetStore: AssetStore(baseDirectory: directory), settings: AppSettings(defaults: defaults))
        vm.monitor.stop(); vm.purgeScheduler.stop()
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        let coordinator = PanelCoordinator(viewModel: vm, queuePasteboard: board)
        vm.onStartPasteQueue?(items)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(board.data(forType: .png), images[0])
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(board.data(forType: .png), images[0], "Reading or waiting must not replace image A")
        XCTAssertEqual(vm.pasteQueue.count, 2)
        vm.onConfirmPasteQueue?()
        XCTAssertEqual(board.string(forType: .string), items[1].plainText)
        XCTAssertEqual(vm.pasteQueue.count, 1)
        vm.onConfirmPasteQueue?()
        XCTAssertEqual(board.data(forType: .png), images[1])
        vm.onStopPasteQueue?()
        XCTAssertNil(vm.pasteQueueProgress)
        XCTAssertEqual(board.data(forType: .png), images[1])
        withExtendedLifetime(coordinator) {}
    }

    func testManualQueueStopsOnExternalClipboardReplacement() async throws {
        let (directory, _, items, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "clipkit-queue-stop-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "clipkit.iCloudSyncEnabled"); defaults.set("never", forKey: "clipkit.autoPurgePreset")
        let vm = ClipStoreViewModel(store: try SQLiteStore(dbURL: directory.appendingPathComponent("queue.sqlite")), assetStore: AssetStore(baseDirectory: directory), settings: AppSettings(defaults: defaults))
        vm.monitor.stop(); vm.purgeScheduler.stop()
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        let coordinator = PanelCoordinator(viewModel: vm, queuePasteboard: board)
        vm.onStartPasteQueue?(items)
        try await Task.sleep(for: .milliseconds(100))
        board.clearContents(); board.setString("external", forType: .string)
        vm.onConfirmPasteQueue?()
        XCTAssertNil(vm.pasteQueueProgress); XCTAssertTrue(vm.pasteQueue.isEmpty)
        XCTAssertEqual(board.string(forType: .string), "external")
        withExtendedLifetime(coordinator) {}
    }

    func testAtomicMixedBatchWritesOnceAndPreservesTextAndDistinctImagesInOrder() throws {
        let (directory, _, items, images) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let assets = AssetStore(baseDirectory: directory)
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        let initialChangeCount = board.changeCount

        let payload = try BatchClipboardBuilder.build(items: items, separator: .newline, plainTextOnly: false, assets: assets)
        XCTAssertEqual(payload.count, 3)
        XCTAssertTrue(payload.containsAttachments)
        let writtenCount = try XCTUnwrap(payload.write(to: board))
        XCTAssertEqual(writtenCount, initialChangeCount + 1, "Atomic batch must commit to NSPasteboard exactly once without rotation")

        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        editor.isRichText = true; editor.importsGraphics = true
        XCTAssertTrue(editor.readSelection(from: board))
        XCTAssertEqual(editor.string, "\u{FFFC}\n" + items[1].plainText + "\n\u{FFFC}")
        XCTAssertFalse(editor.string.contains("不要粘贴标题"))

        var inserted: [Data] = []
        editor.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: editor.textStorage!.length)) { value, _, _ in
            if let attachment = value as? NSTextAttachment, let bytes = attachment.fileWrapper?.regularFileContents {
                inserted.append(bytes)
            }
        }
        XCTAssertEqual(inserted, images, "The editor must receive two distinct original images, in selection order")
    }

    func testAllImagesAndAllFilesBatchWriteNativeFileURLsAtomically() throws {
        let (directory, _, items, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let assets = AssetStore(baseDirectory: directory)
        let imageItems = [items[0], items[2]]
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("原剪贴板内容", forType: .string)
        let before = board.changeCount

        let payload = try BatchClipboardBuilder.build(items: imageItems, separator: .newline, plainTextOnly: false, assets: assets)
        let after = try XCTUnwrap(payload.write(to: board))
        XCTAssertEqual(after, before + 1)
        let urls = try XCTUnwrap(board.readObjects(forClasses: [NSURL.self]) as? [URL])
        XCTAssertEqual(urls.count, 2)

        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        editor.isRichText = true; editor.importsGraphics = true
        XCTAssertTrue(editor.readSelection(from: board))
        XCTAssertEqual(editor.string, "\u{FFFC}\u{FFFC}")

        let missingItem = ClipItem(contentType: .image, plainText: "缺失图片", assetSha256: "missing-sha", contentHash: "missing")
        XCTAssertThrowsError(try BatchClipboardBuilder.build(items: [items[0], missingItem], separator: .newline, plainTextOnly: false, assets: assets))
    }

    func testBatchPasteProgressAndStopOperationsCancelInFlightPreparation() async throws {
        let (directory, _, items, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "clipkit-batch-stop-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "clipkit.iCloudSyncEnabled"); defaults.set("never", forKey: "clipkit.autoPurgePreset")
        let vm = ClipStoreViewModel(
            store: try SQLiteStore(dbURL: directory.appendingPathComponent("stop.sqlite")),
            assetStore: AssetStore(baseDirectory: directory),
            settings: AppSettings(defaults: defaults)
        )
        vm.monitor.stop(); vm.purgeScheduler.stop()

        XCTAssertTrue(vm.pasteService.pasteBatch(
            items: items, separator: .newline, plainTextOnly: false, copyOnly: true,
            into: nil, monitor: vm.monitor
        ))
        XCTAssertTrue(vm.isAutomaticPasteActive)
        XCTAssertEqual(vm.automaticPasteStatus, "正在准备 3 项")
        vm.stopPasteOperations()
        XCTAssertFalse(vm.isAutomaticPasteActive)
        XCTAssertEqual(vm.automaticPasteStatus, "已停止粘贴操作")
    }

    func testPasteInterruptionNeverReopensPanelAndPreservesSessionOnNextOpen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-interrupt-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "clipkit-interrupt-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "clipkit.iCloudSyncEnabled"); defaults.set("never", forKey: "clipkit.autoPurgePreset")

        let store = try SQLiteStore(dbURL: directory.appendingPathComponent("interrupt.sqlite"))
        let group = ClipGroup(name: "财务分组")
        try store.upsertGroup(group)
        let validItem = ClipItem(groupId: group.id, contentType: .text, plainText: "发票编号 1001", contentHash: "inv-1")
        let missingFileItem = ClipItem(groupId: group.id, contentType: .file, plainText: "发票附件", filePaths: [directory.appendingPathComponent("missing.pdf").path], contentHash: "inv-2")
        try store.upsertItem(validItem)
        try store.upsertItem(missingFileItem)

        let vm = ClipStoreViewModel(store: store, assetStore: AssetStore(baseDirectory: directory), settings: AppSettings(defaults: defaults))
        vm.monitor.stop(); vm.purgeScheduler.stop()
        let coordinator = PanelCoordinator(viewModel: vm)
        vm.selectedGroupId = group.id
        vm.searchText = "发票"
        vm.selectedItemIds = [validItem.id, missingFileItem.id]
        vm.selectedItemId = validItem.id

        // Trigger batch paste with a missing file: must fail in background without reopening panel.
        vm.pasteSelectedItems(plainTextOnly: false, copyOnly: true)
        for _ in 0..<100 {
            if vm.automaticPasteStatus?.contains("不可用") == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(coordinator.isMainPanelVisible, "Paste interruption must never automatically reopen the panel")
        XCTAssertTrue(vm.automaticPasteStatus?.contains("不可用") == true)

        // When the user manually reopens the panel, their search, group, and selection are preserved.
        coordinator.showMainPanelAtCursor()
        XCTAssertEqual(vm.selectedGroupId, group.id)
        XCTAssertEqual(vm.searchText, "发票")
        XCTAssertEqual(Set(vm.selectedItemIds), Set([validItem.id, missingFileItem.id]))
        coordinator.hideAllPanels(restorePreviousApp: false, animated: false)

        // Subsequent normal open resets cleanly.
        coordinator.showMainPanelAtCursor()
        XCTAssertNil(vm.selectedGroupId)
        XCTAssertEqual(vm.searchText, "")
        coordinator.hideAllPanels(restorePreviousApp: false, animated: false)
    }

    func testAsyncSearchEnterWaitsForCurrentQueryAndNeverPastesStaleSelection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-async-enter-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "clipkit-async-enter-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "clipkit.iCloudSyncEnabled"); defaults.set("never", forKey: "clipkit.autoPurgePreset")

        let store = try SQLiteStore(dbURL: directory.appendingPathComponent("search-enter.sqlite"))
        let itemA = ClipItem(contentType: .text, plainText: "alpha-first-row", contentHash: "a", lastCopiedAt: 200)
        let itemB = ClipItem(contentType: .text, plainText: "omega-unique-target-999", contentHash: "b", lastCopiedAt: 100)
        try store.upsertItem(itemA)
        try store.upsertItem(itemB)

        let vm = ClipStoreViewModel(store: store, assetStore: AssetStore(baseDirectory: directory), settings: AppSettings(defaults: defaults), asynchronousUI: true)
        vm.monitor.stop(); vm.purgeScheduler.stop()
        for _ in 0..<100 where vm.allItems.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(vm.selectedItem?.id, itemA.id)

        var pastedBatches: [[UUID]] = []
        vm.onRequestBatchPasteClose = { items, _, _, _ in
            pastedBatches.append(items.map(\.id))
        }

        // Type a new query and immediately hit Return before the 35ms async search finishes.
        vm.searchText = "omega-unique-target-999"
        XCTAssertTrue(vm.isFiltering)
        XCTAssertNil(vm.selectedItem, "Stale previous selection must not be exposed while filtering")
        vm.pasteSelectedItems()

        for _ in 0..<100 where pastedBatches.isEmpty {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(pastedBatches, [[itemB.id]], "Enter must wait for the new query and paste itemB, never stale itemA")

        // Now type a query with zero matches and immediately hit Return: nothing should paste.
        vm.searchText = "definitely-no-match-xyz"
        XCTAssertTrue(vm.isFiltering)
        vm.pasteSelectedItems()
        for _ in 0..<100 where vm.isFiltering {
            try await Task.sleep(for: .milliseconds(15))
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(pastedBatches.count, 1, "Zero-match query must never fall back to pasting a previous item")
    }

    func testSequentialQueueUsesNoGlobalShortcutPrompt() async throws {
        let (directory, _, items, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "clipkit-queue-label-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "clipkit.iCloudSyncEnabled"); defaults.set("never", forKey: "clipkit.autoPurgePreset")
        let vm = ClipStoreViewModel(store: try SQLiteStore(dbURL: directory.appendingPathComponent("q.sqlite")), assetStore: AssetStore(baseDirectory: directory), settings: AppSettings(defaults: defaults))
        vm.monitor.stop(); vm.purgeScheduler.stop()
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        let coordinator = PanelCoordinator(viewModel: vm, queuePasteboard: board)
        vm.onStartPasteQueue?(items)
        try await Task.sleep(for: .milliseconds(100))
        let progress = try XCTUnwrap(vm.pasteQueueProgress)
        XCTAssertFalse(progress.contains("⌘⇧↩"), "Queue progress must not claim an unregistered global shortcut")
        XCTAssertEqual(vm.pasteQueueBadge, "1/3")
        vm.stopPasteOperations()
        XCTAssertNil(vm.pasteQueueBadge)
        withExtendedLifetime(coordinator) {}
    }

}
