import Foundation
import SQLite3

public final class SQLiteStore: @unchecked Sendable {
    public let dbURL: URL
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var cachedStatements: [String: OpaquePointer] = [:]
    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()

    public init(dbURL: URL? = nil, readOnly: Bool = false) throws {
        let resolved: URL
        if let dbURL {
            resolved = dbURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            let dir = appSupport.appendingPathComponent("ClipKitPaste", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            resolved = dir.appendingPathComponent("clipkit.sqlite")
        }
        self.dbURL = resolved
        try FileManager.default.createDirectory(at: resolved.deletingLastPathComponent(), withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let openRC = sqlite3_open_v2(resolved.path, &handle, flags, nil)
        guard openRC == SQLITE_OK, let handle else {
            if let handle {
                sqlite3_close(handle)
            }
            throw NSError(
                domain: "ClipKitPaste.SQLite",
                code: Int(openRC),
                userInfo: [NSLocalizedDescriptionKey: "Failed to open SQLite database (rc=\(openRC))"]
            )
        }
        self.db = handle
        if readOnly { try execute("PRAGMA busy_timeout = 3000;") }
        else { try configureAndMigrate() }
    }

    deinit {
        lock.lock()
        for (_, stmt) in cachedStatements {
            sqlite3_finalize(stmt)
        }
        cachedStatements.removeAll()
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        lock.unlock()
    }

    private func sqliteError(code: Int32, context: String) -> NSError {
        let msg = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite error \(code)"
        return NSError(
            domain: "ClipKitPaste.SQLite",
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: "\(context): \(msg) (rc=\(code))"]
        )
    }

    private func cachedStatement(for sql: String) throws -> OpaquePointer {
        if let existing = cachedStatements[sql] {
            sqlite3_reset(existing)
            sqlite3_clear_bindings(existing)
            return existing
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw sqliteError(code: rc, context: "prepare")
        }
        cachedStatements[sql] = stmt
        return stmt
    }

    private func resetStatement(_ stmt: OpaquePointer) {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
    }

    private func stepDone(_ stmt: OpaquePointer, context: String) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else {
            throw sqliteError(code: rc, context: context)
        }
    }

    private func inTransaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        // Recursive helpers participate in the caller's transaction while the
        // recursive store lock prevents another thread entering it.
        if let db, sqlite3_get_autocommit(db) == 0 { return try body() }
        try executeUnlocked("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try executeUnlocked("COMMIT;")
            return result
        } catch {
            if let db, sqlite3_get_autocommit(db) == 0 {
                _ = try? executeUnlocked("ROLLBACK;")
            }
            throw error
        }
    }

    private func configureAndMigrate() throws {
        try execute("PRAGMA busy_timeout = 3000;")
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA synchronous = NORMAL;")
        try execute("PRAGMA journal_size_limit = 4194304;")
        try execute("PRAGMA cache_size = -2000;")
        try execute("PRAGMA foreign_keys = ON;")

        try inTransaction {
            try execute("""
            CREATE TABLE IF NOT EXISTS clip_groups (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                name_pinyin_full TEXT NOT NULL DEFAULT '',
                name_pinyin_initials TEXT NOT NULL DEFAULT '',
                icon TEXT NOT NULL DEFAULT 'folder.fill',
                color_hex TEXT NOT NULL DEFAULT '#007AFF',
                sort_order INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
            );
            """)

            try execute("""
            CREATE TABLE IF NOT EXISTS clip_items (
                id TEXT PRIMARY KEY,
                group_id TEXT REFERENCES clip_groups(id) ON DELETE SET NULL,
                is_in_history INTEGER NOT NULL DEFAULT 1,
                is_pinned INTEGER NOT NULL DEFAULT 0,
                title TEXT,
                title_pinyin_full TEXT NOT NULL DEFAULT '',
                title_pinyin_initials TEXT NOT NULL DEFAULT '',
                content_type TEXT NOT NULL,
                plain_text TEXT NOT NULL DEFAULT '',
                content_pinyin_full TEXT NOT NULL DEFAULT '',
                content_pinyin_initials TEXT NOT NULL DEFAULT '',
                rich_data_filename TEXT,
                asset_sha256 TEXT,
                asset_ext TEXT,
                thumb_filename TEXT,
                image_width INTEGER,
                image_height INTEGER,
                ocr_text TEXT,
                ocr_pinyin_initials TEXT NOT NULL DEFAULT '',
                file_paths_json TEXT NOT NULL DEFAULT '[]',
                color_hex TEXT,
                content_hash TEXT NOT NULL,
                source_app_bundle_id TEXT,
                source_app_name TEXT,
                source_app_pinyin_initials TEXT NOT NULL DEFAULT '',
                byte_size INTEGER NOT NULL DEFAULT 0,
                copy_count INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL,
                last_copied_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL,
                follow_up_steps_json TEXT NOT NULL DEFAULT '[]'
            );
            """)

            // Idempotent migration for existing databases created prior to v1.5
            if !columnExists(table: "clip_items", column: "is_in_history") {
                try execute("ALTER TABLE clip_items ADD COLUMN is_in_history INTEGER NOT NULL DEFAULT 1;")
            }
            if !columnExists(table: "clip_items", column: "file_attachments_json") {
                try execute("ALTER TABLE clip_items ADD COLUMN file_attachments_json TEXT NOT NULL DEFAULT '[]';")
            }
            if !columnExists(table: "clip_items", column: "group_updated_at") {
                try execute("ALTER TABLE clip_items ADD COLUMN group_updated_at INTEGER NOT NULL DEFAULT 0;")
                try execute("UPDATE clip_items SET group_updated_at = updated_at;")
            }
            if !columnExists(table: "clip_items", column: "rich_data_sha256") {
                try execute("ALTER TABLE clip_items ADD COLUMN rich_data_sha256 TEXT;")
            }
            if !columnExists(table: "clip_items", column: "follow_up_steps_json") {
                try execute("ALTER TABLE clip_items ADD COLUMN follow_up_steps_json TEXT NOT NULL DEFAULT '[]';")
            }
            try execute("CREATE TABLE IF NOT EXISTS cloud_operations (entity_id TEXT NOT NULL, entity_kind TEXT NOT NULL, action TEXT NOT NULL, version INTEGER NOT NULL, device_id TEXT NOT NULL DEFAULT '', pending INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(entity_id, entity_kind, action));")
            try execute("CREATE TABLE IF NOT EXISTS cloud_known_entities (entity_id TEXT NOT NULL, entity_kind TEXT NOT NULL, PRIMARY KEY(entity_id, entity_kind));")

            try execute("CREATE INDEX IF NOT EXISTS idx_items_content_hash ON clip_items(content_hash);")
            try execute("CREATE INDEX IF NOT EXISTS idx_items_hash_copied ON clip_items(content_hash, last_copied_at DESC);")
            try execute("CREATE INDEX IF NOT EXISTS idx_items_last_copied ON clip_items(last_copied_at DESC);")
            try execute("CREATE INDEX IF NOT EXISTS idx_items_group_id ON clip_items(group_id);")
            try execute("CREATE INDEX IF NOT EXISTS idx_items_in_history ON clip_items(is_in_history);")
            try execute("CREATE INDEX IF NOT EXISTS idx_items_temp_copied ON clip_items(last_copied_at DESC) WHERE group_id IS NULL AND is_pinned = 0;")
            try execute("CREATE INDEX IF NOT EXISTS idx_items_group_history_expiry ON clip_items(last_copied_at) WHERE group_id IS NOT NULL AND is_in_history = 1 AND is_pinned = 0;")
        }
    }

    private func columnExists(table: String, column: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        let sql = "PRAGMA table_info(\(table));"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = colString(stmt, 1), name == column {
                return true
            }
        }
        return false
    }

    private func execute(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked(sql)
    }

    private func executeUnlocked(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            throw NSError(domain: "ClipKitPaste.SQLite", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    /// Binary-safe UTF-8 binding (preserves embedded NUL bytes instead of truncating at `\0`).
    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        guard let value else {
            sqlite3_bind_null(stmt, index)
            return
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let bytes = Array(value.utf8)
        if bytes.isEmpty {
            sqlite3_bind_text(stmt, index, "", 0, transient)
        } else {
            bytes.withUnsafeBufferPointer { buf in
                buf.baseAddress?.withMemoryRebound(to: CChar.self, capacity: buf.count) { cPtr in
                    _ = sqlite3_bind_text(stmt, index, cPtr, Int32(buf.count), transient)
                }
            }
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer?, _ index: Int32, _ value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    /// Binary-safe UTF-8 column reader (preserves embedded NUL bytes and distinguishes NULL vs empty string).
    private func colString(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        let byteCount = Int(sqlite3_column_bytes(stmt, index))
        if byteCount == 0 { return "" }
        guard let rawPtr = sqlite3_column_blob(stmt, index) else { return "" }
        let bytes = rawPtr.assumingMemoryBound(to: UInt8.self)
        return String(decoding: UnsafeBufferPointer(start: bytes, count: byteCount), as: UTF8.self)
    }

    private func colInt(_ stmt: OpaquePointer?, _ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    // MARK: - Groups

    public func fetchGroups() -> [ClipGroup] {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
        SELECT id, name, name_pinyin_full, name_pinyin_initials, icon, color_hex, sort_order, created_at, updated_at
        FROM clip_groups ORDER BY sort_order ASC, created_at ASC;
        """
        guard let stmt = try? cachedStatement(for: sql) else { return [] }
        defer { resetStatement(stmt) }
        var result: [ClipGroup] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idStr = colString(stmt, 0), let id = UUID(uuidString: idStr),
                  let name = colString(stmt, 1) else { continue }
            result.append(ClipGroup(
                id: id,
                name: name,
                namePinyinFull: colString(stmt, 2) ?? "",
                namePinyinInitials: colString(stmt, 3) ?? "",
                icon: colString(stmt, 4) ?? "folder.fill",
                colorHex: colString(stmt, 5) ?? "#007AFF",
                sortOrder: Int(sqlite3_column_int64(stmt, 6)),
                createdAt: sqlite3_column_int64(stmt, 7),
                updatedAt: sqlite3_column_int64(stmt, 8)
            ))
        }
        return result
    }

    public func upsertGroup(_ group: ClipGroup) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
        INSERT INTO clip_groups (id, name, name_pinyin_full, name_pinyin_initials, icon, color_hex, sort_order, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            name_pinyin_full = excluded.name_pinyin_full,
            name_pinyin_initials = excluded.name_pinyin_initials,
            icon = excluded.icon,
            color_hex = excluded.color_hex,
            sort_order = excluded.sort_order,
            updated_at = excluded.updated_at;
        """
        let stmt = try cachedStatement(for: sql)
        defer { resetStatement(stmt) }
        bindText(stmt, 1, group.id.uuidString)
        bindText(stmt, 2, group.name)
        bindText(stmt, 3, group.namePinyinFull)
        bindText(stmt, 4, group.namePinyinInitials)
        bindText(stmt, 5, group.icon)
        bindText(stmt, 6, group.colorHex)
        sqlite3_bind_int64(stmt, 7, Int64(group.sortOrder))
        sqlite3_bind_int64(stmt, 8, group.createdAt)
        sqlite3_bind_int64(stmt, 9, group.updatedAt)
        try stepDone(stmt, context: "upsertGroup")
    }

    /// Atomically detaches any member items (surfacing previously hidden group items back into visible history)
    /// and deletes the group row.
    public func deleteGroup(id: UUID) throws {
        try inTransaction {
            let members = fetchAllItems().filter { $0.groupId == id }
            let groupVersion = fetchGroups().first(where: { $0.id == id })?.updatedAt ?? 0
            let now = max(ClipTimestamp.nowMs(), groupVersion + 1, (members.map(\.groupUpdatedAt).max() ?? 0) + 1)
            try queueCloudOperation(CloudOperation(entityId: id, entityKind: "group", action: .delete, version: now))
            for member in members {
                try queueCloudOperation(CloudOperation(entityId: member.id, action: .retract, version: now))
            }
            let detachSQL = "UPDATE clip_items SET group_id = NULL, is_in_history = 1, updated_at = MAX(updated_at + 1, ?), group_updated_at = ? WHERE group_id = ?;"
            let detachStmt = try cachedStatement(for: detachSQL)
            defer { resetStatement(detachStmt) }
            sqlite3_bind_int64(detachStmt, 1, now)
            sqlite3_bind_int64(detachStmt, 2, now)
            bindText(detachStmt, 3, id.uuidString)
            try stepDone(detachStmt, context: "detachGroupMembers")

            let delSQL = "DELETE FROM clip_groups WHERE id = ?;"
            let delStmt = try cachedStatement(for: delSQL)
            defer { resetStatement(delStmt) }
            bindText(delStmt, 1, id.uuidString)
            try stepDone(delStmt, context: "deleteGroup")
        }
    }

    // MARK: - Items

    private static let selectItemColumns = """
        id, group_id, is_pinned, title, title_pinyin_full, title_pinyin_initials,
        content_type, plain_text, content_pinyin_full, content_pinyin_initials,
        rich_data_filename, asset_sha256, asset_ext, thumb_filename, image_width, image_height,
        ocr_text, ocr_pinyin_initials, file_paths_json, color_hex, content_hash,
        source_app_bundle_id, source_app_name, source_app_pinyin_initials,
        byte_size, copy_count, created_at, last_copied_at, updated_at, is_in_history, file_attachments_json, group_updated_at, rich_data_sha256, follow_up_steps_json
    """

    public func fetchAllItems() -> [ClipItem] {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT \(Self.selectItemColumns) FROM clip_items ORDER BY last_copied_at DESC;"
        guard let stmt = try? cachedStatement(for: sql) else { return [] }
        defer { resetStatement(stmt) }
        var items: [ClipItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = decodeItem(stmt) {
                items.append(item)
            }
        }
        return items
    }

    public func findUngroupedItem(byContentHash hash: String) -> ClipItem? {
        lock.lock()
        defer { lock.unlock() }
        return findItemUnlocked(byContentHash: hash)
    }

    private func findItemUnlocked(byContentHash hash: String) -> ClipItem? {
        let sql = """
        SELECT \(Self.selectItemColumns)
        FROM clip_items
        WHERE content_hash = ?
        ORDER BY last_copied_at DESC
        LIMIT 1;
        """
        guard let stmt = try? cachedStatement(for: sql) else { return nil }
        defer { resetStatement(stmt) }
        bindText(stmt, 1, hash)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeItem(stmt)
    }

    /// Atomically inserts a new item or deduplicates by contentHash (bumping lastCopiedAt, copyCount & restoring isInHistory).
    @discardableResult
    public func insertOrBumpItem(_ item: ClipItem) throws -> ClipItem {
        try inTransaction {
            if let existing = findItemUnlocked(byContentHash: item.contentHash) {
                var bumped = existing
                bumped.isInHistory = true
                bumped.copyCount += 1
                bumped.lastCopiedAt = max(existing.lastCopiedAt, item.lastCopiedAt)
                bumped.updatedAt = max(ClipTimestamp.nowMs(), existing.updatedAt + 1)
                bumped.contentType = item.contentType
                bumped.plainText = item.plainText
                bumped.cardPreviewText = item.cardPreviewText
                bumped.richDataFilename = item.richDataFilename
                bumped.richDataSha256 = item.richDataSha256
                bumped.assetSha256 = item.assetSha256
                bumped.assetExt = item.assetExt
                bumped.thumbFilename = item.thumbFilename
                bumped.imageWidth = item.imageWidth
                bumped.imageHeight = item.imageHeight
                bumped.filePaths = item.filePaths
                bumped.fileAttachments = item.fileAttachments
                bumped.byteSize = item.byteSize
                if let name = item.sourceAppName {
                    bumped.sourceAppName = name
                    bumped.sourceAppPinyinInitials = item.sourceAppPinyinInitials
                    bumped.sourceAppBundleId = item.sourceAppBundleId
                }
                if bumped.sourceAppName == nil, let appName = item.sourceAppName, !appName.isEmpty {
                    bumped.sourceAppName = appName
                    bumped.sourceAppPinyinInitials = item.sourceAppPinyinInitials.isEmpty
                        ? PinyinFuzzySearchEngine.buildIndex(for: appName).initials
                        : item.sourceAppPinyinInitials
                }
                if bumped.sourceAppBundleId == nil {
                    bumped.sourceAppBundleId = item.sourceAppBundleId
                }
                try upsertItemUnlocked(bumped)
                return bumped
            } else {
                try upsertItemUnlocked(item)
                return item
            }
        }
    }

    public func upsertItem(_ item: ClipItem) throws {
        lock.lock()
        defer { lock.unlock() }
        try upsertItemUnlocked(item)
    }

    private func upsertItemUnlocked(_ item: ClipItem) throws {
        let sql = """
        INSERT INTO clip_items (
            id, group_id, is_pinned, title, title_pinyin_full, title_pinyin_initials,
            content_type, plain_text, content_pinyin_full, content_pinyin_initials,
            rich_data_filename, asset_sha256, asset_ext, thumb_filename, image_width, image_height,
            ocr_text, ocr_pinyin_initials, file_paths_json, color_hex, content_hash,
            source_app_bundle_id, source_app_name, source_app_pinyin_initials,
            byte_size, copy_count, created_at, last_copied_at, updated_at, is_in_history, file_attachments_json, group_updated_at, rich_data_sha256, follow_up_steps_json
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            group_id = excluded.group_id,
            is_pinned = excluded.is_pinned,
            title = excluded.title,
            title_pinyin_full = excluded.title_pinyin_full,
            title_pinyin_initials = excluded.title_pinyin_initials,
            content_type = excluded.content_type,
            plain_text = excluded.plain_text,
            content_pinyin_full = excluded.content_pinyin_full,
            content_pinyin_initials = excluded.content_pinyin_initials,
            rich_data_filename = excluded.rich_data_filename,
            asset_sha256 = excluded.asset_sha256,
            asset_ext = excluded.asset_ext,
            thumb_filename = excluded.thumb_filename,
            image_width = excluded.image_width,
            image_height = excluded.image_height,
            ocr_text = excluded.ocr_text,
            ocr_pinyin_initials = excluded.ocr_pinyin_initials,
            file_paths_json = excluded.file_paths_json,
            color_hex = excluded.color_hex,
            content_hash = excluded.content_hash,
            source_app_bundle_id = excluded.source_app_bundle_id,
            source_app_name = excluded.source_app_name,
            source_app_pinyin_initials = excluded.source_app_pinyin_initials,
            byte_size = excluded.byte_size,
            copy_count = excluded.copy_count,
            last_copied_at = excluded.last_copied_at,
            updated_at = excluded.updated_at,
            is_in_history = excluded.is_in_history,
            file_attachments_json = excluded.file_attachments_json,
            group_updated_at = excluded.group_updated_at,
            rich_data_sha256 = excluded.rich_data_sha256,
            follow_up_steps_json = excluded.follow_up_steps_json;
        """
        let stmt = try cachedStatement(for: sql)
        defer { resetStatement(stmt) }

        let filePathsJson: String
        if item.filePaths.isEmpty {
            filePathsJson = "[]"
        } else {
            filePathsJson = (try? String(data: jsonEncoder.encode(item.filePaths), encoding: .utf8)) ?? "[]"
        }

        bindText(stmt, 1, item.id.uuidString)
        bindText(stmt, 2, item.groupId?.uuidString)
        sqlite3_bind_int64(stmt, 3, item.isPinned ? 1 : 0)
        bindText(stmt, 4, item.title)
        bindText(stmt, 5, item.titlePinyinFull)
        bindText(stmt, 6, item.titlePinyinInitials)
        bindText(stmt, 7, item.contentType.rawValue)
        bindText(stmt, 8, item.plainText)
        bindText(stmt, 9, item.contentPinyinFull)
        bindText(stmt, 10, item.contentPinyinInitials)
        bindText(stmt, 11, item.richDataFilename)
        bindText(stmt, 12, item.assetSha256)
        bindText(stmt, 13, item.assetExt)
        bindText(stmt, 14, item.thumbFilename)
        bindOptionalInt(stmt, 15, item.imageWidth)
        bindOptionalInt(stmt, 16, item.imageHeight)
        bindText(stmt, 17, item.ocrText)
        bindText(stmt, 18, item.ocrPinyinInitials)
        bindText(stmt, 19, filePathsJson)
        bindText(stmt, 20, item.colorHex)
        bindText(stmt, 21, item.contentHash)
        bindText(stmt, 22, item.sourceAppBundleId)
        bindText(stmt, 23, item.sourceAppName)
        bindText(stmt, 24, item.sourceAppPinyinInitials)
        sqlite3_bind_int64(stmt, 25, Int64(item.byteSize))
        sqlite3_bind_int64(stmt, 26, Int64(item.copyCount))
        sqlite3_bind_int64(stmt, 27, item.createdAt)
        sqlite3_bind_int64(stmt, 28, item.lastCopiedAt)
        sqlite3_bind_int64(stmt, 29, item.updatedAt)
        sqlite3_bind_int64(stmt, 30, item.isInHistory ? 1 : 0)
        bindText(stmt, 31, String(data: (try? jsonEncoder.encode(item.fileAttachments)) ?? Data("[]".utf8), encoding: .utf8))
        sqlite3_bind_int64(stmt, 32, item.groupUpdatedAt)
        bindText(stmt, 33, item.richDataSha256)
        let followUpStepsJson: String
        if item.followUpSteps.isEmpty {
            followUpStepsJson = "[]"
        } else {
            followUpStepsJson = (try? String(data: jsonEncoder.encode(item.followUpSteps), encoding: .utf8)) ?? "[]"
        }
        bindText(stmt, 34, followUpStepsJson)
        try stepDone(stmt, context: "upsertItem")
    }

    public func deleteItem(id: UUID) throws {
        try deleteItems(ids: [id])
    }

    public func deleteItems(ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        try inTransaction {
            let sql = "DELETE FROM clip_items WHERE id = ?;"
            let stmt = try cachedStatement(for: sql)
            defer { resetStatement(stmt) }
            for id in ids {
                let version = max(ClipTimestamp.nowMs(), (item(id: id)?.updatedAt ?? 0) + 1)
                try queueCloudOperation(CloudOperation(entityId: id, action: .delete, version: version))
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                bindText(stmt, 1, id.uuidString)
                try stepDone(stmt, context: "deleteItems")
            }
        }
    }

    public func updateOCR(itemId: UUID, ocrText: String) throws {
        // Compute pinyin index outside SQLite lock to minimize lock hold time
        let idx = PinyinFuzzySearchEngine.buildIndex(for: String(ocrText.prefix(1000)))
        _ = try mutateItem(id: itemId) { $0.ocrText = ocrText; $0.ocrPinyinInitials = idx.initials }
    }

    /// Auto-purge ONLY deletes ungrouped AND unpinned items older than `cutoffMs`, plus optional max count trim.
    /// Persistent group items (`group_id IS NOT NULL`) and pinned items (`is_pinned = 1`) are 100% immune.
    @discardableResult
    public func purgeExpiredTemporaryItems(olderThanMs cutoffMs: Int64?, maxTemporaryCount: Int? = nil) throws -> [UUID] {
        try purgeExpiredTemporaryItemsDetailed(olderThanMs: cutoffMs, maxTemporaryCount: maxTemporaryCount).deletedIds
    }

    public func purgeExpiredTemporaryItemsDetailed(
        olderThanMs cutoffMs: Int64?,
        maxTemporaryCount: Int? = nil
    ) throws -> (deletedIds: [UUID], hiddenCount: Int) {
        lock.lock()
        defer { lock.unlock() }
        // Most checks find nothing expired. Use indexed existence probes before opening a write transaction.
        var needsPurge = false
        if let cutoffMs {
            let sql = "SELECT 1 FROM clip_items WHERE group_id IS NULL AND is_pinned = 0 AND last_copied_at < ? LIMIT 1;"
            let stmt = try cachedStatement(for: sql)
            sqlite3_bind_int64(stmt, 1, cutoffMs)
            needsPurge = sqlite3_step(stmt) == SQLITE_ROW
            resetStatement(stmt)
            if !needsPurge {
                let groupSQL = "SELECT 1 FROM clip_items WHERE group_id IS NOT NULL AND is_in_history = 1 AND is_pinned = 0 AND last_copied_at < ? LIMIT 1;"
                let groupStmt = try cachedStatement(for: groupSQL)
                sqlite3_bind_int64(groupStmt, 1, cutoffMs)
                needsPurge = sqlite3_step(groupStmt) == SQLITE_ROW
                resetStatement(groupStmt)
            }
        }
        if !needsPurge, let maxTemporaryCount, maxTemporaryCount > 0 {
            let sql = "SELECT 1 FROM clip_items WHERE group_id IS NULL AND is_pinned = 0 ORDER BY last_copied_at DESC LIMIT 1 OFFSET ?;"
            let stmt = try cachedStatement(for: sql)
            sqlite3_bind_int64(stmt, 1, Int64(maxTemporaryCount))
            needsPurge = sqlite3_step(stmt) == SQLITE_ROW
            resetStatement(stmt)
        }
        guard needsPurge else { return ([], 0) }
        return try inTransaction {
            var deletedIds: [UUID] = []
            var hiddenCount = 0

            if let cutoffMs {
                let selectSQL = "SELECT id FROM clip_items WHERE group_id IS NULL AND is_pinned = 0 AND last_copied_at < ?;"
                let sStmt = try cachedStatement(for: selectSQL)
                sqlite3_bind_int64(sStmt, 1, cutoffMs)
                while sqlite3_step(sStmt) == SQLITE_ROW {
                    if let str = colString(sStmt, 0), let uuid = UUID(uuidString: str) {
                        deletedIds.append(uuid)
                    }
                }
                resetStatement(sStmt)

                if !deletedIds.isEmpty {
                    try stageDeletions(deletedIds)
                    let delSQL = "DELETE FROM clip_items WHERE group_id IS NULL AND is_pinned = 0 AND last_copied_at < ?;"
                    let dStmt = try cachedStatement(for: delSQL)
                    defer { resetStatement(dStmt) }
                    sqlite3_bind_int64(dStmt, 1, cutoffMs)
                    try stepDone(dStmt, context: "purgeExpiredDelete")
                }

                // Hide expired grouped items from the All timeline without deleting permanent group memories
                let hideSQL = "UPDATE clip_items SET is_in_history = 0 WHERE group_id IS NOT NULL AND is_in_history = 1 AND is_pinned = 0 AND last_copied_at < ?;"
                let hStmt = try cachedStatement(for: hideSQL)
                defer { resetStatement(hStmt) }
                sqlite3_bind_int64(hStmt, 1, cutoffMs)
                try stepDone(hStmt, context: "purgeExpiredHideGrouped")
                hiddenCount = Int(sqlite3_changes(db))
            }

            if let maxTemporaryCount, maxTemporaryCount > 0 {
                let overflowSQL = """
                SELECT id FROM clip_items
                WHERE group_id IS NULL AND is_pinned = 0
                ORDER BY last_copied_at DESC
                LIMIT -1 OFFSET ?;
                """
                let oStmt = try cachedStatement(for: overflowSQL)
                var overflowIds: [UUID] = []
                sqlite3_bind_int64(oStmt, 1, Int64(maxTemporaryCount))
                while sqlite3_step(oStmt) == SQLITE_ROW {
                    if let str = colString(oStmt, 0), let uuid = UUID(uuidString: str) {
                        overflowIds.append(uuid)
                    }
                }
                resetStatement(oStmt)

                if !overflowIds.isEmpty {
                    try stageDeletions(overflowIds)
                    let delOne = "DELETE FROM clip_items WHERE id = ?;"
                    let delStmt = try cachedStatement(for: delOne)
                    defer { resetStatement(delStmt) }
                    for id in overflowIds {
                        sqlite3_reset(delStmt)
                        sqlite3_clear_bindings(delStmt)
                        bindText(delStmt, 1, id.uuidString)
                        try stepDone(delStmt, context: "purgeOverflowDelete")
                        deletedIds.append(id)
                    }
                }
            }

            return (deletedIds, hiddenCount)
        }
    }

    public func clearAllTemporaryHistory() throws -> [UUID] {
        try purgeExpiredTemporaryItems(olderThanMs: Int64.max, maxTemporaryCount: nil)
    }

    public func allItemIds() -> Set<UUID> {
        lock.lock(); defer { lock.unlock() }
        guard let stmt = try? cachedStatement(for: "SELECT id FROM clip_items;") else { return [] }
        defer { resetStatement(stmt) }
        var ids = Set<UUID>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let raw = colString(stmt, 0), let id = UUID(uuidString: raw) { ids.insert(id) }
        }
        return ids
    }

    public func referencedAssets() -> (shas: Set<String>, richFiles: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        var shas = Set<String>()
        var rich = Set<String>()
        let sql = "SELECT asset_sha256, rich_data_filename FROM clip_items WHERE asset_sha256 IS NOT NULL OR rich_data_filename IS NOT NULL;"
        guard let stmt = try? cachedStatement(for: sql) else { return (shas, rich) }
        defer { resetStatement(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let sha = colString(stmt, 0), !sha.isEmpty { shas.insert(sha) }
            if let rf = colString(stmt, 1), !rf.isEmpty { rich.insert(rf) }
        }
        return (shas, rich)
    }

    public func item(id: UUID) -> ClipItem? {
        lock.lock()
        defer { lock.unlock() }
        guard let stmt = try? cachedStatement(for: "SELECT \(Self.selectItemColumns) FROM clip_items WHERE id = ?;") else { return nil }
        defer { resetStatement(stmt) }
        bindText(stmt, 1, id.uuidString)
        return sqlite3_step(stmt) == SQLITE_ROW ? decodeItem(stmt) : nil
    }

    public func readSnapshot() throws -> (groups: [ClipGroup], items: [ClipItem]) {
        let reader = try SQLiteStore(dbURL: dbURL, readOnly: true)
        try reader.execute("BEGIN;")
        defer { try? reader.execute("COMMIT;") }
        return (reader.fetchGroups(), reader.fetchAllItems())
    }

    @discardableResult
    public func updateGroupFields(_ desired: ClipGroup) throws -> ClipGroup {
        try inTransaction {
            guard var current = fetchGroups().first(where: { $0.id == desired.id }) else { throw sqliteError(code: SQLITE_NOTFOUND, context: "group") }
            current.name = desired.name
            current.namePinyinFull = desired.namePinyinFull
            current.namePinyinInitials = desired.namePinyinInitials
            current.icon = desired.icon
            current.colorHex = desired.colorHex
            current.sortOrder = desired.sortOrder
            current.updatedAt = max(ClipTimestamp.nowMs(), current.updatedAt + 1)
            try upsertGroup(current)
            return current
        }
    }

    public func setHistoryVisible(id: UUID, visible: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        let stmt = try cachedStatement(for: "UPDATE clip_items SET is_in_history=? WHERE id=?;")
        defer { resetStatement(stmt) }
        sqlite3_bind_int(stmt, 1, visible ? 1 : 0)
        bindText(stmt, 2, id.uuidString)
        try stepDone(stmt, context: "setHistoryVisible")
    }

    public func archiveItem(id: UUID, toGroupId: UUID) throws -> (saved: ClipItem, removed: UUID?)? {
        try inTransaction {
            guard let source = item(id: id), fetchGroups().contains(where: { $0.id == toGroupId }) else { return nil }
            if source.groupId == toGroupId { return (source, nil) }
            let duplicates = fetchAllItems().filter {
                $0.groupId == toGroupId && $0.id != source.id && $0.contentHash == source.contentHash
                    && (!$0.hasCustomTitle || !source.hasCustomTitle || $0.title == source.title)
            }
            if let destination = duplicates.first {
                let updated = try mutateItem(id: destination.id) { value in
                    value.isInHistory = true
                    value.lastCopiedAt = max(value.lastCopiedAt, source.lastCopiedAt)
                    if !value.hasCustomTitle { value.title = source.title; value.titlePinyinFull = source.titlePinyinFull; value.titlePinyinInitials = source.titlePinyinInitials }
                    if source.lastCopiedAt >= destination.lastCopiedAt {
                        value.contentType = source.contentType
                        value.richDataFilename = source.richDataFilename
                        value.richDataSha256 = source.richDataSha256
                        value.filePaths = source.filePaths
                        value.fileAttachments = source.fileAttachments
                    }
                }
                // This is already inside a transaction; do not nest BEGIN.
                try queueCloudOperation(CloudOperation(entityId: source.id, action: .delete, version: max(ClipTimestamp.nowMs(), source.updatedAt + 1)))
                let stmt = try cachedStatement(for: "DELETE FROM clip_items WHERE id=?;")
                defer { resetStatement(stmt) }
                bindText(stmt, 1, source.id.uuidString)
                try stepDone(stmt, context: "archiveDuplicate")
                return updated.map { ($0, source.id) }
            }
            return try mutateItem(id: source.id) { $0.groupId = toGroupId; $0.isInHistory = true }.map { ($0, nil) }
        }
    }

    @discardableResult
    public func mutateItem(id: UUID, _ update: (inout ClipItem) -> Void) throws -> ClipItem? {
        try inTransaction {
            guard var value = item(id: id) else { return nil }
            let old = value
            update(&value)
            let operations = cloudOperations(entityId: id)
            value.updatedAt = max(ClipTimestamp.nowMs(), old.updatedAt + 1, (operations.map(\.version).max() ?? 0) + 1)
            if value.groupId != old.groupId {
                value.groupUpdatedAt = max(value.updatedAt, old.groupUpdatedAt + 1)
                if value.groupId == nil {
                    try queueCloudOperation(CloudOperation(entityId: id, action: .retract, version: value.groupUpdatedAt))
                }
            }
            try upsertItemUnlocked(value)
            return value
        }
    }

    @discardableResult
    public func restoreItem(_ value: ClipItem) throws -> ClipItem {
        try inTransaction {
            var revived = value
            let version = cloudOperations(entityId: value.id).map(\.version).max() ?? 0
            revived.updatedAt = max(ClipTimestamp.nowMs(), value.updatedAt + 1, version + 1)
            if let gid = revived.groupId, !fetchGroups().contains(where: { $0.id == gid }) {
                revived.groupId = nil
                revived.groupUpdatedAt = revived.updatedAt
            }
            try upsertItemUnlocked(revived)
            return revived
        }
    }

    @discardableResult
    public func mergeRemoteItem(_ incoming: ClipItem) throws -> Bool {
        try inTransaction {
            var incoming = incoming
            for operation in cloudOperations(entityId: incoming.id) where operation.entityId == incoming.id && operation.entityKind == "item" {
                if operation.action == .delete && operation.version >= incoming.updatedAt { return false }
                if operation.action == .retract && operation.version >= incoming.groupUpdatedAt {
                    incoming.groupId = nil
                    incoming.isInHistory = true
                    incoming.groupUpdatedAt = operation.version
                    incoming.updatedAt = max(incoming.updatedAt, operation.version)
                }
            }
            if let current = item(id: incoming.id) {
                incoming.isInHistory = current.isInHistory
                if current.groupUpdatedAt > incoming.groupUpdatedAt {
                    incoming.groupId = current.groupId
                    incoming.groupUpdatedAt = current.groupUpdatedAt
                }
                if !ClipRevision.prefers(incoming, over: current) {
                    // Portable attachment bytes may arrive later without a metadata edit.
                    if ClipRevision.canonical(incoming) == ClipRevision.canonical(current),
                       incoming.filePaths != current.filePaths, !incoming.fileAttachments.isEmpty,
                       current.filePaths.isEmpty || current.filePaths.contains(where: { !FileManager.default.fileExists(atPath: $0) }) {
                        var localized = current
                        localized.filePaths = incoming.filePaths
                        try upsertItemUnlocked(localized)
                        return true
                    }
                    return false
                }
            }
            if let gid = incoming.groupId, !fetchGroups().contains(where: { $0.id == gid }) { return false }
            try upsertItemUnlocked(incoming)
            return true
        }
    }

    @discardableResult
    public func mergeRemoteGroup(_ incoming: ClipGroup) throws -> Bool {
        try inTransaction {
            if cloudOperations(entityId: incoming.id).contains(where: { $0.entityId == incoming.id && $0.entityKind == "group" && $0.action == .delete && $0.version >= incoming.updatedAt }) { return false }
            if let current = fetchGroups().first(where: { $0.id == incoming.id }), !ClipRevision.prefers(incoming, over: current) { return false }
            try upsertGroup(incoming)
            return true
        }
    }

    public func cloudOperations(entityId: UUID? = nil, pendingOnly: Bool = false) -> [CloudOperation] {
        lock.lock()
        defer { lock.unlock() }
        var clauses: [String] = []
        if entityId != nil { clauses.append("entity_id = ?") }
        if pendingOnly { clauses.append("pending = 1") }
        let sql = "SELECT entity_id, entity_kind, action, version, device_id FROM cloud_operations" + (clauses.isEmpty ? ";" : " WHERE " + clauses.joined(separator: " AND ") + ";")
        guard let stmt = try? cachedStatement(for: sql) else { return [] }
        defer { resetStatement(stmt) }
        if let entityId { bindText(stmt, 1, entityId.uuidString) }
        var values: [CloudOperation] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let raw = colString(stmt, 0), let id = UUID(uuidString: raw),
                  let kind = colString(stmt, 1), let actionRaw = colString(stmt, 2), let action = CloudOperation.Action(rawValue: actionRaw) else { continue }
            values.append(CloudOperation(entityId: id, entityKind: kind, action: action, version: sqlite3_column_int64(stmt, 3), deviceId: colString(stmt, 4) ?? ""))
        }
        return values
    }

    public func queueCloudOperation(_ value: CloudOperation, pending: Bool = true) throws {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try cachedStatement(for: "INSERT INTO cloud_operations(entity_id, entity_kind, action, version, device_id, pending) VALUES(?, ?, ?, ?, ?, ?) ON CONFLICT(entity_id, entity_kind, action) DO UPDATE SET version=excluded.version, device_id=excluded.device_id, pending=excluded.pending WHERE excluded.version > cloud_operations.version;")
        defer { resetStatement(stmt) }
        bindText(stmt, 1, value.entityId.uuidString)
        bindText(stmt, 2, value.entityKind)
        bindText(stmt, 3, value.action.rawValue)
        sqlite3_bind_int64(stmt, 4, value.version)
        bindText(stmt, 5, value.deviceId)
        sqlite3_bind_int(stmt, 6, pending ? 1 : 0)
        try stepDone(stmt, context: "queueCloudOperation")
    }

    public func markCloudOperationSent(_ value: CloudOperation) throws {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try cachedStatement(for: "UPDATE cloud_operations SET pending=0 WHERE entity_id=? AND entity_kind=? AND action=? AND version=?;")
        defer { resetStatement(stmt) }
        bindText(stmt, 1, value.entityId.uuidString)
        bindText(stmt, 2, value.entityKind)
        bindText(stmt, 3, value.action.rawValue)
        sqlite3_bind_int64(stmt, 4, value.version)
        try stepDone(stmt, context: "markCloudOperationSent")
    }

    public func markKnownToCloud(id: UUID, kind: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try cachedStatement(for: "INSERT OR IGNORE INTO cloud_known_entities(entity_id, entity_kind) VALUES(?, ?);")
        defer { resetStatement(stmt) }
        bindText(stmt, 1, id.uuidString)
        bindText(stmt, 2, kind)
        try stepDone(stmt, context: "markKnownToCloud")
    }

    private func isKnownToCloud(id: UUID, kind: String) -> Bool {
        guard let stmt = try? cachedStatement(for: "SELECT 1 FROM cloud_known_entities WHERE entity_id=? AND entity_kind=?;") else { return false }
        defer { resetStatement(stmt) }
        bindText(stmt, 1, id.uuidString)
        bindText(stmt, 2, kind)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func stageDeletions(_ ids: [UUID]) throws {
        for id in ids {
            try queueCloudOperation(CloudOperation(entityId: id, action: .delete, version: max(ClipTimestamp.nowMs(), (item(id: id)?.updatedAt ?? 0) + 1)))
        }
    }

    @discardableResult
    public func applyCloudOperation(_ value: CloudOperation) throws -> Bool {
        try inTransaction {
            try queueCloudOperation(value, pending: false)
            if value.entityKind == "group" {
                guard value.action == .delete,
                      let group = fetchGroups().first(where: { $0.id == value.entityId }), group.updatedAt <= value.version else { return false }
                // Remote application must not generate a newer local tombstone.
                for var child in fetchAllItems() where child.groupId == value.entityId && child.groupUpdatedAt <= value.version {
                    child.groupId = nil
                    child.isInHistory = true
                    child.groupUpdatedAt = value.version
                    child.updatedAt = max(child.updatedAt, value.version)
                    try upsertItemUnlocked(child)
                }
                let stmt = try cachedStatement(for: "DELETE FROM clip_groups WHERE id=?;")
                defer { resetStatement(stmt) }
                bindText(stmt, 1, value.entityId.uuidString)
                try stepDone(stmt, context: "applyGroupDeletion")
                return true
            }
            guard var current = item(id: value.entityId) else { return false }
            if value.action == .delete {
                guard current.updatedAt <= value.version else { return false }
                let stmt = try cachedStatement(for: "DELETE FROM clip_items WHERE id=?;")
                defer { resetStatement(stmt) }
                bindText(stmt, 1, value.entityId.uuidString)
                try stepDone(stmt, context: "applyItemDeletion")
            } else {
                guard current.groupUpdatedAt <= value.version,
                      current.groupId != nil || current.groupUpdatedAt < value.version else { return false }
                current.groupId = nil
                current.isInHistory = true
                current.groupUpdatedAt = value.version
                current.updatedAt = max(current.updatedAt, value.version)
                try upsertItemUnlocked(current)
            }
            return true
        }
    }

    private func decodeItem(_ stmt: OpaquePointer?) -> ClipItem? {
        guard let idStr = colString(stmt, 0), let id = UUID(uuidString: idStr),
              let typeRaw = colString(stmt, 6), let contentType = ClipContentType(rawValue: typeRaw),
              let contentHash = colString(stmt, 20) else { return nil }

        let groupId = colString(stmt, 1).flatMap(UUID.init(uuidString:))
        let filePathsJson = colString(stmt, 18) ?? "[]"
        let filePaths: [String]
        if filePathsJson.isEmpty || filePathsJson == "[]" {
            filePaths = []
        } else {
            filePaths = (try? jsonDecoder.decode([String].self, from: Data(filePathsJson.utf8))) ?? []
        }

        return ClipItem(
            id: id,
            groupId: groupId,
            isInHistory: sqlite3_column_int64(stmt, 29) != 0,
            isPinned: sqlite3_column_int64(stmt, 2) != 0,
            title: colString(stmt, 3),
            titlePinyinFull: colString(stmt, 4) ?? "",
            titlePinyinInitials: colString(stmt, 5) ?? "",
            contentType: contentType,
            plainText: colString(stmt, 7) ?? "",
            contentPinyinFull: colString(stmt, 8) ?? "",
            contentPinyinInitials: colString(stmt, 9) ?? "",
            richDataFilename: colString(stmt, 10),
            richDataSha256: colString(stmt, 32),
            assetSha256: colString(stmt, 11),
            assetExt: colString(stmt, 12),
            thumbFilename: colString(stmt, 13),
            imageWidth: colInt(stmt, 14),
            imageHeight: colInt(stmt, 15),
            ocrText: colString(stmt, 16),
            ocrPinyinInitials: colString(stmt, 17) ?? "",
            filePaths: filePaths,
            fileAttachments: (colString(stmt, 30).flatMap { try? jsonDecoder.decode([SyncedFileAttachment].self, from: Data($0.utf8)) }) ?? [],
            groupUpdatedAt: sqlite3_column_int64(stmt, 31),
            colorHex: colString(stmt, 19),
            contentHash: contentHash,
            sourceAppBundleId: colString(stmt, 21),
            sourceAppName: colString(stmt, 22),
            sourceAppPinyinInitials: colString(stmt, 23) ?? "",
            byteSize: Int(sqlite3_column_int64(stmt, 24)),
            copyCount: Int(sqlite3_column_int64(stmt, 25)),
            createdAt: sqlite3_column_int64(stmt, 26),
            lastCopiedAt: sqlite3_column_int64(stmt, 27),
            updatedAt: sqlite3_column_int64(stmt, 28),
            followUpSteps: (colString(stmt, 33).flatMap { try? jsonDecoder.decode([ClipFollowUpStep].self, from: Data($0.utf8)) }) ?? []
        )
    }
}
