import Foundation
import Carbon.HIToolbox

public enum ClipContentType: String, Codable, Sendable, CaseIterable {
    case text
    case rtf
    case html
    case image
    case file
    case url
    case color

    public var displayName: String {
        switch self {
        case .text: return "文本"
        case .rtf: return "富文本"
        case .html: return "HTML"
        case .image: return "图片"
        case .file: return "文件"
        case .url: return "链接"
        case .color: return "色值"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .text: return "doc.text"
        case .rtf, .html: return "doc.richtext"
        case .image: return "photo"
        case .file: return "folder"
        case .url: return "link"
        case .color: return "paintpalette"
        }
    }
}

public enum ContentFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case text
    case image
    case linkAndFile
    case titledOrPinned

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "全部类型"
        case .text: return "仅文本"
        case .image: return "仅图片"
        case .linkAndFile: return "链接与文件"
        case .titledOrPinned: return "已设标题 / 置顶"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .all: return "line.3.horizontal.decrease.circle"
        case .text: return "doc.text"
        case .image: return "photo"
        case .linkAndFile: return "link"
        case .titledOrPinned: return "pin.circle"
        }
    }

    public func matches(_ item: ClipItem) -> Bool {
        switch self {
        case .all:
            return true
        case .text:
            return item.contentType == .text || item.contentType == .rtf || item.contentType == .html || item.contentType == .color
        case .image:
            return item.contentType == .image
        case .linkAndFile:
            return item.contentType == .url || item.contentType == .file
        case .titledOrPinned:
            return item.isPinned || !(item.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }
}

public enum TimeFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case today
    case threeDays
    case sevenDays

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "全部时间"
        case .today: return "今天"
        case .threeDays: return "近 3 天"
        case .sevenDays: return "近 7 天"
        }
    }

    public func matches(timestampMs: Int64, now: Date = Date()) -> Bool {
        guard self != .all else { return true }
        let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
        let cal = Calendar.current
        switch self {
        case .all:
            return true
        case .today:
            return cal.isDate(date, inSameDayAs: now)
        case .threeDays:
            guard let cutoff = cal.date(byAdding: .day, value: -3, to: now) else { return true }
            return date >= cutoff
        case .sevenDays:
            guard let cutoff = cal.date(byAdding: .day, value: -7, to: now) else { return true }
            return date >= cutoff
        }
    }
}

public enum SearchMatchReason: Equatable, Sendable {
    case primaryContent
    case ocrSnippet(String)
    case sourceApp(String)
    case groupName(String)

    public var captionText: String? {
        switch self {
        case .primaryContent: return nil
        case .ocrSnippet(let snippet): return "识别文字：\(snippet)"
        case .sourceApp(let appName): return "来源：\(appName)"
        case .groupName(let name): return "分组：\(name)"
        }
    }
}

public struct ClipGroup: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var namePinyinFull: String
    public var namePinyinInitials: String
    public var icon: String
    public var colorHex: String
    public var sortOrder: Int
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: UUID = UUID(),
        name: String,
        namePinyinFull: String = "",
        namePinyinInitials: String = "",
        icon: String = "folder.fill",
        colorHex: String = "#007AFF",
        sortOrder: Int = 0,
        createdAt: Int64 = ClipTimestamp.nowMs(),
        updatedAt: Int64 = ClipTimestamp.nowMs()
    ) {
        self.id = id
        self.name = name
        if namePinyinFull.isEmpty && namePinyinInitials.isEmpty {
            let idx = PinyinFuzzySearchEngine.buildIndex(for: name)
            self.namePinyinFull = idx.full
            self.namePinyinInitials = idx.initials
        } else {
            self.namePinyinFull = namePinyinFull
            self.namePinyinInitials = namePinyinInitials
        }
        self.icon = icon
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct ClipFollowUpStep: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var label: String
    public var text: String
    public var isSensitive: Bool

    public init(
        id: UUID = UUID(),
        label: String = "",
        text: String,
        isSensitive: Bool = false
    ) {
        self.id = id
        self.label = label
        self.text = text
        self.isSensitive = isSensitive
    }

    public func displayLabel(stepNumber: Int) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "第 \(stepNumber) 步" : trimmed
    }

    public var maskedPreviewText: String {
        if isSensitive {
            return "••••••"
        }
        return CardPresentationMetrics.analyzeText(text, maxPreviewChars: 48).previewText
    }

    public static func suggestsSensitive(forLabel label: String) -> Bool {
        let lower = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let keywords = ["密码", "口令", "密钥", "秘钥", "pass", "pwd", "secret", "token", "pin", "apikey", "api key"]
        return keywords.contains { lower.contains($0) }
    }
}

public struct ClipItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var groupId: UUID?
    public var isInHistory: Bool
    public var isPinned: Bool
    public var title: String?
    public var titlePinyinFull: String
    public var titlePinyinInitials: String
    public var contentType: ClipContentType
    public var plainText: String
    public var cardPreviewText: String
    public var contentPinyinFull: String
    public var contentPinyinInitials: String
    public var richDataFilename: String?
    public var richDataSha256: String?
    public var assetSha256: String?
    public var assetExt: String?
    public var thumbFilename: String?
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var ocrText: String?
    public var ocrPinyinInitials: String
    public var filePaths: [String]
    public var fileAttachments: [SyncedFileAttachment]
    public var groupUpdatedAt: Int64
    public var colorHex: String?
    public var contentHash: String
    public var sourceAppBundleId: String?
    public var sourceAppName: String?
    public var sourceAppPinyinInitials: String
    public var byteSize: Int
    public var copyCount: Int
    public var createdAt: Int64
    public var lastCopiedAt: Int64
    public var updatedAt: Int64
    public var followUpSteps: [ClipFollowUpStep]

    public var isProtectedFromAutoPurge: Bool {
        groupId != nil || isPinned
    }

    public var hasCustomTitle: Bool {
        guard let title else { return false }
        return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var hasFollowUpSteps: Bool {
        !followUpSteps.isEmpty
    }

    public var totalRelayStepCount: Int {
        1 + followUpSteps.count
    }

    public init(
        id: UUID = UUID(),
        groupId: UUID? = nil,
        isInHistory: Bool = true,
        isPinned: Bool = false,
        title: String? = nil,
        titlePinyinFull: String? = nil,
        titlePinyinInitials: String? = nil,
        contentType: ClipContentType,
        plainText: String,
        contentPinyinFull: String? = nil,
        contentPinyinInitials: String? = nil,
        richDataFilename: String? = nil,
        richDataSha256: String? = nil,
        assetSha256: String? = nil,
        assetExt: String? = nil,
        thumbFilename: String? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        ocrText: String? = nil,
        ocrPinyinInitials: String? = nil,
        filePaths: [String] = [],
        fileAttachments: [SyncedFileAttachment] = [],
        groupUpdatedAt: Int64? = nil,
        colorHex: String? = nil,
        contentHash: String,
        sourceAppBundleId: String? = nil,
        sourceAppName: String? = nil,
        sourceAppPinyinInitials: String? = nil,
        byteSize: Int = 0,
        copyCount: Int = 1,
        createdAt: Int64 = ClipTimestamp.nowMs(),
        lastCopiedAt: Int64 = ClipTimestamp.nowMs(),
        updatedAt: Int64 = ClipTimestamp.nowMs(),
        followUpSteps: [ClipFollowUpStep] = []
    ) {
        self.id = id
        self.groupId = groupId
        self.isInHistory = isInHistory
        self.isPinned = isPinned
        self.title = title

        if let tf = titlePinyinFull, let ti = titlePinyinInitials {
            self.titlePinyinFull = tf
            self.titlePinyinInitials = ti
        } else if let title, !title.isEmpty {
            let idx = PinyinFuzzySearchEngine.buildIndex(for: title)
            self.titlePinyinFull = idx.full
            self.titlePinyinInitials = idx.initials
        } else {
            self.titlePinyinFull = ""
            self.titlePinyinInitials = ""
        }

        self.contentType = contentType
        self.plainText = plainText
        self.cardPreviewText = CardPresentationMetrics.analyzeText(plainText, maxPreviewChars: 180).previewText

        if let cf = contentPinyinFull, let ci = contentPinyinInitials {
            self.contentPinyinFull = cf
            self.contentPinyinInitials = ci
        } else {
            let sample = String(plainText.prefix(1000))
            let idx = PinyinFuzzySearchEngine.buildIndex(for: sample)
            self.contentPinyinFull = idx.full
            self.contentPinyinInitials = idx.initials
        }

        self.richDataFilename = richDataFilename
        self.richDataSha256 = richDataSha256
        self.assetSha256 = assetSha256
        self.assetExt = assetExt
        self.thumbFilename = thumbFilename
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.ocrText = ocrText

        if let oi = ocrPinyinInitials {
            self.ocrPinyinInitials = oi
        } else if let ocrText, !ocrText.isEmpty {
            self.ocrPinyinInitials = PinyinFuzzySearchEngine.buildIndex(for: String(ocrText.prefix(1000))).initials
        } else {
            self.ocrPinyinInitials = ""
        }

        self.filePaths = filePaths
        self.fileAttachments = fileAttachments
        self.groupUpdatedAt = groupUpdatedAt ?? updatedAt
        self.colorHex = colorHex
        self.contentHash = contentHash
        self.sourceAppBundleId = sourceAppBundleId
        self.sourceAppName = sourceAppName

        if let si = sourceAppPinyinInitials {
            self.sourceAppPinyinInitials = si
        } else if let sourceAppName, !sourceAppName.isEmpty {
            self.sourceAppPinyinInitials = PinyinFuzzySearchEngine.buildIndex(for: sourceAppName).initials
        } else {
            self.sourceAppPinyinInitials = ""
        }

        self.byteSize = byteSize
        self.copyCount = copyCount
        self.createdAt = createdAt
        self.lastCopiedAt = lastCopiedAt
        self.updatedAt = updatedAt
        self.followUpSteps = followUpSteps
    }

    private enum CodingKeys: String, CodingKey {
        case id, groupId, isInHistory, isPinned, title, titlePinyinFull, titlePinyinInitials
        case contentType, plainText, cardPreviewText, contentPinyinFull, contentPinyinInitials
        case richDataFilename, richDataSha256, assetSha256, assetExt, thumbFilename, imageWidth, imageHeight
        case ocrText, ocrPinyinInitials, filePaths, fileAttachments, groupUpdatedAt, colorHex, contentHash
        case sourceAppBundleId, sourceAppName, sourceAppPinyinInitials
        case byteSize, copyCount, createdAt, lastCopiedAt, updatedAt, followUpSteps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.groupId = try c.decodeIfPresent(UUID.self, forKey: .groupId)
        self.isInHistory = try c.decodeIfPresent(Bool.self, forKey: .isInHistory) ?? true
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        let decodedTitle = try c.decodeIfPresent(String.self, forKey: .title)
        self.title = decodedTitle
        let tf = try c.decodeIfPresent(String.self, forKey: .titlePinyinFull) ?? ""
        let ti = try c.decodeIfPresent(String.self, forKey: .titlePinyinInitials) ?? ""
        if tf.isEmpty && ti.isEmpty, let decodedTitle, !decodedTitle.isEmpty {
            let idx = PinyinFuzzySearchEngine.buildIndex(for: decodedTitle)
            self.titlePinyinFull = idx.full
            self.titlePinyinInitials = idx.initials
        } else {
            self.titlePinyinFull = tf
            self.titlePinyinInitials = ti
        }
        self.contentType = try c.decode(ClipContentType.self, forKey: .contentType)
        let decodedPlainText = try c.decodeIfPresent(String.self, forKey: .plainText) ?? ""
        self.plainText = decodedPlainText
        self.cardPreviewText = try c.decodeIfPresent(String.self, forKey: .cardPreviewText)
            ?? CardPresentationMetrics.analyzeText(decodedPlainText, maxPreviewChars: 180).previewText
        let cf = try c.decodeIfPresent(String.self, forKey: .contentPinyinFull) ?? ""
        let ci = try c.decodeIfPresent(String.self, forKey: .contentPinyinInitials) ?? ""
        if cf.isEmpty && ci.isEmpty && !decodedPlainText.isEmpty {
            let idx = PinyinFuzzySearchEngine.buildIndex(for: String(decodedPlainText.prefix(1000)))
            self.contentPinyinFull = idx.full
            self.contentPinyinInitials = idx.initials
        } else {
            self.contentPinyinFull = cf
            self.contentPinyinInitials = ci
        }
        self.richDataFilename = try c.decodeIfPresent(String.self, forKey: .richDataFilename)
        self.richDataSha256 = try c.decodeIfPresent(String.self, forKey: .richDataSha256)
        self.assetSha256 = try c.decodeIfPresent(String.self, forKey: .assetSha256)
        self.assetExt = try c.decodeIfPresent(String.self, forKey: .assetExt)
        self.thumbFilename = try c.decodeIfPresent(String.self, forKey: .thumbFilename)
        self.imageWidth = try c.decodeIfPresent(Int.self, forKey: .imageWidth)
        self.imageHeight = try c.decodeIfPresent(Int.self, forKey: .imageHeight)
        let decodedOCR = try c.decodeIfPresent(String.self, forKey: .ocrText)
        self.ocrText = decodedOCR
        let oi = try c.decodeIfPresent(String.self, forKey: .ocrPinyinInitials) ?? ""
        if oi.isEmpty, let decodedOCR, !decodedOCR.isEmpty {
            self.ocrPinyinInitials = PinyinFuzzySearchEngine.buildIndex(for: String(decodedOCR.prefix(1000))).initials
        } else {
            self.ocrPinyinInitials = oi
        }
        self.filePaths = try c.decodeIfPresent([String].self, forKey: .filePaths) ?? []
        self.fileAttachments = try c.decodeIfPresent([SyncedFileAttachment].self, forKey: .fileAttachments) ?? []
        self.groupUpdatedAt = try c.decodeIfPresent(Int64.self, forKey: .groupUpdatedAt)
            ?? c.decode(Int64.self, forKey: .updatedAt)
        self.colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex)
        self.contentHash = try c.decode(String.self, forKey: .contentHash)
        self.sourceAppBundleId = try c.decodeIfPresent(String.self, forKey: .sourceAppBundleId)
        let decodedAppName = try c.decodeIfPresent(String.self, forKey: .sourceAppName)
        self.sourceAppName = decodedAppName
        let si = try c.decodeIfPresent(String.self, forKey: .sourceAppPinyinInitials) ?? ""
        if si.isEmpty, let decodedAppName, !decodedAppName.isEmpty {
            self.sourceAppPinyinInitials = PinyinFuzzySearchEngine.buildIndex(for: decodedAppName).initials
        } else {
            self.sourceAppPinyinInitials = si
        }
        self.byteSize = try c.decodeIfPresent(Int.self, forKey: .byteSize) ?? 0
        self.copyCount = try c.decodeIfPresent(Int.self, forKey: .copyCount) ?? 1
        self.createdAt = try c.decode(Int64.self, forKey: .createdAt)
        self.lastCopiedAt = try c.decode(Int64.self, forKey: .lastCopiedAt)
        self.updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
        self.followUpSteps = try c.decodeIfPresent([ClipFollowUpStep].self, forKey: .followUpSteps) ?? []
    }
}

public enum AutoPurgeOption: Equatable, Hashable, Codable, Sendable {
    case oneHour
    case twentyFourHours
    case threeDays
    case sevenDays
    case fourteenDays
    case thirtyDays
    case ninetyDays
    case customDays(Int)
    case customHours(Int)
    case never

    public var durationSeconds: TimeInterval? {
        switch self {
        case .oneHour: return 3600
        case .twentyFourHours: return 86_400
        case .threeDays: return 3 * 86_400
        case .sevenDays: return 7 * 86_400
        case .fourteenDays: return 14 * 86_400
        case .thirtyDays: return 30 * 86_400
        case .ninetyDays: return 90 * 86_400
        case .customDays(let days):
            let clamped = min(max(days, 1), 365)
            return TimeInterval(clamped) * 86_400
        case .customHours(let hours):
            let clamped = min(max(hours, 1), 8_760)
            return TimeInterval(clamped) * 3_600
        case .never: return nil
        }
    }

    public var displayName: String {
        switch self {
        case .oneHour: return "1 小时后"
        case .twentyFourHours: return "24 小时后"
        case .threeDays: return "3 天后"
        case .sevenDays: return "7 天后"
        case .fourteenDays: return "14 天后"
        case .thirtyDays: return "30 天后"
        case .ninetyDays: return "90 天后"
        case .customDays(let days): return "\(min(max(days, 1), 365)) 天后"
        case .customHours(let hours): return "\(min(max(hours, 1), 8_760)) 小时后"
        case .never: return "永不自动清除"
        }
    }
}

public enum SyncScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case persistentGroupsOnly
    case allHistoryAndGroups

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .persistentGroupsOnly: return "仅同步分组记录（默认推荐）"
        case .allHistoryAndGroups: return "全量同步（分组 + 剪贴板历史）"
        }
    }
}

public struct HotkeyBinding: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32
    public var hasActivationModifier: Bool {
        carbonModifiers & UInt32(cmdKey | optionKey | controlKey) != 0
    }

    public static let defaultCommandGrave = HotkeyBinding(
        keyCode: UInt32(kVK_ANSI_Grave),
        carbonModifiers: UInt32(cmdKey)
    )

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    public var displayString: String {
        var parts = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { parts += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { parts += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { parts += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { parts += "⌘" }
        parts += Self.keyCodeToDisplay(keyCode)
        return parts
    }

    public static func keyCodeToDisplay(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_ANSI_Grave: return "~"
        case kVK_Space: return "Space"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        default: return "Key(\(code))"
        }
    }
}

public enum BatchPasteOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case selectionOrder
    case pageOrder

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .selectionOrder: return "按选择顺序"
        case .pageOrder: return "按页面顺序"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .selectionOrder: return "list.number"
        case .pageOrder: return "arrow.up.arrow.down"
        }
    }
}

public enum BatchJoinSeparator: String, Codable, CaseIterable, Identifiable, Sendable {
    case newline
    case doubleNewline
    case tab
    case comma
    case caesura
    case semicolon
    case space
    case none

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .newline: return "换行 (↵)"
        case .doubleNewline: return "空行分段"
        case .tab: return "制表符 (Tab)"
        case .comma: return "逗号 (, )"
        case .caesura: return "顿号 (、)"
        case .semicolon: return "分号 (；)"
        case .space: return "空格"
        case .none: return "无缝拼接"
        }
    }

    public var shortTag: String {
        switch self {
        case .newline: return "换行"
        case .doubleNewline: return "空行"
        case .tab: return "Tab"
        case .comma: return "逗号"
        case .caesura: return "顿号"
        case .semicolon: return "分号"
        case .space: return "空格"
        case .none: return "无缝"
        }
    }

    public var rawSeparator: String {
        switch self {
        case .newline: return "\n"
        case .doubleNewline: return "\n\n"
        case .tab: return "\t"
        case .comma: return ", "
        case .caesura: return "、"
        case .semicolon: return "；"
        case .space: return " "
        case .none: return ""
        }
    }
}

public enum TextTransformAction: String, CaseIterable, Identifiable, Sendable {
    case trimAndCleanLines
    case joinSingleLine
    case formatJSON
    case wrapMarkdownCodeBlock
    case uppercase
    case lowercase
    case extractNumbers

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .trimAndCleanLines: return "去除首尾空白与多余空行"
        case .joinSingleLine: return "合并多行为单行"
        case .formatJSON: return "JSON 格式化美化"
        case .wrapMarkdownCodeBlock: return "包裹为 Markdown 代码块"
        case .uppercase: return "转为全大写"
        case .lowercase: return "转为全小写"
        case .extractNumbers: return "仅提取数字 / 单号"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .trimAndCleanLines: return "text.alignleft"
        case .joinSingleLine: return "arrow.right.to.line"
        case .formatJSON: return "curlybraces"
        case .wrapMarkdownCodeBlock: return "chevron.left.forwardslash.chevron.right"
        case .uppercase: return "textformat.size.larger"
        case .lowercase: return "textformat.size.smaller"
        case .extractNumbers: return "number"
        }
    }

    public func apply(to input: String) -> String {
        switch self {
        case .trimAndCleanLines:
            let lines = input
                .replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return lines.joined(separator: "\n")

        case .joinSingleLine:
            let parts = input
                .replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return parts.joined(separator: " ")

        case .formatJSON:
            guard let data = input.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
                  let str = String(data: pretty, encoding: .utf8) else {
                return input
            }
            return str

        case .wrapMarkdownCodeBlock:
            return MarkdownConverter.wrapFencedCode(input)

        case .uppercase:
            return input.uppercased()

        case .lowercase:
            return input.lowercased()

        case .extractNumbers:
            var runs: [String] = []
            var current = ""
            for ch in input {
                if ch.isASCII && ch.isNumber {
                    current.append(ch)
                } else if !current.isEmpty {
                    runs.append(current)
                    current = ""
                }
            }
            if !current.isEmpty { runs.append(current) }
            return runs.joined(separator: "\n")
        }
    }
}

public enum CardDensityMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case cozy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "紧凑高密（一屏 8~10 条）"
        case .standard: return "标准均衡（默认推荐）"
        case .cozy: return "宽松预览（更大图文区域）"
        }
    }

    public var maxUntitledTextLines: Int {
        switch self {
        case .compact: return 1
        case .standard: return 2
        case .cozy: return 3
        }
    }

    public var maxTitledBodyLines: Int {
        switch self {
        case .compact: return 1
        case .standard: return 1
        case .cozy: return 2
        }
    }

    public var imageViewportHeight: CGFloat {
        switch self {
        case .compact: return 46
        case .standard: return 58
        case .cozy: return 76
        }
    }

    public var cardVerticalPadding: CGFloat {
        switch self {
        case .compact: return 6
        case .standard: return 8
        case .cozy: return 10
        }
    }
}

public enum ImageViewportKind: Equatable, Sendable {
    case tallTopCrop   // aspect < 0.75 (mobile long screenshots, vertical posters)
    case standardFit   // 0.75 <= aspect <= 3.2 (normal screenshots, photos)
    case wideBanner    // aspect > 3.2 (ultra-wide strips, single-line formulas)

    public static func classify(width: Int?, height: Int?) -> ImageViewportKind {
        guard let w = width, let h = height, w > 0, h > 0 else { return .standardFit }
        let aspect = Double(w) / Double(h)
        if aspect < 0.75 { return .tallTopCrop }
        if aspect > 3.2 { return .wideBanner }
        return .standardFit
    }
}

public struct CardPresentationMetrics: Sendable, Equatable {
    public let previewText: String
    public let totalCharCount: Int
    public let totalLineCount: Int
    public let isLongText: Bool
    public let looksLikeCode: Bool
    public let overflowBadge: String?

    public static func analyzeText(_ raw: String, maxPreviewChars: Int = 320) -> CardPresentationMetrics {
        // Single-pass scan capped for preview extraction so giant logs never allocate huge `[String]` arrays
        let totalCharCount = raw.count
        var totalLineCount = 1
        for byte in raw.utf8 where byte == 0x0A { // '\n'
            totalLineCount += 1
        }

        let scanPrefix = raw.count > 4096 ? String(raw.prefix(4096)) : raw
        let normalized = scanPrefix.replacingOccurrences(of: "\r\n", with: "\n")
        var compactLines: [String] = []
        compactLines.reserveCapacity(8)
        var nonEmptyCount = 0
        var scannedChars = 0

        normalized.enumerateLines { line, stop in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return }
            nonEmptyCount += 1
            if compactLines.count < 8 && scannedChars < maxPreviewChars {
                compactLines.append(trimmed)
                scannedChars += trimmed.count + 1
            } else if nonEmptyCount > 4 {
                stop = true
            }
        }

        let joined = compactLines.joined(separator: "\n")
        let previewText = joined.count > maxPreviewChars
            ? String(joined.prefix(maxPreviewChars)) + "…"
            : joined

        let trimmedStart = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        let looksLikeCode = (trimmedStart.hasPrefix("{") && (raw.hasSuffix("}") || trimmedStart.hasSuffix("}")))
            || (trimmedStart.hasPrefix("[") && (raw.hasSuffix("]") || trimmedStart.hasSuffix("]")))
            || trimmedStart.contains("func ")
            || trimmedStart.contains("SELECT ")
            || trimmedStart.contains("import ")
            || trimmedStart.contains("def ")

        let isLongText = totalCharCount > 110 || nonEmptyCount > 3 || totalLineCount > 4
        let overflowBadge: String?
        if isLongText {
            let prefix = looksLikeCode ? "代码" : "\(totalCharCount) 字"
            overflowBadge = "\(prefix) · \(totalLineCount) 行"
        } else {
            overflowBadge = nil
        }

        return CardPresentationMetrics(
            previewText: previewText,
            totalCharCount: totalCharCount,
            totalLineCount: totalLineCount,
            isLongText: isLongText,
            looksLikeCode: looksLikeCode,
            overflowBadge: overflowBadge
        )
    }
}

public enum ClipTimestamp {
    private static let formatterLock = NSLock()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd"
        return f
    }()
    private static let fullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    public static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000.0)
    }

    public static func relativeDisplay(fromMs ms: Int64, now: Date = Date()) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            formatterLock.lock()
            defer { formatterLock.unlock() }
            return timeFormatter.string(from: date)
        } else if cal.isDateInYesterday(date) {
            return "昨天"
        } else {
            formatterLock.lock()
            defer { formatterLock.unlock() }
            return shortDateFormatter.string(from: date)
        }
    }

    private static let fileStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    public static func fullDisplay(fromMs ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return fullDateFormatter.string(from: date)
    }

    public static func fileStamp(fromMs ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return fileStampFormatter.string(from: date)
    }
}
