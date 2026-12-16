import AppKit
import Foundation
import QuickLookUI

public final class NativeQuickLookItem: NSObject, QLPreviewItem {
    public let previewItemURL: URL?
    public let previewItemTitle: String?

    public init(url: URL, title: String?) {
        self.previewItemURL = url
        self.previewItemTitle = title
    }
}

/// Bridges ClipKit Paste items directly into macOS's native Quick Look (`QLPreviewPanel.shared()`).
/// - Images: opens the original high-res asset directly (native Retina zoom, Live Text OCR, Markup, Share)
/// - Files: opens real Finder URLs natively (PDF, Excel, Word, Video, Audio, ZIP, etc.)
/// - Text / JSON / RTF / HTML / URL / Color: materializes a clean temporary preview file for Quick Look
@MainActor
public final class NativeQuickLookController: NSObject, @MainActor QLPreviewPanelDataSource, @MainActor QLPreviewPanelDelegate {
    private var previewItems: [NativeQuickLookItem] = []
    private let tempRoot: URL
    private var tempDir: URL
    private weak var currentHostWindow: NSWindow?
    private var isClosing: Bool = false
    private var hasPositionedOnce: Bool = false
    private var openedAtUptime: TimeInterval = 0
    private weak var observedPanel: QLPreviewPanel?
    private var panelObservers: [NSObjectProtocol] = []

    public private(set) var isSessionActive: Bool = false
    public var openedRecently: Bool {
        ProcessInfo.processInfo.systemUptime - openedAtUptime < 0.35
    }

    public var onUnhandledKeyEvent: ((NSEvent) -> Bool)?
    public var onPanelDidClose: (() -> Void)?

    public override init() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipKitQuickLook", isDirectory: true).appendingPathComponent(UUID().uuidString)
        self.tempRoot = root
        self.tempDir = root.appendingPathComponent(UUID().uuidString)
        super.init()
    }

    isolated deinit {
        for observer in panelObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        let root = tempRoot
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: root) }
    }

    public var isVisible: Bool {
        !isClosing && QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    public var isKeyWindow: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isKeyWindow
    }

    public var currentPanelFrame: CGRect? {
        guard isVisible else { return nil }
        return QLPreviewPanel.shared().frame
    }

    public func isQuickLookWindow(_ window: NSWindow?) -> Bool {
        guard let window, QLPreviewPanel.sharedPreviewPanelExists() else { return false }
        return window == QLPreviewPanel.shared()
    }

    @discardableResult
    public func preparePreview(for items: [ClipItem], assetStore: AssetStore) -> [NativeQuickLookItem] {
        let fm = FileManager.default
        let previous = tempDir
        tempDir = tempRoot.appendingPathComponent(UUID().uuidString)
        // A cleanup task owns only its old session. Reopening cannot reuse it.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
            try? FileManager.default.removeItem(at: previous)
        }
        try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var built: [NativeQuickLookItem] = []
        for item in items {
            let displayTitle: String = {
                if let t = item.title, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return t
                }
                if let app = item.sourceAppName, !app.isEmpty {
                    return "\(app) · \(item.contentType.displayName)"
                }
                return item.contentType.displayName
            }()

            switch item.contentType {
            case .image:
                if let sha = item.assetSha256 {
                    let ext = item.assetExt ?? "png"
                    let url = assetStore.assetURL(sha256: sha, ext: ext)
                    if fm.fileExists(atPath: url.path) {
                        // APFS copy-on-write clone with a human-readable filename so
                        // Quick Look Markup or "Open with Preview" never mutates the
                        // content-addressed asset file in Assets/<sha>.<ext>.
                        let previewURL = cloneImageForPreview(
                            from: url,
                            displayTitle: displayTitle,
                            id: item.id,
                            ext: ext
                        ) ?? url
                        built.append(NativeQuickLookItem(url: previewURL, title: displayTitle))
                        continue
                    }
                }
                if let fallback = writeTempText(item.plainText, id: item.id, ext: "txt") {
                    built.append(NativeQuickLookItem(url: fallback, title: displayTitle))
                }

            case .file:
                let validURLs = assetStore.resolvedFileURLs(for: item)
                    .filter { fm.fileExists(atPath: $0.path) }
                if !validURLs.isEmpty {
                    for url in validURLs {
                        built.append(NativeQuickLookItem(url: url, title: url.lastPathComponent))
                    }
                } else if let fallback = writeTempText(item.filePaths.joined(separator: "\n"), id: item.id, ext: "txt") {
                    built.append(NativeQuickLookItem(url: fallback, title: displayTitle))
                }

            case .rtf:
                if let richFile = item.richDataFilename,
                   let data = assetStore.loadRichData(filename: richFile),
                   let url = writeTempData(data, id: item.id, ext: "rtf") {
                    built.append(NativeQuickLookItem(url: url, title: displayTitle))
                } else if let url = writeTempText(item.plainText, id: item.id, ext: "txt") {
                    built.append(NativeQuickLookItem(url: url, title: displayTitle))
                }

            case .html:
                if let url = writeTempText(item.plainText, id: item.id, ext: "txt") {
                    built.append(NativeQuickLookItem(url: url, title: displayTitle))
                }

            case .text, .url, .color:
                let trimmed = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
                   let data = trimmed.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data),
                   let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
                   let url = writeTempData(pretty, id: item.id, ext: "json") {
                    built.append(NativeQuickLookItem(url: url, title: displayTitle))
                } else if let url = writeTempText(item.plainText, id: item.id, ext: "txt") {
                    built.append(NativeQuickLookItem(url: url, title: displayTitle))
                }
            }
        }

        self.previewItems = built
        return built
    }

    public func toggle(for items: [ClipItem], assetStore: AssetStore, hostWindow: NSWindow) {
        if isVisible {
            close()
        } else {
            open(for: items, assetStore: assetStore, hostWindow: hostWindow)
        }
    }

    private func configurePanelIfNeeded(_ ql: QLPreviewPanel, hostWindow: NSWindow) {
        // Keep QLPreviewPanel as a genuine native activating Quick Look panel so
        // QuickLookUIService receives 100% of trackpad pinch-to-zoom, smart zoom,
        // two-finger pan, Cmd+/Cmd-, Live Text selection, and Markup toolbar events.
        ql.styleMask.remove(.nonactivatingPanel)
        ql.becomesKeyOnlyIfNeeded = false
        ql.hidesOnDeactivate = false
        ql.level = NSWindow.Level(rawValue: hostWindow.level.rawValue + 1)

        if observedPanel !== ql {
            for observer in panelObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            panelObservers.removeAll()
            observedPanel = ql

            let willCloseObs = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: ql,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isSessionActive = false
                    self.onPanelDidClose?()
                }
            }

            panelObservers = [willCloseObs]
        }
    }

    public func open(for items: [ClipItem], assetStore: AssetStore, hostWindow: NSWindow) {
        let prepared = preparePreview(for: items, assetStore: assetStore)
        guard !prepared.isEmpty else { return }

        isClosing = false
        isSessionActive = true
        openedAtUptime = ProcessInfo.processInfo.systemUptime
        currentHostWindow = hostWindow

        // Activate our accessory process so QuickLookUIService's out-of-process view
        // gets full trackpad gesture and responder ownership, while keeping hostWindow
        // as mainWindow so QLPreviewPanel's responder-chain controller stays anchored.
        NSApp.activate()
        hostWindow.orderFront(nil)
        hostWindow.makeMain()

        guard let ql = QLPreviewPanel.shared() else { return }
        configurePanelIfNeeded(ql, hostWindow: hostWindow)

        if !hasPositionedOnce {
            positionPreviewPanelBesideHost(ql, hostWindow: hostWindow)
            hasPositionedOnce = true
        }

        ql.updateController()
        ql.dataSource = self
        ql.delegate = self
        ql.currentPreviewItemIndex = 0
        ql.reloadData()
        ql.makeKeyAndOrderFront(nil)
    }

    private func positionPreviewPanelBesideHost(_ ql: QLPreviewPanel, hostWindow: NSWindow) {
        let hostFrame = (hostWindow as? FloatingGlassPanel)?.visualFrame ?? hostWindow.frame
        let screen = hostWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else { return }
        let targetWidth = min(860, max(WindowAnchorCalculator.previewPanelSize.width, visibleFrame.width - hostFrame.width - 36))
        let targetHeight = min(680, max(WindowAnchorCalculator.previewPanelSize.height, visibleFrame.height - 60))
        let size = CGSize(width: round(targetWidth), height: round(targetHeight))
        let origin = WindowAnchorCalculator.computePreviewPanelOrigin(
            mainFrame: hostFrame,
            previewSize: size,
            visibleFrame: visibleFrame
        )
        ql.setFrame(CGRect(origin: origin, size: size), display: false)
    }

    public func refreshIfVisible(for items: [ClipItem], assetStore: AssetStore) {
        guard isVisible else { return }
        let prepared = preparePreview(for: items, assetStore: assetStore)
        guard !prepared.isEmpty, let ql = QLPreviewPanel.shared() else {
            close()
            return
        }
        ql.dataSource = self
        ql.delegate = self
        ql.currentPreviewItemIndex = 0
        ql.reloadData()
        ql.refreshCurrentPreviewItem()
    }

    public func close() {
        let exists = QLPreviewPanel.sharedPreviewPanelExists()
        let panelVisible = exists && QLPreviewPanel.shared().isVisible
        isClosing = true
        isSessionActive = false
        if panelVisible {
            QLPreviewPanel.shared().orderOut(nil)
        }
        if exists {
            let ql = QLPreviewPanel.shared()!
            if ql.dataSource === self { ql.dataSource = nil }
            if ql.delegate === self { ql.delegate = nil }
        }
        previewItems.removeAll(keepingCapacity: false)
        let dirToClean = tempDir
        // Delay temp directory cleanup so "Open with Preview" handoff never races deletion.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60) {
            try? FileManager.default.removeItem(at: dirToClean)
        }
        onPanelDidClose?()
    }

    // MARK: - QLPreviewPanelDataSource & QLPreviewPanelDelegate

    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewItems.count
    }

    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard index >= 0 && index < previewItems.count else { return nil }
        return previewItems[index]
    }

    public func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        return onUnhandledKeyEvent?(event) ?? false
    }

    // MARK: - Temp File Helpers

    private func cloneImageForPreview(from sourceURL: URL, displayTitle: String, id: UUID, ext: String) -> URL? {
        let sanitized = Self.sanitizedFilenameBase(displayTitle, fallback: "ClipKit图片")
        let shortId = String(id.uuidString.prefix(6))
        let dest = tempDir.appendingPathComponent("\(sanitized)-\(shortId).\(ext)")
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            try? fm.removeItem(at: dest)
        }
        do {
            try fm.copyItem(at: sourceURL, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    public static func sanitizedFilenameBase(_ raw: String, fallback: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bounded = String(cleaned.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: ".- "))
        return bounded.isEmpty ? fallback : bounded
    }

    private func writeTempText(_ text: String, id: UUID, ext: String) -> URL? {
        guard let data = text.data(using: .utf8) else { return nil }
        return writeTempData(data, id: id, ext: ext)
    }

    private func writeTempData(_ data: Data, id: UUID, ext: String) -> URL? {
        let url = tempDir.appendingPathComponent("\(id.uuidString).\(ext)")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
