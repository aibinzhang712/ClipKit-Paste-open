import Foundation

public struct PinyinIndex: Sendable, Equatable {
    public let full: String
    public let initials: String

    public init(full: String, initials: String) {
        self.full = full
        self.initials = initials
    }
}

public enum PinyinFuzzySearchEngine {
    private static let polyphones: [UnicodeScalar: [String]] = [
        "重": ["chong", "zhong"],
        "行": ["hang", "xing"],
        "长": ["chang", "zhang"],
        "单": ["dan", "shan", "chan"],
        "调": ["diao", "tiao"],
        "乐": ["le", "yue"],
        "厦": ["xia", "sha"],
        "藏": ["cang", "zang"],
        "传": ["chuan", "zhuan"],
        "率": ["lv", "shuai"],
        "省": ["sheng", "xing"],
        "参": ["can", "shen"],
        "差": ["cha", "chai", "ci"],
        "朝": ["chao", "zhao"],
        "便": ["bian", "pian"],
        "会": ["hui", "kuai"],
        "奇": ["qi", "ji"],
        "数": ["shu", "shuo"],
        "核": ["he", "hu"],
        "解": ["jie", "xie"],
        "卡": ["ka", "qia"],
        "划": ["hua", "huai"]
    ]

    private final class ScalarCache: @unchecked Sendable {
        private let lock = NSLock()
        private var table: [UnicodeScalar: [String]] = [:]

        func syllables(for scalar: UnicodeScalar) -> [String] {
            if let poly = PinyinFuzzySearchEngine.polyphones[scalar] {
                return poly
            }
            lock.lock()
            if let cached = table[scalar] {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let mutable = NSMutableString(string: String(scalar)) as CFMutableString
            CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
            CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
            let raw = (mutable as String)
                .lowercased()
                .replacingOccurrences(of: " ", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let result = raw.isEmpty ? [String(scalar).lowercased()] : [raw]

            lock.lock()
            table[scalar] = result
            lock.unlock()
            return result
        }
    }

    private static let cache = ScalarCache()

    private static func isHanzi(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
    }

    private static func isAsciiAlphaNumeric(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x30...0x39).contains(v) || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
    }

    private static func isAsciiDigit(_ scalar: UnicodeScalar) -> Bool {
        (0x30...0x39).contains(scalar.value)
    }

    /// Character-level segmentation avoiding CFStringTransform sticking Hanzi to ASCII/digits.
    /// Produces `|`-delimited polyphone variants for both full pinyin and initials (plus pure-alpha initials).
    public static func buildIndex(for text: String) -> PinyinIndex {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return PinyinIndex(full: "", initials: "") }

        let maxCombinations = 8
        var fullVariants: [String] = [""]
        var initialVariants: [String] = [""]
        var alphaOnlyInitialVariants: [String] = [""]

        var asciiRun = ""
        func flushAsciiRun() {
            guard !asciiRun.isEmpty else { return }
            let lowered = asciiRun.lowercased()
            let hasDigitsOnly = lowered.unicodeScalars.allSatisfy(isAsciiDigit)
            for i in fullVariants.indices {
                fullVariants[i].append(lowered)
            }
            for i in initialVariants.indices {
                initialVariants[i].append(lowered)
            }
            if !hasDigitsOnly {
                for i in alphaOnlyInitialVariants.indices {
                    alphaOnlyInitialVariants[i].append(lowered)
                }
            }
            asciiRun.removeAll(keepingCapacity: true)
        }

        for scalar in trimmed.unicodeScalars {
            if isHanzi(scalar) {
                flushAsciiRun()
                let syllables = cache.syllables(for: scalar)
                if syllables.count == 1 {
                    let syl = syllables[0]
                    let firstChar = syl.first.map(String.init) ?? ""
                    for i in fullVariants.indices { fullVariants[i].append(syl) }
                    for i in initialVariants.indices { initialVariants[i].append(firstChar) }
                    for i in alphaOnlyInitialVariants.indices { alphaOnlyInitialVariants[i].append(firstChar) }
                } else {
                    var nextFull: [String] = []
                    var nextInit: [String] = []
                    var nextAlpha: [String] = []
                    for (idx, existingFull) in fullVariants.enumerated() {
                        let existingInit = initialVariants[idx]
                        let existingAlpha = alphaOnlyInitialVariants[idx]
                        for syl in syllables {
                            if nextFull.count >= maxCombinations { break }
                            let firstChar = syl.first.map(String.init) ?? ""
                            nextFull.append(existingFull + syl)
                            nextInit.append(existingInit + firstChar)
                            nextAlpha.append(existingAlpha + firstChar)
                        }
                        if nextFull.count >= maxCombinations { break }
                    }
                    fullVariants = nextFull
                    initialVariants = nextInit
                    alphaOnlyInitialVariants = nextAlpha
                }
            } else if isAsciiAlphaNumeric(scalar) {
                asciiRun.unicodeScalars.append(scalar)
            } else {
                flushAsciiRun()
            }
        }
        flushAsciiRun()

        var initSet: [String] = []
        for s in initialVariants + alphaOnlyInitialVariants where !s.isEmpty {
            if !initSet.contains(s) { initSet.append(s) }
        }
        var fullSet: [String] = []
        for s in fullVariants where !s.isEmpty {
            if !fullSet.contains(s) { fullSet.append(s) }
        }
        return PinyinIndex(
            full: fullSet.joined(separator: "|"),
            initials: initSet.joined(separator: "|")
        )
    }

    public struct PreparedToken: Sendable {
        public let text: String
        public let isASCII: Bool
        public let utf8Bytes: [UInt8]
        public let chars: [Character]

        init(_ token: String) {
            self.text = token
            let bytes = Array(token.utf8)
            self.utf8Bytes = bytes
            self.isASCII = bytes.allSatisfy { $0 < 0x80 }
            self.chars = Array(token)
        }
    }

    public struct PreparedQuery: Sendable {
        public let tokens: [PreparedToken]
    }

    public static func prepare(_ query: String) -> PreparedQuery? {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedQuery.isEmpty else { return nil }
        let rawTokens = normalizedQuery.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !rawTokens.isEmpty else { return nil }
        return PreparedQuery(tokens: rawTokens.map(PreparedToken.init))
    }

    public static func score(item: ClipItem, group: ClipGroup?, query: String) -> Double? {
        guard let prepared = prepare(query) else { return 0 }
        return score(item: item, group: group, prepared: prepared)
    }

    public static func score(item: ClipItem, group: ClipGroup?, prepared: PreparedQuery) -> Double? {
        guard !prepared.tokens.isEmpty else { return 0 }

        var totalScore: Double = 0
        for token in prepared.tokens {
            guard let tokenScore = bestTokenScore(token: token, item: item, group: group) else {
                return nil
            }
            totalScore += tokenScore
        }

        if item.groupId != nil {
            totalScore += 15.0
        }
        if item.isPinned {
            totalScore += 8.0
        }
        return totalScore
    }

    /// Explains why a matched item surfaced in search so the UI can show a quiet
    /// secondary hint when the hit came from image OCR text or source application
    /// rather than the visible title/body.
    public static func explainMatch(item: ClipItem, group: ClipGroup?, prepared: PreparedQuery) -> SearchMatchReason {
        guard !prepared.tokens.isEmpty else { return .primaryContent }

        let allTokensHitPrimary = prepared.tokens.allSatisfy { token in
            if let title = item.title, !title.isEmpty {
                let loweredTitle = title.lowercased()
                if matchDirectScore(token: token, target: loweredTitle[...]) != nil
                    || matchTightSubsequenceScore(token: token, target: loweredTitle[...]) != nil
                    || matchVariantScore(token: token, variantsString: item.titlePinyinInitials, allowTightSubsequence: true) != nil
                    || matchVariantScore(token: token, variantsString: item.titlePinyinFull, allowTightSubsequence: false) != nil {
                    return true
                }
            }
            if !item.plainText.isEmpty {
                let lowered = item.plainText.lowercased()
                if matchDirectScore(token: token, target: lowered[...]) != nil
                    || matchVariantScore(token: token, variantsString: item.contentPinyinInitials, allowTightSubsequence: false) != nil
                    || matchVariantScore(token: token, variantsString: item.contentPinyinFull, allowTightSubsequence: false) != nil {
                    return true
                }
            }
            return false
        }
        if allTokensHitPrimary { return .primaryContent }

        if let ocr = item.ocrText, !ocr.isEmpty {
            let loweredOCR = ocr.lowercased()
            let hitsOCR = prepared.tokens.contains { token in
                matchDirectScore(token: token, target: loweredOCR[...]) != nil
                    || matchVariantScore(token: token, variantsString: item.ocrPinyinInitials, allowTightSubsequence: false) != nil
            }
            if hitsOCR {
                let snippet = extractSnippet(from: ocr, tokens: prepared.tokens, maxLength: 76)
                return .ocrSnippet(snippet)
            }
        }

        if let appName = item.sourceAppName, !appName.isEmpty {
            let loweredApp = appName.lowercased()
            let hitsApp = prepared.tokens.contains { token in
                matchDirectScore(token: token, target: loweredApp[...]) != nil
                    || matchVariantScore(token: token, variantsString: item.sourceAppPinyinInitials, allowTightSubsequence: false) != nil
            }
            if hitsApp {
                return .sourceApp(appName)
            }
        }

        if let group {
            return .groupName(group.name)
        }
        return .primaryContent
    }

    private static func extractSnippet(from raw: String, tokens: [PreparedToken], maxLength: Int) -> String {
        // 1. Prefer the exact OCR line containing the keyword so navigation/header noise is excluded.
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }

        for token in tokens {
            if let hitLine = lines.first(where: { $0.lowercased().contains(token.text) }) {
                return sliceContext(in: hitLine, matching: token.text, maxLength: maxLength)
            }
        }

        // 2. Fall back to collapsed text direct match
        let collapsed = lines.joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }
        for token in tokens {
            if collapsed.lowercased().contains(token.text) {
                return sliceContext(in: collapsed, matching: token.text, maxLength: maxLength)
            }
        }

        // 3. Pinyin-matched OCR: find the first line whose pinyin matches the token
        for token in tokens where token.text.allSatisfy(\.isASCII) {
            if let hitLine = lines.first(where: { line in
                let idx = buildIndex(for: line)
                return idx.initials.lowercased().contains(token.text)
                    || idx.full.lowercased().contains(token.text)
            }) {
                if hitLine.count <= maxLength { return hitLine }
                return String(hitLine.prefix(maxLength)) + "…"
            }
        }

        if collapsed.count <= maxLength { return collapsed }
        return String(collapsed.prefix(maxLength)) + "…"
    }

    private static func sliceContext(in text: String, matching needle: String, maxLength: Int) -> String {
        let lowered = text.lowercased()
        guard let range = lowered.range(of: needle) else {
            return text.count <= maxLength ? text : String(text.prefix(maxLength)) + "…"
        }
        let matchStart = lowered.distance(from: lowered.startIndex, to: range.lowerBound)
        let matchEnd = lowered.distance(from: lowered.startIndex, to: range.upperBound)
        let chars = Array(text)
        let contextBefore = 12
        let startIdx = max(0, matchStart - contextBefore)
        let endIdx = min(chars.count, max(matchEnd + 28, startIdx + maxLength))
        let slice = String(chars[startIdx..<endIdx]).trimmingCharacters(in: .whitespaces)
        let prefix = startIdx > 0 ? "…" : ""
        let suffix = endIdx < chars.count ? "…" : ""
        return prefix + slice + suffix
    }

    private static func bestTokenScore(token: PreparedToken, item: ClipItem, group: ClipGroup?) -> Double? {
        var best: Double = 0

        // Tier 1: Custom Title (strict top priority: +10,000 tier base)
        if let title = item.title, !title.isEmpty {
            let loweredTitle = title.lowercased()
            if let rawMatch = matchDirectScore(token: token, target: loweredTitle[...])
                ?? matchTightSubsequenceScore(token: token, target: loweredTitle[...]) {
                best = max(best, 10_000.0 + rawMatch * 10.0)
            }
            if let initMatch = matchVariantScore(token: token, variantsString: item.titlePinyinInitials, allowTightSubsequence: true) {
                best = max(best, 10_000.0 + initMatch * 9.8)
            }
            if let fullMatch = matchVariantScore(token: token, variantsString: item.titlePinyinFull, allowTightSubsequence: false) {
                best = max(best, 10_000.0 + fullMatch * 9.5)
            }
        }

        // Tier 2: Persistent Group Name (+2,000 tier base)
        if let group {
            let loweredGroup = group.name.lowercased()
            if let rawMatch = matchDirectScore(token: token, target: loweredGroup[...]) {
                best = max(best, 2_000.0 + rawMatch * 3.0)
            }
            if let initMatch = matchVariantScore(token: token, variantsString: group.namePinyinInitials, allowTightSubsequence: true) {
                best = max(best, 2_000.0 + initMatch * 2.9)
            }
            if let fullMatch = matchVariantScore(token: token, variantsString: group.namePinyinFull, allowTightSubsequence: false) {
                best = max(best, 2_000.0 + fullMatch * 2.8)
            }
        }

        // Tier 3: Plain Text / File / URL (+500 tier base, contiguous only — no scattered cross-paragraph noise)
        if !item.plainText.isEmpty {
            let lowered = item.plainText.lowercased()
            if let rawMatch = matchDirectScore(token: token, target: lowered[...]) {
                best = max(best, 500.0 + rawMatch * 2.0)
            }
            if let initMatch = matchVariantScore(token: token, variantsString: item.contentPinyinInitials, allowTightSubsequence: false) {
                best = max(best, 500.0 + initMatch * 1.9)
            }
            if let fullMatch = matchVariantScore(token: token, variantsString: item.contentPinyinFull, allowTightSubsequence: false) {
                best = max(best, 500.0 + fullMatch * 1.8)
            }
        }

        // Tier 4: Image OCR text & Source App Name (+100 tier base, contiguous only)
        if let ocr = item.ocrText, !ocr.isEmpty {
            let loweredOCR = ocr.lowercased()
            if let rawMatch = matchDirectScore(token: token, target: loweredOCR[...]) {
                best = max(best, 100.0 + rawMatch * 1.2)
            }
            if let initMatch = matchVariantScore(token: token, variantsString: item.ocrPinyinInitials, allowTightSubsequence: false) {
                best = max(best, 100.0 + initMatch * 1.1)
            }
        }

        if let appName = item.sourceAppName, !appName.isEmpty {
            let loweredApp = appName.lowercased()
            if let rawMatch = matchDirectScore(token: token, target: loweredApp[...]) {
                best = max(best, 100.0 + rawMatch)
            }
            if let initMatch = matchVariantScore(token: token, variantsString: item.sourceAppPinyinInitials, allowTightSubsequence: false) {
                best = max(best, 100.0 + initMatch)
            }
        }

        return best > 0 ? best : nil
    }

    /// Zero-allocation `Substring` scan across `|`-delimited pinyin variants.
    private static func matchVariantScore(token: PreparedToken, variantsString: String, allowTightSubsequence: Bool) -> Double? {
        guard !variantsString.isEmpty else { return nil }
        var best: Double = 0
        var start = variantsString.startIndex
        let end = variantsString.endIndex

        while start < end {
            let sep = variantsString[start..<end].firstIndex(of: "|") ?? end
            let slice = variantsString[start..<sep]
            if !slice.isEmpty {
                if let score = matchDirectScore(token: token, target: slice) {
                    best = max(best, score)
                } else if allowTightSubsequence, let score = matchTightSubsequenceScore(token: token, target: slice) {
                    best = max(best, score)
                }
            }
            start = sep < end ? variantsString.index(after: sep) : end
        }
        return best > 0 ? best : nil
    }

    /// Contiguous exact / prefix / substring match (115..150) with ASCII UTF-8 fast path.
    private static func matchDirectScore(token: PreparedToken, target: Substring) -> Double? {
        guard !token.text.isEmpty, !target.isEmpty else { return nil }
        if token.isASCII {
            let qBytes = token.utf8Bytes
            let qLen = qBytes.count
            let tUTF8 = target.utf8
            let tLen = tUTF8.count
            guard tLen >= qLen else { return nil }

            // Fast byte-level scan when target is pure ASCII (all pinyin indexes & English/numbers).
            // Return values: >= 0 matched byte offset; -1 ASCII no match; -2 non-ASCII fallback.
            if let scanResult = tUTF8.withContiguousStorageIfAvailable({ buf -> Int in
                for i in 0..<buf.count {
                    if buf[i] >= 0x80 {
                        return -2
                    }
                }
                let firstByte = qBytes[0]
                let limit = buf.count - qLen
                var i = 0
                while i <= limit {
                    if buf[i] == firstByte {
                        var match = true
                        var j = 1
                        while j < qLen {
                            if buf[i + j] != qBytes[j] {
                                match = false
                                break
                            }
                            j += 1
                        }
                        if match { return i }
                    }
                    i += 1
                }
                return -1
            }) {
                if scanResult >= 0 {
                    if scanResult == 0 {
                        return tLen == qLen ? 150.0 : 135.0
                    }
                    let positionPenalty = min(25.0, Double(scanResult) * 0.2)
                    return 115.0 - positionPenalty
                }
                if scanResult == -1 {
                    return nil
                }
            }
        }

        if target == token.text { return 150.0 }
        if target.hasPrefix(token.text) { return 135.0 }
        if let range = target.range(of: token.text) {
            let pos = target.distance(from: target.startIndex, to: range.lowerBound)
            let positionPenalty = min(25.0, Double(pos) * 0.2)
            return 115.0 - positionPenalty
        }
        return nil
    }

    /// Tight subsequence fuzzy match for short titles & group initials only (`maxGap <= 3`, `totalSpan <= query.count * 3`).
    /// Backtracks across every candidate start position matching `qChars[0]` so earlier wide-gap occurrences never mask later valid matches.
    private static func matchTightSubsequenceScore(token: PreparedToken, target: Substring) -> Double? {
        let qChars = token.chars
        guard qChars.count >= 2, !target.isEmpty else { return nil }
        let tChars = Array(target)
        let qCount = qChars.count
        let tCount = tChars.count
        guard tCount >= qCount else { return nil }

        let maxSpan = qCount * 3
        var bestScore: Double? = nil

        for startPos in 0...(tCount - qCount) where tChars[startPos] == qChars[0] {
            var qIdx = 1
            var lastPos = startPos
            let searchEnd = min(tCount, startPos + maxSpan)
            var tPos = startPos + 1

            while tPos < searchEnd && qIdx < qCount {
                if tPos - lastPos - 1 > 3 {
                    break
                }
                if tChars[tPos] == qChars[qIdx] {
                    lastPos = tPos
                    qIdx += 1
                }
                tPos += 1
            }

            if qIdx == qCount {
                let span = lastPos - startPos + 1
                if span <= maxSpan {
                    let compactnessBonus = max(0.0, 25.0 - Double(startPos) * 0.5)
                    let candidate = 65.0 + compactnessBonus
                    if let currentBest = bestScore {
                        bestScore = max(currentBest, candidate)
                    } else {
                        bestScore = candidate
                    }
                    if startPos == 0 { break }
                }
            }
        }
        return bestScore
    }
}
