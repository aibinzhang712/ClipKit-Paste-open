import AppKit
import Carbon.HIToolbox
import XCTest
@testable import ClipKitCore

private final class SyncFixture: @unchecked Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("clipkit-deep-\(UUID())")
    let cloud: URL
    let a: SQLiteStore, b: SQLiteStore
    let aa: AssetStore, ba: AssetStore
    let ae: iCloudDriveSyncEngine, be: iCloudDriveSyncEngine
    init(grace: TimeInterval = 7 * 86400) throws {
        cloud = root.appendingPathComponent("CloudDocs/ClipKitPaste/v1")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        a = try SQLiteStore(dbURL: root.appendingPathComponent("A/db.sqlite"))
        b = try SQLiteStore(dbURL: root.appendingPathComponent("B/db.sqlite"))
        aa = AssetStore(baseDirectory: root.appendingPathComponent("A"))
        ba = AssetStore(baseDirectory: root.appendingPathComponent("B"))
        ae = iCloudDriveSyncEngine(rootURL: cloud, store: a, assetStore: aa, garbageCollectionGrace: grace)
        be = iCloudDriveSyncEngine(rootURL: cloud, store: b, assetStore: ba, garbageCollectionGrace: grace)
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    @discardableResult func sync(_ engine: iCloudDriveSyncEngine, scope: SyncScope = .allHistoryAndGroups, cap: Int = 10) throws -> SyncSummary {
        try engine.syncNow(scope: scope, maxImageMB: cap, deviceId: "regression")
    }
    func disk(_ id: UUID) throws -> ClipItem { try JSONDecoder().decode(ClipItem.self, from: Data(contentsOf: cloud.appendingPathComponent("items/\(id.uuidString).json"))) }
    func text(_ text: String = "body", version: Int64 = 100) -> ClipItem { ClipItem(contentType: .text, plainText: text, contentHash: AssetStore.sha256Hex(of: text), updatedAt: version) }
    func image() throws -> ClipItem {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a2ioAAAAASUVORK5CYII=")!
        let saved = try XCTUnwrap(aa.saveImage(pngData: png))
        return ClipItem(contentType: .image, plainText: "image", assetSha256: saved.sha256, assetExt: "png", contentHash: saved.sha256, updatedAt: 100)
    }
}

final class DeepRegressionTests: XCTestCase {
    func testConcurrentPurgeAndCachedReads() throws {
        let f = try SyncFixture()
        try f.a.upsertItem(f.text())
        DispatchQueue.concurrentPerform(iterations: 6) { worker in
            for _ in 0..<120 {
                if worker.isMultiple(of: 2) { _ = try? f.a.purgeExpiredTemporaryItemsDetailed(olderThanMs: 0, maxTemporaryCount: 1000) }
                else { XCTAssertEqual(f.a.fetchAllItems().count, 1) }
            }
        }
        XCTAssertEqual(f.a.fetchAllItems().count, 1)
    }

    func testLateRemoteMergePreservesConcurrentLocalEdit() throws {
        let f = try SyncFixture()
        var item = try f.image()
        try f.b.upsertItem(item)
        item.title = "remote150"; item.updatedAt = 150
        try f.a.upsertItem(item); try f.sync(f.ae)
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        let asset = f.cloud.appendingPathComponent("assets/\(item.assetSha256!).png")
        DispatchQueue.global().async {
            let coordinator = NSFileCoordinator(); var error: NSError?
            coordinator.coordinate(writingItemAt: asset, options: .forReplacing, error: &error) { _ in
                entered.signal(); _ = release.wait(timeout: .now() + 5)
            }
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 3), .success)
        DispatchQueue.global().async { _ = try? f.sync(f.be); finished.signal() }
        // The remote asset read is held by the coordinator while the local edit commits.
        Thread.sleep(forTimeInterval: 0.1)
        item.title = "local200"; item.updatedAt = 200
        try f.b.upsertItem(item)
        release.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(f.b.item(id: item.id)?.title, "local200")
        XCTAssertEqual(try f.disk(item.id).title, "local200")
    }

    func testImmediatePushCannotReplaceNewerRemoteAndTimestampTiesConverge() throws {
        let f = try SyncFixture()
        var item = f.text(); try f.a.upsertItem(item); try f.sync(f.ae); try f.sync(f.be)
        var newer = item; newer.title = "new300"; newer.updatedAt = 300
        try f.b.upsertItem(newer); XCTAssertTrue(f.be.pushItem(newer, scope: .allHistoryAndGroups, maxImageMB: 10, deviceId: "B"))
        item.title = "stale200"; item.updatedAt = 200
        try f.a.upsertItem(item); XCTAssertFalse(f.ae.pushItem(item, scope: .allHistoryAndGroups, maxImageMB: 10, deviceId: "A"))
        XCTAssertEqual(try f.disk(item.id).title, "new300")
        try f.sync(f.ae)
        var left = newer, right = newer
        left.title = "A"; right.title = "B"; left.updatedAt = 400; right.updatedAt = 400
        try f.a.upsertItem(left); try f.b.upsertItem(right)
        _ = f.ae.pushItem(left, scope: .allHistoryAndGroups, maxImageMB: 10, deviceId: "A")
        _ = f.be.pushItem(right, scope: .allHistoryAndGroups, maxImageMB: 10, deviceId: "B")
        try f.sync(f.ae); try f.sync(f.be); try f.sync(f.ae)
        XCTAssertEqual(f.a.item(id: item.id)?.title, f.b.item(id: item.id)?.title)
        XCTAssertEqual(ClipRevision.canonical(try XCTUnwrap(f.a.item(id: item.id))), ClipRevision.canonical(try XCTUnwrap(f.b.item(id: item.id))))
    }

    func testOversizedAttachmentPublishesOnlyAfterCapRaised() throws {
        let f = try SyncFixture()
        // Transfer validation concerns immutable bytes; decoding is covered by image tests.
        let data = Data(repeating: 91, count: 2 * 1024 * 1024)
        let sha = AssetStore.sha256Hex(of: data)
        try data.write(to: f.aa.assetURL(sha256: sha))
        let item = ClipItem(contentType: .image, plainText: "original", assetSha256: sha, assetExt: "png", contentHash: sha, updatedAt: 100)
        try f.a.upsertItem(item)
        XCTAssertFalse(f.ae.pushItem(item, scope: .allHistoryAndGroups, maxImageMB: 1, deviceId: "A"))
        XCTAssertEqual(f.ae.itemState(item.id), .attachmentPending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.cloud.appendingPathComponent("items/\(item.id).json").path))
        XCTAssertFalse(f.ae.syncedItemIds().contains(item.id))
        try f.sync(f.ae, cap: 10); try f.sync(f.be, cap: 10)
        XCTAssertEqual(try Data(contentsOf: f.ba.assetURL(sha256: sha)), data)
        XCTAssertNotNil(f.b.item(id: item.id))
        XCTAssertEqual(f.be.itemState(item.id), .localReady, "A local cloud mirror is not server delivery")
    }

    func testMissingAndCorruptCloudAssetNeverCreatesUnpasteableRow() throws {
        let f = try SyncFixture()
        let item = try f.image(); try f.a.upsertItem(item); try f.sync(f.ae)
        let remote = f.cloud.appendingPathComponent("assets/\(item.assetSha256!).png")
        try FileManager.default.removeItem(at: remote)
        let missing = try f.sync(f.be)
        XCTAssertGreaterThan(missing.pendingAttachments, 0); XCTAssertNil(f.b.item(id: item.id))
        try Data("corrupt".utf8).write(to: remote)
        let corrupt = try f.sync(f.be)
        XCTAssertGreaterThan(corrupt.pendingAttachments, 0); XCTAssertNil(f.b.item(id: item.id))
        try f.sync(f.ae); let repaired = try f.sync(f.be)
        XCTAssertEqual(repaired.pendingAttachments, 0); XCTAssertNotNil(f.b.item(id: item.id))
    }

    func testDeletionOutboxSurvivesFailureAndEngineRestart() throws {
        let f = try SyncFixture()
        let item = f.text(); try f.a.upsertItem(item); try f.sync(f.ae); try f.sync(f.be)
        let tombs = f.cloud.appendingPathComponent("tombstones")
        try FileManager.default.removeItem(at: tombs); try Data("blocked".utf8).write(to: tombs)
        try f.a.deleteItem(id: item.id)
        f.ae.recordDeletion(entityId: item.id, kind: "item", deviceId: "A")
        XCTAssertEqual(f.a.cloudOperations(pendingOnly: true).count, 1)
        try FileManager.default.removeItem(at: tombs)
        let reopened = try SQLiteStore(dbURL: f.root.appendingPathComponent("A/db.sqlite"))
        let engine = iCloudDriveSyncEngine(rootURL: f.cloud, store: reopened, assetStore: f.aa)
        try f.sync(engine); try f.sync(f.be)
        XCTAssertNil(reopened.item(id: item.id)); XCTAssertNil(f.b.item(id: item.id))
        XCTAssertTrue(reopened.cloudOperations(pendingOnly: true).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tombs.appendingPathComponent("\(item.id).json").path))
    }

    func testRetractionCannotBeReuploadedByOtherDeviceAndCanBeReassigned() throws {
        let f = try SyncFixture()
        let group = ClipGroup(name: "G", updatedAt: 100); try f.a.upsertGroup(group)
        var item = f.text(); item.groupId = group.id
        try f.a.upsertItem(item); try f.sync(f.ae, scope: .persistentGroupsOnly); try f.sync(f.be, scope: .persistentGroupsOnly)
        _ = try f.a.mutateItem(id: item.id) { $0.groupId = nil }
        f.ae.retractItemFromCloud(itemId: item.id)
        for _ in 0..<2 { try f.sync(f.be, scope: .persistentGroupsOnly); try f.sync(f.ae, scope: .persistentGroupsOnly) }
        XCTAssertNil(f.b.item(id: item.id)?.groupId)
        _ = try f.b.mutateItem(id: item.id) { $0.groupId = group.id }
        try f.sync(f.be, scope: .persistentGroupsOnly); try f.sync(f.ae, scope: .persistentGroupsOnly)
        XCTAssertEqual(f.a.item(id: item.id)?.groupId, group.id)
    }

    func testGroupDeletionAndUndoDoNotLeaveDanglingMembers() throws {
        let f = try SyncFixture()
        let group = ClipGroup(name: "G", updatedAt: 100); try f.a.upsertGroup(group)
        var item = f.text(); item.groupId = group.id
        try f.a.upsertItem(item); try f.sync(f.ae); try f.sync(f.be)
        try f.a.deleteGroup(id: group.id)
        try f.sync(f.ae); try f.sync(f.be)
        XCTAssertTrue(f.b.fetchGroups().isEmpty)
        XCTAssertNil(f.b.item(id: item.id)?.groupId)
        try f.a.deleteItem(id: item.id)
        let restored = try f.a.restoreItem(item)
        XCTAssertNil(restored.groupId)
        XCTAssertGreaterThan(restored.updatedAt, f.a.cloudOperations(entityId: item.id).map(\.version).max() ?? 0)
        try f.sync(f.ae); try f.sync(f.be)
        XCTAssertNotNil(f.b.item(id: item.id))
    }

    func testRichRecopyChangesFormatButRetainsCustomIdentityAndGroup() throws {
        let f = try SyncFixture()
        let group = ClipGroup(name: "G"); try f.a.upsertGroup(group)
        let first = ClipItem(groupId: group.id, title: "my title", contentType: .rtf, plainText: "same", richDataFilename: "old.rtf", contentHash: "same")
        _ = try f.a.insertOrBumpItem(first)
        let second = ClipItem(contentType: .html, plainText: "same", richDataFilename: "new.html", contentHash: "same")
        let saved = try f.a.insertOrBumpItem(second)
        XCTAssertEqual(saved.id, first.id); XCTAssertEqual(saved.groupId, group.id)
        XCTAssertEqual(saved.title, "my title"); XCTAssertEqual(saved.contentType, .html)
        XCTAssertEqual(saved.richDataFilename, "new.html"); XCTAssertEqual(saved.copyCount, 2)
        let third = try f.a.insertOrBumpItem(ClipItem(contentType: .text, plainText: "same", contentHash: "same"))
        XCTAssertEqual(third.contentType, .text); XCTAssertNil(third.richDataFilename)
    }

    func testPortableFilesAndDirectoriesRoundTripWithSameNames() throws {
        let f = try SyncFixture()
        let folder = f.root.appendingPathComponent("original/资料"), other = f.root.appendingPathComponent("other/资料.txt")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("空目录"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("folder file".utf8).write(to: folder.appendingPathComponent("资料.txt"))
        try Data("second root".utf8).write(to: other)
        let item = ClipItem(contentType: .file, plainText: "two roots", filePaths: [folder.path, other.path], contentHash: "files")
        try f.a.upsertItem(item); try f.sync(f.ae); try f.sync(f.be)
        let received = try XCTUnwrap(f.b.item(id: item.id))
        XCTAssertEqual(received.filePaths.count, 2); XCTAssertFalse(received.fileAttachments.isEmpty)
        XCTAssertTrue(try f.disk(item.id).filePaths.isEmpty)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: received.filePaths[0]).appendingPathComponent("资料.txt")), Data("folder file".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: URL(fileURLWithPath: received.filePaths[0]).appendingPathComponent("空目录").path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: received.filePaths[1])), Data("second root".utf8))
        XCTAssertTrue(received.filePaths.allSatisfy { $0.contains("FileCopies") })
        try f.sync(f.be); try f.sync(f.ae)
        XCTAssertEqual(f.a.item(id: item.id)?.filePaths, [folder.path, other.path], "Do not replace valid source URLs with another device's paths")
    }

    func testManifestRejectsTraversalAndInconsistentRoots() throws {
        let f = try SyncFixture()
        let transfer = CloudAttachmentTransfer(assetStore: f.ba, remote: f.cloud.appendingPathComponent("assets"))
        var item = ClipItem(contentType: .file, plainText: "invalid", contentHash: "invalid")
        for descriptors in [[SyncedFileAttachment(rootIndex: 0, relativePath: "../../escape", isDirectory: true)],
                            [SyncedFileAttachment(rootIndex: 2, relativePath: "folder", isDirectory: true)],
                            [SyncedFileAttachment(rootIndex: 0, relativePath: "a", isDirectory: true), SyncedFileAttachment(rootIndex: 0, relativePath: "b/file", isDirectory: true)]] {
            item.fileAttachments = descriptors
            XCTAssertThrowsError(try transfer.download(item, maxImageMB: 10))
        }
    }

    func testCloudGarbageCollectionPreservesLiveAssetsAndDeletionEvents() throws {
        let f = try SyncFixture(grace: 0)
        let item = try f.image(); try f.a.upsertItem(item); try f.sync(f.ae)
        let asset = f.cloud.appendingPathComponent("assets/\(item.assetSha256!).png")
        let orphan = f.cloud.appendingPathComponent("assets/orphan.png")
        try Data("orphan".utf8).write(to: orphan)
        try f.sync(f.ae)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: asset.path))
        try f.a.deleteItem(id: item.id); try f.sync(f.ae)
        XCTAssertFalse(FileManager.default.fileExists(atPath: asset.path))
        let tomb = f.cloud.appendingPathComponent("tombstones/\(item.id).json")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: tomb.path)
        try f.sync(f.ae); try f.sync(f.be)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tomb.path)); XCTAssertNil(f.b.item(id: item.id))
    }

    func testLocalHistoryVisibilitySurvivesRemoteRename() throws {
        let f = try SyncFixture()
        let group = ClipGroup(name: "G"); try f.a.upsertGroup(group)
        var item = f.text(); item.groupId = group.id
        try f.a.upsertItem(item); try f.sync(f.ae); try f.sync(f.be)
        try f.a.setHistoryVisible(id: item.id, visible: false)
        _ = try f.b.mutateItem(id: item.id) { $0.title = "renamed" }
        try f.sync(f.be); try f.sync(f.ae)
        XCTAssertEqual(f.a.item(id: item.id)?.title, "renamed")
        XCTAssertEqual(f.a.item(id: item.id)?.isInHistory, false)
    }

    func testArchiveIsAtomicAndPreservesDistinctNamedCopies() throws {
        let f = try SyncFixture()
        let group = ClipGroup(name: "G"); try f.a.upsertGroup(group)
        var original = f.text(); original.groupId = group.id
        try f.a.upsertItem(original)
        let source = f.text(); try f.a.upsertItem(source)
        let result = try XCTUnwrap(f.a.archiveItem(id: source.id, toGroupId: group.id))
        XCTAssertEqual(result.removed, source.id); XCTAssertEqual(f.a.fetchAllItems().count, 1)
        _ = try f.a.mutateItem(id: original.id) { $0.title = "name A" }
        var named = f.text(); named.title = "name B"; try f.a.upsertItem(named)
        XCTAssertNil(try f.a.archiveItem(id: named.id, toGroupId: group.id)?.removed)
        XCTAssertEqual(f.a.fetchAllItems().count, 2)
    }

    @MainActor func testQuickLookSessionCleanupCannotDeleteReopenedPreview() async throws {
        let f = try SyncFixture()
        let controller = NativeQuickLookController()
        let old = try XCTUnwrap(controller.preparePreview(for: [f.text("old")], assetStore: f.aa).first?.previewItemURL)
        controller.close()
        let new = try XCTUnwrap(controller.preparePreview(for: [f.text("new")], assetStore: f.aa).first?.previewItemURL)
        XCTAssertNotEqual(old.deletingLastPathComponent(), new.deletingLastPathComponent())
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try String(contentsOf: new, encoding: .utf8), "new")
    }

    @MainActor func testInvalidHotkeyDoesNotDestroyActiveBinding() {
        let manager = GlobalHotkeyManager.shared
        defer { manager.unregisterCurrentHotKey() }
        var toggles = 0
        let valid = HotkeyBinding(keyCode: UInt32(kVK_F19), carbonModifiers: UInt32(optionKey | controlKey))
        XCTAssertTrue(manager.register(binding: valid) { toggles += 1 })
        let invalid = HotkeyBinding(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(shiftKey))
        XCTAssertFalse(manager.register(binding: invalid) { XCTFail("Invalid shortcut callback installed") })
        manager.handleHotKeyPressed(); XCTAssertEqual(toggles, 1)
        var reserved: EventHotKeyRef?
        let collision = HotkeyBinding(keyCode: UInt32(kVK_F18), carbonModifiers: UInt32(optionKey | controlKey))
        let status = RegisterEventHotKey(collision.keyCode, collision.carbonModifiers, EventHotKeyID(signature: 0x54455354, id: 9), GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &reserved)
        XCTAssertEqual(status, noErr)
        defer { if let reserved { UnregisterEventHotKey(reserved) } }
        XCTAssertFalse(manager.register(binding: collision) { XCTFail("Occupied shortcut replaced active shortcut") })
        manager.handleHotKeyPressed(); XCTAssertEqual(toggles, 2)
        XCTAssertTrue(manager.register(binding: valid) { toggles += 10 })
        manager.handleHotKeyPressed(); XCTAssertEqual(toggles, 12)
    }
    @MainActor func testAsyncSearchDiscardsObsoleteResultsAndLeavesSetterResponsive() async throws {
        let f = try SyncFixture()
        let suite = "clipkit-search-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "clipkit.iCloudSyncEnabled"); defaults.set("never", forKey: "clipkit.autoPurgePreset")
        let vm = ClipStoreViewModel(store: f.a, assetStore: f.aa, settings: AppSettings(defaults: defaults), asynchronousUI: true)
        vm.monitor.stop(); vm.purgeScheduler.stop()
        try await Task.sleep(for: .milliseconds(100))
        let repeated = String(repeating: "order reconciliation details ABCDEFG 12345 ", count: 50)
        vm.allItems = (0..<10000).map { n in ClipItem(contentType: .text, plainText: repeated, contentPinyinFull: "", contentPinyinInitials: "", contentHash: "item-\(n)", lastCopiedAt: Int64(n)) }
        let final = f.text("unique-last-query-731")
        vm.allItems.append(final)
        vm.rebuildFilteredItems()
        let start = ContinuousClock.now
        for query in ["order", "details", "12345", "unique-last-query-731"] { vm.searchText = query }
        let elapsed = start.duration(to: .now)
        print("ASYNC_SEARCH 10001 rows, 2150B text, four query setters: \(elapsed)")
        XCTAssertLessThan(elapsed, .milliseconds(40))
        for _ in 0..<500 {
            if vm.filteredItems.count == 1 && vm.filteredItems.first?.id == final.id { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(vm.filteredItems.count, 1)
        XCTAssertEqual(vm.filteredItems.first?.id, final.id)
        vm.searchText = "details"; vm.searchText = ""
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(vm.filteredItems.count, 10001, "A late search result must not replace the cleared search")
    }

    func testDeletionBeforeFirstSyncStillCreatesDurableIntent() throws {
        let f = try SyncFixture()
        let item = f.text(); try f.a.upsertItem(item)
        // A legacy client may already have published this UUID before the new
        // local cloud tracking table existed.
        try f.b.upsertItem(item); try f.sync(f.be)
        try f.a.deleteItem(id: item.id)
        XCTAssertEqual(f.a.cloudOperations(pendingOnly: true).count, 1)
        try f.sync(f.ae); try f.sync(f.be)
        XCTAssertNil(f.a.item(id: item.id)); XCTAssertNil(f.b.item(id: item.id))
    }

    func testPublisherAndGarbageCollectorCannotRaceBetweenAssetAndMetadata() throws {
        let f = try SyncFixture(grace: 0)
        let item = try f.image(); try f.a.upsertItem(item)
        // Initialize folders, then stage a blob with no published metadata.
        try f.sync(f.be)
        let asset = f.cloud.appendingPathComponent("assets/\(item.assetSha256!).png")
        try FileManager.default.copyItem(at: f.aa.assetURL(sha256: item.assetSha256!), to: asset)
        let packet = ClipRevision.data(item)
        let revision = f.cloud.appendingPathComponent("revisions/items/\(item.id)_\(item.updatedAt)_\(AssetStore.sha256Hex(of: packet)).json")
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let published = DispatchSemaphore(value: 0), collected = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let coordinator = NSFileCoordinator(); var error: NSError?
            coordinator.coordinate(writingItemAt: revision, options: .forReplacing, error: &error) { _ in
                entered.signal(); _ = release.wait(timeout: .now() + 5)
            }
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 3), .success)
        DispatchQueue.global().async {
            _ = f.ae.pushItem(item, scope: .allHistoryAndGroups, maxImageMB: 10, deviceId: "A")
            published.signal()
        }
        Thread.sleep(forTimeInterval: 0.1)
        DispatchQueue.global().async { _ = try? f.sync(f.be); collected.signal() }
        Thread.sleep(forTimeInterval: 0.1)
        release.signal()
        XCTAssertEqual(published.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(collected.wait(timeout: .now() + 5), .success)
        XCTAssertTrue(FileManager.default.fileExists(atPath: asset.path))
        try f.sync(f.be)
        XCTAssertNotNil(f.b.item(id: item.id))
    }

    func testFolderSyncEnforcesFileRecordAndEntryLimitsAndRetriesWhenRaised() throws {
        let f = try SyncFixture()
        let folder = f.root.appendingPathComponent("large-folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let chunk = Data(repeating: 0x42, count: 700 * 1024)
        for idx in 0..<3 {
            try chunk.write(to: folder.appendingPathComponent("part-\(idx).bin"))
        }
        let item = ClipItem(contentType: .file, plainText: "large-folder", filePaths: [folder.path], contentHash: "large-folder")
        try f.a.upsertItem(item)

        // Enforce 1 MB record cap: 3 * 700 KB = 2.1 MB exceeds cap -> must pause as attachmentPending without publishing JSON.
        f.ae.setFileSyncLimits(FileSyncLimits(maximumFileMB: 1, maximumRecordMB: 1, maximumEntries: 100))
        let blocked = try f.sync(f.ae)
        XCTAssertGreaterThan(blocked.pendingAttachments, 0)
        XCTAssertEqual(f.ae.itemState(item.id), .attachmentPending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.cloud.appendingPathComponent("items/\(item.id.uuidString).json").path))

        // Enforce entry-count cap (folder + 3 files = 4 entries > 2).
        f.ae.setFileSyncLimits(FileSyncLimits(maximumFileMB: 10, maximumRecordMB: 10, maximumEntries: 2))
        let entryBlocked = try f.sync(f.ae)
        XCTAssertGreaterThan(entryBlocked.pendingAttachments, 0)
        XCTAssertEqual(f.ae.itemState(item.id), .attachmentPending)

        // Raising limits retries and syncs the full folder to device B.
        f.ae.setFileSyncLimits(FileSyncLimits(maximumFileMB: 10, maximumRecordMB: 10, maximumEntries: 100))
        f.be.setFileSyncLimits(FileSyncLimits(maximumFileMB: 10, maximumRecordMB: 10, maximumEntries: 100))
        let syncedA = try f.sync(f.ae)
        XCTAssertEqual(syncedA.pendingAttachments, 0)
        XCTAssertEqual(syncedA.uploadedItems, 1)
        let syncedB = try f.sync(f.be)
        XCTAssertEqual(syncedB.downloadedItems, 1)
        let received = try XCTUnwrap(f.b.item(id: item.id))
        XCTAssertEqual(received.filePaths.count, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: received.filePaths[0]).appendingPathComponent("part-2.bin")), chunk)
    }

    @MainActor func testFailedHotkeyRegistrationPreservesCustomUserSetting() throws {
        let suite = "clipkit-hotkey-preserve-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        let custom = HotkeyBinding(keyCode: UInt32(kVK_F18), carbonModifiers: UInt32(optionKey | controlKey))
        let settings = AppSettings(defaults: defaults)
        settings.hotkey = custom

        var reserved: EventHotKeyRef?
        let status = RegisterEventHotKey(custom.keyCode, custom.carbonModifiers, EventHotKeyID(signature: 0x54455355, id: 11), GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &reserved)
        XCTAssertEqual(status, noErr)
        defer { if let reserved { UnregisterEventHotKey(reserved) } }

        let manager = GlobalHotkeyManager.shared
        defer { manager.unregisterCurrentHotKey() }
        XCTAssertFalse(manager.register(binding: settings.hotkey) {})
        // Custom binding in AppSettings and UserDefaults must remain intact, never overwritten to ⌘~.
        XCTAssertEqual(settings.hotkey, custom)
        XCTAssertEqual(AppSettings(defaults: defaults).hotkey, custom)
    }

}
