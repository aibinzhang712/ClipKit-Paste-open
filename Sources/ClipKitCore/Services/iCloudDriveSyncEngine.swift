import Foundation
import Darwin

public struct SyncTombstone: Codable, Sendable {
    public let entityId: UUID
    public let entityKind: String
    public let deletedAt: Int64
    public let deviceId: String
    public init(entityId: UUID, entityKind: String, deletedAt: Int64 = ClipTimestamp.nowMs(), deviceId: String) {
        self.entityId = entityId; self.entityKind = entityKind; self.deletedAt = deletedAt; self.deviceId = deviceId
    }
}

public protocol CloudSyncProvider: AnyObject, Sendable {
    var rootURL: URL { get }
    var isAvailable: Bool { get }
    func syncNow(scope: SyncScope, maxImageMB: Int, deviceId: String) throws -> SyncSummary
    func pushGroup(_ group: ClipGroup, deviceId: String)
    @discardableResult func pushItem(_ item: ClipItem, scope: SyncScope, maxImageMB: Int, deviceId: String) -> Bool
    func recordDeletion(entityId: UUID, kind: String, deviceId: String)
    func retractItemFromCloud(itemId: UUID)
    func syncedItemIds() -> Set<UUID>
}

public struct CloudSyncIssue: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let state: CloudItemState
    public let reason: String

    public init(id: UUID, state: CloudItemState, reason: String) {
        self.id = id
        self.state = state
        self.reason = reason
    }
}

public struct SyncSummary: Sendable, Equatable {
    public var uploadedGroups = 0
    public var downloadedGroups = 0
    public var uploadedItems = 0
    public var downloadedItems = 0
    public var downloadedAssets = 0
    public var appliedTombstones = 0
    public var pendingAttachments = 0
    public var errors: [String] = []
    public var completedAt = Date()
}

/// Local work is serialized on the sync worker. Immutable revision packets prevent
/// disconnected devices overwriting each other's last copy; canonical packets keep
/// compatibility with the original folder layout. UI status has its own tiny lock.
public final class iCloudDriveSyncEngine: CloudSyncProvider, @unchecked Sendable {
    public let rootURL: URL
    private let store: SQLiteStore
    private let assetStore: AssetStore
    private let fm = FileManager.default
    private let syncLock = NSRecursiveLock()
    private let statusLock = NSLock()
    private let fileCoordinator = NSFileCoordinator()
    private var workGeneration: UInt64 = 0
    public func cancelPendingWork() { statusLock.withLock { workGeneration &+= 1 } }
    private func checkCancellation(_ generation: UInt64) throws {
        if statusLock.withLock({ workGeneration != generation }) { throw CancellationError() }
    }
    private var states: [UUID: CloudItemState] = [:]
    private var itemErrors: [UUID: String] = [:]
    private var readyIDs = Set<UUID>()
    private var statusError: String?
    private var packetCache: [String: (Date, Int, Any)] = [:]
    private var decodeCounter = 0
    private var cycleHasPendingPackets = false
    private var cycleErrors: [String] = []
    private let garbageCollectionGrace: TimeInterval
    private lazy var transfer = CloudAttachmentTransfer(assetStore: assetStore, remote: assetsDir, coordinator: fileCoordinator)

    public func setFileSyncLimits(_ limits: FileSyncLimits) {
        syncLock.lock(); defer { syncLock.unlock() }
        transfer.limits = limits
    }
    private func configureTransferCancellation(_ generation: UInt64) {
        transfer.isCancelled = { [weak self] in
            guard let self else { return true }
            return self.statusLock.withLock { self.workGeneration != generation }
        }
    }

    public static var defaultiCloudDriveRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/ClipKitPaste/v1", isDirectory: true)
    }
    private var isRealCloud: Bool { rootURL.standardizedFileURL == Self.defaultiCloudDriveRoot.resolvingSymlinksInPath().standardizedFileURL }
    public var isAvailable: Bool {
        if isRealCloud { return fm.ubiquityIdentityToken != nil && fm.fileExists(atPath: rootURL.deletingLastPathComponent().deletingLastPathComponent().path) }
        return fm.fileExists(atPath: rootURL.deletingLastPathComponent().deletingLastPathComponent().path)
    }
    public var diskPacketDecodeCount: Int { statusLock.withLock { decodeCounter } }
    public var lastError: String? { statusLock.withLock { statusError } }
    public func itemState(_ id: UUID) -> CloudItemState? { statusLock.withLock { states[id] } }
    public func itemError(_ id: UUID) -> String? { statusLock.withLock { itemErrors[id] } }
    public func syncIssues() -> [CloudSyncIssue] {
        statusLock.withLock {
            states.compactMap { (id, state) in
                guard state == .attachmentPending || state == .failed else { return nil }
                let reason = itemErrors[id] ?? state.label
                return CloudSyncIssue(id: id, state: state, reason: reason)
            }.sorted { $0.id.uuidString < $1.id.uuidString }
        }
    }
    /// Complete local mirrors, not proof of server delivery. UI uses itemState.
    public func syncedItemIds() -> Set<UUID> { statusLock.withLock { readyIDs } }

    public init(rootURL: URL? = nil, store: SQLiteStore, assetStore: AssetStore, garbageCollectionGrace: TimeInterval = 7 * 86_400) {
        self.rootURL = (rootURL ?? Self.defaultiCloudDriveRoot).resolvingSymlinksInPath()
        self.store = store; self.assetStore = assetStore
        self.garbageCollectionGrace = max(0, garbageCollectionGrace)
    }

    private var groupsDir: URL { rootURL.appendingPathComponent("groups") }
    private var itemsDir: URL { rootURL.appendingPathComponent("items") }
    private var assetsDir: URL { rootURL.appendingPathComponent("assets") }
    private var tombstonesDir: URL { rootURL.appendingPathComponent("tombstones") }
    private var scopeDir: URL { rootURL.appendingPathComponent("scopeChanges") }
    private func revisions(_ kind: String) -> URL { rootURL.appendingPathComponent("revisions/\(kind)") }

    private func ensureDirectories() throws {
        guard isAvailable else { throw CocoaError(.fileReadNoSuchFile) }
        for path in [groupsDir, itemsDir, assetsDir, tombstonesDir, scopeDir, revisions("groups"), revisions("items")] {
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
        }
    }
    /// Every publisher and garbage collector takes the same directory write
    /// claim. Nested file claims reuse this coordinator, so they do not block
    /// their own outer claim. A collector cannot delete a blob between a
    /// publisher verifying that blob and committing its metadata.
    private func withCloudWrite<T>(_ body: () throws -> T) throws -> T {
        var error: NSError?
        var result: Result<T, Error>?
        fileCoordinator.coordinate(writingItemAt: rootURL, options: [], error: &error) { _ in result = Result { try body() } }
        if let error { throw error }
        guard let result else { throw CloudTransferError.pending }
        return try result.get()
    }

    private func fail(_ error: Error) { statusLock.withLock { statusError = error.localizedDescription } }

    private func coordinatedRead(_ url: URL) throws -> Data {
        try transfer.materialize(url)
        let coordinator = fileCoordinator
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { read in
            result = Result { try Data(contentsOf: read) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CloudTransferError.pending }
        return try result.get()
    }

    private func packetKey(_ url: URL) -> String {
        url.path.withCString { path in
            guard let pointer = realpath(path, nil) else { return url.standardizedFileURL.path }
            defer { free(pointer) }
            return String(cString: pointer)
        }
    }

    private func fingerprint(_ url: URL) -> (Date, Int)? {
        let freshURL = URL(fileURLWithPath: url.path)
        guard let values = try? freshURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = values.contentModificationDate, let size = values.fileSize else { return nil }
        return (date, size)
    }

    private func packets<T: Decodable>(in directory: URL, as: T.Type) -> [T] {
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return [] }
        var result: [T] = []
        for url in files {
            if url.lastPathComponent.hasSuffix(".icloud") {
                let name = String(url.lastPathComponent.dropFirst().dropLast(".icloud".count))
                try? fm.startDownloadingUbiquitousItem(at: directory.appendingPathComponent(name))
                cycleHasPendingPackets = true
                continue
            }
            guard url.pathExtension == "json" else { continue }
            do {
                let key = packetKey(url)
                let decoded: T
                if let (date, size) = fingerprint(url), let cached = packetCache[key],
                   cached.0 == date && cached.1 == size, let value = cached.2 as? T {
                    decoded = value
                } else {
                    decoded = try JSONDecoder().decode(T.self, from: coordinatedRead(url))
                    if let (date, size) = fingerprint(url) { packetCache[key] = (date, size, decoded) }
                    statusLock.withLock { decodeCounter += 1 }
                }
                result.append(decoded)
                // File Provider can expose simultaneous remote edits as conflict versions.
                for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
                    result.append(try JSONDecoder().decode(T.self, from: coordinatedRead(version.url)))
                }
            } catch {
                cycleHasPendingPackets = true // Never overwrite unknown packets or GC their attachments.
                cycleErrors.append(error.localizedDescription)
            }
        }
        return result
    }

    private func writeImmutable(_ data: Data, to url: URL) throws {
        let coordinator = fileCoordinator
        var coordinationError: NSError?
        var failure: Error?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do {
                if self.fm.fileExists(atPath: target.path) {
                    guard try Data(contentsOf: target) == data else { throw CloudTransferError.corrupt }
                } else { try data.write(to: target, options: .atomic) }
            } catch { failure = error }
        }
        if let coordinationError { throw coordinationError }
        if let failure { throw failure }
    }

    private func publish<T: Codable>(_ value: T, id: UUID, version: Int64, kind: String,
                                     prefers: (T, T) -> Bool) throws -> Bool {
        let data = ClipRevision.data(value)
        let revisionURL = revisions(kind).appendingPathComponent("\(id.uuidString)_\(version)_\(AssetStore.sha256Hex(of: data)).json")
        // Immutable revisions survive provider conflicts even when two offline
        // machines both replace the compatibility packet.
        try writeImmutable(data, to: revisionURL)
        if let (date, size) = fingerprint(revisionURL) { packetCache[packetKey(revisionURL)] = (date, size, value) }
        let url = (kind == "groups" ? groupsDir : itemsDir).appendingPathComponent("\(id.uuidString).json")
        let coordinator = fileCoordinator
        var coordinationError: NSError?
        var failure: Error?
        var accepted = false
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do {
                let placeholder = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).icloud")
                if self.fm.fileExists(atPath: placeholder.path) {
                    try? self.fm.startDownloadingUbiquitousItem(at: target)
                    throw CloudTransferError.pending
                }
                var winner = value
                if self.fm.fileExists(atPath: target.path) {
                    let current = try JSONDecoder().decode(T.self, from: Data(contentsOf: target))
                    if prefers(current, winner) { winner = current }
                }
                for conflict in NSFileVersion.unresolvedConflictVersionsOfItem(at: target) ?? [] {
                    let candidate = try JSONDecoder().decode(T.self, from: Data(contentsOf: conflict.url))
                    if prefers(candidate, winner) { winner = candidate }
                }
                let winningData = ClipRevision.data(winner)
                let previousData = self.fm.fileExists(atPath: target.path) ? try Data(contentsOf: target) : nil
                if previousData != winningData {
                    try winningData.write(to: target, options: .atomic)
                }
                if let (date, size) = self.fingerprint(target) { self.packetCache[self.packetKey(target)] = (date, size, winner) }
                accepted = winningData == data
                for conflict in NSFileVersion.unresolvedConflictVersionsOfItem(at: target) ?? [] { conflict.isResolved = true }
            } catch { failure = error }
        }
        if let coordinationError { throw coordinationError }
        if let failure { throw failure }
        return accepted
    }

    private func writeOperation(_ operation: CloudOperation) throws {
        let url = (operation.action == .delete ? tombstonesDir : scopeDir).appendingPathComponent("\(operation.entityId.uuidString).json")
        let coordinator = fileCoordinator
        var coordinationError: NSError?
        var failure: Error?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do {
                var currentVersion: Int64 = -1
                if self.fm.fileExists(atPath: target.path) {
                    let existing = try Data(contentsOf: target)
                    currentVersion = operation.action == .delete
                        ? try JSONDecoder().decode(SyncTombstone.self, from: existing).deletedAt
                        : try JSONDecoder().decode(CloudOperation.self, from: existing).version
                }
                if currentVersion < operation.version {
                    let bytes = operation.action == .delete
                        ? ClipRevision.data(SyncTombstone(entityId: operation.entityId, entityKind: operation.entityKind, deletedAt: operation.version, deviceId: operation.deviceId))
                        : ClipRevision.data(operation)
                    try bytes.write(to: target, options: .atomic)
                    self.packetCache.removeValue(forKey: self.packetKey(target))
                }
            } catch { failure = error }
        }
        if let coordinationError { throw coordinationError }
        if let failure { throw failure }
        try store.markCloudOperationSent(operation)
    }

    private func flushOperations(deviceId: String) {
        for var operation in store.cloudOperations(pendingOnly: true) {
            if operation.deviceId.isEmpty { operation.deviceId = deviceId }
            do { try writeOperation(operation) }
            catch { cycleErrors.append(error.localizedDescription); fail(error) }
        }
    }

    public func recordDeletion(entityId: UUID, kind: String, deviceId: String) {
        syncLock.lock(); defer { syncLock.unlock() }
        do {
            if !store.cloudOperations(entityId: entityId).contains(where: { $0.entityId == entityId && $0.entityKind == kind && $0.action == .delete }) {
                try store.queueCloudOperation(CloudOperation(entityId: entityId, entityKind: kind, action: .delete,
                    version: max(ClipTimestamp.nowMs(), (store.item(id: entityId)?.updatedAt ?? 0) + 1), deviceId: deviceId))
            }
            try ensureDirectories()
            flushOperations(deviceId: deviceId)
        } catch { fail(error) }
    }

    public func retractItemFromCloud(itemId: UUID) {
        syncLock.lock(); defer { syncLock.unlock() }
        do {
            let item = store.item(id: itemId)
            let existing = store.cloudOperations(entityId: itemId).first { $0.entityId == itemId && $0.action == .retract }
            if existing == nil {
                try store.queueCloudOperation(CloudOperation(entityId: itemId, action: .retract,
                    version: max(ClipTimestamp.nowMs(), item?.updatedAt ?? 0, item?.groupUpdatedAt ?? 0)))
            }
            try ensureDirectories()
            flushOperations(deviceId: "")
            // The event is authoritative; removing stale JSON alone is not.
            statusLock.withLock { readyIDs.remove(itemId); states.removeValue(forKey: itemId); itemErrors.removeValue(forKey: itemId) }
        } catch { fail(error) }
    }

    private func shouldSync(_ item: ClipItem, scope: SyncScope) -> Bool {
        scope == .allHistoryAndGroups || item.groupId != nil
    }

    public func pushGroup(_ group: ClipGroup, deviceId: String) {
        syncLock.lock(); defer { syncLock.unlock() }
        let generation = statusLock.withLock { workGeneration }
        do {
            try ensureDirectories()
            try checkCancellation(generation)
            guard !store.cloudOperations(entityId: group.id).contains(where: { $0.entityId == group.id && $0.entityKind == "group" && $0.action == .delete && $0.version >= group.updatedAt }) else { return }
            if try publish(group, id: group.id, version: group.updatedAt, kind: "groups", prefers: { ClipRevision.prefers($0, over: $1) }) {
                try store.markKnownToCloud(id: group.id, kind: "group")
            }
        } catch { fail(error); cycleErrors.append(error.localizedDescription) }
    }

    private func preparedFileItem(_ value: ClipItem) throws -> ClipItem {
        let needsFiles = value.contentType == .file && value.fileAttachments.isEmpty
        let needsRichHash = value.richDataFilename != nil && value.richDataSha256 == nil
        guard needsFiles || needsRichHash else { return value }
        let manifest = needsFiles ? try transfer.manifest(for: value) : value.fileAttachments
        let richHash = try value.richDataFilename.map { try transfer.hash(assetStore.richDirectory.appendingPathComponent($0)) }
        if let current = store.item(id: value.id) {
            guard current.filePaths == value.filePaths, current.richDataFilename == value.richDataFilename else { throw CloudTransferError.pending }
            return try store.mutateItem(id: value.id) {
                $0.fileAttachments = manifest
                $0.richDataSha256 = richHash
            } ?? value
        }
        var copy = value
        copy.fileAttachments = manifest
        copy.richDataSha256 = richHash
        return copy
    }

    @discardableResult
    public func pushItem(_ item: ClipItem, scope: SyncScope, maxImageMB: Int, deviceId: String) -> Bool {
        syncLock.lock(); defer { syncLock.unlock() }
        let generation = statusLock.withLock { workGeneration }
        configureTransferCancellation(generation)
        do {
            try ensureDirectories()
            return try withCloudWrite {
                try checkCancellation(generation)
                var value = try preparedFileItem(item)
                for operation in store.cloudOperations(entityId: value.id) where operation.entityId == value.id && operation.entityKind == "item" {
                    if operation.action == .delete && operation.version >= value.updatedAt { return false }
                    if operation.action == .retract && operation.version >= value.groupUpdatedAt {
                        value.groupId = nil; value.groupUpdatedAt = operation.version
                    }
                }
                guard shouldSync(value, scope: scope) else { return false }
                // Upload/verify on every reconciliation, even when the JSON version
                // did not change, so a failed or previously oversized asset is retried.
                try transfer.upload(value, maxImageMB: maxImageMB)
                try checkCancellation(generation)
                var packet = value
                packet.isInHistory = true
                if !packet.fileAttachments.isEmpty { packet.filePaths = [] }
                let accepted = try publish(packet, id: packet.id, version: packet.updatedAt, kind: "items", prefers: { ClipRevision.prefers($0, over: $1) })
                if accepted {
                    try store.markKnownToCloud(id: packet.id, kind: "item")
                    updateState(for: value)
                }
                return accepted
            }
        } catch {
            statusLock.withLock {
                states[item.id] = .attachmentPending
                itemErrors[item.id] = error.localizedDescription
                readyIDs.remove(item.id)
                statusError = error.localizedDescription
            }
            cycleErrors.append(error.localizedDescription)
            return false
        }
    }

    private func updateState(for item: ClipItem) {
        var state: CloudItemState = .localReady
        if isRealCloud {
            let urls = [itemsDir.appendingPathComponent("\(item.id.uuidString).json")] + transfer.remoteNames(for: item).map { assetsDir.appendingPathComponent($0) }
            let uploaded = urls.allSatisfy { (try? $0.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey]))?.ubiquitousItemIsUploaded == true }
            state = uploaded ? .uploaded : .uploading
        }
        statusLock.withLock {
            states[item.id] = state
            itemErrors.removeValue(forKey: item.id)
            readyIDs.insert(item.id)
        }
    }

    private func remoteItems() -> [UUID: ClipItem] {
        let packets = packets(in: itemsDir, as: ClipItem.self) + packets(in: revisions("items"), as: ClipItem.self)
        var result: [UUID: ClipItem] = [:]
        for value in packets {
            if let old = result[value.id], !ClipRevision.prefers(value, over: old) { continue }
            result[value.id] = value
        }
        return result
    }

    public func syncNow(scope: SyncScope, maxImageMB: Int, deviceId: String) throws -> SyncSummary {
        syncLock.lock(); defer { syncLock.unlock() }
        let generation = statusLock.withLock { workGeneration }
        configureTransferCancellation(generation)
        try ensureDirectories()
        try checkCancellation(generation)
        cycleErrors = []; cycleHasPendingPackets = false
        if packetCache.count > 1024 { packetCache.removeAll(keepingCapacity: false) }
        var summary = SyncSummary()
        let tombstones = packets(in: tombstonesDir, as: SyncTombstone.self)
        let scopeChanges = packets(in: scopeDir, as: CloudOperation.self)
        for tombstone in tombstones {
            try store.queueCloudOperation(CloudOperation(entityId: tombstone.entityId, entityKind: tombstone.entityKind, action: .delete,
                version: tombstone.deletedAt, deviceId: tombstone.deviceId), pending: false)
        }
        for change in scopeChanges where change.action == .retract { try store.queueCloudOperation(change, pending: false) }
        // Operations are retained locally AND remotely. Age alone cannot prove an
        // offline device has observed a deletion, so tombstones are not age-pruned.
        for operation in store.cloudOperations() {
            try checkCancellation(generation)
            if operation.action == .delete && operation.entityKind == "item" && scope == .persistentGroupsOnly,
               let item = store.item(id: operation.entityId), item.groupId == nil { continue }
            if try store.applyCloudOperation(operation) { summary.appliedTombstones += 1 }
        }
        flushOperations(deviceId: deviceId)

        let groupPackets = packets(in: groupsDir, as: ClipGroup.self) + packets(in: revisions("groups"), as: ClipGroup.self)
        var groups: [UUID: ClipGroup] = [:]
        for value in groupPackets {
            if let old = groups[value.id], !ClipRevision.prefers(value, over: old) { continue }
            groups[value.id] = value
        }
        for value in groups.values {
            try checkCancellation(generation)
            if try store.mergeRemoteGroup(value) { summary.downloadedGroups += 1 }
            try store.markKnownToCloud(id: value.id, kind: "group")
        }
        for value in store.fetchGroups() {
            try checkCancellation(generation)
            if groups[value.id].map({ ClipRevision.prefers(value, over: $0) }) ?? true {
                pushGroup(value, deviceId: deviceId); summary.uploadedGroups += 1
            }
        }

        var remote = remoteItems()
        let operations = store.cloudOperations()
        for (id, var value) in remote {
            try checkCancellation(generation)
            if operations.contains(where: { $0.entityId == id && $0.entityKind == "item" && $0.action == .delete && $0.version >= value.updatedAt }) {
                remote.removeValue(forKey: id); continue
            }
            for operation in operations where operation.entityId == id && operation.action == .retract && operation.version >= value.groupUpdatedAt {
                value.groupId = nil; value.groupUpdatedAt = operation.version
                value.isInHistory = true; value.updatedAt = max(value.updatedAt, operation.version)
            }
            remote[id] = value
            guard shouldSync(value, scope: scope) else { continue }
            guard value.groupId == nil || store.fetchGroups().contains(where: { $0.id == value.groupId }) else { continue }
            do {
                // Keep a missing-attachment record pending; do not expose a
                // pretend image/file row that cannot actually be pasted.
                let downloadedBefore = transfer.downloadedCount
                let localized = try transfer.download(value, maxImageMB: maxImageMB)
                try checkCancellation(generation)
                if try store.mergeRemoteItem(localized) { summary.downloadedItems += 1 }
                summary.downloadedAssets += transfer.downloadedCount - downloadedBefore
                try store.markKnownToCloud(id: id, kind: "item")
                updateState(for: localized)
            } catch {
                summary.pendingAttachments += 1
                statusLock.withLock {
                    states[id] = .attachmentPending
                    itemErrors[id] = error.localizedDescription
                    readyIDs.remove(id)
                }
                cycleErrors.append(error.localizedDescription)
            }
        }

        let local = try store.readSnapshot().items
        for value in local where shouldSync(value, scope: scope) {
            try checkCancellation(generation)
            let metadataChanged = remote[value.id].map { ClipRevision.prefers(value, over: $0) } ?? true
            // Checking attachments independently is essential to retry failures.
            if metadataChanged {
                if pushItem(value, scope: scope, maxImageMB: maxImageMB, deviceId: deviceId) {
                    summary.uploadedItems += 1
                } else if itemState(value.id) == .attachmentPending {
                    summary.pendingAttachments += 1
                }
            } else {
                do { try transfer.upload(value, maxImageMB: maxImageMB); updateState(for: value) }
                catch {
                    summary.pendingAttachments += 1
                    statusLock.withLock {
                        states[value.id] = .attachmentPending
                        itemErrors[value.id] = error.localizedDescription
                        readyIDs.remove(value.id)
                    }
                    cycleErrors.append(error.localizedDescription)
                }
            }
        }
        let eligibleIDs = Set(local.filter { shouldSync($0, scope: scope) }.map(\.id))
        statusLock.withLock {
            readyIDs.formIntersection(eligibleIDs)
            states = states.filter { eligibleIDs.contains($0.key) || $0.value == .attachmentPending }
            itemErrors = itemErrors.filter { states[$0.key] == .attachmentPending || states[$0.key] == .failed }
        }
        try checkCancellation(generation)
        if !cycleHasPendingPackets { try withCloudWrite { try collectOrphans(remote: remote, local: local, operations: operations) } }
        summary.errors = Array(Set(cycleErrors)).sorted()
        statusLock.withLock { statusError = summary.errors.first }
        summary.completedAt = Date()
        return summary
    }

    private func collectOrphans(remote: [UUID: ClipItem], local: [ClipItem], operations: [CloudOperation]) throws {
        var references = Set<String>()
        for item in Array(remote.values) + local {
            if operations.contains(where: { $0.entityId == item.id && $0.action == .delete && $0.version >= item.updatedAt }) { continue }
            references.formUnion(transfer.remoteNames(for: item))
        }
        let cutoff = Date().addingTimeInterval(-garbageCollectionGrace)
        let currentGroups = packets(in: groupsDir, as: ClipGroup.self)
        let groupWinners = Dictionary(currentGroups.map { ($0.id, ClipRevision.data($0)) }, uniquingKeysWith: { _, latest in latest })
        for kind in ["items", "groups"] {
            for url in (try? fm.contentsOfDirectory(at: revisions(kind), includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                guard url.pathExtension == "json", let modified = fingerprint(url)?.0, modified <= cutoff,
                      let bytes = try? coordinatedRead(url) else { continue }
                let keep: Bool
                if kind == "items", let old = (packetCache[packetKey(url)]?.2 as? ClipItem) ?? (try? JSONDecoder().decode(ClipItem.self, from: bytes)) {
                    keep = remote[old.id].map { !ClipRevision.prefers($0, over: old) } ?? !operations.contains { $0.entityId == old.id && $0.action == .delete && $0.version >= old.updatedAt }
                } else if let old = try? JSONDecoder().decode(ClipGroup.self, from: bytes) {
                    keep = groupWinners[old.id] == bytes || groupWinners[old.id] == nil
                } else { continue }
                if !keep {
                    let coordinator = fileCoordinator; var error: NSError?
                    coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &error) { target in try? self.fm.removeItem(at: target) }
                    if let error { cycleErrors.append(error.localizedDescription) }
                    else { packetCache.removeValue(forKey: packetKey(url)) }
                }
            }
        }
        for url in (try? fm.contentsOfDirectory(at: assetsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            guard !url.lastPathComponent.hasPrefix("."), !references.contains(url.lastPathComponent),
                  let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified <= cutoff else { continue }
            // Re-read current canonical packets immediately before coordinated
            // deletion. New immutable revisions are included too.
            let fresh = remoteItems()
            let live = fresh.values.filter { candidate in !operations.contains { $0.entityId == candidate.id && $0.action == .delete && $0.version >= candidate.updatedAt } }
            if live.contains(where: { transfer.remoteNames(for: $0).contains(url.lastPathComponent) }) { continue }
            let coordinator = fileCoordinator
            var error: NSError?
            coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &error) { target in
                guard !self.cycleHasPendingPackets,
                      let date = self.fingerprint(target)?.0, date <= cutoff else { return }
                try? self.fm.removeItem(at: target)
            }
            if let error { cycleErrors.append(error.localizedDescription) }
        }
    }
}
