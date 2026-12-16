import Foundation

enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general, appearance, notifications, history, groups, iCloud, privacy, about

    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "通用"
        case .appearance: return "外观"
        case .notifications: return "通知与声音"
        case .history: return "历史记录"
        case .groups: return "分组"
        case .iCloud: return "iCloud"
        case .privacy: return "隐私与权限"
        case .about: return "关于"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .notifications: return "bell.badge"
        case .history: return "clock.arrow.circlepath"
        case .groups: return "folder"
        case .iCloud: return "icloud"
        case .privacy: return "hand.raised"
        case .about: return "info.circle"
        }
    }

    var keywords: String {
        switch self {
        case .general: return "启动 开机 登录 快捷键 呼出 热键 接力 联动 后续 密码 脱敏 清空 迷你 位置 倒计时 超时 自动清空 槽位 盲打 钉图 翻译"
        case .appearance: return "窗口 面板 位置 尺寸 玻璃 透明度 密度 光标 震动 触控板 Force Touch"
        case .notifications: return "刘海 通知 提示 成功 复制 粘贴 报错 声音 音效 震动 触控板 强度 试震 触觉"
        case .history: return "历史 记录 保存 清理 删除 时间 条数 保留 图片 文字识别 OCR"
        case .groups: return "分组 文件夹 新建 重命名 导出 备份 恢复 副本"
        case .iCloud: return "同步 iCloud 云盘 图片 文件 附件 限制"
        case .privacy: return "隐私 权限 剪贴板 辅助功能 敏感 密码 忽略 排除 应用 监听 短文本 大图"
        case .about: return "关于 图标 版本 ClipKit Paste"
        }
    }

    func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        return terms.allSatisfy { (title + " " + keywords).localizedStandardContains(String($0)) }
    }

    static func restored(from rawValue: String) -> Self {
        rawValue == "shortcuts" ? .general : (Self(rawValue: rawValue) ?? .general)
    }
}

extension CardDensityMode {
    var settingsTitle: String {
        switch self {
        case .compact: return "紧凑"
        case .standard: return "标准"
        case .cozy: return "宽松"
        }
    }
}

extension SyncScope {
    var settingsTitle: String {
        self == .persistentGroupsOnly ? "仅分组记录" : "分组与历史记录"
    }
}
