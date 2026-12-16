import Foundation

public struct ClipboardNotice: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case copySuccess, pasteSuccess, pasteError, capturePaused, captureResumed
    }

    public let id = UUID()
    public let kind: Kind
    public let count: Int
    public let detail: String

    public init(kind: Kind, count: Int = 1, detail: String) {
        self.kind = kind
        self.count = count
        self.detail = detail
    }

    var title: String {
        switch kind {
        case .copySuccess: return "已复制"
        case .pasteSuccess: return "已粘贴"
        case .pasteError: return "粘贴失败"
        case .capturePaused: return "已暂停监听"
        case .captureResumed: return "已恢复监听"
        }
    }

    var symbol: String {
        switch kind {
        case .copySuccess, .pasteSuccess: return "checkmark.circle.fill"
        case .pasteError: return "exclamationmark.circle.fill"
        case .capturePaused: return "pause.circle.fill"
        case .captureResumed: return "play.circle.fill"
        }
    }
}
