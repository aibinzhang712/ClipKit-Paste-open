import Foundation

enum ClipFilterEngine {
    static func filter(
        items: [ClipItem],
        groups: [ClipGroup],
        selectedGroupId: UUID?,
        filter: ContentFilter,
        query: String,
        sourceAppBundleId: String? = nil,
        timeFilter: TimeFilter = .all,
        now: Date = Date()
    ) -> [ClipItem] {
        filterDetailed(
            items: items,
            groups: groups,
            selectedGroupId: selectedGroupId,
            filter: filter,
            query: query,
            sourceAppBundleId: sourceAppBundleId,
            timeFilter: timeFilter,
            now: now
        ).items
    }

    static func filterDetailed(
        items: [ClipItem],
        groups: [ClipGroup],
        selectedGroupId: UUID?,
        filter: ContentFilter,
        query: String,
        sourceAppBundleId: String? = nil,
        timeFilter: TimeFilter = .all,
        now: Date = Date()
    ) -> (items: [ClipItem], matchReasons: [UUID: SearchMatchReason]) {
        var result: [ClipItem]
        var reasons: [UUID: SearchMatchReason] = [:]
        let groupMap = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasStructuredFilter = filter != .all || sourceAppBundleId != nil || timeFilter != .all
        let base: [ClipItem]
        if let selectedGroupId {
            base = items.filter { $0.groupId == selectedGroupId }
        } else if trimmed.isEmpty && !hasStructuredFilter {
            base = items.filter { $0.isInHistory }
        } else {
            // Global search or active structured filters in All tab include group records too
            base = items.filter { $0.isInHistory || $0.groupId != nil }
        }

        let structuredFiltered = base.filter { item in
            guard filter.matches(item) else { return false }
            if let sourceAppBundleId, item.sourceAppBundleId != sourceAppBundleId { return false }
            if timeFilter != .all && !timeFilter.matches(timestampMs: item.lastCopiedAt, now: now) { return false }
            return true
        }

        if trimmed.isEmpty {
            result = structuredFiltered.filter(\.isPinned) + structuredFiltered.filter { !$0.isPinned }
        } else if let prepared = PinyinFuzzySearchEngine.prepare(trimmed) {
            let scored: [(ClipItem, Double, SearchMatchReason)] = structuredFiltered.compactMap { item in
                if Task.isCancelled { return nil }
                let grp = item.groupId.flatMap { groupMap[$0] }
                guard let score = PinyinFuzzySearchEngine.score(item: item, group: grp, prepared: prepared) else {
                    return nil
                }
                let reason = PinyinFuzzySearchEngine.explainMatch(item: item, group: grp, prepared: prepared)
                return (item, score, reason)
            }
            let sorted = scored.sorted { lhs, rhs in
                if abs(lhs.1 - rhs.1) > 0.01 { return lhs.1 > rhs.1 }
                return lhs.0.lastCopiedAt > rhs.0.lastCopiedAt
            }
            result = sorted.map(\.0)
            reasons.reserveCapacity(sorted.count)
            for entry in sorted where entry.2 != .primaryContent {
                reasons[entry.0.id] = entry.2
            }
        } else {
            result = structuredFiltered
        }

        return (result, reasons)
    }
}
