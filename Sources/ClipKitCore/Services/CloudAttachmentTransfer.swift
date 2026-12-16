import CryptoKit
import Foundation
import Darwin

enum CloudTransferError: LocalizedError {
    case missing(String), invalidPath, tooLarge, pending, corrupt, fileLimit(String), recordLimit(Int), entryLimit(Int), symbolicLink(String)
    var errorDescription: String? {
        switch self {
        case .missing(let name): return "附件不可用：\(name)"
        case .invalidPath: return "附件路径或清单无效"
        case .tooLarge: return "图片超过当前同步大小限制"
        case .pending: return "等待云盘下载附件"
        case .corrupt: return "附件校验未通过"
        case .fileLimit(let name): return "文件超过单个文件同步上限：\(name)（可在 iCloud 设置中调整）"
        case .recordLimit(let mb): return "本条文件/文件夹总量超过 \(mb) MB，同步已暂停（可在 iCloud 设置中调整）"
        case .entryLimit(let count): return "本条文件/文件夹包含超过 \(count) 个条目，请拆分后同步"
        case .symbolicLink(let name): return "符号链接暂不支持同步：\(name)"
        }
    }
}

/// All methods run on the sync worker. Files are streamed, not decoded or loaded
/// in full, and every portable path is constrained to its per-item directory.
final class CloudAttachmentTransfer {
    let assetStore: AssetStore
    let remote: URL
    private let fm = FileManager.default
    private let coordinator: NSFileCoordinator
    var limits = FileSyncLimits()
    var isCancelled: () -> Bool = { false }
    private var hashCache: [String: (Date, Int, String)] = [:]
    private(set) var downloadedCount = 0

    init(assetStore: AssetStore, remote: URL, coordinator: NSFileCoordinator = NSFileCoordinator()) { self.assetStore = assetStore; self.remote = remote; self.coordinator = coordinator }

    private func canonicalPath(_ url: URL) -> String {
        url.path.withCString { path in
            guard let resolved = realpath(path, nil) else { return url.standardizedFileURL.path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    func hash(_ url: URL) throws -> String {
        let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let key = canonicalPath(url)
        if let cached = hashCache[key], cached.0 == values.contentModificationDate, cached.1 == values.fileSize { return cached.2 }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var digest = SHA256()
        while let bytes = try reader.read(upToCount: 256 * 1024), !bytes.isEmpty {
            if isCancelled() { throw CancellationError() }
            digest.update(data: bytes)
        }
        let result = digest.finalize().map { String(format: "%02x", $0) }.joined()
        if hashCache.count > 512 { hashCache.removeAll(keepingCapacity: false) }
        hashCache[key] = (values.contentModificationDate ?? .distantPast, values.fileSize ?? 0, result)
        return result
    }

    func materialize(_ url: URL) throws {
        let marker = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        if fm.fileExists(atPath: marker.path) || values?.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? fm.startDownloadingUbiquitousItem(at: url)
            throw CloudTransferError.pending
        }
        guard fm.fileExists(atPath: url.path) else { throw CloudTransferError.missing(url.lastPathComponent) }
    }

    private func copyVerified(from source: URL, to target: URL, expectedHash: String, expectedSize: Int64? = nil) throws {
        guard expectedHash.count == 64, expectedHash.allSatisfy(\.isHexDigit) else { throw CloudTransferError.invalidPath }
        if fm.fileExists(atPath: target.path), (try? hash(target)) == expectedHash { return }
        if isCancelled() { throw CancellationError() }
        try materialize(source)
        if let expectedSize {
            let actual = Int64(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard actual <= limits.fileBytes else { throw CloudTransferError.fileLimit(source.lastPathComponent) }
            guard actual == expectedSize else { throw CloudTransferError.corrupt }
        }
        var coordinationError: NSError?
        var failure: Error?
        coordinator.coordinate(readingItemAt: source, options: [], writingItemAt: target, options: .forReplacing, error: &coordinationError) { read, write in
            let temp = write.deletingLastPathComponent().appendingPathComponent(".transfer-\(UUID())")
            do {
                try self.fm.createDirectory(at: write.deletingLastPathComponent(), withIntermediateDirectories: true)
                try self.fm.copyItem(at: read, to: temp)
                guard try self.hash(temp) == expectedHash else { throw CloudTransferError.corrupt }
                if self.fm.fileExists(atPath: write.path) { _ = try self.fm.replaceItemAt(write, withItemAt: temp) }
                else { try self.fm.moveItem(at: temp, to: write) }
                try self.fm.setAttributes([.modificationDate: Date()], ofItemAtPath: write.path)
                if self.canonicalPath(write).hasPrefix(self.canonicalPath(self.assetStore.baseDirectory) + "/") { self.downloadedCount += 1 }
                self.hashCache.removeValue(forKey: temp.path)
                self.hashCache.removeValue(forKey: write.path)
            } catch { failure = error; try? self.fm.removeItem(at: temp) }
        }
        if let coordinationError { throw coordinationError }
        if let failure { throw failure }
    }

    private func validate(_ descriptors: [SyncedFileAttachment]) throws {
        guard descriptors.count <= limits.maximumEntries else { throw CloudTransferError.entryLimit(limits.maximumEntries) }
        var used: Int64 = 0
        for value in descriptors where !value.isDirectory {
            guard value.byteSize >= 0, value.byteSize <= limits.fileBytes else { throw CloudTransferError.fileLimit(value.relativePath) }
            guard value.byteSize <= limits.recordBytes - used else { throw CloudTransferError.recordLimit(limits.maximumRecordMB) }
            used += value.byteSize
        }
    }

    func manifest(for item: ClipItem) throws -> [SyncedFileAttachment] {
        guard item.contentType == .file else { return [] }
        if !item.fileAttachments.isEmpty { try validate(item.fileAttachments); return item.fileAttachments }
        guard !item.filePaths.isEmpty else { throw CloudTransferError.missing("文件") }
        var result: [SyncedFileAttachment] = []
        var total: Int64 = 0
        for (index, path) in item.filePaths.enumerated() {
            if isCancelled() { throw CancellationError() }
            let root = URL(fileURLWithPath: path)
            try materialize(root)
            func append(_ url: URL, relative: String) throws {
                if isCancelled() { throw CancellationError() }
                guard result.count < limits.maximumEntries else { throw CloudTransferError.entryLimit(limits.maximumEntries) }
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isSymbolicLink != true else { throw CloudTransferError.symbolicLink(relative) }
                let size = values.isDirectory == true ? 0 : Int64(values.fileSize ?? 0)
                guard size <= limits.fileBytes else { throw CloudTransferError.fileLimit(relative) }
                guard size <= limits.recordBytes - total else { throw CloudTransferError.recordLimit(limits.maximumRecordMB) }
                total += size
                result.append(SyncedFileAttachment(rootIndex: index, relativePath: relative, isDirectory: values.isDirectory == true, byteSize: size))
            }
            try append(root, relative: root.lastPathComponent)
            if (try root.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true,
               let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]) {
                let rootPath = canonicalPath(root)
                for case let url as URL in enumerator {
                    let childPath = canonicalPath(url)
                    guard childPath.hasPrefix(rootPath + "/") else { throw CloudTransferError.invalidPath }
                    try append(url, relative: root.lastPathComponent + "/" + String(childPath.dropFirst(rootPath.count + 1)))
                }
            }
        }
        guard result.allSatisfy(\.isSafe) else { throw CloudTransferError.invalidPath }
        // Complete the size/count preflight before hashing or uploading bytes.
        for index in result.indices where !result[index].isDirectory {
            result[index].sha256 = try hash(localFile(result[index], item: item))
        }
        return result.sorted { ($0.rootIndex, $0.relativePath) < ($1.rootIndex, $1.relativePath) }
    }

    private func localFile(_ descriptor: SyncedFileAttachment, item: ClipItem) throws -> URL {
        guard descriptor.isSafe, item.filePaths.indices.contains(descriptor.rootIndex) else { throw CloudTransferError.invalidPath }
        let root = URL(fileURLWithPath: item.filePaths[descriptor.rootIndex])
        let components = descriptor.relativePath.split(separator: "/")
        return components.dropFirst().reduce(root) { $0.appendingPathComponent(String($1)) }
    }

    private func portableFile(_ descriptor: SyncedFileAttachment, id: UUID) throws -> URL {
        guard descriptor.isSafe else { throw CloudTransferError.invalidPath }
        return assetStore.fileCopiesDirectory.appendingPathComponent(id.uuidString)
            .appendingPathComponent(String(descriptor.rootIndex)).appendingPathComponent(descriptor.relativePath)
    }

    func upload(_ item: ClipItem, maxImageMB: Int) throws {
        if isCancelled() { throw CancellationError() }
        try validate(item.fileAttachments)
        if let sha = item.assetSha256 {
            let source = assetStore.assetURL(sha256: sha, ext: item.assetExt ?? "png")
            let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard Int64(size) <= Int64(min(max(1, maxImageMB), 500)) * 1024 * 1024 else { throw CloudTransferError.tooLarge }
            try copyVerified(from: source, to: remote.appendingPathComponent("\(sha).\(item.assetExt ?? "png")"), expectedHash: sha)
        }
        if let name = item.richDataFilename {
            guard name == URL(fileURLWithPath: name).lastPathComponent else { throw CloudTransferError.invalidPath }
            let source = assetStore.richDirectory.appendingPathComponent(name)
            try copyVerified(from: source, to: remote.appendingPathComponent("rich_\(name)"), expectedHash: item.richDataSha256 ?? hash(source))
        }
        for descriptor in item.fileAttachments where !descriptor.isDirectory {
            if isCancelled() { throw CancellationError() }
            guard let sha = descriptor.sha256 else { throw CloudTransferError.invalidPath }
            try copyVerified(from: localFile(descriptor, item: item), to: remote.appendingPathComponent("file_\(sha)"), expectedHash: sha, expectedSize: descriptor.byteSize)
        }
    }

    func download(_ item: ClipItem, maxImageMB: Int) throws -> ClipItem {
        if isCancelled() { throw CancellationError() }
        try validate(item.fileAttachments)
        var localized = item
        if let sha = item.assetSha256 {
            let target = assetStore.assetURL(sha256: sha, ext: item.assetExt ?? "png")
            if !fm.fileExists(atPath: target.path) || (try? hash(target)) != sha {
                let source = remote.appendingPathComponent("\(sha).\(item.assetExt ?? "png")")
                try materialize(source)
                let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard Int64(size) <= Int64(min(max(1, maxImageMB), 500)) * 1024 * 1024 else { throw CloudTransferError.tooLarge }
                try copyVerified(from: source, to: target, expectedHash: sha)
            }
        }
        if let name = item.richDataFilename {
            guard name == URL(fileURLWithPath: name).lastPathComponent else { throw CloudTransferError.invalidPath }
            let target = assetStore.richDirectory.appendingPathComponent(name)
            let source = remote.appendingPathComponent("rich_\(name)")
            try materialize(source)
            let expected = try item.richDataSha256 ?? hash(source)
            try copyVerified(from: source, to: target, expectedHash: expected)
            localized.richDataSha256 = expected
        }
        if item.contentType == .file {
            guard !item.fileAttachments.isEmpty else { throw CloudTransferError.missing("文件附件清单") }
            let indices = Set(item.fileAttachments.map(\.rootIndex))
            guard indices == Set(0..<indices.count), item.fileAttachments.allSatisfy(\.isSafe) else { throw CloudTransferError.invalidPath }
            for index in indices {
                let descriptors = item.fileAttachments.filter { $0.rootIndex == index }
                let roots = descriptors.filter { !$0.relativePath.contains("/") }
                guard roots.count == 1, let root = roots.first,
                      descriptors.allSatisfy({ $0.relativePath == root.relativePath || (root.isDirectory && $0.relativePath.hasPrefix(root.relativePath + "/")) }) else { throw CloudTransferError.invalidPath }
            }
            var roots: [Int: URL] = [:]
            for descriptor in item.fileAttachments {
                if isCancelled() { throw CancellationError() }
                let target = try portableFile(descriptor, id: item.id)
                if descriptor.relativePath.split(separator: "/").count == 1 { roots[descriptor.rootIndex] = target }
                if descriptor.isDirectory { try fm.createDirectory(at: target, withIntermediateDirectories: true) }
                else {
                    guard let sha = descriptor.sha256 else { throw CloudTransferError.invalidPath }
                    try copyVerified(from: remote.appendingPathComponent("file_\(sha)"), to: target, expectedHash: sha, expectedSize: descriptor.byteSize)
                }
            }
            localized.filePaths = roots.sorted(by: { $0.key < $1.key }).map { $0.value.path }
        }
        return localized
    }

    func remoteNames(for item: ClipItem) -> Set<String> {
        var names = Set(item.fileAttachments.compactMap { $0.sha256.map { "file_\($0)" } })
        if let sha = item.assetSha256 { names.insert("\(sha).\(item.assetExt ?? "png")") }
        if let name = item.richDataFilename { names.insert("rich_\(name)") }
        return names
    }
}
