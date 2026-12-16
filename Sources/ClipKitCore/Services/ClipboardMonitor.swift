import AppKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
public final class ClipboardMonitor {
    /// Strictly password-manager concealed types (never block screenshot overlays like iShot Pro).
    private static let concealedTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "com.agilebits.onepassword",
        "com.typeit4me.clipping",
        "Pasteboard generator type"
    ]

    private let assetStore: AssetStore
    private let settings: AppSettings
    private let captureQueue = DispatchQueue(
        label: "com.aibinzhang.ClipKitPaste.capture",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )
    private var timer: Timer?
    private var isStarted: Bool = false
    private var monitorGeneration: UInt64 = 0
    private var lastChangeCount: Int
    private var selfSuppressedChangeCount: Int?
    private var pauseTimer: Timer?
    public private(set) var pauseResumeDate: Date?
    public var onPauseStateChanged: ((Bool, Date?) -> Void)?
    public var isPaused: Bool = false {
        didSet {
            guard oldValue != isPaused else { return }
            monitorGeneration &+= 1
            if !isPaused {
                pauseTimer?.invalidate()
                pauseTimer = nil
                pauseResumeDate = nil
                lastChangeCount = NSPasteboard.general.changeCount
            }
            if isStarted {
                if isPaused {
                    timer?.invalidate()
                    timer = nil
                } else {
                    scheduleTimer()
                }
            }
            onPauseStateChanged?(isPaused, pauseResumeDate)
        }
    }
    public var onCaptured: ((ClipItem) -> Void)?

    public func pauseCapture(forMinutes minutes: Int?) {
        pauseTimer?.invalidate()
        pauseTimer = nil
        if let minutes, minutes > 0 {
            let resumeAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
            pauseResumeDate = resumeAt
            isPaused = true
            if isPaused {
                // Ensure UI receives updated deadline even if already paused
                onPauseStateChanged?(true, resumeAt)
            }
            let t = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resumeCapture()
                }
            }
            pauseTimer = t
        } else {
            pauseResumeDate = nil
            isPaused = true
            onPauseStateChanged?(true, nil)
        }
    }

    public func resumeCapture() {
        pauseTimer?.invalidate()
        pauseTimer = nil
        pauseResumeDate = nil
        if isPaused {
            isPaused = false
        } else {
            onPauseStateChanged?(false, nil)
        }
    }

    public init(assetStore: AssetStore, settings: AppSettings) {
        self.assetStore = assetStore
        self.settings = settings
        self.lastChangeCount = NSPasteboard.general.changeCount
    }

    public func start() {
        isStarted = true
        monitorGeneration &+= 1
        lastChangeCount = NSPasteboard.general.changeCount
        guard !isPaused else { return }
        scheduleTimer()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollIfChanged()
            }
        }
        t.tolerance = 0.08
        timer = t
    }

    public func stop() {
        isStarted = false
        monitorGeneration &+= 1
        timer?.invalidate()
        timer = nil
        pauseTimer?.invalidate()
        pauseTimer = nil
    }

    public func suppressNextChange(changeCount: Int) {
        selfSuppressedChangeCount = changeCount
        lastChangeCount = changeCount
    }

    public var pasteboardAccessBehavior: NSPasteboard.AccessBehavior {
        NSPasteboard.general.accessBehavior
    }

    public static func isImageFileURL(_ url: URL) -> Bool {
        let ext = url.pathExtension
        guard !ext.isEmpty else { return false }
        if let ut = UTType(filenameExtension: ext), ut.conforms(to: .image) {
            return true
        }
        return false
    }

    private func pollIfChanged() {
        guard !isPaused else { return }
        let pb = NSPasteboard.general
        let current = pb.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current

        if let suppressed = selfSuppressedChangeCount, suppressed == current {
            selfSuppressedChangeCount = nil
            return
        }

        // Only filter user-configured ignored apps (never block own bundleId so overlay tools like iShot Pro always capture!)
        let sourceApp = NSWorkspace.shared.frontmostApplication
        let bundleId = sourceApp?.bundleIdentifier
        if let bundleId, settings.ignoredBundleIds.contains(bundleId) {
            return
        }

        let types = Set((pb.types ?? []).map(\.rawValue))
        if settings.ignoreConcealed && !types.isDisjoint(with: Self.concealedTypes) {
            return
        }

        let appName = (bundleId == Bundle.main.bundleIdentifier) ? nil : sourceApp?.localizedName
        let effectiveBundleId = (bundleId == Bundle.main.bundleIdentifier) ? nil : bundleId
        let capturedAtMs = ClipTimestamp.nowMs()
        let capturedGen = monitorGeneration

        // 1. File URLs (Finder copies): detect image files and save directly as `.image`!
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            if urls.count == 1, let firstURL = urls.first, Self.isImageFileURL(firstURL) {
                let maxBytes = settings.maxCaptureImageMB > 0 ? settings.maxCaptureImageMB * 1024 * 1024 : 0
                if maxBytes > 0,
                   let fileSize = (try? firstURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                   fileSize > maxBytes {
                    return
                }
                let store = assetStore
                let path = firstURL.path
                captureQueue.async { [weak self] in
                    let captured: ClipItem? = autoreleasepool {
                        let saved: AssetStore.SavedImageResult?
                        if firstURL.pathExtension.lowercased() == "png" {
                            saved = store.saveImageFromFile(at: firstURL, deleteSourceAfterSave: false)
                        } else {
                            let tempURL = store.assetsDirectory.appendingPathComponent(".transcode-\(UUID().uuidString).png")
                            guard Self.transcodeImageFileToPNG(sourceURL: firstURL, destinationURL: tempURL) else {
                                try? FileManager.default.removeItem(at: tempURL)
                                return nil
                            }
                            saved = store.saveImageFromFile(at: tempURL, deleteSourceAfterSave: true)
                        }
                        guard let saved else { return nil }
                        let label = saved.width > 0 && saved.height > 0 ? "图片 \(saved.width)×\(saved.height)" : firstURL.lastPathComponent
                        return ClipItem(
                            contentType: .image,
                            plainText: label,
                            assetSha256: saved.sha256,
                            assetExt: saved.ext,
                            thumbFilename: saved.thumbFilename,
                            imageWidth: saved.width,
                            imageHeight: saved.height,
                            filePaths: [path],
                            contentHash: "img:" + saved.sha256,
                            sourceAppBundleId: effectiveBundleId,
                            sourceAppName: appName,
                            byteSize: saved.byteSize,
                            createdAt: capturedAtMs,
                            lastCopiedAt: capturedAtMs,
                            updatedAt: capturedAtMs
                        )
                    }
                    malloc_zone_pressure_relief(nil, 0)
                    guard let captured else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.isStarted, !self.isPaused, self.monitorGeneration == capturedGen else { return }
                        self.onCaptured?(captured)
                    }
                }
                return
            }

            let paths = urls.map(\.path)
            let names = urls.map(\.lastPathComponent).joined(separator: "\n")
            let hash = AssetStore.sha256Hex(of: "file:" + paths.joined(separator: "|"))
            let item = ClipItem(
                contentType: .file,
                plainText: names,
                filePaths: paths,
                contentHash: hash,
                sourceAppBundleId: effectiveBundleId,
                sourceAppName: appName,
                byteSize: names.utf8.count,
                createdAt: capturedAtMs,
                lastCopiedAt: capturedAtMs,
                updatedAt: capturedAtMs
            )
            onCaptured?(item)
            return
        }

        // 2. Direct Image on Pasteboard (iShot Pro, macOS Screenshot, Chrome Copy Image, WeChat, etc.)
        if let rawImagePayload = autoreleasepool(invoking: { extractRawImagePayload(from: pb) }) {
            let maxBytes = settings.maxCaptureImageMB > 0 ? settings.maxCaptureImageMB * 1024 * 1024 : 0
            if maxBytes > 0 {
                let rawSize: Int = switch rawImagePayload {
                case .png(let d), .encodedImageData(let d): d.count
                }
                if rawSize > maxBytes {
                    return
                }
            }
            let store = assetStore
            captureQueue.async { [weak self] in
                var payload: RawImagePayload? = rawImagePayload
                let tempURL = store.assetsDirectory.appendingPathComponent(".capture-\(UUID().uuidString).png")
                let wroteTemp: Bool = autoreleasepool {
                    guard let current = payload else { return false }
                    let ok = Self.writePayloadAsPNGFile(payload: current, to: tempURL)
                    payload = nil // Release raw pasteboard bytes before ImageIO thumbnailing
                    return ok
                }
                let captured: ClipItem? = autoreleasepool {
                    guard wroteTemp,
                          let saved = store.saveImageFromFile(at: tempURL, deleteSourceAfterSave: true) else {
                        try? FileManager.default.removeItem(at: tempURL)
                        return nil
                    }
                    let label = saved.width > 0 && saved.height > 0 ? "图片 \(saved.width)×\(saved.height)" : "图片"
                    return ClipItem(
                        contentType: .image,
                        plainText: label,
                        assetSha256: saved.sha256,
                        assetExt: saved.ext,
                        thumbFilename: saved.thumbFilename,
                        imageWidth: saved.width,
                        imageHeight: saved.height,
                        contentHash: "img:" + saved.sha256,
                        sourceAppBundleId: effectiveBundleId,
                        sourceAppName: appName,
                        byteSize: saved.byteSize,
                        createdAt: capturedAtMs,
                        lastCopiedAt: capturedAtMs,
                        updatedAt: capturedAtMs
                    )
                }
                malloc_zone_pressure_relief(nil, 0)
                guard let captured else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isStarted, !self.isPaused, self.monitorGeneration == capturedGen else { return }
                    self.onCaptured?(captured)
                }
            }
            return
        }

        // 3. Text / RTF / HTML / URL / Color
        if let rawText = pb.string(forType: .string) {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if settings.ignoreShortTextMinLength > 0 && trimmed.count <= settings.ignoreShortTextMinLength {
                return
            }

            var contentType: ClipContentType = .text
            var colorHex: String?
            var richFilename: String?

            if isHexColor(trimmed) {
                contentType = .color
                colorHex = trimmed.uppercased()
            } else if isWebURL(trimmed) {
                contentType = .url
            } else if let rtfData = pb.data(forType: .rtf), !rtfData.isEmpty {
                contentType = .rtf
                richFilename = assetStore.saveRichData(rtfData, ext: "rtf")
            } else if let htmlData = pb.data(forType: .html), !htmlData.isEmpty {
                contentType = .html
                richFilename = assetStore.saveRichData(htmlData, ext: "html")
            }

            let hash = AssetStore.sha256Hex(of: "txt:" + rawText)
            let item = ClipItem(
                contentType: contentType,
                plainText: rawText,
                richDataFilename: richFilename,
                colorHex: colorHex,
                contentHash: hash,
                sourceAppBundleId: effectiveBundleId,
                sourceAppName: appName,
                byteSize: rawText.utf8.count
            )
            onCaptured?(item)
        }
    }

    private enum RawImagePayload: Sendable {
        case png(Data)
        case encodedImageData(Data)
    }

    private func extractRawImagePayload(from pb: NSPasteboard) -> RawImagePayload? {
        if let png = pb.data(forType: .png), !png.isEmpty {
            return .png(png)
        }
        let jpegType = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
        if let jpg = pb.data(forType: jpegType), !jpg.isEmpty {
            return .encodedImageData(jpg)
        }
        let heicType = NSPasteboard.PasteboardType(UTType.heic.identifier)
        if let heic = pb.data(forType: heicType), !heic.isEmpty {
            return .encodedImageData(heic)
        }
        if let tiff = pb.data(forType: .tiff), !tiff.isEmpty {
            return .encodedImageData(tiff)
        }
        // Fallback: NSImage(pasteboard:) triggers lazy NSPasteboardItemDataProvider promises (used by iShot Pro / Safari)
        return autoreleasepool {
            if let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation, !tiff.isEmpty {
                return .encodedImageData(tiff)
            }
            return nil
        }
    }

    nonisolated private static func writePayloadAsPNGFile(payload: RawImagePayload, to destinationURL: URL) -> Bool {
        switch payload {
        case .png(let data):
            return (try? data.write(to: destinationURL, options: .atomic)) != nil
        case .encodedImageData(let data):
            return autoreleasepool {
                let sourceOpts: [CFString: Any] = [
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceShouldCacheImmediately: false
                ]
                if let source = CGImageSourceCreateWithData(data as CFData, sourceOpts as CFDictionary),
                   let cgImage = CGImageSourceCreateImageAtIndex(source, 0, sourceOpts as CFDictionary),
                   let dest = CGImageDestinationCreateWithURL(destinationURL as CFURL, UTType.png.identifier as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, cgImage, nil)
                    if CGImageDestinationFinalize(dest) {
                        return true
                    }
                }
                guard let rep = NSBitmapImageRep(data: data) ?? NSImage(data: data)?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)),
                      let png = rep.representation(using: .png, properties: [:]) else {
                    return false
                }
                return (try? png.write(to: destinationURL, options: .atomic)) != nil
            }
        }
    }

    nonisolated private static func transcodeImageFileToPNG(sourceURL: URL, destinationURL: URL) -> Bool {
        autoreleasepool {
            let sourceOpts: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false
            ]
            if let source = CGImageSourceCreateWithURL(sourceURL as CFURL, sourceOpts as CFDictionary),
               let cgImage = CGImageSourceCreateImageAtIndex(source, 0, sourceOpts as CFDictionary),
               let dest = CGImageDestinationCreateWithURL(destinationURL as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cgImage, nil)
                if CGImageDestinationFinalize(dest) {
                    return true
                }
            }
            guard let data = try? Data(contentsOf: sourceURL, options: .mappedIfSafe) else { return false }
            return writePayloadAsPNGFile(payload: .encodedImageData(data), to: destinationURL)
        }
    }

    private func isWebURL(_ text: String) -> Bool {
        guard !text.contains("\n"), !text.contains(" "),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else { return false }
        return true
    }

    private func isHexColor(_ text: String) -> Bool {
        guard text.hasPrefix("#") else { return false }
        let hex = text.dropFirst()
        guard hex.count == 6 || hex.count == 8 else { return false }
        return hex.allSatisfy { $0.isHexDigit }
    }
}
