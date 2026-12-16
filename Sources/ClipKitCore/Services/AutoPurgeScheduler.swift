import Foundation

@MainActor
public final class AutoPurgeScheduler {
    private let store: SQLiteStore
    private let assetStore: AssetStore
    private var timer: Timer?
    private var work: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var onPurged: (([UUID]) -> Void)?
    private var protectedAssetsProvider: (@MainActor () -> (shas: Set<String>, richFiles: Set<String>))?

    public init(store: SQLiteStore, assetStore: AssetStore) {
        self.store = store
        self.assetStore = assetStore
    }

    public func start(
        optionProvider: @escaping @MainActor () -> AutoPurgeOption,
        maxCountProvider: @escaping @MainActor () -> Int?,
        checkInterval: TimeInterval = 60,
        protectedAssetsProvider: (@MainActor () -> (shas: Set<String>, richFiles: Set<String>))? = nil,
        onPurged: @escaping @MainActor ([UUID]) -> Void
    ) {
        self.protectedAssetsProvider = protectedAssetsProvider
        self.onPurged = onPurged
        timer?.invalidate()
        scheduleRun(option: optionProvider(), maxTemporaryCount: maxCountProvider())
        let t = Timer(timeInterval: checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduleRun(option: optionProvider(), maxTemporaryCount: maxCountProvider())
            }
        }
        t.tolerance = min(5.0, checkInterval * 0.05)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        generation &+= 1
        work?.cancel()
        work = nil
    }

    private func scheduleRun(option: AutoPurgeOption, maxTemporaryCount: Int?) {
        guard work == nil else { return }
        let token = generation
        work = Task { [weak self] in
            guard let self else { return }
            let result = await self.runOnceDetailedAsync(option: option, maxTemporaryCount: maxTemporaryCount)
            guard !Task.isCancelled, self.generation == token else { return }
            self.work = nil
            if !result.deletedIds.isEmpty || result.hiddenCount > 0 { self.onPurged?(result.deletedIds) }
        }
    }

    public func runOnceDetailedAsync(option: AutoPurgeOption, maxTemporaryCount: Int?, now: Date = Date()) async -> (deletedIds: [UUID], hiddenCount: Int) {
        let cutoff = option.durationSeconds.map { Int64((now.timeIntervalSince1970 - $0) * 1000) }
        let store = self.store
        let assets = self.assetStore
        let protected = protectedAssetsProvider?() ?? (shas: [], richFiles: [])
        return await Task.detached(priority: .utility) {
            let result = (try? store.purgeExpiredTemporaryItemsDetailed(olderThanMs: cutoff, maxTemporaryCount: maxTemporaryCount)) ?? (deletedIds: [], hiddenCount: 0)
            // Periodic collection also reclaims superseded rich payloads when
            // retention deletes no rows during this check.
            let refs = store.referencedAssets()
            assets.pruneOrphanAssets(referencedShas: refs.shas, referencedRichFiles: refs.richFiles, protectedShas: protected.shas, protectedRichFiles: protected.richFiles)
            return result
        }.value
    }

    @discardableResult
    public func runOnce(option: AutoPurgeOption, maxTemporaryCount: Int?, now: Date = Date()) -> [UUID] {
        let result = runOnceDetailed(option: option, maxTemporaryCount: maxTemporaryCount, now: now)
        if !result.deletedIds.isEmpty || result.hiddenCount > 0 {
            onPurged?(result.deletedIds)
        }
        return result.deletedIds
    }

    public func runOnceDetailed(
        option: AutoPurgeOption,
        maxTemporaryCount: Int?,
        now: Date = Date()
    ) -> (deletedIds: [UUID], hiddenCount: Int) {
        let cutoffMs: Int64?
        if let seconds = option.durationSeconds {
            cutoffMs = Int64((now.timeIntervalSince1970 - seconds) * 1000.0)
        } else {
            cutoffMs = nil
        }

        let result = (try? store.purgeExpiredTemporaryItemsDetailed(olderThanMs: cutoffMs, maxTemporaryCount: maxTemporaryCount))
            ?? (deletedIds: [], hiddenCount: 0)
        if !result.deletedIds.isEmpty {
            let refs = store.referencedAssets()
            let protected = protectedAssetsProvider?() ?? (shas: [], richFiles: [])
            assetStore.pruneOrphanAssets(
                referencedShas: refs.shas,
                referencedRichFiles: refs.richFiles,
                protectedShas: protected.shas,
                protectedRichFiles: protected.richFiles
            )
        }
        return result
    }
}
