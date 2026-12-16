import AppleArchive
import Foundation
import System

public struct BackupExportSummary: Equatable, Sendable {
    public let groupCount: Int
    public let itemCount: Int
    public let assetCount: Int
    public let fileAttachmentCount: Int
    public let archiveURL: URL
}

public struct BackupImportSummary: Equatable, Sendable {
    public let importedGroups: Int
    public let importedItems: Int
    public let skippedDuplicates: Int
}

public enum BackupArchiveError: LocalizedError {
    case groupNotFound
    case invalidArchive(String)
    case unsafePath(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .groupNotFound: return "未找到指定的分组"
        case .invalidArchive(let detail): return "备份文件无效：\(detail)"
        case .unsafePath(let path): return "备份包含不安全的路径：\(path)"
        case .ioFailed(let detail): return "备份读写失败：\(detail)"
        }
    }
}

private struct BackupManifest: Codable {
    let schemaVersion: Int
    let exportedAtMs: Int64
    let scope: String
    let groups: [ClipGroup]
    let items: [ClipItem]
}

/// Local portable backup and idempotent non-destructive restore for either a single
/// group or the full ClipKit Paste library (groups, items, image assets, rich data,
/// and available file attachments).
public enum BackupArchiveService {
    public static let fileExtension = "clipkitbackup"

    public static func exportBackup(
        to destinationURL: URL,
        groupId: UUID? = nil,
        store: SQLiteStore,
        assetStore: AssetStore,
        fileLimits: FileSyncLimits = FileSyncLimits()
    ) throws -> BackupExportSummary {
        let fm = FileManager.default
        let snapshot = try store.readSnapshot()
        let selectedGroups: [ClipGroup]
        let selectedItems: [ClipItem]
        let scope: String

        if let groupId {
            guard let group = snapshot.groups.first(where: { $0.id == groupId }) else {
                throw BackupArchiveError.groupNotFound
            }
            selectedGroups = [group]
            selectedItems = snapshot.items.filter { $0.groupId == groupId }
            scope = "group"
        } else {
            selectedGroups = snapshot.groups
            selectedItems = snapshot.items
            scope = "all"
        }

        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("clipkit-backup-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stagingRoot) }
        let assetsOut = stagingRoot.appendingPathComponent("Assets", isDirectory: true)
        let richOut = stagingRoot.appendingPathComponent("Rich", isDirectory: true)
        let filesOut = stagingRoot.appendingPathComponent("Files", isDirectory: true)
        try fm.createDirectory(at: assetsOut, withIntermediateDirectories: true)
        try fm.createDirectory(at: richOut, withIntermediateDirectories: true)
        try fm.createDirectory(at: filesOut, withIntermediateDirectories: true)

        var exportedAssets = Set<String>()
        var exportedRich = Set<String>()
        var exportedFileItems = 0
        var portableItems: [ClipItem] = []
        portableItems.reserveCapacity(selectedItems.count)

        for item in selectedItems {
            if let sha = item.assetSha256, !sha.isEmpty {
                let ext = item.assetExt ?? "png"
                let key = "\(sha).\(ext)"
                if !exportedAssets.contains(key) {
                    let src = assetStore.assetURL(sha256: sha, ext: ext)
                    if fm.fileExists(atPath: src.path) {
                        try fm.copyItem(at: src, to: assetsOut.appendingPathComponent(key))
                        exportedAssets.insert(key)
                    }
                }
            }
            if let richName = item.richDataFilename, !richName.isEmpty,
               richName == URL(fileURLWithPath: richName).lastPathComponent,
               !exportedRich.contains(richName) {
                let src = assetStore.richDirectory.appendingPathComponent(richName)
                if fm.fileExists(atPath: src.path) {
                    try fm.copyItem(at: src, to: richOut.appendingPathComponent(richName))
                    exportedRich.insert(richName)
                }
            }
            if item.contentType == .file && !item.filePaths.isEmpty {
                let resolved = assetStore.resolvedFileURLs(for: item)
                let itemDir = filesOut.appendingPathComponent(item.id.uuidString, isDirectory: true)
                var copiedAny = false
                var totalItemBytes: Int64 = 0
                for (idx, url) in resolved.enumerated() {
                    guard fm.fileExists(atPath: url.path),
                          let vals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]),
                          vals.isSymbolicLink != true else { continue }
                    let size = vals.isDirectory == true ? 0 : Int64(vals.fileSize ?? 0)
                    guard size <= fileLimits.fileBytes, size <= fileLimits.recordBytes - totalItemBytes else { continue }
                    totalItemBytes += size
                    let idxDir = itemDir.appendingPathComponent(String(idx), isDirectory: true)
                    try fm.createDirectory(at: idxDir, withIntermediateDirectories: true)
                    let dst = idxDir.appendingPathComponent(url.lastPathComponent)
                    if !fm.fileExists(atPath: dst.path) {
                        try fm.copyItem(at: url, to: dst)
                        copiedAny = true
                    }
                }
                if copiedAny { exportedFileItems += 1 }
            }
            portableItems.append(item)
        }

        let manifest = BackupManifest(
            schemaVersion: 1,
            exportedAtMs: ClipTimestamp.nowMs(),
            scope: scope,
            groups: selectedGroups,
            items: portableItems
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: stagingRoot.appendingPathComponent("manifest.json"), options: .atomic)

        try compressDirectory(stagingRoot, to: destinationURL)
        return BackupExportSummary(
            groupCount: selectedGroups.count,
            itemCount: portableItems.count,
            assetCount: exportedAssets.count,
            fileAttachmentCount: exportedFileItems,
            archiveURL: destinationURL
        )
    }

    public static func importBackup(
        from sourceURL: URL,
        store: SQLiteStore,
        assetStore: AssetStore
    ) throws -> BackupImportSummary {
        let fm = FileManager.default
        let extractRoot = fm.temporaryDirectory.appendingPathComponent("clipkit-backup-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: extractRoot) }
        try fm.createDirectory(at: extractRoot, withIntermediateDirectories: true)

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw BackupArchiveError.invalidArchive("文件不存在")
        }
        let workingRoot: URL
        if isDir.boolValue {
            workingRoot = sourceURL
        } else {
            try decompressArchive(sourceURL, to: extractRoot)
            workingRoot = extractRoot
        }

        let manifestURL = workingRoot.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw BackupArchiveError.invalidArchive("缺少 manifest.json")
        }
        let manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: manifestURL))
        guard manifest.schemaVersion == 1 else {
            throw BackupArchiveError.invalidArchive("不支持的备份版本 \(manifest.schemaVersion)")
        }

        let existingGroups = store.fetchGroups()
        var existingGroupById = Dictionary(uniqueKeysWithValues: existingGroups.map { ($0.id, $0) })
        var existingGroupIdByName: [String: UUID] = [:]
        for g in existingGroups {
            existingGroupIdByName[g.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = g.id
        }

        var groupIdRemap: [UUID: UUID] = [:]
        var importedGroups = 0
        var nextSortOrder = (existingGroups.map(\.sortOrder).max() ?? -1) + 1

        for var group in manifest.groups {
            if let existing = existingGroupById[group.id] {
                groupIdRemap[group.id] = existing.id
            } else {
                let normalizedName = group.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if let matchedId = existingGroupIdByName[normalizedName] {
                    groupIdRemap[group.id] = matchedId
                } else {
                    group.sortOrder = nextSortOrder
                    nextSortOrder += 1
                    try store.upsertGroup(group)
                    existingGroupById[group.id] = group
                    existingGroupIdByName[normalizedName] = group.id
                    groupIdRemap[group.id] = group.id
                    importedGroups += 1
                }
            }
        }

        let existingItems = store.fetchAllItems()
        var existingIds = Set(existingItems.map(\.id))
        var existingGroupHashes = Set(existingItems.map { "\($0.groupId?.uuidString ?? "history")|\($0.contentHash)" })

        let assetsIn = workingRoot.appendingPathComponent("Assets", isDirectory: true)
        let richIn = workingRoot.appendingPathComponent("Rich", isDirectory: true)
        let filesIn = workingRoot.appendingPathComponent("Files", isDirectory: true)

        var importedItems = 0
        var skippedDuplicates = 0

        for var item in manifest.items {
            if let gid = item.groupId {
                item.groupId = groupIdRemap[gid] ?? (existingGroupById[gid] != nil ? gid : nil)
            }
            let dedupKey = "\(item.groupId?.uuidString ?? "history")|\(item.contentHash)"
            if existingIds.contains(item.id) || existingGroupHashes.contains(dedupKey) {
                skippedDuplicates += 1
                continue
            }

            // Restore image asset if bundled and verified by SHA-256
            if let sha = item.assetSha256, !sha.isEmpty {
                guard sha.count == 64, sha.allSatisfy(\.isHexDigit) else {
                    throw BackupArchiveError.unsafePath(sha)
                }
                let ext = sanitizeSingleComponent(item.assetExt ?? "png") ?? "png"
                let bundled = assetsIn.appendingPathComponent("\(sha).\(ext)")
                if fm.fileExists(atPath: bundled.path) {
                    if let (actualSha, _) = AssetStore.streamSha256Hex(of: bundled), actualSha == sha {
                        let target = assetStore.assetURL(sha256: sha, ext: ext)
                        if !fm.fileExists(atPath: target.path) {
                            try fm.copyItem(at: bundled, to: target)
                        }
                    }
                }
            }

            // Restore rich data blob if bundled
            if let richName = item.richDataFilename, let safeName = sanitizeSingleComponent(richName) {
                let bundled = richIn.appendingPathComponent(safeName)
                let target = assetStore.richDirectory.appendingPathComponent(safeName)
                if fm.fileExists(atPath: bundled.path) && !fm.fileExists(atPath: target.path) {
                    try fm.copyItem(at: bundled, to: target)
                }
            }

            // Restore bundled file copies into FileCopies/<itemId>/ so missing original paths still work
            if item.contentType == .file {
                let bundledItemDir = filesIn.appendingPathComponent(item.id.uuidString, isDirectory: true)
                if fm.fileExists(atPath: bundledItemDir.path) {
                    let targetItemDir = assetStore.fileCopiesDirectory.appendingPathComponent(item.id.uuidString, isDirectory: true)
                    if !fm.fileExists(atPath: targetItemDir.path) {
                        try fm.copyItem(at: bundledItemDir, to: targetItemDir)
                    }
                }
            }

            try store.upsertItem(item)
            existingIds.insert(item.id)
            existingGroupHashes.insert(dedupKey)
            importedItems += 1
        }

        return BackupImportSummary(
            importedGroups: importedGroups,
            importedItems: importedItems,
            skippedDuplicates: skippedDuplicates
        )
    }

    private static func sanitizeSingleComponent(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !raw.contains("/"),
              !raw.contains("\\"),
              raw != ".",
              raw != "..",
              raw == URL(fileURLWithPath: raw).lastPathComponent else {
            return nil
        }
        return raw
    }

    private static func compressDirectory(_ directory: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        let tempDest = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tempDest) }

        guard let writeFileStream = ArchiveByteStream.fileStream(
            path: FilePath(tempDest.path),
            mode: .writeOnly,
            options: [.create, .truncate],
            permissions: FilePermissions(rawValue: 0o644)
        ) else {
            throw BackupArchiveError.ioFailed("无法创建目标备份文件")
        }
        defer { try? writeFileStream.close() }

        guard let compressStream = ArchiveByteStream.compressionStream(
            using: .lzfse,
            writingTo: writeFileStream
        ) else {
            throw BackupArchiveError.ioFailed("无法初始化压缩流")
        }
        defer { try? compressStream.close() }

        guard let encodeStream = ArchiveStream.encodeStream(writingTo: compressStream) else {
            throw BackupArchiveError.ioFailed("无法初始化归档编码流")
        }
        defer { try? encodeStream.close() }

        guard let keySet = ArchiveHeader.FieldKeySet("TYP,PAT,LNK,DEV,DAT,UID,GID,MOD,FLG,MTM,BTM,CTM") else {
            throw BackupArchiveError.ioFailed("无法构建归档字段集")
        }
        try encodeStream.writeDirectoryContents(
            archiveFrom: FilePath(directory.path),
            keySet: keySet
        )
        try encodeStream.close()
        try compressStream.close()
        try writeFileStream.close()

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempDest)
        } else {
            try fm.moveItem(at: tempDest, to: destinationURL)
        }
    }

    private static func decompressArchive(_ archiveURL: URL, to destinationDir: URL) throws {
        guard let readFileStream = ArchiveByteStream.fileStream(
            path: FilePath(archiveURL.path),
            mode: .readOnly,
            options: [],
            permissions: FilePermissions(rawValue: 0o644)
        ) else {
            throw BackupArchiveError.invalidArchive("无法打开备份文件")
        }
        defer { try? readFileStream.close() }

        guard let decompressStream = ArchiveByteStream.decompressionStream(readingFrom: readFileStream) else {
            throw BackupArchiveError.invalidArchive("无法解压备份流")
        }
        defer { try? decompressStream.close() }

        guard let decodeStream = ArchiveStream.decodeStream(readingFrom: decompressStream) else {
            throw BackupArchiveError.invalidArchive("无法解码归档内容")
        }
        defer { try? decodeStream.close() }

        guard let extractStream = ArchiveStream.extractStream(
            extractingTo: FilePath(destinationDir.path),
            flags: [.ignoreOperationNotPermitted]
        ) else {
            throw BackupArchiveError.ioFailed("无法初始化解包流")
        }
        defer { try? extractStream.close() }

        _ = try ArchiveStream.process(readingFrom: decodeStream, writingTo: extractStream)
    }
}
