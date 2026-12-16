import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public final class AssetStore: @unchecked Sendable {
    public let baseDirectory: URL
    public let assetsDirectory: URL
    public let thumbsDirectory: URL
    public let richDirectory: URL
    public let fileCopiesDirectory: URL

    /// Strictly thumbnail-only cache with a tight 8 MiB decoded-bitmap budget (never caches full-res originals).
    private let thumbCache = NSCache<NSString, NSImage>()
    private let fm = FileManager.default

    public static let thumbnailMaxPixelSize: Int = 320

    public init(baseDirectory: URL? = nil) {
        let root: URL
        if let baseDirectory {
            root = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            root = appSupport.appendingPathComponent("ClipKitPaste", isDirectory: true)
        }
        self.baseDirectory = root
        self.assetsDirectory = root.appendingPathComponent("Assets", isDirectory: true)
        self.thumbsDirectory = root.appendingPathComponent("Thumbs", isDirectory: true)
        self.richDirectory = root.appendingPathComponent("Rich", isDirectory: true)
        self.fileCopiesDirectory = root.appendingPathComponent("FileCopies", isDirectory: true)

        thumbCache.countLimit = 28
        thumbCache.totalCostLimit = 4 * 1024 * 1024
        try? fm.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: thumbsDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: richDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: fileCopiesDirectory, withIntermediateDirectories: true)
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(of string: String) -> String {
        sha256Hex(of: Data(string.utf8))
    }

    public struct SavedImageResult: Sendable {
        public let sha256: String
        public let ext: String
        public let thumbFilename: String
        public let width: Int
        public let height: Int
        public let byteSize: Int
    }

    public static func streamSha256Hex(of fileURL: URL) -> (sha256: String, byteSize: Int)? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var total = 0
        while let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
            total += chunk.count
        }
        guard total > 0 else { return nil }
        let sha = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (sha, total)
    }

    /// Writes PNG asset and generates a bounded 320px thumbnail via streaming ImageIO from disk
    /// so raw PNG bytes and full-resolution decode buffers are never held simultaneously in RAM.
    public func saveImage(pngData: Data) -> SavedImageResult? {
        guard !pngData.isEmpty else { return nil }
        let tempURL = assetsDirectory.appendingPathComponent(".incoming-\(UUID().uuidString).png")
        do {
            try pngData.write(to: tempURL, options: .atomic)
        } catch {
            try? fm.removeItem(at: tempURL)
            return nil
        }
        return saveImageFromFile(at: tempURL, deleteSourceAfterSave: true)
    }

    /// Saves a PNG file on disk into content-addressed storage and generates a 320px thumbnail
    /// directly via file-backed `CGImageSourceCreateWithURL` (zero full-file heap `Data` copy).
    public func saveImageFromFile(at sourceURL: URL, deleteSourceAfterSave: Bool = false) -> SavedImageResult? {
        defer {
            if deleteSourceAfterSave && fm.fileExists(atPath: sourceURL.path) {
                try? fm.removeItem(at: sourceURL)
            }
        }
        guard let (sha, byteSize) = Self.streamSha256Hex(of: sourceURL) else { return nil }
        return autoreleasepool {
            let ext = "png"
            let assetURL = assetsDirectory.appendingPathComponent("\(sha).\(ext)")
            if !fm.fileExists(atPath: assetURL.path) {
                do {
                    if deleteSourceAfterSave {
                        try fm.moveItem(at: sourceURL, to: assetURL)
                    } else {
                        let tempURL = assetsDirectory.appendingPathComponent(".copy-\(UUID().uuidString).png")
                        do {
                            try fm.copyItem(at: sourceURL, to: tempURL)
                            try fm.moveItem(at: tempURL, to: assetURL)
                        } catch {
                            try? fm.removeItem(at: tempURL)
                            if !fm.fileExists(atPath: assetURL.path) { return nil }
                        }
                    }
                } catch {
                    if !fm.fileExists(atPath: assetURL.path) { return nil }
                }
            }

            var pixelWidth = 0
            var pixelHeight = 0
            let sourceOpts: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false
            ]
            let thumbFilename = "\(sha)_thumb.png"
            let thumbURL = thumbsDirectory.appendingPathComponent(thumbFilename)
            if let source = CGImageSourceCreateWithURL(assetURL as CFURL, sourceOpts as CFDictionary) {
                if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                    pixelWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                    pixelHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                }
                if !fm.fileExists(atPath: thumbURL.path) {
                    _ = writeThumbnailPNG(from: source, to: thumbURL, maxPixelSize: Self.thumbnailMaxPixelSize)
                }
            }

            return SavedImageResult(
                sha256: sha,
                ext: ext,
                thumbFilename: thumbFilename,
                width: pixelWidth,
                height: pixelHeight,
                byteSize: byteSize
            )
        }
    }

    public func assetURL(sha256: String, ext: String = "png") -> URL {
        assetsDirectory.appendingPathComponent("\(sha256).\(ext)")
    }

    public func thumbURL(filename: String) -> URL {
        thumbsDirectory.appendingPathComponent(filename)
    }

    /// Loads a bounded thumbnail (`<= 320px`) for list display. If the thumbnail file is missing on disk,
    /// regenerates a 320px thumbnail from the original asset via ImageIO — NEVER loads full-resolution bitmaps into RAM.
    public func loadThumbnail(filename: String?, fallbackSha: String?, ext: String = "png") -> NSImage? {
        let resolvedName = filename ?? fallbackSha.map { "\($0)_thumb.png" }
        if let resolvedName {
            let key = "thumb:\(resolvedName)" as NSString
            if let cached = thumbCache.object(forKey: key) {
                return cached
            }
            let url = thumbURL(filename: resolvedName)
            if fm.fileExists(atPath: url.path),
               let (img, cost) = decodeBoundedImage(at: url, maxPixelSize: Self.thumbnailMaxPixelSize) {
                thumbCache.setObject(img, forKey: key, cost: cost)
                return img
            }
        }

        if let fallbackSha {
            let origURL = assetURL(sha256: fallbackSha, ext: ext)
            guard fm.fileExists(atPath: origURL.path) else { return nil }
            let generatedName = resolvedName ?? "\(fallbackSha)_thumb.png"
            let targetThumbURL = thumbURL(filename: generatedName)
            let key = "thumb:\(generatedName)" as NSString

            return autoreleasepool {
                let sourceOpts: [CFString: Any] = [
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceShouldCacheImmediately: false
                ]
                guard let source = CGImageSourceCreateWithURL(origURL as CFURL, sourceOpts as CFDictionary) else {
                    return nil
                }
                if let cgImage = makeThumbnailCGImage(from: source, maxPixelSize: Self.thumbnailMaxPixelSize) {
                    _ = writeCGImageAsPNG(cgImage, to: targetThumbURL)
                    let img = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    let cost = cgImage.bytesPerRow * cgImage.height
                    thumbCache.setObject(img, forKey: key, cost: cost)
                    return img
                }
                return nil
            }
        }
        return nil
    }

    /// Reads raw original image bytes from disk without decoding or caching any bitmap in memory.
    public func loadOriginalData(sha256: String, ext: String = "png") -> Data? {
        let url = assetURL(sha256: sha256, ext: ext)
        return try? Data(contentsOf: url)
    }

    /// Loads a short-lived original `NSImage` on demand without storing it in any memory cache.
    public func loadOriginalImage(sha256: String, ext: String = "png") -> NSImage? {
        let url = assetURL(sha256: sha256, ext: ext)
        return NSImage(contentsOf: url)
    }

    public func clearMemoryCaches() {
        thumbCache.removeAllObjects()
    }

    public func saveRichData(_ data: Data, ext: String) -> String? {
        let filename = "\(UUID().uuidString).\(ext)"
        let url = richDirectory.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: .atomic)
            return filename
        } catch {
            return nil
        }
    }

    public func loadRichData(filename: String) -> Data? {
        let url = richDirectory.appendingPathComponent(filename)
        return try? Data(contentsOf: url)
    }

    public func pruneOrphanAssets(
        referencedShas: Set<String>,
        referencedRichFiles: Set<String>,
        protectedShas: Set<String> = [],
        protectedRichFiles: Set<String> = [],
        recentGraceSeconds: TimeInterval = 15.0
    ) {
        let keepShas = referencedShas.union(protectedShas)
        let keepRich = referencedRichFiles.union(protectedRichFiles)
        let cutoffDate = Date().addingTimeInterval(-max(0, recentGraceSeconds))

        func isRecentlyModified(_ url: URL) -> Bool {
            guard recentGraceSeconds > 0,
                  let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else {
                return false
            }
            return mod > cutoffDate
        }

        if let assetFiles = try? fm.contentsOfDirectory(at: assetsDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in assetFiles {
                let sha = url.deletingPathExtension().lastPathComponent
                if !keepShas.contains(sha) && !isRecentlyModified(url) {
                    try? fm.removeItem(at: url)
                }
            }
        }
        if let thumbFiles = try? fm.contentsOfDirectory(at: thumbsDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in thumbFiles {
                let name = url.deletingPathExtension().lastPathComponent
                let sha = name.replacingOccurrences(of: "_thumb", with: "")
                if !keepShas.contains(sha) && !isRecentlyModified(url) {
                    try? fm.removeItem(at: url)
                    thumbCache.removeObject(forKey: "thumb:\(url.lastPathComponent)" as NSString)
                }
            }
        }
        if let richFiles = try? fm.contentsOfDirectory(at: richDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in richFiles {
                if !keepRich.contains(url.lastPathComponent) && !isRecentlyModified(url) {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    public func pruneFileCopies(keeping ids: Set<UUID>, recentGraceSeconds: TimeInterval = 60) {
        let cutoff = Date().addingTimeInterval(-max(0, recentGraceSeconds))
        for url in (try? fm.contentsOfDirectory(at: fileCopiesDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            guard let id = UUID(uuidString: url.lastPathComponent), !ids.contains(id),
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date <= cutoff else { continue }
            try? fm.removeItem(at: url)
        }
    }

    /// Resolves each file entry of a `.file` ClipItem to its existing local path,
    /// transparently falling back to any preserved portable copy in `FileCopies/<id>/<index>/`.
    public func resolvedFileURLs(for item: ClipItem) -> [URL] {
        guard item.contentType == .file else { return [] }
        var result: [URL] = []
        result.reserveCapacity(item.filePaths.count)
        for (index, path) in item.filePaths.enumerated() {
            if fm.fileExists(atPath: path) {
                result.append(URL(fileURLWithPath: path))
            } else if let copyURL = localFileCopyURL(for: item.id, rootIndex: index, originalPath: path) {
                result.append(copyURL)
            } else {
                result.append(URL(fileURLWithPath: path))
            }
        }
        return result
    }

    public func localFileCopyURL(for itemId: UUID, rootIndex: Int, originalPath: String) -> URL? {
        let name = URL(fileURLWithPath: originalPath).lastPathComponent
        guard !name.isEmpty else { return nil }
        let candidate = fileCopiesDirectory
            .appendingPathComponent(itemId.uuidString, isDirectory: true)
            .appendingPathComponent(String(rootIndex), isDirectory: true)
            .appendingPathComponent(name)
        return fm.fileExists(atPath: candidate.path) ? candidate : nil
    }

    public func hasLocalFileCopy(for item: ClipItem) -> Bool {
        guard item.contentType == .file, !item.filePaths.isEmpty else { return false }
        for (index, path) in item.filePaths.enumerated() {
            if localFileCopyURL(for: item.id, rootIndex: index, originalPath: path) == nil {
                return false
            }
        }
        return true
    }

    /// Streams regular files/directories into `FileCopies/<itemId>/` when within `limits`.
    /// Skips symbolic links and oversized files so temporary or giant media never bloat disk.
    @discardableResult
    public func saveLocalFileCopies(for itemId: UUID, filePaths: [String], limits: FileSyncLimits) -> [SyncedFileAttachment]? {
        guard !filePaths.isEmpty else { return nil }
        let itemRoot = fileCopiesDirectory.appendingPathComponent(itemId.uuidString, isDirectory: true)
        var descriptors: [SyncedFileAttachment] = []
        var totalBytes: Int64 = 0
        var entryCount = 0

        // Preflight all files/folders before copying any bytes
        for (index, path) in filePaths.enumerated() {
            let rootURL = URL(fileURLWithPath: path)
            guard fm.fileExists(atPath: path),
                  let values = try? rootURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isSymbolicLink != true else {
                return nil
            }
            entryCount += 1
            guard entryCount <= limits.maximumEntries else { return nil }
            let isDir = values.isDirectory == true
            let size = isDir ? 0 : Int64(values.fileSize ?? 0)
            guard size <= limits.fileBytes, size <= limits.recordBytes - totalBytes else { return nil }
            totalBytes += size
            descriptors.append(SyncedFileAttachment(rootIndex: index, relativePath: rootURL.lastPathComponent, isDirectory: isDir, byteSize: size))

            if isDir, let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]) {
                let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
                for case let child as URL in enumerator {
                    guard let childVals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]),
                          childVals.isSymbolicLink != true else { return nil }
                    entryCount += 1
                    guard entryCount <= limits.maximumEntries else { return nil }
                    let childIsDir = childVals.isDirectory == true
                    let childSize = childIsDir ? 0 : Int64(childVals.fileSize ?? 0)
                    guard childSize <= limits.fileBytes, childSize <= limits.recordBytes - totalBytes else { return nil }
                    totalBytes += childSize
                    let childPath = child.resolvingSymlinksInPath().standardizedFileURL.path
                    guard childPath.hasPrefix(canonicalRoot + "/") else { return nil }
                    let rel = rootURL.lastPathComponent + "/" + String(childPath.dropFirst(canonicalRoot.count + 1))
                    descriptors.append(SyncedFileAttachment(rootIndex: index, relativePath: rel, isDirectory: childIsDir, byteSize: childSize))
                }
            }
        }

        let stagingRoot = fileCopiesDirectory.appendingPathComponent(".staging-\(itemId.uuidString)-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            for (index, path) in filePaths.enumerated() {
                let source = URL(fileURLWithPath: path)
                let indexDir = stagingRoot.appendingPathComponent(String(index), isDirectory: true)
                try fm.createDirectory(at: indexDir, withIntermediateDirectories: true)
                let dest = indexDir.appendingPathComponent(source.lastPathComponent)
                try fm.copyItem(at: source, to: dest)
            }
            if fm.fileExists(atPath: itemRoot.path) {
                try fm.removeItem(at: itemRoot)
            }
            try fm.moveItem(at: stagingRoot, to: itemRoot)
            return descriptors
        } catch {
            try? fm.removeItem(at: stagingRoot)
            return nil
        }
    }

    public func removeLocalFileCopies(for itemId: UUID) {
        let itemRoot = fileCopiesDirectory.appendingPathComponent(itemId.uuidString, isDirectory: true)
        if fm.fileExists(atPath: itemRoot.path) {
            try? fm.removeItem(at: itemRoot)
        }
    }

    /// Computes total disk bytes used by `FileCopies` (call off main thread).
    public func localFileCopiesDiskUsageBytes() -> Int64 {
        guard let enumerator = fm.enumerator(
            at: fileCopiesDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    // MARK: - ImageIO Helpers

    private func decodeBoundedImage(at url: URL, maxPixelSize: Int) -> (NSImage, Int)? {
        autoreleasepool {
            let sourceOpts: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary),
                  let cgImage = makeThumbnailCGImage(from: source, maxPixelSize: maxPixelSize) else {
                return nil
            }
            let img = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            let cost = cgImage.bytesPerRow * cgImage.height
            return (img, cost)
        }
    }

    private func makeThumbnailCGImage(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
    }

    @discardableResult
    private func writeThumbnailPNG(from source: CGImageSource, to url: URL, maxPixelSize: Int) -> Bool {
        guard let cgImage = makeThumbnailCGImage(from: source, maxPixelSize: maxPixelSize) else {
            return false
        }
        return writeCGImageAsPNG(cgImage, to: url)
    }

    @discardableResult
    private func writeCGImageAsPNG(_ cgImage: CGImage, to url: URL) -> Bool {
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            try? fm.removeItem(at: tempURL)
            return false
        }
        do {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: url)
            }
            return true
        } catch {
            try? fm.removeItem(at: tempURL)
            return false
        }
    }
}
