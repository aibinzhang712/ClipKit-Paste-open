import AppKit
import Foundation
import Observation

private final class SyncWorkGate: @unchecked Sendable {
    private let lock = NSLock()
    private var version: UInt64 = 0
    var generation: UInt64 { lock.withLock { version } }
    func invalidate() { lock.withLock { version &+= 1 } }
}

@MainActor
@Observable
public final class ClipStoreViewModel {
    public let store: SQLiteStore
    public let assetStore: AssetStore
    public let settings: AppSettings
    public let monitor: ClipboardMonitor
    public let pasteService: PasteService
    public let purgeScheduler: AutoPurgeScheduler
    public let syncEngine: iCloudDriveSyncEngine
    public let authService: BiometricAuthService

    /// Optional test/override authorizer; defaults to `BiometricAuthService` (Touch ID / system owner auth).
    public var customAuthHandler: ((BiometricAuthSurface, String, String, String) async -> BiometricAuthOutcome)? = nil
    public var onRequestPanelKeyForAuth: (() -> Void)?

    public var groups: [ClipGroup] = [] { didSet { dataGeneration &+= 1 } }
    public var allItems: [ClipItem] = [] {
        didSet {
            dataGeneration &+= 1
            if !pasteItemIssues.isEmpty {
                let existing = Set(allItems.map(\.id))
                pasteItemIssues = pasteItemIssues.filter { existing.contains($0.key) }
                pasteIssueOrder.removeAll { pasteItemIssues[$0] == nil }
                if pasteItemIssues.isEmpty && failureIsUnavailableItems { dismissPasteFailureNotice() }
            }
        }
    }
    /// Cached filtered items — only recomputed when data, search, group, or filter changes (zero cost on hover/click).
    public private(set) var filteredItems: [ClipItem] = []

    public var searchText: String = "" {
        didSet {
            if oldValue != searchText {
                rebuildFilteredItems(selectFirst: true)
            }
        }
    }
    public var selectedGroupId: UUID? = nil {
        didSet {
            if oldValue != selectedGroupId {
                rebuildFilteredItems(selectFirst: true)
            }
        }
    }
    public var contentFilter: ContentFilter = .all {
        didSet {
            if oldValue != contentFilter {
                rebuildFilteredItems(selectFirst: true)
            }
        }
    }
    public var timeFilter: TimeFilter = .all {
        didSet {
            if oldValue != timeFilter {
                rebuildFilteredItems(selectFirst: true)
            }
        }
    }
    public var sourceAppBundleIdFilter: String? = nil {
        didSet {
            if oldValue != sourceAppBundleIdFilter {
                rebuildFilteredItems(selectFirst: true)
            }
        }
    }
    public private(set) var searchMatchReasons: [UUID: SearchMatchReason] = [:]
    public var targetApplicationName: String? = nil
    public var isModalDialogActive: Bool = false

    public var hasActiveStructuredFilter: Bool {
        contentFilter != .all || timeFilter != .all || sourceAppBundleIdFilter != nil
    }

    public var availableSourceApps: [(bundleId: String, name: String, count: Int)] {
        var counts: [String: (name: String, count: Int)] = [:]
        for item in allItems {
            guard let bid = item.sourceAppBundleId, !bid.isEmpty,
                  let name = item.sourceAppName, !name.isEmpty else { continue }
            var entry = counts[bid] ?? (name: name, count: 0)
            entry.count += 1
            counts[bid] = entry
        }
        return counts
            .map { (bundleId: $0.key, name: $0.value.name, count: $0.value.count) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name < rhs.name
            }
            .prefix(8)
            .map { $0 }
    }

    public var activeFilterSummaryChip: String? {
        var parts: [String] = []
        if contentFilter != .all {
            switch contentFilter {
            case .text: parts.append("文本")
            case .image: parts.append("图片")
            case .linkAndFile: parts.append("链接/文件")
            case .titledOrPinned: parts.append("标题/置顶")
            case .all: break
            }
        }
        if let bid = sourceAppBundleIdFilter {
            let name = availableSourceApps.first(where: { $0.bundleId == bid })?.name
                ?? allItems.first(where: { $0.sourceAppBundleId == bid })?.sourceAppName
                ?? bid
            parts.append(name)
        }
        if timeFilter != .all {
            parts.append(timeFilter.label)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "·")
    }

    public func resetStructuredFilters() {
        let hadAny = hasActiveStructuredFilter
        contentFilter = .all
        timeFilter = .all
        sourceAppBundleIdFilter = nil
        if hadAny {
            rebuildFilteredItems(selectFirst: true)
        }
    }

    public struct BatchSelectionSummary: Equatable, Sendable {
        public let totalCount: Int
        public let textCount: Int
        public let imageCount: Int
        public let fileCount: Int
        public let unavailableCount: Int
        public let compositionText: String
        public let deliveryModeText: String
        public let targetLabel: String?
        public var hasTextItems: Bool { textCount > 0 }
    }

    public var batchSelectionSummary: BatchSelectionSummary {
        let items = orderedSelectedItems()
        let textTypes: Set<ClipContentType> = [.text, .rtf, .html, .url, .color]
        var textCount = 0
        var imageCount = 0
        var fileCount = 0
        var unavailableCount = 0
        for item in items {
            if pasteItemIssues[item.id] != nil { unavailableCount += 1 }
            if textTypes.contains(item.contentType) { textCount += 1 }
            else if item.contentType == .image { imageCount += 1 }
            else if item.contentType == .file { fileCount += 1 }
        }
        let nonZeroCategories = (textCount > 0 ? 1 : 0) + (imageCount > 0 ? 1 : 0) + (fileCount > 0 ? 1 : 0)
        let compositionText: String
        if nonZeroCategories <= 1 {
            if textCount > 0 { compositionText = "\(textCount) 段文本" }
            else if imageCount > 0 { compositionText = "\(imageCount) 张图片" }
            else if fileCount > 0 { compositionText = "\(fileCount) 条文件" }
            else { compositionText = "\(items.count) 项" }
        } else {
            var parts: [String] = []
            if textCount > 0 { parts.append("\(textCount) 文") }
            if imageCount > 0 { parts.append("\(imageCount) 图") }
            if fileCount > 0 { parts.append("\(fileCount) 文件") }
            compositionText = parts.joined(separator: " · ")
        }

        let deliveryModeText: String
        if imageCount == 0 && fileCount == 0 {
            deliveryModeText = "\(batchSeparator.shortTag)拼接"
        } else if textCount == 0 {
            deliveryModeText = "原文件批量"
        } else {
            deliveryModeText = "图文混合"
        }

        let target = targetApplicationName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return BatchSelectionSummary(
            totalCount: items.count,
            textCount: textCount,
            imageCount: imageCount,
            fileCount: fileCount,
            unavailableCount: unavailableCount,
            compositionText: compositionText,
            deliveryModeText: deliveryModeText,
            targetLabel: (target?.isEmpty == false) ? "→ \(target!)" : nil
        )
    }
    public var selectedItemId: UUID? = nil
    /// Only updated on keyboard navigation or fresh-open reset (never on mouse click, preventing scroll jumps).
    public var keyboardScrollTargetId: UUID? = nil
    public var scrollResetToken: Int = 0
    public var isSearchFocusedDesired: Bool = false
    public var searchFocusToken: Int = 0
    /// Ordered array of selected item IDs (preserves exact click / drag-sweep order).
    public var selectedItemIds: [UUID] = [] {
        didSet {
            rebuildSelectionLookup()
        }
    }
    public var selectionAnchorId: UUID? = nil

    public var batchPasteOrder: BatchPasteOrder = .selectionOrder {
        didSet {
            if oldValue != batchPasteOrder {
                rebuildSelectionLookup()
            }
        }
    }
    public var batchSeparator: BatchJoinSeparator = .newline
    public struct PanelSessionSnapshot: Equatable {
        public let searchText: String
        public let selectedGroupId: UUID?
        public let contentFilter: ContentFilter
        public let timeFilter: TimeFilter
        public let sourceAppBundleIdFilter: String?
        public let selectedItemIds: [UUID]
        public let selectedItemId: UUID?
        public let selectionAnchorId: UUID?
        public let batchPasteOrder: BatchPasteOrder
        public let batchSeparator: BatchJoinSeparator
    }

    public var pasteQueue: [ClipItem] = []
    public var pasteQueueProgress: String? {
        didSet {
            if oldValue != pasteQueueProgress {
                onPasteStatusChanged?(activePasteStatusSummary, isAutomaticPasteActive)
            }
        }
    }
    public var pasteQueueBadge: String?
    public private(set) var automaticPasteStatus: String?
    public private(set) var isAutomaticPasteActive = false
    public private(set) var pasteItemIssues: [UUID: PasteItemIssue] = [:]
    public private(set) var pasteFailureNotice: String?
    public private(set) var revealedPasteIssueID: UUID?
    public private(set) var pasteIssueRevealToken: UInt64 = 0
    @ObservationIgnored private var attemptedPasteIDs: Set<UUID> = []
    @ObservationIgnored private var pasteIssueOrder: [UUID] = []
    @ObservationIgnored private var failureIsUnavailableItems = false
    public var onPasteStatusChanged: ((String?, Bool) -> Void)?
    public var onClipboardNotice: ((ClipboardNotice) -> Void)?
    public var hotkeyRegistrationError: String?
    public private(set) var isFiltering = false
    @ObservationIgnored private var selectionPasteTask: Task<Void, Never>?
    @ObservationIgnored private var pasteStatusClearTask: Task<Void, Never>?
    public var onConfirmPasteQueue: (() -> Void)?
    public var onStopPasteQueue: (() -> Void)?

    public var activePasteStatusSummary: String? {
        if isAutomaticPasteActive { return automaticPasteStatus }
        return pasteQueueProgress ?? pasteFailureNotice ?? automaticPasteStatus
            ?? (pasteItemIssues.isEmpty ? nil : "\(pasteItemIssues.count) 项原始内容不可用，打开面板查看")
    }

    public var hasUnresolvedPasteIssue: Bool { pasteFailureNotice != nil || !pasteItemIssues.isEmpty }
    public var pasteFailureUnavailableCount: Int { failureIsUnavailableItems ? pasteItemIssues.count : 0 }

    public var canSelectAvailablePasteItems: Bool {
        let selected = orderedSelectedItems()
        return selected.contains { pasteItemIssues[$0.id] != nil } && selected.contains { pasteItemIssues[$0.id] == nil }
    }

    public func beginPasteAttempt(items: [ClipItem]) {
        attemptedPasteIDs = Set(items.map(\.id))
        pasteFailureNotice = nil
        failureIsUnavailableItems = false
    }

    private func resolveAttemptedPasteIssues() {
        clearPasteItemIssues(for: attemptedPasteIDs)
    }

    public func clearPasteItemIssues(for ids: Set<UUID>) {
        if !pasteItemIssues.isEmpty { pasteItemIssues = pasteItemIssues.filter { !ids.contains($0.key) } }
        pasteIssueOrder.removeAll { pasteItemIssues[$0] == nil }
        pasteFailureNotice = nil
        failureIsUnavailableItems = false
    }

    public func reportUnavailablePasteItems(_ issues: [PasteItemIssue], detail: String? = nil) {
        guard !issues.isEmpty else { return }
        var updated = pasteItemIssues
        for issue in issues { updated[issue.itemID] = issue }
        pasteItemIssues = updated
        let failedIDs = Set(issues.map(\.itemID))
        pasteIssueOrder = issues.map(\.itemID) + pasteIssueOrder.filter { !failedIDs.contains($0) && updated[$0] != nil }
        failureIsUnavailableItems = true
        reportPasteIssue(detail ?? "\(pasteItemIssues.count) 项原始内容不可用，本次未复制或粘贴")
    }

    public func dismissPasteFailureNotice() {
        pasteFailureNotice = nil
        if !isAutomaticPasteActive { automaticPasteStatus = nil }
        onPasteStatusChanged?(activePasteStatusSummary, isAutomaticPasteActive)
    }

    public func selectAvailablePasteItems() {
        let available = orderedSelectedItems().filter { pasteItemIssues[$0.id] == nil }
        guard !available.isEmpty else { return }
        selectedItemIds = available.map(\.id)
        selectedItemId = selectedItemIds.first
        selectionAnchorId = selectedItemId
        // This only changes selection; it never starts another paste or deletes records.
    }

    public func revealNextUnavailablePasteItem() {
        let ordered = pasteIssueOrder.filter { pasteItemIssues[$0] != nil }
        guard !ordered.isEmpty else { return }
        let nextIndex = revealedPasteIssueID.flatMap { ordered.firstIndex(of: $0) }.map { ($0 + 1) % ordered.count } ?? 0
        let id = ordered[nextIndex]
        guard let item = allItems.first(where: { $0.id == id }) else { return }
        if !filteredItems.contains(where: { $0.id == id }) {
            let oldSelection = selectedItemIds
            let oldPrimary = selectedItemId
            searchText = ""
            contentFilter = .all
            timeFilter = .all
            sourceAppBundleIdFilter = nil
            selectedGroupId = item.isInHistory ? nil : item.groupId
            let visible = Set(filteredItems.map(\.id))
            selectedItemIds = oldSelection.filter { visible.contains($0) }
            selectedItemId = oldPrimary.flatMap { visible.contains($0) ? $0 : nil } ?? selectedItemIds.first
            selectionAnchorId = selectedItemId
        }
        revealedPasteIssueID = id
        pasteIssueRevealToken &+= 1
    }
    public var recentlyDeletedItems: [ClipItem] = []
    public var recentlyHiddenHistoryIds: [UUID] = []
    public var canUndoLastDelete: Bool {
        !recentlyDeletedItems.isEmpty || !recentlyHiddenHistoryIds.isEmpty
    }

    public var isWindowPinned: Bool = false {
        didSet {
            if oldValue != isWindowPinned {
                onWindowPinnedChanged?(isWindowPinned)
            }
        }
    }
    public var isPreviewOpen: Bool = false
    public var isMonitoringPaused: Bool = false {
        didSet { monitor.isPaused = isMonitoringPaused }
    }

    public var statusToast: String? = nil
    public var showUndoInToast: Bool = false
    public var lastSyncSummary: SyncSummary? = nil
    public var isSyncing: Bool = false
    public private(set) var syncedItemIds: Set<UUID> = []
    public private(set) var syncStatusToken: UInt64 = 0

    public func cloudState(for id: UUID) -> CloudItemState? {
        _ = syncStatusToken
        return settings.iCloudSyncEnabled ? syncEngine.itemState(id) : nil
    }

    public func cloudSyncError(for id: UUID) -> String? {
        _ = syncStatusToken
        return settings.iCloudSyncEnabled ? syncEngine.itemError(id) : nil
    }

    public var cloudSyncIssues: [CloudSyncIssue] {
        _ = syncStatusToken
        return settings.iCloudSyncEnabled ? syncEngine.syncIssues() : []
    }

    public func isItemSyncedToiCloud(_ id: UUID) -> Bool {
        settings.iCloudSyncEnabled && syncEngine.itemState(id) == .uploaded
    }

    public var editingTitleItemId: UUID? = nil
    public var editingContentItemId: UUID? = nil
    public var inspectingItemId: UUID? = nil
    public var movingGroupItemId: UUID? = nil
    public var translatingItemId: UUID? = nil {
        didSet {
            if oldValue != translatingItemId {
                onNotchTranslationChanged?()
            }
        }
    }
    public var showBatchSelectionPopover: Bool = false
    public var showGroupPickerPopover: Bool = false
    public var showQuickSlotDial: Bool = false {
        didSet {
            if oldValue != showQuickSlotDial {
                onNotchQuickSlotDialChanged?()
            }
        }
    }
    public var isNotchIslandAvailable: Bool = false
    public var requestNewSnippetPopover: Bool = false
    public var isCapturePaused: Bool = false
    public var capturePauseResumeDate: Date? = nil
    public var isExtractingOCRItemId: UUID? = nil

    public var onRequestBatchPasteClose: (([ClipItem], BatchJoinSeparator, Bool, Bool) -> Void)?
    public var onRequestZipPasteClose: ((ClipItem) -> Void)?
    public var onRequestSingleStepPaste: ((ClipFollowUpStep) -> Void)?
    public var zippingItemId: UUID? = nil
    public var onStartPasteQueue: (([ClipItem]) -> Void)?
    public var onPinImage: ((ClipItem) -> Void)?
    public var onShareItem: ((ClipItem) -> Void)?
    public var onTogglePreview: (() -> Void)?
    public var onOpenInSystemPreview: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onWindowPinnedChanged: ((Bool) -> Void)?
    public var onPauseStateChanged: ((Bool, Date?) -> Void)?
    public var onNotchTranslationChanged: (() -> Void)?
    public var onNotchQuickSlotDialChanged: (() -> Void)?

    @ObservationIgnored private let asynchronousUI: Bool
    @ObservationIgnored private var dataGeneration: UInt64 = 0
    @ObservationIgnored private var filterGeneration: UInt64 = 0
    @ObservationIgnored private var reloadGeneration: UInt64 = 0
    @ObservationIgnored private var filterTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    public private(set) var assetRefreshToken: UInt64 = 0
    private var syncTimer: Timer?
    private let syncGate = SyncWorkGate()
    private let syncQueue = DispatchQueue(
        label: "com.aibinzhang.ClipKitPaste.icloud",
        qos: .utility,
        autoreleaseFrequency: .workItem
    )
    private var lastAssetPrune = Date.distantPast
    private let databaseQueue = DispatchQueue(label: "com.aibinzhang.ClipKitPaste.database", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let appIconCache = NSCache<NSString, NSImage>()
    private var missingBundleIds = Set<String>()
    @ObservationIgnored private var selectedItemIdSet = Set<UUID>()
    @ObservationIgnored private var selectionBadgeMap: [UUID: Int] = [:]

    public init(
        store: SQLiteStore,
        assetStore: AssetStore,
        settings: AppSettings = .shared,
        syncRootURL: URL? = nil,
        asynchronousUI: Bool = false
    ) {
        self.asynchronousUI = asynchronousUI
        self.store = store
        self.assetStore = assetStore
        self.settings = settings
        self.monitor = ClipboardMonitor(assetStore: assetStore, settings: settings)
        self.pasteService = PasteService(assetStore: assetStore)
        self.purgeScheduler = AutoPurgeScheduler(store: store, assetStore: assetStore)
        self.syncEngine = iCloudDriveSyncEngine(rootURL: syncRootURL, store: store, assetStore: assetStore)
        self.authService = BiometricAuthService()

        appIconCache.countLimit = 32
        appIconCache.totalCostLimit = 1 * 1024 * 1024

        reloadFromDisk()
        wireServices()
    }

    isolated deinit {
        filterTask?.cancel(); reloadTask?.cancel(); selectionPasteTask?.cancel(); pasteStatusClearTask?.cancel()
        syncGate.invalidate(); syncEngine.cancelPendingWork()
        syncTimer?.invalidate()
        monitor.stop(); purgeScheduler.stop()
    }

    public func releaseUICaches() {
        assetStore.clearMemoryCaches()
    }

    private func enqueueSyncWork(_ work: @escaping @Sendable () -> Void) {
        let gate = syncGate
        let generation = gate.generation
        syncQueue.async {
            guard gate.generation == generation else { return }
            autoreleasepool {
                work()
            }
        }
    }

    public func updateSyncSchedule() {
        syncTimer?.invalidate()
        syncTimer = nil
        guard settings.iCloudSyncEnabled else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.settings.iCloudSyncEnabled {
                    self.updateSyncSchedule()
                    return
                }
                self.triggerSyncNow(silent: true)
            }
        }
        t.tolerance = 5.0
        syncTimer = t
    }

    public func cancelPendingSelectionActions() {
        selectionPasteTask?.cancel()
        selectionPasteTask = nil
    }

    public func clearAutomaticPasteStatus() {
        pasteStatusClearTask?.cancel()
        pasteStatusClearTask = nil
        automaticPasteStatus = nil
        isAutomaticPasteActive = false
        onPasteStatusChanged?(activePasteStatusSummary, false)
    }

    private func scheduleAutomaticPasteStatusClear(after delay: Duration, matching expected: String) {
        pasteStatusClearTask?.cancel()
        pasteStatusClearTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !self.isAutomaticPasteActive, self.automaticPasteStatus == expected else { return }
            self.automaticPasteStatus = nil
            self.onPasteStatusChanged?(self.activePasteStatusSummary, false)
        }
    }

    public func reportPasteIssue(_ detail: String, notify: Bool = true) {
        pasteStatusClearTask?.cancel()
        automaticPasteStatus = detail
        isAutomaticPasteActive = false
        pasteFailureNotice = detail
        statusToast = nil
        onPasteStatusChanged?(activePasteStatusSummary, false)
        if notify { onClipboardNotice?(ClipboardNotice(kind: .pasteError, detail: detail)) }
    }

    public func stopPasteOperations() {
        cancelPendingSelectionActions()
        pasteService.cancelPendingPaste()
        onStopPasteQueue?()
    }

    private func wireServices() {
        pasteService.onBatchStateChange = { [weak self] state in
            guard let self else { return }
            self.pasteStatusClearTask?.cancel()
            switch state {
            case .preparing(let count):
                self.pasteFailureNotice = nil
                self.automaticPasteStatus = "正在准备 \(count) 项"
                self.isAutomaticPasteActive = true
            case .ready(let count):
                self.resolveAttemptedPasteIssues()
                self.automaticPasteStatus = "已准备 \(count) 项，正在提交粘贴"
                self.isAutomaticPasteActive = true
            case .submitted(let count, let attachments):
                self.resolveAttemptedPasteIssues()
                let msg = "已粘贴 \(count) 项\(attachments ? "图文/附件" : "文本")"
                self.automaticPasteStatus = msg
                self.isAutomaticPasteActive = false
                let targetName = NSWorkspace.shared.frontmostApplication
                    .flatMap { $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0.localizedName }
                    .flatMap { $0.isEmpty ? nil : $0 }
                let detail = targetName.map { "已写入 \($0)" } ?? "已写入当前应用"
                self.onClipboardNotice?(ClipboardNotice(kind: .pasteSuccess, count: count, detail: detail))
                self.scheduleAutomaticPasteStatusClear(after: .seconds(4), matching: msg)
            case .copied(let count, _):
                self.resolveAttemptedPasteIssues()
                let msg = count > 1 ? "已复制完整 \(count) 项，可按 ⌘V 粘贴" : "已复制到剪贴板，可按 ⌘V 粘贴"
                self.automaticPasteStatus = msg
                self.isAutomaticPasteActive = false
                self.onClipboardNotice?(ClipboardNotice(kind: .copySuccess, count: count, detail: "可在目标应用粘贴"))
                self.showToast(msg)
                self.scheduleAutomaticPasteStatusClear(after: .seconds(4), matching: msg)
            case .failed(let detail):
                self.failureIsUnavailableItems = false
                self.reportPasteIssue(detail)
            case .unavailable(let issues):
                self.reportUnavailablePasteItems(issues)
            case .validated(let ids):
                self.clearPasteItemIssues(for: Set(ids))
                self.automaticPasteStatus = nil
            case .cancelled:
                let msg = "已停止粘贴操作"
                self.automaticPasteStatus = msg
                self.isAutomaticPasteActive = false
                self.showToast(msg)
                self.scheduleAutomaticPasteStatusClear(after: .seconds(4), matching: msg)
            }
            self.onPasteStatusChanged?(self.activePasteStatusSummary, self.isAutomaticPasteActive)
        }

        monitor.onCaptured = { [weak self] item in
            guard let self else { return }
            self.handleCapturedItem(item)
        }
        monitor.onPauseStateChanged = { [weak self] paused, resumeDate in
            guard let self else { return }
            self.isCapturePaused = paused
            self.capturePauseResumeDate = resumeDate
            if self.isMonitoringPaused != paused {
                self.isMonitoringPaused = paused
            }
            self.onPauseStateChanged?(paused, resumeDate)
        }
        monitor.start()

        purgeScheduler.start(
            optionProvider: { [weak self] in self?.settings.autoPurgeOption ?? .sevenDays },
            maxCountProvider: { [weak self] in
                guard let maxCount = self?.settings.maxTemporaryItems, maxCount > 0 else { return nil }
                return maxCount
            },
            protectedAssetsProvider: { [weak self] in
                guard let self else { return ([], []) }
                return self.undoProtectedAssets()
            },
            onPurged: { [weak self] deletedIds in
                guard let self else { return }
                if !deletedIds.isEmpty && self.settings.iCloudSyncEnabled && self.settings.syncScope == .allHistoryAndGroups {
                    self.enqueueCloudDeletions(entityIds: deletedIds, kind: "item")
                }
                self.reloadFromDisk()
            }
        )

        settings.onSyncConfigChanged = { [weak self] in
            guard let self else { return }
            self.syncGate.invalidate()
            self.syncEngine.cancelPendingWork()
            self.isSyncing = false
            self.updateSyncSchedule()
            if self.settings.iCloudSyncEnabled {
                self.triggerSyncNow(silent: true)
            } else {
                self.syncedItemIds = []
            }
        }

        if settings.iCloudSyncEnabled {
            triggerSyncNow(silent: true)
            updateSyncSchedule()
        }
    }

    private func undoProtectedAssets() -> (shas: Set<String>, richFiles: Set<String>) {
        var shas = Set<String>()
        var rich = Set<String>()
        for item in recentlyDeletedItems {
            if let sha = item.assetSha256, !sha.isEmpty { shas.insert(sha) }
            if let rf = item.richDataFilename, !rf.isEmpty { rich.insert(rf) }
        }
        return (shas, rich)
    }

    private func pruneAssetsPreservingUndo(force: Bool = true) {
        if !force && Date().timeIntervalSince(lastAssetPrune) < 60 { return }
        lastAssetPrune = Date()
        let store = self.store
        let assets = assetStore
        let protected = undoProtectedAssets()
        let protectedFiles = Set(recentlyDeletedItems.map(\.id))
        let work: @Sendable () -> Void = {
            let refs = store.referencedAssets()
            assets.pruneOrphanAssets(referencedShas: refs.shas, referencedRichFiles: refs.richFiles, protectedShas: protected.shas, protectedRichFiles: protected.richFiles)
            assets.pruneFileCopies(keeping: store.allItemIds().union(protectedFiles))
        }
        if asynchronousUI { databaseQueue.async(execute: work) } else { work() }
    }

    private func enqueueCloudGroupPush(_ group: ClipGroup) {
        guard settings.iCloudSyncEnabled else { return }
        let engine = syncEngine
        let devId = settings.deviceId
        enqueueSyncWork {
            engine.pushGroup(group, deviceId: devId)
        }
    }

    private func enqueueCloudItemPush(_ item: ClipItem) {
        guard settings.iCloudSyncEnabled else { return }
        let engine = syncEngine
        let limits = settings.fileSyncLimits
        let scope = settings.syncScope
        let maxMB = settings.maxSyncImageMB
        let devId = settings.deviceId
        enqueueSyncWork { [weak self] in
            engine.setFileSyncLimits(limits)
            if engine.pushItem(item, scope: scope, maxImageMB: maxMB, deviceId: devId) {
                let ids = engine.syncedItemIds()
                DispatchQueue.main.async {
                    guard let self, self.settings.iCloudSyncEnabled else { return }
                    self.syncedItemIds = ids
                    self.syncStatusToken &+= 1
                }
            }
        }
    }

    private func enqueueCloudDeletions(entityIds: [UUID], kind: String) {
        guard settings.iCloudSyncEnabled, !entityIds.isEmpty else { return }
        let engine = syncEngine
        let devId = settings.deviceId
        enqueueSyncWork { [weak self] in
            for id in entityIds {
                engine.recordDeletion(entityId: id, kind: kind, deviceId: devId)
            }
            if kind == "item" {
                let ids = engine.syncedItemIds()
                DispatchQueue.main.async {
                    guard let self, self.settings.iCloudSyncEnabled else { return }
                    self.syncedItemIds = ids
                }
            }
        }
    }

    private func enqueueCloudItemRetract(_ itemId: UUID) {
        guard settings.iCloudSyncEnabled else { return }
        let engine = syncEngine
        enqueueSyncWork { [weak self] in
            engine.retractItemFromCloud(itemId: itemId)
            let ids = engine.syncedItemIds()
            DispatchQueue.main.async {
                guard let self, self.settings.iCloudSyncEnabled else { return }
                self.syncedItemIds = ids
            }
        }
    }

    /// Fast in-memory mutation helpers avoiding full SQLite table re-decodes on routine CRUD.
    func applyLocalItemUpsert(_ item: ClipItem) {
        if let idx = allItems.firstIndex(where: { $0.id == item.id }) {
            allItems[idx] = item
        } else {
            allItems.append(item)
        }
        allItems.sort { $0.lastCopiedAt > $1.lastCopiedAt }
        rebuildFilteredItems()
    }

    private func applyLocalItemDeletions(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        allItems.removeAll { ids.contains($0.id) }
        pruneQuickSlotBindings(for: ids)
        rebuildFilteredItems()
    }

    private func pruneQuickSlotBindings(for deletedIds: Set<UUID>) {
        guard !deletedIds.isEmpty, !settings.quickSlotBindings.isEmpty else { return }
        let filtered = settings.quickSlotBindings.filter { !deletedIds.contains($0.value) }
        if filtered.count != settings.quickSlotBindings.count {
            settings.quickSlotBindings = filtered
        }
    }

    private func applyLocalGroupUpsert(_ group: ClipGroup) {
        if let idx = groups.firstIndex(where: { $0.id == group.id }) {
            groups[idx] = group
        } else {
            groups.append(group)
        }
        groups.sort {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.createdAt < $1.createdAt
        }
        rebuildFilteredItems()
    }

    public func reloadFromDisk() {
        if asynchronousUI {
            reloadGeneration &+= 1
            let token = reloadGeneration
            let dataToken = dataGeneration
            let store = store
            reloadTask?.cancel()
            reloadTask = Task { @MainActor [weak self] in
                let snapshot = await Task.detached(priority: .utility) { try? store.readSnapshot() }.value
                guard let self, !Task.isCancelled, self.reloadGeneration == token, let snapshot else { return }
                guard self.dataGeneration == dataToken else { self.reloadFromDisk(); return }
                self.groups = snapshot.groups
                self.allItems = snapshot.items
                self.syncedItemIds = self.settings.iCloudSyncEnabled ? self.syncEngine.syncedItemIds() : []
                self.assetRefreshToken &+= 1
                self.rebuildFilteredItems()
            }
        } else {
            groups = store.fetchGroups()
            allItems = store.fetchAllItems()
            syncedItemIds = settings.iCloudSyncEnabled ? syncEngine.syncedItemIds() : []
            assetRefreshToken &+= 1
            rebuildFilteredItems()
        }
    }

    public func rebuildFilteredItems(selectFirst: Bool = false) {
        filterGeneration &+= 1
        let token = filterGeneration
        filterTask?.cancel()
        cancelPendingSelectionActions()
        if selectFirst {
            selectedItemId = nil; selectedItemIds = []; selectionAnchorId = nil
        }
        if asynchronousUI && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            isFiltering = true
            let items = allItems, groups = groups, group = selectedGroupId, filter = contentFilter, query = searchText
            let sourceApp = sourceAppBundleIdFilter, time = timeFilter
            filterTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
                let worker = Task.detached(priority: .userInitiated) {
                    ClipFilterEngine.filterDetailed(
                        items: items,
                        groups: groups,
                        selectedGroupId: group,
                        filter: filter,
                        query: query,
                        sourceAppBundleId: sourceApp,
                        timeFilter: time
                    )
                }
                let detailed = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard let self, !Task.isCancelled, self.filterGeneration == token else { return }
                self.filteredItems = detailed.items
                self.searchMatchReasons = detailed.matchReasons
                self.isFiltering = false
                self.finishFiltering(selectFirst: selectFirst)
            }
            return
        }
        isFiltering = false
        let detailed = ClipFilterEngine.filterDetailed(
            items: allItems,
            groups: groups,
            selectedGroupId: selectedGroupId,
            filter: contentFilter,
            query: searchText,
            sourceAppBundleId: sourceAppBundleIdFilter,
            timeFilter: timeFilter
        )
        filteredItems = detailed.items
        searchMatchReasons = detailed.matchReasons
        finishFiltering(selectFirst: selectFirst)
    }

    private func finishFiltering(selectFirst: Bool) {
        if selectFirst {
            if let first = filteredItems.first {
                selectedItemId = first.id
                selectionAnchorId = first.id
                selectedItemIds = [first.id]
                keyboardScrollTargetId = first.id
            } else {
                selectedItemId = nil
                selectionAnchorId = nil
                selectedItemIds = []
                keyboardScrollTargetId = nil
            }
            scrollResetToken &+= 1
        } else {
            reconcileSelection()
        }
        rebuildSelectionLookup()
    }

    private func rebuildSelectionLookup() {
        selectedItemIdSet = Set(selectedItemIds)
        guard selectedItemIds.count >= 2 else {
            if !selectionBadgeMap.isEmpty { selectionBadgeMap.removeAll(keepingCapacity: true) }
            return
        }
        let ordered = orderedSelectedItems()
        var map: [UUID: Int] = [:]
        map.reserveCapacity(ordered.count)
        for (idx, item) in ordered.enumerated() {
            map[item.id] = idx + 1
        }
        selectionBadgeMap = map
    }

    public func captureSessionSnapshot() -> PanelSessionSnapshot {
        PanelSessionSnapshot(
            searchText: searchText,
            selectedGroupId: selectedGroupId,
            contentFilter: contentFilter,
            timeFilter: timeFilter,
            sourceAppBundleIdFilter: sourceAppBundleIdFilter,
            selectedItemIds: selectedItemIds,
            selectedItemId: selectedItemId,
            selectionAnchorId: selectionAnchorId,
            batchPasteOrder: batchPasteOrder,
            batchSeparator: batchSeparator
        )
    }

    public func restoreSessionSnapshot(_ snapshot: PanelSessionSnapshot) {
        cancelPendingSelectionActions()
        filterTask?.cancel()
        filterGeneration &+= 1
        isFiltering = false
        editingTitleItemId = nil
        editingContentItemId = nil
        inspectingItemId = nil
        movingGroupItemId = nil
        translatingItemId = nil
        showBatchSelectionPopover = false
        showGroupPickerPopover = false
        showQuickSlotDial = false
        batchPasteOrder = snapshot.batchPasteOrder
        batchSeparator = snapshot.batchSeparator
        if searchText != snapshot.searchText { searchText = snapshot.searchText }
        if selectedGroupId != snapshot.selectedGroupId { selectedGroupId = snapshot.selectedGroupId }
        if contentFilter != snapshot.contentFilter { contentFilter = snapshot.contentFilter }
        if timeFilter != snapshot.timeFilter { timeFilter = snapshot.timeFilter }
        if sourceAppBundleIdFilter != snapshot.sourceAppBundleIdFilter { sourceAppBundleIdFilter = snapshot.sourceAppBundleIdFilter }
        // Cancel any async search kicked off by the property setters above and compute synchronously.
        filterTask?.cancel()
        filterGeneration &+= 1
        isFiltering = false
        let detailed = ClipFilterEngine.filterDetailed(
            items: allItems,
            groups: groups,
            selectedGroupId: selectedGroupId,
            filter: contentFilter,
            query: searchText,
            sourceAppBundleId: sourceAppBundleIdFilter,
            timeFilter: timeFilter
        )
        filteredItems = detailed.items
        searchMatchReasons = detailed.matchReasons
        selectedItemIds = snapshot.selectedItemIds
        selectedItemId = snapshot.selectedItemId
        selectionAnchorId = snapshot.selectionAnchorId
        reconcileSelection()
        rebuildSelectionLookup()
        keyboardScrollTargetId = selectedItemId
        isSearchFocusedDesired = true
        searchFocusToken &+= 1
    }

    /// Resets search, group tab, type/time/app filters, popovers, and multi-select state back to clean initial state on close/open.
    public func resetToCleanInitialState() {
        cancelPendingSelectionActions()
        editingTitleItemId = nil
        editingContentItemId = nil
        inspectingItemId = nil
        movingGroupItemId = nil
        translatingItemId = nil
        showBatchSelectionPopover = false
        showGroupPickerPopover = false
        showQuickSlotDial = false
        batchPasteOrder = .selectionOrder
        let needsRebuild = !searchText.isEmpty || selectedGroupId != nil || hasActiveStructuredFilter
        searchText = ""
        selectedGroupId = nil
        contentFilter = .all
        timeFilter = .all
        sourceAppBundleIdFilter = nil
        searchMatchReasons = [:]
        if needsRebuild {
            rebuildFilteredItems()
        }
        if let first = filteredItems.first {
            selectedItemId = first.id
            selectionAnchorId = first.id
            selectedItemIds = [first.id]
            keyboardScrollTargetId = first.id
        } else {
            selectedItemId = nil
            selectionAnchorId = nil
            selectedItemIds = []
            keyboardScrollTargetId = nil
        }
        scrollResetToken &+= 1
        isSearchFocusedDesired = true
        searchFocusToken &+= 1
    }

    public var isMultiSelecting: Bool {
        selectedItemIds.count >= 2
    }

    public var isAllVisibleSelected: Bool {
        let visible = filteredItems
        guard !visible.isEmpty else { return false }
        let selectedSet = Set(selectedItemIds)
        return visible.allSatisfy { selectedSet.contains($0.id) }
    }

    public var selectedItem: ClipItem? {
        if isFiltering && selectedItemId == nil { return nil }
        guard let selectedItemId else { return filteredItems.first }
        return filteredItems.first(where: { $0.id == selectedItemId }) ?? filteredItems.first
    }

    public func isItemSelected(_ id: UUID) -> Bool {
        if selectedItemIdSet.isEmpty {
            return selectedItem?.id == id
        }
        return selectedItemIdSet.contains(id)
    }

    /// Returns items to paste in the exact user-chosen order (`.selectionOrder` or `.pageOrder`).
    public func orderedSelectedItems() -> [ClipItem] {
        let visible = filteredItems
        guard !visible.isEmpty else { return [] }
        let visibleMap = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })

        let effectiveIds: [UUID]
        if selectedItemIds.isEmpty {
            if let primary = selectedItem {
                effectiveIds = [primary.id]
            } else {
                effectiveIds = []
            }
        } else {
            effectiveIds = selectedItemIds.filter { visibleMap[$0] != nil }
        }

        switch batchPasteOrder {
        case .selectionOrder:
            return effectiveIds.compactMap { visibleMap[$0] }
        case .pageOrder:
            let set = Set(effectiveIds)
            return visible.filter { set.contains($0.id) }
        }
    }

    /// Returns 1-based paste sequence number for badge display when >= 2 items are selected.
    public func selectionOrderBadge(for itemId: UUID) -> Int? {
        guard selectedItemIds.count >= 2 else { return nil }
        return selectionBadgeMap[itemId]
    }

    public func reconcileSelection() {
        let current = filteredItems
        let validSet = Set(current.map(\.id))
        selectedItemIds = selectedItemIds.filter { validSet.contains($0) }

        if let selectedItemId, validSet.contains(selectedItemId) {
            if selectedItemIds.isEmpty {
                selectedItemIds = [selectedItemId]
            }
            return
        }
        if let first = current.first {
            selectedItemId = first.id
            selectionAnchorId = first.id
            if selectedItemIds.isEmpty {
                selectedItemIds = [first.id]
            }
        } else {
            selectedItemId = nil
            selectionAnchorId = nil
            selectedItemIds = []
        }
    }

    public func selectSingle(_ id: UUID) {
        selectedItemId = id
        selectionAnchorId = id
        selectedItemIds = [id]
    }

    public func toggleSelection(_ id: UUID) {
        if let idx = selectedItemIds.firstIndex(of: id) {
            selectedItemIds.remove(at: idx)
            if selectedItemId == id {
                selectedItemId = selectedItemIds.last ?? filteredItems.first?.id
            }
            if selectedItemIds.isEmpty, let fallback = selectedItemId {
                selectedItemIds = [fallback]
            }
        } else {
            selectedItemIds.append(id)
            selectedItemId = id
            selectionAnchorId = id
        }
        HapticService.alignment()
    }

    public func selectRange(to targetId: UUID) {
        let list = filteredItems
        guard let targetIdx = list.firstIndex(where: { $0.id == targetId }) else { return }
        let anchor = selectionAnchorId ?? selectedItemId ?? list.first?.id
        guard let anchor, let anchorIdx = list.firstIndex(where: { $0.id == anchor }) else {
            selectSingle(targetId)
            return
        }
        let rangeIds: [UUID]
        if anchorIdx <= targetIdx {
            rangeIds = list[anchorIdx...targetIdx].map(\.id)
        } else {
            rangeIds = list[targetIdx...anchorIdx].reversed().map(\.id)
        }
        selectedItemIds = rangeIds
        selectedItemId = targetId
        HapticService.alignment()
    }

    /// Applies drag-sweep selection in the exact chronological order cards were swept over.
    public func applyDragSweepSelection(orderedIds: [UUID], additive: Bool) {
        guard !orderedIds.isEmpty else { return }
        if additive {
            for id in orderedIds where !selectedItemIds.contains(id) {
                selectedItemIds.append(id)
            }
        } else {
            selectedItemIds = orderedIds
        }
        selectedItemId = orderedIds.last
        selectionAnchorId = orderedIds.first
    }

    public func selectAllVisible() {
        let visibleIds = filteredItems.map(\.id)
        guard !visibleIds.isEmpty else { return }
        selectedItemIds = visibleIds
        selectedItemId = visibleIds.first
        selectionAnchorId = visibleIds.first
        HapticService.levelChange()
    }

    public func deselectToSingle() {
        if let primary = selectedItem {
            selectSingle(primary.id)
        } else {
            selectedItemIds = []
            selectedItemId = nil
        }
        HapticService.alignment()
    }

    public func toggleBatchPasteOrder() {
        batchPasteOrder = (batchPasteOrder == .selectionOrder) ? .pageOrder : .selectionOrder
        HapticService.alignment()
    }

    /// Reorders a selected item within `selectedItemIds` and switches batch order to `.selectionOrder`.
    public func moveSelectedOrderItem(from sourceIndex: Int, delta: Int) {
        if batchPasteOrder != .selectionOrder {
            selectedItemIds = orderedSelectedItems().map(\.id)
            batchPasteOrder = .selectionOrder
        }
        let targetIndex = sourceIndex + delta
        guard selectedItemIds.indices.contains(sourceIndex),
              selectedItemIds.indices.contains(targetIndex),
              sourceIndex != targetIndex else { return }
        let moving = selectedItemIds.remove(at: sourceIndex)
        selectedItemIds.insert(moving, at: targetIndex)
        HapticService.alignment()
    }

    public func moveSelection(delta: Int, extendSelection: Bool = false) {
        let list = filteredItems
        guard !list.isEmpty else {
            selectedItemId = nil
            selectedItemIds = []
            return
        }
        guard let currentId = selectedItemId, let idx = list.firstIndex(where: { $0.id == currentId }) else {
            if let first = list.first { selectSingle(first.id) }
            return
        }
        let next = min(max(idx + delta, 0), list.count - 1)
        let targetId = list[next].id
        if extendSelection {
            selectRange(to: targetId)
        } else {
            selectSingle(targetId)
            if next != idx {
                HapticService.alignment()
            }
        }
        keyboardScrollTargetId = targetId
    }

    public func group(for id: UUID?) -> ClipGroup? {
        guard let id else { return nil }
        return groups.first(where: { $0.id == id })
    }

    // MARK: - Capture & CRUD

    private func handleCapturedItem(_ rawItem: ClipItem) {
        if asynchronousUI {
            let store = self.store
            databaseQueue.async { [weak self] in
                let result = Result { try store.insertOrBumpItem(rawItem) }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    switch result {
                    case .success(let saved): self.finishCapturedItem(saved)
                    case .failure: self.showToast("保存剪贴板条目失败")
                    }
                }
            }
            return
        }
        do {
            let saved = try store.insertOrBumpItem(rawItem)
            finishCapturedItem(saved)
        } catch { showToast("保存剪贴板条目失败") }
    }

    private func finishCapturedItem(_ saved: ClipItem) {
        applyLocalItemUpsert(saved)
        onClipboardNotice?(ClipboardNotice(kind: .copySuccess, detail: "已存入剪贴历史"))

        if settings.playCopySound {
            SoundService.shared.playCopySuccess(styleRaw: settings.copySoundStyle)
        }

        if settings.iCloudSyncEnabled && (saved.groupId != nil || settings.syncScope == .allHistoryAndGroups) {
            enqueueCloudItemPush(saved)
        }

        let alreadyHasOCR = !(saved.ocrText?.isEmpty ?? true)
        if settings.enableOCR, !alreadyHasOCR, saved.contentType == .image, let sha = saved.assetSha256 {
            let imageURL = assetStore.assetURL(sha256: sha, ext: saved.assetExt ?? "png")
            let itemId = saved.id
            Task {
                let recognized = await VisionOCRService.recognizeText(fromImageAt: imageURL)
                guard !recognized.isEmpty else { return }
                let store = self.store
                let saved = await Task.detached(priority: .utility) { () -> ClipItem? in
                    try? store.updateOCR(itemId: itemId, ocrText: recognized)
                    return store.item(id: itemId)
                }.value
                await MainActor.run {
                    if let saved {
                        self.applyLocalItemUpsert(saved)
                        self.enqueueCloudItemPush(saved)
                    }
                }
            }
        }
        pruneAssetsPreservingUndo(force: false)
    }

    @discardableResult
    public func createGroup(name: String, icon: String = "folder.fill", colorHex: String = "#007AFF") -> ClipGroup? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let order = (groups.map(\.sortOrder).max() ?? -1) + 1
        let group = ClipGroup(name: clean, icon: icon, colorHex: colorHex, sortOrder: order)
        do {
            try store.upsertGroup(group)
        } catch {
            showToast("创建分组失败")
            return nil
        }
        enqueueCloudGroupPush(group)
        applyLocalGroupUpsert(group)
        selectedGroupId = group.id
        return group
    }

    public func updateGroup(_ group: ClipGroup) {
        var updated = group
        let idx = PinyinFuzzySearchEngine.buildIndex(for: group.name)
        updated.namePinyinFull = idx.full
        updated.namePinyinInitials = idx.initials
        updated.updatedAt = ClipTimestamp.nowMs()
        do {
            updated = try store.updateGroupFields(updated)
        } catch {
            showToast("更新分组失败")
            return
        }
        enqueueCloudGroupPush(updated)
        applyLocalGroupUpsert(updated)
    }

    public func deleteGroup(id: UUID, surface: BiometricAuthSurface = .mainPanel) {
        guard let target = group(for: id) else { return }
        let itemCount = allItems.filter { $0.groupId == id }.count
        let detail = itemCount > 0 ? "将删除分组「\(target.name)」，其中 \(itemCount) 条记录会移回历史记录。" : "将删除分组「\(target.name)」。"
        Task { @MainActor in
            let outcome = await authorizePermanentAction(
                surface: surface,
                verb: "删除分组",
                detail: detail,
                reason: "验证触控 ID 以删除分组「\(target.name)」"
            )
            guard outcome == .authenticated else { return }
            if self.selectedGroupId == id { self.selectedGroupId = nil }
            do {
                try self.store.deleteGroup(id: id)
            } catch {
                self.showToast("删除分组失败")
                return
            }
            self.enqueueCloudDeletions(entityIds: [id], kind: "group")
            self.groups.removeAll { $0.id == id }
            let now = ClipTimestamp.nowMs()
            for i in self.allItems.indices where self.allItems[i].groupId == id {
                self.allItems[i].groupId = nil
                self.allItems[i].isInHistory = true
                self.allItems[i].updatedAt = now
            }
            self.rebuildFilteredItems()
            self.showToast("已删除分组「\(target.name)」")
        }
    }

    public func createManualSnippet(
        title: String,
        text: String,
        inGroupId groupId: UUID?,
        followUpSteps: [ClipFollowUpStep] = []
    ) {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedSteps = Self.normalizedFollowUpSteps(followUpSteps)
        let item = ClipItem(
            groupId: groupId,
            title: cleanTitle.isEmpty ? nil : cleanTitle,
            contentType: .text,
            plainText: cleanText,
            contentHash: AssetStore.sha256Hex(of: "manual:\(UUID().uuidString):\(cleanText)"),
            sourceAppBundleId: "com.aibinzhang.ClipKitPaste",
            sourceAppName: "ClipKit Paste",
            byteSize: cleanText.utf8.count,
            followUpSteps: cleanedSteps
        )
        do {
            try store.upsertItem(item)
        } catch {
            showToast("创建内容失败")
            return
        }
        enqueueCloudItemPush(item)
        applyLocalItemUpsert(item)
        selectedItemId = item.id
    }

    public func updateTitle(for itemId: UUID, newTitle: String) {
        let clean = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let index = PinyinFuzzySearchEngine.buildIndex(for: clean)
        do {
            guard let item = try store.mutateItem(id: itemId, {
                $0.title = clean.isEmpty ? nil : clean
                $0.titlePinyinFull = index.full
                $0.titlePinyinInitials = index.initials
            }) else { return }
            enqueueCloudItemPush(item)
            applyLocalItemUpsert(item)
        } catch { showToast("更新标题失败") }
    }

    /// Updates the text body (and optional title/group/follow-up steps) of an existing text-compatible record in place.
    @discardableResult
    public func updateItemTextContent(
        for itemId: UUID,
        newTitle: String?,
        newText: String,
        groupId: UUID?,
        followUpSteps: [ClipFollowUpStep]? = nil
    ) -> Bool {
        let cleanText = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return false }
        let cleanTitle = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleIndex = PinyinFuzzySearchEngine.buildIndex(for: cleanTitle)
        let contentIndex = PinyinFuzzySearchEngine.buildIndex(for: String(cleanText.prefix(1000)))
        let preview = CardPresentationMetrics.analyzeText(cleanText, maxPreviewChars: 180).previewText
        let newHash = AssetStore.sha256Hex(of: "edited:\(itemId.uuidString):\(cleanText)")
        let cleanedSteps = followUpSteps.map(Self.normalizedFollowUpSteps)
        do {
            guard let updated = try store.mutateItem(id: itemId, { item in
                item.title = cleanTitle.isEmpty ? nil : cleanTitle
                item.titlePinyinFull = titleIndex.full
                item.titlePinyinInitials = titleIndex.initials
                if item.plainText != cleanText {
                    item.plainText = cleanText
                    item.cardPreviewText = preview
                    item.contentPinyinFull = contentIndex.full
                    item.contentPinyinInitials = contentIndex.initials
                    item.richDataFilename = nil
                    item.richDataSha256 = nil
                    if item.contentType == .rtf || item.contentType == .html {
                        item.contentType = .text
                    }
                    item.contentHash = newHash
                    item.byteSize = cleanText.utf8.count
                }
                if let cleanedSteps {
                    item.followUpSteps = cleanedSteps
                }
                if let groupId {
                    item.groupId = groupId
                    item.isInHistory = true
                }
            }) else { return false }
            enqueueCloudItemPush(updated)
            applyLocalItemUpsert(updated)
            showToast("已更新内容")
            return true
        } catch {
            showToast("更新内容失败")
            return false
        }
    }

    @discardableResult
    public func mergeSelectedItemsIntoRelayItem() -> ClipItem? {
        let textItems = orderedSelectedItems().filter {
            !$0.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.contentType != .image
        }
        guard textItems.count >= 2, let primary = textItems.first else {
            showToast("请至少选择 2 条文本类记录")
            return nil
        }
        let primaryText = primary.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryTitle = primary.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let steps: [ClipFollowUpStep] = textItems.dropFirst().map { item in
            let stepLabel = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let stepText = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            return ClipFollowUpStep(
                label: stepLabel,
                text: stepText,
                isSensitive: ClipFollowUpStep.suggestsSensitive(forLabel: stepLabel)
            )
        }
        let targetGroupId = primary.groupId ?? selectedGroupId
        let combined = ClipItem(
            groupId: targetGroupId,
            title: (primaryTitle?.isEmpty == false) ? primaryTitle : nil,
            contentType: .text,
            plainText: primaryText,
            contentHash: AssetStore.sha256Hex(of: "relay-merge:\(UUID().uuidString):\(primaryText)"),
            sourceAppBundleId: primary.sourceAppBundleId ?? "com.aibinzhang.ClipKitPaste",
            sourceAppName: primary.sourceAppName ?? "ClipKit Paste",
            byteSize: primaryText.utf8.count,
            followUpSteps: steps
        )
        do {
            try store.upsertItem(combined)
        } catch {
            showToast("合并连续粘贴条目失败")
            return nil
        }
        enqueueCloudItemPush(combined)
        applyLocalItemUpsert(combined)
        selectSingle(combined.id)
        showToast("已合并为 \(combined.totalRelayStepCount) 步联动粘贴条目")
        return combined
    }

    private static func normalizedFollowUpSteps(_ steps: [ClipFollowUpStep]) -> [ClipFollowUpStep] {
        steps.compactMap { step in
            let cleanedText = step.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedText.isEmpty else { return nil }
            let cleanedLabel = step.label.trimmingCharacters(in: .whitespacesAndNewlines)
            return ClipFollowUpStep(
                id: step.id,
                label: cleanedLabel,
                text: cleanedText,
                isSensitive: step.isSensitive
            )
        }
    }

    // MARK: - File Attachment Recovery & Local Copies

    public func canRevealInFinder(_ item: ClipItem) -> Bool {
        switch item.contentType {
        case .image:
            guard let sha = item.assetSha256 else { return false }
            return FileManager.default.fileExists(atPath: assetStore.assetURL(sha256: sha, ext: item.assetExt ?? "png").path)
        case .file:
            if !item.filePaths.isEmpty { return true }
            return false
        default:
            return false
        }
    }

    public func revealInFinder(_ item: ClipItem) {
        let fm = FileManager.default
        if item.contentType == .image, let sha = item.assetSha256 {
            let url = assetStore.assetURL(sha256: sha, ext: item.assetExt ?? "png")
            if fm.fileExists(atPath: url.path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                return
            }
            showToast("本机未找到原图片文件")
            return
        }
        guard item.contentType == .file, !item.filePaths.isEmpty else { return }
        let resolved = assetStore.resolvedFileURLs(for: item)
        let existing = resolved.filter { fm.fileExists(atPath: $0.path) }
        if !existing.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(existing)
            return
        }
        // Fallback: open the nearest existing parent directory so user can locate renamed/moved files
        for path in item.filePaths {
            var dir = URL(fileURLWithPath: path).deletingLastPathComponent()
            while dir.path != "/" && !dir.path.isEmpty {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: dir.path)
                    showToast("原文件不在原位，已打开上级文件夹")
                    return
                }
                dir.deleteLastPathComponent()
            }
        }
        showToast("原文件与上级文件夹均已不存在")
    }

    /// Relinks a `.file` record to new local URL(s), preserving its ID, title, group, and pin state.
    @discardableResult
    public func relinkFiles(for itemId: UUID, newURLs: [URL]) -> Bool {
        let validPaths = newURLs
            .map { $0.standardizedFileURL.path }
            .filter { FileManager.default.fileExists(atPath: $0) }
        guard !validPaths.isEmpty else { return false }
        let displayText = validPaths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: "\n")
        let contentIndex = PinyinFuzzySearchEngine.buildIndex(for: String(displayText.prefix(1000)))
        let preview = CardPresentationMetrics.analyzeText(displayText, maxPreviewChars: 180).previewText
        let newHash = AssetStore.sha256Hex(of: "file:" + validPaths.joined(separator: "|"))
        do {
            guard let updated = try store.mutateItem(id: itemId, { item in
                item.filePaths = validPaths
                item.fileAttachments = []
                item.plainText = displayText
                item.cardPreviewText = preview
                item.contentPinyinFull = contentIndex.full
                item.contentPinyinInitials = contentIndex.initials
                item.contentHash = newHash
            }) else { return false }
            assetStore.removeLocalFileCopies(for: itemId)
            clearPasteItemIssues(for: [itemId])
            applyLocalItemUpsert(updated)
            scheduleLocalFileCopyIfNeeded(for: updated)
            if updated.groupId != nil || settings.syncScope == .allHistoryAndGroups {
                enqueueCloudItemPush(updated)
            }
            showToast("已重新关联 \(validPaths.count) 个文件")
            return true
        } catch {
            showToast("重新关联文件失败")
            return false
        }
    }

    public func promptRelinkFiles(for itemId: UUID) {
        guard let item = allItems.first(where: { $0.id == itemId }), item.contentType == .file else { return }
        let panel = NSOpenPanel()
        panel.title = "重新关联文件"
        panel.prompt = "关联文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = item.filePaths.count > 1
        let fm = FileManager.default
        for path in item.filePaths {
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue {
                panel.directoryURL = parent
                break
            }
        }
        isModalDialogActive = true
        panel.begin { [weak self] response in
            Task { @MainActor in
                guard let self else { return }
                self.isModalDialogActive = false
                if response == .OK && !panel.urls.isEmpty {
                    _ = self.relinkFiles(for: itemId, newURLs: panel.urls)
                }
            }
        }
    }

    /// Saves a local copy in `AssetStore.fileCopiesDirectory` for a `.file` record (on-demand or on group/pin archive).
    public func preserveLocalFileCopy(for itemId: UUID, silent: Bool = false) {
        guard let item = allItems.first(where: { $0.id == itemId }),
              item.contentType == .file,
              !item.filePaths.isEmpty else { return }
        let limits = settings.fileSyncLimits
        let assets = assetStore
        let paths = item.filePaths
        let work: @Sendable () -> Bool = {
            assets.saveLocalFileCopies(for: itemId, filePaths: paths, limits: limits) != nil
        }
        if asynchronousUI {
            databaseQueue.async { [weak self] in
                let ok = work()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.assetRefreshToken &+= 1
                    if !silent {
                        self.showToast(ok ? "已保留本地附件副本" : "文件超出大小上限或无法读取，未保留副本")
                    }
                }
            }
        } else {
            let ok = work()
            assetRefreshToken &+= 1
            if !silent {
                showToast(ok ? "已保留本地附件副本" : "文件超出大小上限或无法读取，未保留副本")
            }
        }
    }

    private func scheduleLocalFileCopyIfNeeded(for item: ClipItem) {
        guard settings.keepLocalCopyForGroupedFiles,
              item.contentType == .file,
              (item.groupId != nil || item.isPinned),
              !item.filePaths.isEmpty else { return }
        preserveLocalFileCopy(for: item.id, silent: true)
    }

    public func currentUnavailableActionItem() -> ClipItem? {
        if let revealed = revealedPasteIssueID,
           let item = allItems.first(where: { $0.id == revealed }),
           pasteItemIssues[revealed] != nil {
            return item
        }
        if let firstId = pasteIssueOrder.first(where: { pasteItemIssues[$0] != nil }),
           let item = allItems.first(where: { $0.id == firstId }) {
            return item
        }
        return nil
    }

    public func moveItem(_ itemId: UUID, toGroupId groupId: UUID?) {
        guard let item = allItems.first(where: { $0.id == itemId }) else { return }
        // Stripping permanent group protection requires Touch ID
        if item.groupId != nil && groupId == nil {
            let groupName = group(for: item.groupId)?.name ?? "分组"
            Task { @MainActor in
                let outcome = await authorizePermanentAction(
                    surface: .mainPanel,
                    verb: "移出分组",
                    detail: "将从「\(groupName)」移出该条记录",
                    reason: "验证触控 ID 以将记录移出分组"
                )
                guard outcome == .authenticated else { return }
                self.performMoveItem(itemId, toGroupId: nil)
            }
            return
        }
        performMoveItem(itemId, toGroupId: groupId)
    }

    private func performMoveItem(_ itemId: UUID, toGroupId groupId: UUID?) {
        do {
            guard let item = try store.mutateItem(id: itemId, {
                $0.groupId = groupId
                $0.isInHistory = true
            }) else { return }
            scheduleLocalFileCopyIfNeeded(for: item)
            if groupId != nil || settings.syncScope == .allHistoryAndGroups { enqueueCloudItemPush(item) }
            else if settings.iCloudSyncEnabled { enqueueCloudItemRetract(item.id) }
            applyLocalItemUpsert(item)
            showToast(group(for: groupId).map { "已存入「\($0.name)」" } ?? "已移出分组")
        } catch { showToast("移动分组失败") }
    }

    public func togglePin(_ itemId: UUID) {
        do {
            guard let item = try store.mutateItem(id: itemId, { $0.isPinned.toggle() }) else { return }
            scheduleLocalFileCopyIfNeeded(for: item)
            enqueueCloudItemPush(item)
            applyLocalItemUpsert(item)
            HapticService.alignment()
        } catch { showToast("置顶操作失败") }
    }

    public func deleteItem(_ itemId: UUID) {
        deleteItems(ids: [itemId])
    }

    public func deleteSelectedItems() {
        withCurrentResults { model in
            let targets = model.orderedSelectedItems()
            guard !targets.isEmpty else { return }
            model.deleteItems(ids: targets.map(\.id))
        }
    }

    public func deleteItems(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let idSet = Set(ids)
        let targets = allItems.filter { idSet.contains($0.id) }
        guard !targets.isEmpty else { return }

        if selectedGroupId == nil {
            // In "全部" tab: permanent group memories MUST NEVER be deleted from their group!
            // Temporary items are physically deleted; grouped items are only removed from the "全部" timeline.
            let toPhysicallyDelete = targets.filter { $0.groupId == nil }
            let toHideFromHistory = targets.filter { $0.groupId != nil && $0.isInHistory }
            let protectedSearchOnly = targets.filter { $0.groupId != nil && !$0.isInHistory }

            if toPhysicallyDelete.isEmpty && toHideFromHistory.isEmpty && !protectedSearchOnly.isEmpty {
                showToast("分组记录请切到对应分组下删除")
                return
            }

            recentlyDeletedItems = toPhysicallyDelete
            recentlyHiddenHistoryIds = toHideFromHistory.map(\.id)

            if !toPhysicallyDelete.isEmpty {
                let deleteIds = toPhysicallyDelete.map(\.id)
                do {
                    try store.deleteItems(ids: deleteIds)
                } catch {
                    recentlyDeletedItems = []
                    recentlyHiddenHistoryIds = []
                    showToast("删除条目失败")
                    return
                }
                pruneAssetsPreservingUndo()
                if settings.iCloudSyncEnabled && settings.syncScope == .allHistoryAndGroups {
                    enqueueCloudDeletions(entityIds: deleteIds, kind: "item")
                }
                allItems.removeAll { idSet.contains($0.id) && $0.groupId == nil }
                pruneQuickSlotBindings(for: Set(deleteIds))
            }

            for var item in toHideFromHistory {
                item.isInHistory = false
                if (try? store.setHistoryVisible(id: item.id, visible: false)) != nil,
                   let idx = allItems.firstIndex(where: { $0.id == item.id }) {
                    allItems[idx] = item
                }
            }

            selectedItemIds.removeAll { idSet.contains($0) }
            rebuildFilteredItems()

            if !toHideFromHistory.isEmpty {
                showToast("已从「全部」移除（分组已保留）", withUndo: true)
            } else {
                showToast("已删除 \(toPhysicallyDelete.count) 项", withUndo: true)
            }
            HapticService.generic()
        } else {
            // Inside a Group tab: MUST authenticate with Touch ID before physically deleting!
            let groupName = group(for: selectedGroupId)?.name ?? "分组"
            let detail = targets.count > 1
                ? "将从「\(groupName)」彻底删除 \(targets.count) 条分组记录"
                : "将从「\(groupName)」彻底删除此条分组记录"
            Task { @MainActor in
                let outcome = await authorizePermanentAction(
                    surface: .mainPanel,
                    verb: "删除分组记录",
                    detail: detail,
                    reason: "验证触控 ID 以删除分组「\(groupName)」中的记录"
                )
                guard outcome == .authenticated else { return }
                self.performPhysicalPermanentDelete(targets: targets)
            }
        }
    }

    private func performPhysicalPermanentDelete(targets: [ClipItem]) {
        guard !targets.isEmpty else { return }
        let idSet = Set(targets.map(\.id))
        recentlyDeletedItems = targets
        recentlyHiddenHistoryIds = []

        let deleteIds = targets.map(\.id)
        do {
            try store.deleteItems(ids: deleteIds)
        } catch {
            recentlyDeletedItems = []
            showToast("删除永久记录失败")
            return
        }
        pruneAssetsPreservingUndo()
        enqueueCloudDeletions(entityIds: deleteIds, kind: "item")
        selectedItemIds.removeAll { idSet.contains($0) }
        applyLocalItemDeletions(idSet)
        HapticService.generic()
        showToast("已从分组删除 \(targets.count) 项", withUndo: true)
    }

    private func authorizePermanentAction(
        surface: BiometricAuthSurface,
        verb: String,
        detail: String,
        reason: String
    ) async -> BiometricAuthOutcome {
        if let customAuthHandler {
            return await customAuthHandler(surface, verb, detail, reason)
        }
        if surface == .mainPanel {
            onRequestPanelKeyForAuth?()
        }
        return await authService.authenticate(
            surface: surface,
            verb: verb,
            detail: detail,
            reason: reason
        )
    }

    public func undoLastDelete() {
        guard canUndoLastDelete else { return }
        let restoredDeleted = recentlyDeletedItems
        let restoredHiddenIds = recentlyHiddenHistoryIds
        recentlyDeletedItems = []
        recentlyHiddenHistoryIds = []

        let baseTs = ClipTimestamp.nowMs()
        for (offset, item) in restoredDeleted.enumerated() {
            _ = (baseTs, offset)
            if let revived = try? store.restoreItem(item) {
                enqueueCloudItemPush(revived)
                if let idx = allItems.firstIndex(where: { $0.id == revived.id }) {
                    allItems[idx] = revived
                } else {
                    allItems.append(revived)
                }
            }
        }

        for id in restoredHiddenIds {
            if let idx = allItems.firstIndex(where: { $0.id == id }) {
                var item = allItems[idx]
                item.isInHistory = true
                if (try? store.setHistoryVisible(id: id, visible: true)) != nil {
                    allItems[idx].isInHistory = true
                }
            }
        }

        allItems.sort { $0.lastCopiedAt > $1.lastCopiedAt }
        rebuildFilteredItems()
        let restoredAllIds = restoredDeleted.map(\.id) + restoredHiddenIds
        if !restoredAllIds.isEmpty {
            selectedItemIds = restoredAllIds
            selectedItemId = restoredAllIds.first
        }
        HapticService.generic()
        showToast("已撤销并恢复 \(restoredAllIds.count) 项")
    }

    /// Archives one or more items into a permanent group (via drag-and-drop or menu), deduplicating within the target group.
    public func archiveItems(_ ids: [UUID], toGroupId groupId: UUID) {
        guard !ids.isEmpty, let targetGroup = group(for: groupId) else { return }
        var archivedCount = 0
        var removedSourceIds: [UUID] = []

        for id in ids {
            do {
                guard let result = try store.archiveItem(id: id, toGroupId: groupId) else { continue }
                if let removed = result.removed {
                    allItems.removeAll { $0.id == removed }
                    removedSourceIds.append(removed)
                }
                applyLocalItemUpsert(result.saved)
                scheduleLocalFileCopyIfNeeded(for: result.saved)
                enqueueCloudItemPush(result.saved)
                archivedCount += 1
            } catch { showToast("部分条目归档失败，请重试") }
        }

        if !removedSourceIds.isEmpty && settings.iCloudSyncEnabled && settings.syncScope == .allHistoryAndGroups {
            enqueueCloudDeletions(entityIds: removedSourceIds, kind: "item")
        }
        allItems.sort { $0.lastCopiedAt > $1.lastCopiedAt }
        rebuildFilteredItems()
        if archivedCount > 0 {
            HapticService.levelChange()
            showToast(archivedCount > 1 ? "已将 \(archivedCount) 项存入「\(targetGroup.name)」" : "已存入「\(targetGroup.name)」")
        }
    }

    public func moveSelectedItems(toGroupId groupId: UUID?) {
        let targets = orderedSelectedItems()
        guard !targets.isEmpty else { return }
        if groupId == nil && targets.contains(where: { $0.groupId != nil }) {
            Task { @MainActor in
                let outcome = await authorizePermanentAction(
                    surface: .mainPanel,
                    verb: "移出分组",
                    detail: "将把 \(targets.count) 条记录移出分组",
                    reason: "验证触控 ID 以将记录移出分组"
                )
                guard outcome == .authenticated else { return }
                for item in targets {
                    self.moveItemSilent(item.id, toGroupId: nil)
                }
                self.rebuildFilteredItems()
                self.showToast("已将 \(targets.count) 项移出分组")
            }
            return
        }
        for item in targets {
            moveItemSilent(item.id, toGroupId: groupId)
        }
        rebuildFilteredItems()
        if let g = group(for: groupId) {
            showToast("已将 \(targets.count) 项存入「\(g.name)」")
        } else {
            showToast("已将 \(targets.count) 项移出分组")
        }
    }

    private func moveItemSilent(_ itemId: UUID, toGroupId groupId: UUID?) {
        guard let item = try? store.mutateItem(id: itemId, {
            $0.groupId = groupId
            $0.isInHistory = true
        }) else { return }
        if let index = allItems.firstIndex(where: { $0.id == itemId }) { allItems[index] = item }
        scheduleLocalFileCopyIfNeeded(for: item)
        if groupId != nil || settings.syncScope == .allHistoryAndGroups { enqueueCloudItemPush(item) }
        else if settings.iCloudSyncEnabled { enqueueCloudItemRetract(itemId) }
    }

    public func applyTextTransform(_ action: TextTransformAction, to item: ClipItem, pasteImmediately: Bool = true) {
        let transformed = action.apply(to: item.plainText)
        guard !transformed.isEmpty else {
            showToast("转换结果为空")
            return
        }
        let tempItem = ClipItem(
            groupId: item.groupId,
            title: item.title,
            contentType: .text,
            plainText: transformed,
            contentHash: AssetStore.sha256Hex(of: "txt:" + transformed),
            sourceAppBundleId: item.sourceAppBundleId,
            sourceAppName: item.sourceAppName,
            byteSize: transformed.utf8.count
        )
        if pasteImmediately {
            HapticService.levelChange()
            onRequestBatchPasteClose?([tempItem], .newline, true, false)
        } else {
            if let saved = try? store.insertOrBumpItem(tempItem) {
                applyLocalItemUpsert(saved)
            }
            showToast("已生成转换后的新剪贴项")
        }
    }

    public func splitItemIntoClips(_ item: ClipItem) -> Int {
        let lines = item.plainText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else {
            showToast("内容不足 2 行，无需拆分")
            return 0
        }
        let baseTs = ClipTimestamp.nowMs()
        var insertedCount = 0
        // Insert in reverse so line 1 ends up at the top of history
        for (offset, line) in lines.reversed().enumerated() {
            let splitItem = ClipItem(
                groupId: item.groupId,
                contentType: .text,
                plainText: line,
                contentHash: AssetStore.sha256Hex(of: "split:\(UUID().uuidString):\(line)"),
                sourceAppBundleId: item.sourceAppBundleId,
                sourceAppName: item.sourceAppName,
                byteSize: line.utf8.count,
                createdAt: baseTs + Int64(offset),
                lastCopiedAt: baseTs + Int64(offset),
                updatedAt: baseTs + Int64(offset)
            )
            if (try? store.upsertItem(splitItem)) != nil {
                allItems.append(splitItem)
                insertedCount += 1
            }
        }
        allItems.sort { $0.lastCopiedAt > $1.lastCopiedAt }
        rebuildFilteredItems()
        showToast("已按行拆分为 \(insertedCount) 条独立剪贴项")
        return insertedCount
    }

    public func startSequentialPasteQueue() {
        withCurrentResults { model in
            let items = model.orderedSelectedItems()
            guard items.count >= 2 else {
                if let single = items.first {
                    model.pasteItem(single)
                }
                return
            }
            model.clearAutomaticPasteStatus()
            model.pasteQueue = items
            model.onStartPasteQueue?(items)
        }
    }

    public func runManualPurge() {
        let maxCount = settings.maxTemporaryItems > 0 ? settings.maxTemporaryItems : nil
        if asynchronousUI {
            Task { [weak self] in
                guard let self else { return }
                let result = await self.purgeScheduler.runOnceDetailedAsync(option: self.settings.autoPurgeOption, maxTemporaryCount: maxCount)
                self.reloadFromDisk()
                self.pruneAssetsPreservingUndo()
                self.showToast("已清理 \(result.deletedIds.count) 条过期临时历史（分组与置顶已保留）")
            }
            return
        }
        let result = purgeScheduler.runOnceDetailed(option: settings.autoPurgeOption, maxTemporaryCount: maxCount)
        if !result.deletedIds.isEmpty && settings.iCloudSyncEnabled && settings.syncScope == .allHistoryAndGroups {
            enqueueCloudDeletions(entityIds: result.deletedIds, kind: "item")
        }
        if !result.deletedIds.isEmpty || result.hiddenCount > 0 {
            reloadFromDisk()
        }
        showToast("已清理 \(result.deletedIds.count) 条过期临时历史（分组与置顶已保留）")
    }

    public func clearAllTemporaryHistory() {
        if asynchronousUI {
            let store = self.store
            Task { [weak self] in
                let result = await Task.detached(priority: .utility) { Result { try store.clearAllTemporaryHistory() } }.value
                guard let self else { return }
                switch result {
                case .failure: self.showToast("清空临时历史失败，请重试")
                case .success(let deleted):
                    self.recentlyDeletedItems = []; self.recentlyHiddenHistoryIds = []
                    self.pruneAssetsPreservingUndo(); self.reloadFromDisk()
                    self.showToast("已清空 \(deleted.count) 条临时历史，分组与置顶已保留")
                }
            }
            return
        }
        let deleted = (try? store.clearAllTemporaryHistory()) ?? []
        recentlyDeletedItems = []
        recentlyHiddenHistoryIds = []
        pruneAssetsPreservingUndo()
        if settings.iCloudSyncEnabled && settings.syncScope == .allHistoryAndGroups {
            enqueueCloudDeletions(entityIds: deleted, kind: "item")
        }
        reloadFromDisk()
        showToast("已清空 \(deleted.count) 条临时历史，分组与置顶已保留")
    }

    public func retrySyncItem(_ itemId: UUID) {
        guard settings.iCloudSyncEnabled, syncEngine.isAvailable else {
            showToast("iCloud 同步未开启或云盘不可用")
            return
        }
        if let local = allItems.first(where: { $0.id == itemId }) {
            let engine = syncEngine
            let limits = settings.fileSyncLimits
            let scope = settings.syncScope
            let maxMB = settings.maxSyncImageMB
            let devId = settings.deviceId
            enqueueSyncWork { [weak self] in
                engine.setFileSyncLimits(limits)
                let ok = engine.pushItem(local, scope: scope, maxImageMB: maxMB, deviceId: devId)
                let ids = engine.syncedItemIds()
                let err = engine.itemError(itemId)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.syncedItemIds = ids
                    self.syncStatusToken &+= 1
                    self.showToast(ok ? "已重新上传至 iCloud" : (err ?? "重试失败，请检查附件与大小限制"))
                }
            }
        } else {
            triggerSyncNow(silent: false)
        }
    }

    public func triggerSyncNow(silent: Bool = false) {
        guard !isSyncing else { return }
        guard syncEngine.isAvailable else {
            if !silent { showToast("未检测到可用的 iCloud 账户或云盘") }
            return
        }
        isSyncing = true
        let limits = settings.fileSyncLimits
        let scope = settings.syncScope
        let maxMB = settings.maxSyncImageMB
        let deviceId = settings.deviceId
        let engine = syncEngine
        let gate = syncGate
        let generation = gate.generation

        enqueueSyncWork { [weak self] in
            engine.setFileSyncLimits(limits)
            let summary = try? engine.syncNow(scope: scope, maxImageMB: maxMB, deviceId: deviceId)
            let latestSyncedIds = engine.syncedItemIds()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard gate.generation == generation else { return }
                self.isSyncing = false
                self.syncStatusToken &+= 1
                if let summary {
                    self.lastSyncSummary = summary
                    if summary.downloadedGroups > 0 || summary.downloadedItems > 0 || summary.downloadedAssets > 0 || summary.appliedTombstones > 0 {
                        self.reloadFromDisk()
                    } else {
                        self.syncedItemIds = self.settings.iCloudSyncEnabled ? latestSyncedIds : []
                    }
                    if !silent {
                        self.showToast(summary.errors.isEmpty && summary.pendingAttachments == 0
                            ? "本机同步检查完成（↑\(summary.uploadedItems + summary.uploadedGroups) ↓\(summary.downloadedItems + summary.downloadedGroups)）"
                            : "同步尚未完成：\(summary.errors.first ?? "部分附件待传输")")
                    }
                } else if !silent {
                    self.showToast("iCloud 同步失败，请检查系统 iCloud 登录状态")
                }
            }
        }
    }

    /// Submission belongs to the search version that the user acted on. A late
    /// query can never reuse the previous query's selected item or hotkey index.
    private func withCurrentResults(_ action: @escaping @MainActor (ClipStoreViewModel) -> Void) {
        selectionPasteTask?.cancel()
        guard isFiltering else { action(self); return }
        let token = filterGeneration
        let pending = filterTask
        selectionPasteTask = Task { @MainActor [weak self] in
            await pending?.value
            guard let self, !Task.isCancelled, self.filterGeneration == token, !self.isFiltering else { return }
            action(self)
        }
    }

    public func pasteItem(_ item: ClipItem, plainTextOnly: Bool = false, copyOnly: Bool = false) {
        let needsCurrentResult = isFiltering
        withCurrentResults { model in
            guard !needsCurrentResult || model.filteredItems.contains(where: { $0.id == item.id }) else { return }
            HapticService.generic()
            model.onRequestBatchPasteClose?([item], model.batchSeparator, plainTextOnly, copyOnly)
        }
    }

    public func pasteItemAtVisibleIndex(_ index: Int) {
        withCurrentResults { model in
            guard model.filteredItems.indices.contains(index) else { return }
            HapticService.generic()
            model.onRequestBatchPasteClose?([model.filteredItems[index]], model.batchSeparator, false, false)
        }
    }

    public func pasteSelectedItems(plainTextOnly: Bool = false, copyOnly: Bool = false) {
        withCurrentResults { model in
            let items = model.orderedSelectedItems()
            guard !items.isEmpty else { return }
            HapticService.generic()
            model.onRequestBatchPasteClose?(items, model.batchSeparator, plainTextOnly, copyOnly)
        }
    }

    public func zipAndPasteFolder(_ item: ClipItem) {
        guard zippingItemId == nil else { return }
        HapticService.generic()
        onRequestZipPasteClose?(item)
    }

    // MARK: - OCR Extract, Markdown Paste, Save Image, Quick Slots, Pause & Group Ordering

    /// Recognizes (or reuses cached) OCR text from an image item and pastes or copies it as plain text.
    public func extractAndPasteOCRText(for item: ClipItem, copyOnly: Bool) {
        guard item.contentType == .image else { return }
        if let existing = item.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
            dispatchSynthesizedPlainText(existing, sourceItem: item, copyOnly: copyOnly, haptic: .levelChange)
            return
        }
        guard let sha = item.assetSha256 else {
            showToast("找不到原图文件，无法识别文字")
            return
        }
        let imageURL = assetStore.assetURL(sha256: sha, ext: item.assetExt ?? "png")
        let itemId = item.id
        isExtractingOCRItemId = itemId
        Task { @MainActor [weak self] in
            let recognized = await VisionOCRService.recognizeText(fromImageAt: imageURL)
            guard let self else { return }
            self.isExtractingOCRItemId = nil
            let clean = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else {
                self.showToast("未在图片中识别到文字")
                return
            }
            let store = self.store
            let updated = await Task.detached(priority: .utility) { () -> ClipItem? in
                try? store.updateOCR(itemId: itemId, ocrText: clean)
                return store.item(id: itemId)
            }.value
            if let updated {
                self.applyLocalItemUpsert(updated)
                self.enqueueCloudItemPush(updated)
            }
            self.dispatchSynthesizedPlainText(clean, sourceItem: updated ?? item, copyOnly: copyOnly, haptic: .levelChange)
        }
    }

    /// Runs (or re-runs) Vision OCR on an image item and saves the result for inspector/search use.
    public func runOCRNow(for item: ClipItem) {
        guard item.contentType == .image, let sha = item.assetSha256 else { return }
        let imageURL = assetStore.assetURL(sha256: sha, ext: item.assetExt ?? "png")
        let itemId = item.id
        isExtractingOCRItemId = itemId
        Task { @MainActor [weak self] in
            let recognized = await VisionOCRService.recognizeText(fromImageAt: imageURL)
            guard let self else { return }
            self.isExtractingOCRItemId = nil
            let clean = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else {
                self.showToast("未在图片中识别到文字")
                return
            }
            let store = self.store
            let updated = await Task.detached(priority: .utility) { () -> ClipItem? in
                try? store.updateOCR(itemId: itemId, ocrText: clean)
                return store.item(id: itemId)
            }.value
            if let updated {
                self.applyLocalItemUpsert(updated)
                self.enqueueCloudItemPush(updated)
            }
            HapticService.levelChange()
            self.showToast("已更新图片识别文字")
        }
    }

    /// Converts HTML / RTF / URL / text into clean Markdown and pastes or copies it.
    public func pasteAsMarkdown(_ item: ClipItem, copyOnly: Bool = false) {
        let md = MarkdownConverter.convert(item: item, assetStore: assetStore)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !md.isEmpty else {
            showToast("没有可转换的 Markdown 内容")
            return
        }
        dispatchSynthesizedPlainText(md, sourceItem: item, copyOnly: copyOnly, haptic: .levelChange)
    }

    /// Pastes or copies arbitrary derived text (OCR result, Markdown output, or translation) using the main paste pipeline.
    public func dispatchSynthesizedPlainText(
        _ text: String,
        sourceItem: ClipItem? = nil,
        copyOnly: Bool = false,
        haptic: NSHapticFeedbackManager.FeedbackPattern = .generic
    ) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let tempItem = ClipItem(
            groupId: sourceItem?.groupId,
            title: sourceItem?.title,
            contentType: .text,
            plainText: clean,
            contentHash: AssetStore.sha256Hex(of: "txt:" + clean),
            sourceAppBundleId: sourceItem?.sourceAppBundleId,
            sourceAppName: sourceItem?.sourceAppName,
            byteSize: clean.utf8.count
        )
        HapticService.perform(haptic)
        onRequestBatchPasteClose?([tempItem], .newline, true, copyOnly)
    }

    /// Opens a native Save panel to export an image item as PNG or JPEG.
    public func saveImageAs(_ item: ClipItem) {
        guard item.contentType == .image, let sha = item.assetSha256 else { return }
        let ext = item.assetExt ?? "png"
        guard let image = assetStore.loadOriginalImage(sha256: sha, ext: ext) else {
            showToast("本机未找到原图文件")
            return
        }
        let panel = NSSavePanel()
        panel.title = "图片另存为"
        panel.allowedContentTypes = [.png, .jpeg]
        let baseTitle = (item.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "ClipKit-\(ClipTimestamp.fileStamp(fromMs: item.lastCopiedAt))"
        let sanitized = baseTitle.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "\(sanitized).png"
        isModalDialogActive = true
        panel.begin { [weak self] response in
            Task { @MainActor in
                guard let self else { return }
                self.isModalDialogActive = false
                guard response == .OK, let dest = panel.url else { return }
                let targetExt = dest.pathExtension.lowercased()
                let wrote: Bool
                if targetExt == "jpg" || targetExt == "jpeg",
                   let tiff = image.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) {
                    wrote = (try? jpg.write(to: dest, options: .atomic)) != nil
                } else if ext.lowercased() == "png",
                          let raw = self.assetStore.loadOriginalData(sha256: sha, ext: ext) {
                    wrote = (try? raw.write(to: dest, options: .atomic)) != nil
                } else if let tiff = image.tiffRepresentation,
                          let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:]) {
                    wrote = (try? png.write(to: dest, options: .atomic)) != nil
                } else {
                    wrote = false
                }
                if wrote {
                    HapticService.generic()
                    self.showToast("已保存图片「\(dest.lastPathComponent)」")
                } else {
                    self.showToast("保存图片失败")
                }
            }
        }
    }

    /// Binds or unbinds an item to a global Quick Slot (`1...9`, accessed via Right `⌘ + 1~9`).
    public func toggleQuickSlot(_ slot: Int, for itemId: UUID) {
        guard (1...9).contains(slot) else { return }
        var map = settings.quickSlotBindings
        if map[slot] == itemId {
            map.removeValue(forKey: slot)
            settings.quickSlotBindings = map
            HapticService.levelChange()
            showToast("已解绑快捷槽位 右⌘+\(slot)")
            return
        }
        // Ensure one item occupies at most one slot so badges stay unambiguous
        for (existingSlot, boundId) in map where boundId == itemId {
            map.removeValue(forKey: existingSlot)
        }
        map[slot] = itemId
        settings.quickSlotBindings = map
        HapticService.levelChange()
        showToast("已绑定到快捷槽位 右⌘+\(slot)")
    }

    public func quickSlotNumber(for itemId: UUID) -> Int? {
        settings.quickSlotBindings.first(where: { $0.value == itemId })?.key
    }

    public func itemForQuickSlot(_ slot: Int) -> ClipItem? {
        guard let id = settings.quickSlotBindings[slot] else { return nil }
        return allItems.first(where: { $0.id == id })
    }

    public func clearQuickSlot(_ slot: Int) {
        var map = settings.quickSlotBindings
        guard map.removeValue(forKey: slot) != nil else { return }
        settings.quickSlotBindings = map
        HapticService.alignment()
    }

    public func clearAllQuickSlots() {
        guard !settings.quickSlotBindings.isEmpty else { return }
        settings.quickSlotBindings = [:]
        HapticService.generic()
        showToast("已清空全部快捷槽位")
    }

    /// Switches to previous/next group tab (including "全部" at index 0) for 2-finger trackpad horizontal swipes.
    public func switchGroupRelative(delta: Int) {
        let tabIds: [UUID?] = [nil] + groups.map { Optional($0.id) }
        guard tabIds.count > 1 else { return }
        let currentIdx = tabIds.firstIndex(where: { $0 == selectedGroupId }) ?? 0
        let nextIdx = min(max(currentIdx + delta, 0), tabIds.count - 1)
        guard nextIdx != currentIdx else { return }
        selectedGroupId = tabIds[nextIdx]
        HapticService.alignment()
    }

    /// Moves a group tab left (`delta = -1`) or right (`delta = 1`) and persists `sortOrder`.
    public func reorderGroup(id: UUID, delta: Int) {
        var ordered = groups
        guard let idx = ordered.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + delta
        guard ordered.indices.contains(target), target != idx else { return }
        let moving = ordered.remove(at: idx)
        ordered.insert(moving, at: target)
        for (orderIndex, var grp) in ordered.enumerated() where grp.sortOrder != orderIndex {
            grp.sortOrder = orderIndex
            updateGroup(grp)
        }
        HapticService.alignment()
    }

    public func pauseCapture(forMinutes minutes: Int?) {
        monitor.pauseCapture(forMinutes: minutes)
        HapticService.generic()
        let detail = minutes.map { "暂停 \($0) 分钟（可点恢复）" } ?? "手动暂停中（可点恢复）"
        onClipboardNotice?(ClipboardNotice(kind: .capturePaused, detail: detail))
        if let minutes {
            showToast("已暂停剪贴板记录 \(minutes) 分钟")
        } else {
            showToast("已暂停剪贴板记录")
        }
    }

    public func resumeCapture() {
        monitor.resumeCapture()
        HapticService.generic()
        onClipboardNotice?(ClipboardNotice(kind: .captureResumed, detail: "剪贴板监听继续运行"))
        showToast("已恢复剪贴板记录")
    }

    /// Returns true if `item` represents a single existing local folder (directory).
    public func isLocalDirectoryItem(_ item: ClipItem) -> Bool {
        guard item.contentType == .file, item.filePaths.count == 1 else { return false }
        let path = assetStore.resolvedFileURLs(for: item).first?.path ?? item.filePaths[0]
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Cached native macOS folder icon for directory items.
    public func folderIcon(for item: ClipItem) -> NSImage? {
        guard isLocalDirectoryItem(item) else { return nil }
        let path = assetStore.resolvedFileURLs(for: item).first?.path ?? item.filePaths[0]
        let key = "folder::\(path)" as NSString
        if let cached = appIconCache.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        let rasterized = Self.rasterizeSmallIcon(icon, pixelDimension: 48)
        appIconCache.setObject(rasterized, forKey: key, cost: 48 * 48 * 4)
        return rasterized
    }

    /// Cached custom macOS File Cabinet icon for multi-file items.
    public func multiFileIcon() -> NSImage? {
        let key = "builtin::MultiFileIcon" as NSString
        if let cached = appIconCache.object(forKey: key) { return cached }
        guard let url = Bundle.main.url(forResource: "MultiFileIcon", withExtension: "png"),
              let img = NSImage(contentsOf: url) else {
            return nil
        }
        appIconCache.setObject(img, forKey: key, cost: 128 * 128 * 4)
        return img
    }

    /// Cached native macOS file icon for multi-file items (uses the first file's real icon).
    public func primaryFileIcon(for item: ClipItem) -> NSImage? {
        guard item.contentType == .file, !item.filePaths.isEmpty else { return nil }
        let path = assetStore.resolvedFileURLs(for: item).first?.path ?? item.filePaths[0]
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        let key = (ext.isEmpty ? "file::\(path)" : "fileext::\(ext)") as NSString
        if let cached = appIconCache.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        let rasterized = Self.rasterizeSmallIcon(icon, pixelDimension: 48)
        appIconCache.setObject(rasterized, forKey: key, cost: 48 * 48 * 4)
        return rasterized
    }

    public func appIcon(for bundleId: String?) -> NSImage? {
        guard let bundleId, !bundleId.isEmpty else { return nil }
        let key = bundleId as NSString
        if let cached = appIconCache.object(forKey: key) { return cached }
        if missingBundleIds.contains(bundleId) { return nil }

        let rasterized: NSImage? = autoreleasepool {
            let sourceImage: NSImage?
            if bundleId == "com.aibinzhang.ClipKitPaste",
               let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") {
                sourceImage = NSImage(contentsOf: iconURL)
            } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
                sourceImage = NSWorkspace.shared.icon(forFile: appURL.path)
            } else {
                sourceImage = nil
            }
            guard let sourceImage else { return nil }
            return Self.rasterizeSmallIcon(sourceImage, pixelDimension: 44)
        }

        if let rasterized {
            appIconCache.setObject(rasterized, forKey: key, cost: 44 * 44 * 4)
            return rasterized
        }
        missingBundleIds.insert(bundleId)
        return nil
    }

    private static func rasterizeSmallIcon(_ source: NSImage, pixelDimension: Int) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelDimension,
            pixelsHigh: pixelDimension,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return source }
        rep.size = NSSize(width: 22, height: 22)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(
            in: NSRect(x: 0, y: 0, width: 22, height: 22),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: NSSize(width: 22, height: 22))
        out.addRepresentation(rep)
        return out
    }

    public func showToast(_ message: String, withUndo: Bool = false) {
        statusToast = message
        showUndoInToast = withUndo
        let delay: Duration = withUndo ? .seconds(5.0) : .seconds(2.4)
        Task {
            try? await Task.sleep(for: delay)
            if self.statusToast == message {
                self.statusToast = nil
                self.showUndoInToast = false
            }
        }
    }
}
