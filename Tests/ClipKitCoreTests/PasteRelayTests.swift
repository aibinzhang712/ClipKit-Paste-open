import AppKit
import SQLite3
import SwiftUI
import XCTest
@testable import ClipKitCore

@MainActor
final class PasteRelayTests: XCTestCase {

    private func makeTestEnvironment(
        autoPreload: Bool = true,
        autoClearSensitive: Bool = true
    ) throws -> (URL, SQLiteStore, AssetStore, AppSettings, PasteService, ClipboardMonitor, UserDefaults, String) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkit-relay-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try SQLiteStore(dbURL: dir.appendingPathComponent("test.sqlite"))
        let assets = AssetStore(baseDirectory: dir)
        let suiteName = "clipkit.relay.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let settings = AppSettings(defaults: defaults)
        settings.relayAutoPreloadNext = autoPreload
        settings.relayAutoClearSensitive = autoClearSensitive
        let pasteService = PasteService(assetStore: assets)
        let monitor = ClipboardMonitor(assetStore: assets, settings: settings)
        return (dir, store, assets, settings, pasteService, monitor, defaults, suiteName)
    }

    func testClipItemCodableRoundTripAndLegacyDecoding() throws {
        let step1 = ClipFollowUpStep(label: "用户名", text: "admin", isSensitive: false)
        let step2 = ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "hash-demo",
            followUpSteps: [step1, step2]
        )

        let data = try JSONEncoder().encode(item)
        let decoded = try JSONDecoder().decode(ClipItem.self, from: data)
        XCTAssertEqual(decoded.followUpSteps, [step1, step2])
        XCTAssertTrue(decoded.hasFollowUpSteps)
        XCTAssertEqual(decoded.totalRelayStepCount, 3)

        // Legacy JSON missing `followUpSteps` key must decode cleanly as []
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj.removeValue(forKey: "followUpSteps")
        let legacyData = try JSONSerialization.data(withJSONObject: obj)
        let legacyDecoded = try JSONDecoder().decode(ClipItem.self, from: legacyData)
        XCTAssertEqual(legacyDecoded.followUpSteps, [])
        XCTAssertFalse(legacyDecoded.hasFollowUpSteps)
    }

    func testClipRevisionCanonicalDifferentiatesFollowUpSteps() {
        let base = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "hash-demo",
            updatedAt: 1000
        )
        var modified = base
        modified.followUpSteps = [ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)]
        XCTAssertNotEqual(ClipRevision.canonical(base), ClipRevision.canonical(modified))
    }

    func testSQLiteStoreMigrationAndPersistencePreservesFollowUpSteps() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipkit-sqlite-mig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("legacy.sqlite")

        // Create a legacy clip_items table WITHOUT follow_up_steps_json
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &rawDB), SQLITE_OK)
        let legacyDDL = """
        CREATE TABLE clip_groups (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, name_pinyin_full TEXT NOT NULL DEFAULT '',
            name_pinyin_initials TEXT NOT NULL DEFAULT '', icon TEXT NOT NULL DEFAULT 'folder.fill',
            color_hex TEXT NOT NULL DEFAULT '#007AFF', sort_order INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
        );
        CREATE TABLE clip_items (
            id TEXT PRIMARY KEY, group_id TEXT, is_in_history INTEGER NOT NULL DEFAULT 1,
            is_pinned INTEGER NOT NULL DEFAULT 0, title TEXT, title_pinyin_full TEXT NOT NULL DEFAULT '',
            title_pinyin_initials TEXT NOT NULL DEFAULT '', content_type TEXT NOT NULL,
            plain_text TEXT NOT NULL DEFAULT '', content_pinyin_full TEXT NOT NULL DEFAULT '',
            content_pinyin_initials TEXT NOT NULL DEFAULT '', rich_data_filename TEXT,
            asset_sha256 TEXT, asset_ext TEXT, thumb_filename TEXT, image_width INTEGER,
            image_height INTEGER, ocr_text TEXT, ocr_pinyin_initials TEXT NOT NULL DEFAULT '',
            file_paths_json TEXT NOT NULL DEFAULT '[]', color_hex TEXT, content_hash TEXT NOT NULL,
            source_app_bundle_id TEXT, source_app_name TEXT, source_app_pinyin_initials TEXT NOT NULL DEFAULT '',
            byte_size INTEGER NOT NULL DEFAULT 0, copy_count INTEGER NOT NULL DEFAULT 1,
            created_at INTEGER NOT NULL, last_copied_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
        );
        """
        XCTAssertEqual(sqlite3_exec(rawDB, legacyDDL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        let store = try SQLiteStore(dbURL: dbURL)
        let steps = [
            ClipFollowUpStep(label: "用户名", text: "admin", isSensitive: false),
            ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
        ]
        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "hash-demo-db",
            followUpSteps: steps
        )
        try store.upsertItem(item)

        let fetched = store.fetchAllItems()
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.followUpSteps, steps)

        // Re-copying the same plain text must preserve existing followUpSteps
        let recopied = ClipItem(
            contentType: .text,
            plainText: "900001",
            contentHash: "hash-demo-db"
        )
        let bumped = try store.insertOrBumpItem(recopied)
        XCTAssertEqual(bumped.followUpSteps, steps)
    }

    func testWriteReadTrackedPlainTextAndClearIfOwned() throws {
        let (dir, _, _, _, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let pub = try XCTUnwrap(pasteService.writeReadTrackedPlainText("demo-pass-1234", sensitive: true, to: pb))
        let types = Set((pb.types ?? []).map(\.rawValue))
        XCTAssertTrue(types.contains("org.nspasteboard.ConcealedType"))
        XCTAssertTrue(types.contains("org.nspasteboard.TransientType"))
        XCTAssertFalse(pub.receipt.hasBeenRead)

        // Reading concealed marker alone must NOT flip read receipt
        _ = pb.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        XCTAssertFalse(pub.receipt.hasBeenRead)

        // Reading actual string payload flips read receipt
        XCTAssertEqual(pb.string(forType: .string), "demo-pass-1234")
        XCTAssertTrue(pub.receipt.hasBeenRead)

        // Owned clipboard is cleared cleanly
        XCTAssertTrue(pasteService.clearPasteboardIfOwned(expectedChangeCount: pub.changeCount, monitor: monitor, on: pb))
        XCTAssertNil(pb.string(forType: .string))

        // External write prevents clearing
        pb.clearContents()
        pb.setString("用户新复制", forType: .string)
        XCTAssertFalse(pasteService.clearPasteboardIfOwned(expectedChangeCount: pub.changeCount, monitor: monitor, on: pb))
        XCTAssertEqual(pb.string(forType: .string), "用户新复制")
    }

    func testRelayAutoPreloadsAdvancesOnlyOnUserCmdVAndClearsSensitiveClipboard() async throws {
        let (dir, _, _, settings, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let relay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { false },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(30),
            postPasteSettleDelay: .milliseconds(30),
            sensitiveClearDelay: .milliseconds(80),
            completedHideDelay: .milliseconds(80),
            idleTimeout: .seconds(30)
        )

        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-1",
            followUpSteps: [
                ClipFollowUpStep(label: "用户名", text: "admin", isSensitive: false),
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        let step1ChangeCount = pasteService.writePlainText("900001", sensitive: false, to: pb)
        relay.startRelay(for: item, step1Completed: true, step1ChangeCount: step1ChangeCount, anchorPoint: .zero)

        // Wait for Step 2 ("admin") to preload
        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 1 }
        XCTAssertTrue(relay.isVisible)
        XCTAssertEqual(pb.string(forType: .string), "admin")

        // User focuses Step 2 field and presses ⌘V
        relay.handleUserCommandVPressed()
        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 2 }
        XCTAssertTrue(relay.steps[1].isCompleted)
        XCTAssertEqual(pb.string(forType: .string), "demo-pass-1234")

        // User focuses Step 3 field and presses ⌘V
        relay.handleUserCommandVPressed()

        // Wait for completion + sensitive clipboard auto-clear
        try await waitUntil(timeout: .seconds(2)) { !relay.isVisible }
        XCTAssertNil(pb.string(forType: .string))
    }

    func testBackgroundClipboardReadsNeverAdvanceRelay() async throws {
        let (dir, _, _, settings, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let relay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { false },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(30),
            postPasteSettleDelay: .milliseconds(30),
            sensitiveClearDelay: .milliseconds(80),
            completedHideDelay: .milliseconds(80)
        )

        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-bg",
            followUpSteps: [
                ClipFollowUpStep(label: "用户名", text: "admin", isSensitive: false),
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        let step1ChangeCount = pasteService.writePlainText("900001", sensitive: false, to: pb)
        relay.startRelay(for: item, step1Completed: true, step1ChangeCount: step1ChangeCount, anchorPoint: .zero)

        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 1 }

        // Simulate Universal Clipboard / Handoff / background tools reading the clipboard 5 times over 350ms
        for _ in 0..<5 {
            XCTAssertEqual(pb.string(forType: .string), "admin")
            try await Task.sleep(for: .milliseconds(70))
        }

        // Relay MUST still be waiting on Step 2 without advancing or completing!
        XCTAssertTrue(relay.isVisible)
        XCTAssertEqual(relay.preloadedStepIndex, 1)
        XCTAssertFalse(relay.steps[1].isCompleted)
        XCTAssertFalse(relay.steps[2].isCompleted)
        XCTAssertEqual(pb.string(forType: .string), "admin")

        // Only explicit user ⌘V advances to Step 3 and completes
        relay.handleUserCommandVPressed()
        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 2 }
        XCTAssertEqual(pb.string(forType: .string), "demo-pass-1234")

        relay.handleUserCommandVPressed()
        try await waitUntil(timeout: .seconds(2)) { !relay.isVisible }
        XCTAssertNil(pb.string(forType: .string))
    }

    func testExternalCopyCancelsRelayWithoutOverwritingUsersClipboard() async throws {
        let (dir, _, _, settings, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let relay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { false },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(30),
            postPasteSettleDelay: .milliseconds(30),
            sensitiveClearDelay: .milliseconds(80),
            completedHideDelay: .milliseconds(80)
        )

        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-2",
            followUpSteps: [
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        let step1ChangeCount = pasteService.writePlainText("900001", sensitive: false, to: pb)
        relay.startRelay(for: item, step1Completed: true, step1ChangeCount: step1ChangeCount, anchorPoint: .zero)

        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 1 }

        // User copies unrelated text via ⌘C
        pb.clearContents()
        pb.setString("外部复制文本", forType: .string)

        try await waitUntil(timeout: .seconds(2)) { !relay.isVisible }
        XCTAssertEqual(pb.string(forType: .string), "外部复制文本")
    }

    func testDirectJumpPasteSkipsStep2AndCompletesOnStep3() async throws {
        let (dir, _, _, settings, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        var sentPasteCount = 0
        let relay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { false },
            pasteCommandSender: {
                sentPasteCount += 1
                return true
            },
            step1SettleDelay: .milliseconds(30),
            postPasteSettleDelay: .milliseconds(30),
            sensitiveClearDelay: .milliseconds(80),
            completedHideDelay: .milliseconds(80)
        )

        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-3",
            followUpSteps: [
                ClipFollowUpStep(label: "用户名", text: "admin", isSensitive: false),
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        let step1ChangeCount = pasteService.writePlainText("900001", sensitive: false, to: pb)
        relay.startRelay(for: item, step1Completed: true, step1ChangeCount: step1ChangeCount, anchorPoint: .zero)

        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 1 }

        // Skip Step 2 ("admin") and directly click Step 3 ("密码")
        relay.triggerDirectPaste(stepIndex: 2)
        XCTAssertEqual(sentPasteCount, 1)

        try await waitUntil(timeout: .seconds(2)) { !relay.isVisible }
        XCTAssertNil(pb.string(forType: .string))
    }

    func testMergeSelectedItemsIntoRelayItemCreatesSensitivePasswordStep() throws {
        let (dir, store, assets, settings, _, _, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let vm = ClipStoreViewModel(store: store, assetStore: assets, settings: settings, asynchronousUI: false)
        let idItem = ClipItem(title: "DEMO 示例账号", contentType: .text, plainText: "900001", contentHash: "m1")
        let pwdItem = ClipItem(title: "登录密码", contentType: .text, plainText: "demo-pass-1234", contentHash: "m2")
        try store.upsertItem(idItem)
        try store.upsertItem(pwdItem)
        vm.reloadFromDisk()

        vm.selectSingle(idItem.id)
        vm.toggleSelection(pwdItem.id)

        let merged = try XCTUnwrap(vm.mergeSelectedItemsIntoRelayItem())
        XCTAssertEqual(merged.title, "DEMO 示例账号")
        XCTAssertEqual(merged.plainText, "900001")
        XCTAssertEqual(merged.followUpSteps.count, 1)
        XCTAssertEqual(merged.followUpSteps[0].label, "登录密码")
        XCTAssertEqual(merged.followUpSteps[0].text, "demo-pass-1234")
        XCTAssertTrue(merged.followUpSteps[0].isSensitive)
    }

    func testContentEditorPopoverRendersUnclippedWithFollowUpSteps() {
        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-popover",
            followUpSteps: [
                ClipFollowUpStep(label: "用户名", text: "admin", isSensitive: false),
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )
        let view = ClipContentEditorPopoverView(
            mode: .edit(item: item),
            groups: [ClipGroup(name: "集团信息")],
            onCancel: {},
            onSaveNew: { _, _, _, _ in }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(hosting.fittingSize.width, 390)
        XCTAssertGreaterThanOrEqual(hosting.fittingSize.height, 360)
    }

    func testRelayMiniCardMeasuresUnclippedInActiveAndCompletedPhases() async throws {
        let (dir, _, _, settings, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let relay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { false },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(20),
            postPasteSettleDelay: .milliseconds(20),
            sensitiveClearDelay: .milliseconds(60),
            completedHideDelay: .milliseconds(60)
        )
        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-card",
            followUpSteps: [
                ClipFollowUpStep(label: "用户名", text: "admin", isSensitive: false),
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        let step1Count = pasteService.writePlainText("900001", sensitive: false, to: pb)
        relay.startRelay(for: item, step1Completed: true, step1ChangeCount: step1Count, anchorPoint: .zero)
        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 1 }

        // Default collapsed mini-capsule
        XCTAssertFalse(relay.isExpanded)
        let hosting = NSHostingView(rootView: PasteRelayPillView(controller: relay))
        hosting.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(hosting.fittingSize.width, 266)
        XCTAssertLessThanOrEqual(hosting.fittingSize.width, 272)
        XCTAssertGreaterThanOrEqual(hosting.fittingSize.height, 34)
        XCTAssertLessThanOrEqual(hosting.fittingSize.height, 42)

        // Expand on demand into full multi-step card
        relay.toggleExpanded()
        XCTAssertTrue(relay.isExpanded)
        hosting.rootView = PasteRelayPillView(controller: relay)
        hosting.invalidateIntrinsicContentSize()
        hosting.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(hosting.fittingSize.width, 266)
        XCTAssertLessThanOrEqual(hosting.fittingSize.width, 272)
        XCTAssertGreaterThanOrEqual(hosting.fittingSize.height, 120)

        relay.dismiss(clearSensitiveIfOwned: true)
    }

    func testRelaySavedPositionPersistsAndResetsInAppSettings() {
        let suite = "clipkit.relay.pos.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.relayDefaultCollapsed)
        XCTAssertNil(settings.savedRelayPosition)

        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let frame = CGRect(x: 920, y: 600, width: 268, height: 36)
        let saved = SavedPanelPosition(screenID: "display-1", frame: frame, visibleFrame: visible)
        settings.savedRelayPosition = saved
        settings.relayDefaultCollapsed = false

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.savedRelayPosition, saved)
        XCTAssertFalse(reloaded.relayDefaultCollapsed)

        reloaded.savedRelayPosition = nil
        XCTAssertNil(AppSettings(defaults: defaults).savedRelayPosition)
    }

    func testSecurePasswordFieldPasteCompletesWhenGlobalKeyMonitorIsBlocked() async throws {
        let (dir, _, _, settings, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        @MainActor final class FlagBox { var value = false }
        let secureFlag = FlagBox()
        let commandFlag = FlagBox()
        let relay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { secureFlag.value },
            isCommandKeyPressed: { commandFlag.value },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(25),
            postPasteSettleDelay: .milliseconds(25),
            secureReadSettleDelay: .milliseconds(80),
            sensitiveClearDelay: .milliseconds(60),
            completedHideDelay: .milliseconds(60)
        )

        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-secure",
            followUpSteps: [
                ClipFollowUpStep(label: "用户名", text: "admin", isSensitive: false),
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        let step1Count = pasteService.writePlainText("900001", sensitive: false, to: pb)
        relay.startRelay(for: item, step1Completed: true, step1ChangeCount: step1Count, anchorPoint: .zero)
        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 1 }

        // User completes Step 2 via ⌘V
        relay.handleUserCommandVPressed()
        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 2 }

        // Allow Step 3 to pass settle window cleanly while NOT in Secure Input
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(relay.isVisible)
        XCTAssertEqual(relay.preloadedStepIndex, 2)
        XCTAssertFalse(relay.steps[2].isCompleted)

        // Focus moves into Chrome <input type="password"> -> Secure Input turns ON
        secureFlag.value = true
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(relay.preloadedStepIndex, 2)

        // User holds ⌘ and presses V inside Chrome password field (global key monitor blocked)
        commandFlag.value = true
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(pb.string(forType: .string), "demo-pass-1234")
        commandFlag.value = false

        try await waitUntil(timeout: .seconds(2)) { !relay.isVisible }
        XCTAssertNil(pb.string(forType: .string))
    }

    func testBackgroundReadBeforeOrDuringSecureInputNeverFalselyCompletesStep3() async throws {
        let (dir, _, _, settings, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        @MainActor final class FlagBox { var value = false }
        let secureFlag = FlagBox()
        let commandFlag = FlagBox()
        let relay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { secureFlag.value },
            isCommandKeyPressed: { commandFlag.value },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(25),
            postPasteSettleDelay: .milliseconds(25),
            secureReadSettleDelay: .milliseconds(120),
            sensitiveClearDelay: .milliseconds(60),
            completedHideDelay: .milliseconds(60)
        )

        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-tainted-step3",
            followUpSteps: [
                ClipFollowUpStep(label: "用户名", text: "admin", isSensitive: false),
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        let step1Count = pasteService.writePlainText("900001", sensitive: false, to: pb)
        relay.startRelay(for: item, step1Completed: true, step1ChangeCount: step1Count, anchorPoint: .zero)
        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 1 }

        // User manually clicks Step 2 in expanded Notch -> Step 3 ("密码") preloads
        relay.triggerDirectPaste(stepIndex: 1)
        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 2 }

        // Background clipboard reader touches Step 3 right after preload (before Secure Input arming)
        XCTAssertEqual(pb.string(forType: .string), "demo-pass-1234")
        try await Task.sleep(for: .milliseconds(150))

        // Even if Secure Input turns ON and ⌘ is held, tainted read receipt MUST NOT falsely complete Step 3
        secureFlag.value = true
        commandFlag.value = true
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(relay.isVisible)
        XCTAssertEqual(relay.preloadedStepIndex, 2)
        XCTAssertFalse(relay.steps[2].isCompleted)

        // Manual click on Step 3 still works cleanly and clears sensitive password
        relay.triggerDirectPaste(stepIndex: 2)
        try await waitUntil(timeout: .seconds(2)) { !relay.isVisible }
        XCTAssertNil(pb.string(forType: .string))
    }

    func testSecureInputReadWithoutCommandKeyNeverFalselyCompletes() async throws {
        let (dir, _, _, settings, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        @MainActor final class FlagBox { var value = false }
        let secureFlag = FlagBox()
        let relay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { secureFlag.value },
            isCommandKeyPressed: { false },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(25),
            postPasteSettleDelay: .milliseconds(25),
            secureReadSettleDelay: .milliseconds(60),
            sensitiveClearDelay: .milliseconds(60),
            completedHideDelay: .milliseconds(60)
        )

        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-no-cmd",
            followUpSteps: [
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        let step1Count = pasteService.writePlainText("900001", sensitive: false, to: pb)
        relay.startRelay(for: item, step1Completed: true, step1ChangeCount: step1Count, anchorPoint: .zero)
        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 1 }

        try await Task.sleep(for: .milliseconds(90))
        secureFlag.value = true
        try await Task.sleep(for: .milliseconds(80))

        // Background/IME reads clipboard while Secure Input is active, WITHOUT ⌘ held
        XCTAssertEqual(pb.string(forType: .string), "demo-pass-1234")
        try await Task.sleep(for: .milliseconds(160))

        XCTAssertTrue(relay.isVisible)
        XCTAssertEqual(relay.preloadedStepIndex, 1)
        XCTAssertFalse(relay.steps[1].isCompleted)

        relay.dismiss(clearSensitiveIfOwned: true, clearPreloadedSubStepIfOwned: true)
        XCTAssertNil(pb.string(forType: .string))
    }

    func testRelayIdleCountdownAutoClearsSubStepsAndSettingsPersist() async throws {
        let (dir, _, _, settings, pasteService, monitor, defaults, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        // Settings default, clamp, disable & restore persistence
        XCTAssertEqual(settings.relayIdleTimeoutSeconds, 30)
        settings.relayIdleTimeoutSeconds = 2
        XCTAssertEqual(settings.relayIdleTimeoutSeconds, 5)
        settings.relayIdleTimeoutSeconds = 900
        XCTAssertEqual(settings.relayIdleTimeoutSeconds, 600)
        settings.relayIdleTimeoutSeconds = 45
        XCTAssertEqual(settings.lastRelayIdleTimeoutSeconds, 45)
        settings.relayIdleTimeoutSeconds = 0
        XCTAssertEqual(settings.relayIdleTimeoutSeconds, 0)
        XCTAssertEqual(settings.lastRelayIdleTimeoutSeconds, 45)
        XCTAssertEqual(AppSettings(defaults: defaults).relayIdleTimeoutSeconds, 0)
        settings.relayIdleTimeoutSeconds = settings.lastRelayIdleTimeoutSeconds
        XCTAssertEqual(AppSettings(defaults: defaults).relayIdleTimeoutSeconds, 45)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-timeout",
            followUpSteps: [
                ClipFollowUpStep(label: "用户名", text: "admin", isSensitive: false),
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        // When relayIdleTimeoutSeconds == 0, countdown is disabled (remainingSeconds == nil)
        settings.relayIdleTimeoutSeconds = 0
        let disabledRelay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { false },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(25),
            postPasteSettleDelay: .milliseconds(25)
        )
        let s1 = pasteService.writePlainText("900001", sensitive: false, to: pb)
        disabledRelay.startRelay(for: item, step1Completed: true, step1ChangeCount: s1, anchorPoint: .zero)
        XCTAssertNil(disabledRelay.remainingSeconds)
        try await waitUntil(timeout: .seconds(2)) { disabledRelay.preloadedStepIndex == 1 }
        // External write preserves user's new clipboard even on dismiss
        pb.clearContents()
        pb.setString("外部保留内容", forType: .string)
        disabledRelay.dismiss(clearSensitiveIfOwned: true, clearPreloadedSubStepIfOwned: true)
        XCTAssertEqual(pb.string(forType: .string), "外部保留内容")

        // When idle timeout fires, non-sensitive preloaded Step 2 ("admin") is automatically cleared
        settings.relayIdleTimeoutSeconds = 30
        let timedRelay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { false },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(25),
            postPasteSettleDelay: .milliseconds(25),
            idleTimeout: .milliseconds(250)
        )
        let s2 = pasteService.writePlainText("900001", sensitive: false, to: pb)
        timedRelay.startRelay(for: item, step1Completed: true, step1ChangeCount: s2, anchorPoint: .zero)
        XCTAssertEqual(timedRelay.remainingSeconds, 1)
        try await waitUntil(timeout: .seconds(2)) { timedRelay.preloadedStepIndex == 1 }
        XCTAssertEqual(pb.string(forType: .string), "admin")

        try await waitUntil(timeout: .seconds(2)) { !timedRelay.isVisible }
        XCTAssertNil(timedRelay.remainingSeconds)
        XCTAssertNil(pb.string(forType: .string))
    }

    func testSecureInputBlurWithoutPasteDoesNotPrematurelyComplete() async throws {
        let (dir, _, _, settings, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        @MainActor final class SecureFlag { var enabled = false }
        let secureFlag = SecureFlag()
        let relay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: false,
            isSecureInputEnabled: { secureFlag.enabled },
            isCommandKeyPressed: { false },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(25),
            postPasteSettleDelay: .milliseconds(25),
            sensitiveClearDelay: .milliseconds(60),
            completedHideDelay: .milliseconds(60)
        )

        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-secure-blur",
            followUpSteps: [
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        let step1Count = pasteService.writePlainText("900001", sensitive: false, to: pb)
        relay.startRelay(for: item, step1Completed: true, step1ChangeCount: step1Count, anchorPoint: .zero)
        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 1 }

        secureFlag.enabled = true
        try await Task.sleep(for: .milliseconds(120))
        secureFlag.enabled = false
        try await Task.sleep(for: .milliseconds(120))

        XCTAssertTrue(relay.isVisible)
        XCTAssertEqual(relay.preloadedStepIndex, 1)
        XCTAssertFalse(relay.steps[1].isCompleted)

        relay.dismiss(clearSensitiveIfOwned: true)
    }

    func testRelayDelegatesToNotchHostWhenNotchIsAvailable() async throws {
        let (dir, _, _, settings, pasteService, monitor, _, suiteName) = try makeTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: dir)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let relay = PasteRelayController(
            settings: settings,
            pasteService: pasteService,
            monitor: monitor,
            pasteboard: pb,
            presentsHUDWindow: true,
            installGlobalKeyMonitor: false,
            isSecureInputEnabled: { false },
            pasteCommandSender: { true },
            step1SettleDelay: .milliseconds(25),
            postPasteSettleDelay: .milliseconds(25),
            sensitiveClearDelay: .milliseconds(60),
            completedHideDelay: .milliseconds(60)
        )

        var notchSyncCount = 0
        relay.notchHostAvailable = { true }
        relay.onNotchRelayStateChanged = { notchSyncCount += 1 }

        let item = ClipItem(
            title: "DEMO 示例账号",
            contentType: .text,
            plainText: "900001",
            contentHash: "demo-notch",
            followUpSteps: [
                ClipFollowUpStep(label: "密码", text: "demo-pass-1234", isSensitive: true)
            ]
        )

        let step1Count = pasteService.writePlainText("900001", sensitive: false, to: pb)
        relay.startRelay(for: item, step1Completed: true, step1ChangeCount: step1Count, anchorPoint: .zero)
        XCTAssertGreaterThanOrEqual(notchSyncCount, 1)

        try await waitUntil(timeout: .seconds(2)) { relay.preloadedStepIndex == 1 }
        let beforeExpand = notchSyncCount
        relay.toggleExpanded()
        XCTAssertGreaterThan(notchSyncCount, beforeExpand)

        let beforeDismiss = notchSyncCount
        relay.dismiss(clearSensitiveIfOwned: true)
        XCTAssertGreaterThan(notchSyncCount, beforeDismiss)
        XCTAssertFalse(relay.isVisible)
    }

    private func waitUntil(timeout: Duration, condition: @escaping @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}
