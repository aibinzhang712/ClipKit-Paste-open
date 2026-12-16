import Foundation

/// Availability is evaluated for a paste attempt, never from a row's body or
/// hover handler. Errors retain record identity even when filenames repeat.
public struct PasteItemIssue: Identifiable, Equatable, Sendable {
    public var id: UUID { itemID }
    public let itemID: UUID
    public let reasons: [String]
    public let missingPaths: [String]
    public let existingPaths: [String]

    public init(
        itemID: UUID,
        reasons: [String],
        missingPaths: [String] = [],
        existingPaths: [String] = []
    ) {
        self.itemID = itemID
        self.reasons = reasons
        self.missingPaths = missingPaths
        self.existingPaths = existingPaths
    }

    public var summary: String {
        let totalFiles = missingPaths.count + existingPaths.count
        if totalFiles > 1 && !missingPaths.isEmpty {
            let firstMissing = URL(fileURLWithPath: missingPaths[0]).lastPathComponent
            if missingPaths.count == 1 {
                return "共 \(totalFiles) 个文件，1 个缺失：\(firstMissing)"
            }
            return "共 \(totalFiles) 个文件，\(missingPaths.count) 个缺失：\(firstMissing) 等"
        }
        guard let first = reasons.first else { return "原始内容不可用" }
        return reasons.count > 1 ? "\(first)（另有 \(reasons.count - 1) 个问题）" : first
    }

    public var detail: String {
        var lines = reasons
        if !existingPaths.isEmpty && !missingPaths.isEmpty {
            let availableNames = existingPaths.map { URL(fileURLWithPath: $0).lastPathComponent }
            lines.append("仍可用（\(existingPaths.count)）：\(availableNames.joined(separator: "、"))")
        }
        return lines.joined(separator: "\n")
    }
}

enum PasteItemAvailability {
    static func issues(for items: [ClipItem], plainTextOnly: Bool, assets: AssetStore) throws -> [PasteItemIssue] {
        if plainTextOnly { return [] }
        var issues: [PasteItemIssue] = []
        for item in items {
            try Task.checkCancellation()
            let paths: [String]
            switch item.contentType {
            case .image:
                guard let sha = item.assetSha256 else {
                    issues.append(PasteItemIssue(itemID: item.id, reasons: ["原图片未保存在本机，请重新复制或等待附件同步"]))
                    continue
                }
                paths = [assets.assetURL(sha256: sha, ext: item.assetExt ?? "png").path]
            case .file:
                guard !item.filePaths.isEmpty else {
                    issues.append(PasteItemIssue(itemID: item.id, reasons: ["没有可用的原文件路径，请重新复制文件"]))
                    continue
                }
                paths = assets.resolvedFileURLs(for: item).map(\.path)
            default: continue
            }
            var reasons: [String] = []
            var missingPaths: [String] = []
            var existingPaths: [String] = []
            for (idx, path) in paths.enumerated() {
                try Task.checkCancellation()
                let originalPath = (item.contentType == .file && item.filePaths.indices.contains(idx)) ? item.filePaths[idx] : path
                let name = URL(fileURLWithPath: originalPath).lastPathComponent
                if !FileManager.default.fileExists(atPath: path) {
                    if item.contentType == .file { missingPaths.append(originalPath) }
                    reasons.append(item.contentType == .image
                        ? "原图片不在本机，请重新复制或等待附件同步"
                        : "找不到原文件（或未授权访问该文件夹）：\(name)")
                } else if !FileManager.default.isReadableFile(atPath: path) {
                    if item.contentType == .file { missingPaths.append(originalPath) }
                    reasons.append("无权读取原文件，请在“系统设置 → 隐私与安全性 → 文件与文件夹”中允许 ClipKit Paste：\(name)")
                } else if item.contentType == .image,
                          let size = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size == 0 {
                    reasons.append("原图片文件为空，请重新复制")
                } else if item.contentType == .file {
                    existingPaths.append(path)
                }
            }
            if !reasons.isEmpty {
                issues.append(PasteItemIssue(
                    itemID: item.id,
                    reasons: reasons,
                    missingPaths: missingPaths,
                    existingPaths: existingPaths
                ))
            }
        }
        return issues
    }
}
