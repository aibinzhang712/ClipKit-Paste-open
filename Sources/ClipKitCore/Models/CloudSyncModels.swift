import Foundation

public struct SyncedFileAttachment: Codable, Equatable, Hashable, Sendable {
    public var rootIndex: Int
    public var relativePath: String
    public var isDirectory: Bool
    public var sha256: String?
    public var byteSize: Int64

    public init(rootIndex: Int, relativePath: String, isDirectory: Bool = false, sha256: String? = nil, byteSize: Int64 = 0) {
        self.rootIndex = rootIndex
        self.relativePath = relativePath
        self.isDirectory = isDirectory
        self.sha256 = sha256
        self.byteSize = byteSize
    }

    public var isSafe: Bool {
        rootIndex >= 0 && !relativePath.isEmpty && !relativePath.hasPrefix("/")
            && !relativePath.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." || $0.isEmpty })
    }
}

public struct CloudOperation: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case delete, retract }
    public var entityId: UUID
    public var entityKind: String
    public var action: Action
    public var version: Int64
    public var deviceId: String

    public init(entityId: UUID, entityKind: String = "item", action: Action, version: Int64, deviceId: String = "") {
        self.entityId = entityId
        self.entityKind = entityKind
        self.action = action
        self.version = version
        self.deviceId = deviceId
    }
}

/// Timestamp ties have a stable total order on every device. Device-local file
/// paths are excluded once a portable attachment manifest exists.
public enum ClipRevision {
    public static func data<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)) ?? Data()
    }

    public static func canonical(_ item: ClipItem) -> Data {
        var copy = item
        copy.isInHistory = true // Retention and hiding in All are device-local.
        // Derived search/preview caches are rebuilt by older decoders. They are
        // not edits and cannot decide a semantic conflict or cause a sync loop.
        copy.titlePinyinFull = ""; copy.titlePinyinInitials = ""
        copy.contentPinyinFull = ""; copy.contentPinyinInitials = ""
        copy.ocrPinyinInitials = ""; copy.sourceAppPinyinInitials = ""
        copy.cardPreviewText = ""
        if !copy.fileAttachments.isEmpty { copy.filePaths = [] }
        return data(copy)
    }

    public static func prefers(_ incoming: ClipItem, over current: ClipItem) -> Bool {
        incoming.updatedAt != current.updatedAt ? incoming.updatedAt > current.updatedAt
            : canonical(current).lexicographicallyPrecedes(canonical(incoming))
    }

    public static func prefers(_ incoming: ClipGroup, over current: ClipGroup) -> Bool {
        incoming.updatedAt != current.updatedAt ? incoming.updatedAt > current.updatedAt
            : data(current).lexicographicallyPrecedes(data(incoming))
    }
}

public enum CloudItemState: String, Sendable {
    case localReady, uploading, uploaded, attachmentPending, failed

    public var label: String {
        switch self {
        case .localReady: return "本机已准备，等待云盘确认"
        case .uploading: return "云盘上传中"
        case .uploaded: return "已上传至 iCloud"
        case .attachmentPending: return "附件待传输"
        case .failed: return "同步未完成"
        }
    }
}

public struct FileSyncLimits: Sendable, Equatable {
    public var maximumFileMB: Int
    public var maximumRecordMB: Int
    public var maximumEntries: Int
    public init(maximumFileMB: Int = 100, maximumRecordMB: Int = 500, maximumEntries: Int = 5000) {
        self.maximumFileMB = min(max(maximumFileMB, 1), 5120)
        self.maximumRecordMB = min(max(maximumRecordMB, 1), 10240)
        self.maximumEntries = min(max(maximumEntries, 1), 20000)
    }
    var fileBytes: Int64 { Int64(maximumFileMB) * 1024 * 1024 }
    var recordBytes: Int64 { Int64(maximumRecordMB) * 1024 * 1024 }
}
