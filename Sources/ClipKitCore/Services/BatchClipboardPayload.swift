import AppKit
import Foundation

extension NSPasteboard {
    /// Writes standardized file URLs using pure modern `writeObjects([NSURL])`, which
    /// natively populates `public.file-url`, `NSFilenamesPboardType`, and Finder URL flavors
    /// without corrupting pasteboard items via legacy `addTypes` mixing.
    @discardableResult
    func writeNativeFileURLs(_ urls: [URL]) -> Bool {
        let standardized = urls.map { $0.standardizedFileURL as NSURL }
        guard !standardized.isEmpty else { return false }
        clearContents()
        return writeObjects(standardized)
    }
}

/// One immutable clipboard publication for the whole selection. No later item
/// can replace bytes while an editor is still importing an earlier attachment.
struct BatchClipboardPayload: Sendable {
    enum Storage: Sendable {
        case fileURLs([URL])
        case items([[String: Data]])
    }

    let storage: Storage
    let count: Int
    let containsAttachments: Bool

    func write(to board: NSPasteboard) -> Int? {
        switch storage {
        case .fileURLs(let urls):
            guard board.writeNativeFileURLs(urls) else { return nil }
            return board.changeCount
        case .items(let objects):
            let items = objects.map { formats in
                let item = NSPasteboardItem()
                for (type, bytes) in formats { item.setData(bytes, forType: .init(type)) }
                return item
            }
            guard !items.isEmpty else { return nil }
            board.clearContents()
            guard board.writeObjects(items) else { return nil }
            return board.changeCount
        }
    }
}

enum BatchClipboardError: LocalizedError {
    case missing(String), tooLarge, encodeFailed
    case unavailable([PasteItemIssue])
    var errorDescription: String? {
        switch self {
        case .missing(let name): return "原始内容不可用：\(name)"
        case .unavailable(let issues): return "\(issues.count) 项原始内容不可用，本次未复制或粘贴"
        case .tooLarge: return "本批图文附件超过 256 MB，请减少所选内容后重试"
        case .encodeFailed: return "无法准备完整图文内容，剪贴板未改动"
        }
    }
}

enum BatchClipboardBuilder {
    private static let maximumAttachmentBytes: Int64 = 256 * 1024 * 1024

    static func build(items: [ClipItem], separator: BatchJoinSeparator, plainTextOnly: Bool, assets: AssetStore) throws -> BatchClipboardPayload {
        try Task.checkCancellation()
        guard !items.isEmpty else { throw BatchClipboardError.encodeFailed }
        let issues = try PasteItemAvailability.issues(for: items, plainTextOnly: plainTextOnly, assets: assets)
        guard issues.isEmpty else { throw BatchClipboardError.unavailable(issues) }
        let textTypes: Set<ClipContentType> = [.text, .rtf, .html, .url, .color]
        let hasAttachments = !plainTextOnly && items.contains { !textTypes.contains($0.contentType) }
        if plainTextOnly || !hasAttachments {
            let text = items.map { $0.contentType == .file ? $0.filePaths.joined(separator: "\n") : $0.plainText }.joined(separator: separator.rawSeparator)
            return BatchClipboardPayload(storage: .items([[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]]), count: items.count, containsAttachments: false)
        }
        // Native multiple-image/file paste: one URL per original, one key event.
        // Files are kept at their existing stable locations; no temporary preview.
        if items.allSatisfy({ $0.contentType == .image || $0.contentType == .file }) {
            let urls = try items.flatMap { item -> [URL] in
                try preparing(item) {
                try Task.checkCancellation()
                if item.contentType == .image { return [try originalImage(item, assets: assets)] }
                let resolved = assets.resolvedFileURLs(for: item)
                guard !resolved.isEmpty else { throw BatchClipboardError.missing("文件") }
                return try resolved.map { url in
                    guard FileManager.default.fileExists(atPath: url.path) else { throw BatchClipboardError.missing(url.lastPathComponent) }
                    return url
                }
                }
            }
            return BatchClipboardPayload(storage: .fileURLs(urls), count: items.count, containsAttachments: true)
        }

        // Standard native rich document plus self-contained HTML. Both contain
        // every original text and attachment in the selected order. No single-
        // image format is advertised that could shadow the rest of the batch.
        return try autoreleasepool {
            let document = NSMutableAttributedString(string: "")
            var html = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>"
            var plain: [String] = []
            var used: Int64 = 0
            for (index, item) in items.enumerated() {
                try Task.checkCancellation()
                if index > 0 {
                    document.append(NSAttributedString(string: separator.rawSeparator))
                    html += escaped(separator.rawSeparator)
                }
                try preparing(item) {
                switch item.contentType {
                case .image:
                    let url = try originalImage(item, assets: assets)
                    let bytes = try readAttachment(url, used: &used)
                    let wrapper = FileWrapper(regularFileWithContents: bytes)
                    wrapper.preferredFilename = "clipkit-\(index).\(item.assetExt ?? "png")"
                    document.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
                    let ext = (item.assetExt ?? "png").lowercased()
                    let mime = ext == "jpg" || ext == "jpeg" ? "image/jpeg" : ext == "tif" || ext == "tiff" ? "image/tiff" : "image/\(ext)"
                    html += "<img src=\"data:\(mime);base64,\(bytes.base64EncodedString())\" alt=\"\">"
                case .file:
                    let resolved = assets.resolvedFileURLs(for: item)
                    guard !resolved.isEmpty else { throw BatchClipboardError.missing("文件") }
                    for url in resolved {
                        try Task.checkCancellation()
                        guard FileManager.default.fileExists(atPath: url.path) else { throw BatchClipboardError.missing(url.lastPathComponent) }
                        // FileWrapper also preserves folder structure. Preflight
                        // its total size before loading any directory contents.
                        try reserveSize(url, used: &used)
                        let wrapper = try FileWrapper(url: url, options: .immediate)
                        wrapper.preferredFilename = "\(index)-\(url.lastPathComponent)"
                        document.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
                        html += "<a href=\"\(escaped(url.absoluteString))\">\(escaped(url.lastPathComponent))</a>"
                    }
                    plain.append(item.filePaths.joined(separator: "\n"))
                case .rtf:
                    if !plainTextOnly,
                       let richFile = item.richDataFilename,
                       let rtfData = assets.loadRichData(filename: richFile),
                       let richAttr = NSAttributedString(rtf: rtfData, documentAttributes: nil) {
                        document.append(richAttr)
                    } else {
                        document.append(NSAttributedString(string: item.plainText))
                    }
                    html += escaped(item.plainText)
                    plain.append(item.plainText)
                case .text, .html, .url, .color:
                    document.append(NSAttributedString(string: item.plainText))
                    html += escaped(item.plainText)
                    plain.append(item.plainText)
                }
                }
            }
            html += "</body></html>"
            try Task.checkCancellation()
            guard let rtfd = document.rtfd(from: NSRange(location: 0, length: document.length), documentAttributes: [:]) else { throw BatchClipboardError.encodeFailed }
            return BatchClipboardPayload(storage: .items([[
                NSPasteboard.PasteboardType.rtfd.rawValue: rtfd,
                NSPasteboard.PasteboardType.html.rawValue: Data(html.utf8),
                NSPasteboard.PasteboardType.string.rawValue: Data(plain.joined(separator: separator.rawSeparator).utf8)
            ]]), count: items.count, containsAttachments: true)
        }
    }

    private static func originalImage(_ item: ClipItem, assets: AssetStore) throws -> URL {
        guard let sha = item.assetSha256 else { throw BatchClipboardError.missing("图片") }
        let url = assets.assetURL(sha256: sha, ext: item.assetExt ?? "png")
        guard FileManager.default.fileExists(atPath: url.path) else { throw BatchClipboardError.missing(url.lastPathComponent) }
        return url
    }
    private static func preparing<T>(_ item: ClipItem, _ operation: () throws -> T) throws -> T {
        do { return try operation() }
        catch is CancellationError { throw CancellationError() }
        catch let error as BatchClipboardError {
            if case .missing(let name) = error {
                throw BatchClipboardError.unavailable([PasteItemIssue(itemID: item.id, reasons: ["原始内容不可用：\(name)"])])
            }
            throw error
        } catch {
            throw BatchClipboardError.unavailable([PasteItemIssue(itemID: item.id, reasons: [error.localizedDescription])])
        }
    }
    private static func addSize(_ size: Int64, used: inout Int64) throws {
        guard size >= 0, size <= maximumAttachmentBytes - used else { throw BatchClipboardError.tooLarge }
        used += size
    }
    private static func reserveSize(_ url: URL, used: inout Int64) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw BatchClipboardError.missing("符号链接：\(url.lastPathComponent)") }
        if values.isDirectory == true {
            guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey, .isSymbolicLinkKey]) else { throw BatchClipboardError.missing(url.lastPathComponent) }
            var entries = 0
            for case let child as URL in enumerator {
                try Task.checkCancellation()
                entries += 1
                guard entries <= 5000 else { throw BatchClipboardError.tooLarge }
                let childValues = try child.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .isSymbolicLinkKey])
                guard childValues.isSymbolicLink != true else { throw BatchClipboardError.missing("符号链接：\(child.lastPathComponent)") }
                if childValues.isDirectory != true { try addSize(Int64(childValues.fileSize ?? 0), used: &used) }
            }
        } else { try addSize(Int64(values.fileSize ?? 0), used: &used) }
    }
    private static func readAttachment(_ url: URL, used: inout Int64) throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try addSize(Int64(size), used: &used)
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "<br>")
    }
}
