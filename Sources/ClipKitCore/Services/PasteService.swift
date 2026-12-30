import AppKit
import Carbon.HIToolbox
import Foundation

public enum BatchPasteState: Sendable {
    case preparing(Int), ready(Int), submitted(Int, Bool), copied(Int, Bool), failed(String), cancelled
    case unavailable([PasteItemIssue])
    case validated([UUID])
}

enum PasteSubmission {
    case submitted, permissionDenied, focusUnavailable, interrupted

    func state(count: Int, attachments: Bool, clearsSensitive: Bool = false) -> BatchPasteState {
        switch self {
        case .submitted:
            return .submitted(count, attachments)
        case .permissionDenied:
            return .failed(clearsSensitive
                ? "缺少辅助功能权限，未自动粘贴。敏感内容将自动清除"
                : "缺少辅助功能权限，已仅复制。请在目标位置按 ⌘V")
        case .focusUnavailable:
            return .failed(clearsSensitive
                ? "无法确认原输入框，敏感内容将自动清除，请重新定位后重试"
                : "无法确认原粘贴位置，已仅复制。请点回目标位置按 ⌘V")
        case .interrupted:
            return .failed("本次粘贴已中止，请重新选择内容")
        }
    }
}

@MainActor
public final class PasteService {
    let access = PasteAccessController()
    private let assetStore: AssetStore
    private var activePasteGeneration: UInt64 = 0
    private var batchTask: Task<Void, Never>?
    private var preparationTask: Task<BatchClipboardPayload, Error>?
    public var onBatchStateChange: ((BatchPasteState) -> Void)?

    public init(assetStore: AssetStore) {
        self.assetStore = assetStore
    }

    public static func isAccessibilityTrusted(prompt: Bool = false, for app: NSRunningApplication? = nil) -> Bool {
        var options: [String: Any] = ["AXTrustedCheckOptionPrompt": prompt]
        // On macOS 27.3 a global check can succeed for a different app.
        if #available(macOS 27.3, *), let id = app?.bundleIdentifier {
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = id
        }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// Writes ONLY the pure original clipboard payload (never `item.title`) to `NSPasteboard.general`.
    /// Returns the new `changeCount` so `ClipboardMonitor` can suppress self-echo.
    @discardableResult
    public func writeToPasteboard(item: ClipItem, plainTextOnly: Bool = false) -> Int {
        writePayload(item: item, plainTextOnly: plainTextOnly, to: .general)
    }

    public func canWriteSingleItem(_ item: ClipItem, plainTextOnly: Bool = false) -> Bool {
        if !unavailableItems([item], plainTextOnly: plainTextOnly).isEmpty { return false }
        if item.contentType == .image {
            guard let sha = item.assetSha256,
                  FileManager.default.fileExists(atPath: assetStore.assetURL(sha256: sha, ext: item.assetExt ?? "png").path) else {
                return false
            }
        }
        if item.contentType == .file && !plainTextOnly {
            let resolved = assetStore.resolvedFileURLs(for: item)
            guard !resolved.isEmpty,
                  resolved.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                return false
            }
        }
        return true
    }

    public func unavailableItems(_ items: [ClipItem], plainTextOnly: Bool = false) -> [PasteItemIssue] {
        (try? PasteItemAvailability.issues(for: items, plainTextOnly: plainTextOnly, assets: assetStore)) ?? []
    }

    @discardableResult
    private func writePayload(item: ClipItem, plainTextOnly: Bool, to pb: NSPasteboard) -> Int {
        // Validate before clearing the user's clipboard. Missing originals are
        // errors, never a request to paste a preview label or stale file URL.
        guard canWriteSingleItem(item, plainTextOnly: plainTextOnly) else { return pb.changeCount }
        // Resolve image bytes before clearing the clipboard. An unreadable or
        // invalid image must never be replaced by its preview text.
        var originalPNG: Data?
        var originalImage: NSImage?
        if item.contentType == .image {
            let ext = item.assetExt ?? "png"
            if let sha = item.assetSha256, ext.lowercased() == "png",
               let bytes = assetStore.loadOriginalData(sha256: sha, ext: ext), !bytes.isEmpty {
                originalPNG = bytes
            } else if let sha = item.assetSha256 {
                originalImage = assetStore.loadOriginalImage(sha256: sha, ext: ext)
            }
            guard originalPNG != nil || originalImage != nil else { return pb.changeCount }
        }
        pb.clearContents()

        switch item.contentType {
        case .image:
            autoreleasepool {
                if let pngData = originalPNG {
                    // Writing raw PNG bytes registers public.png without decoding any bitmap in RAM
                    pb.setData(pngData, forType: .png)
                } else if let img = originalImage {
                    pb.writeObjects([img])
                }
            }

        case .file:
            if plainTextOnly {
                pb.setString(item.filePaths.joined(separator: "\n"), forType: .string)
            } else {
                let urls = assetStore.resolvedFileURLs(for: item)
                if !urls.isEmpty {
                    _ = pb.writeNativeFileURLs(urls)
                } else {
                    pb.setString(item.plainText, forType: .string)
                }
            }

        case .rtf:
            if !plainTextOnly,
               let richFile = item.richDataFilename,
               let data = assetStore.loadRichData(filename: richFile) {
                pb.setData(data, forType: .rtf)
            }
            pb.setString(item.plainText, forType: .string)

        case .html:
            if !plainTextOnly,
               let richFile = item.richDataFilename,
               let data = assetStore.loadRichData(filename: richFile) {
                pb.setData(data, forType: .html)
            }
            pb.setString(item.plainText, forType: .string)

        case .text, .url, .color:
            pb.setString(item.plainText, forType: .string)
        }

        return pb.changeCount
    }

    /// Snapshot each item's formats before publishing promises. The next selected
    /// item must not replace these bytes until a recipient has requested them.
    func writeReadTrackedItem(_ item: ClipItem, to pb: NSPasteboard = .general) -> PublishedPaste? {
        let scratch = NSPasteboard.withUniqueName()
        defer { scratch.releaseGlobally() }
        writePayload(item: item, plainTextOnly: false, to: scratch)
        let receipt = PasteboardReadReceipt()
        var providers: [ReadTrackedPasteboardProvider] = []
        var objects: [NSPasteboardItem] = []
        for source in scratch.pasteboardItems ?? [] {
            var payload: [NSPasteboard.PasteboardType: Data] = [:]
            for type in source.types { payload[type] = source.data(forType: type) }
            guard !payload.isEmpty else { return nil }
            if item.contentType == .image && !payload.keys.contains(where: { $0 == .png || $0 == .tiff }) {
                return nil // Never substitute a missing image with its preview label.
            }
            let provider = ReadTrackedPasteboardProvider(payload: payload, receipt: receipt)
            let object = NSPasteboardItem()
            object.setDataProvider(provider, forTypes: Array(payload.keys))
            providers.append(provider)
            objects.append(object)
        }
        guard !objects.isEmpty else { return nil }
        pb.clearContents()
        guard pb.writeObjects(objects) else { return nil }
        return PublishedPaste(changeCount: pb.changeCount, receipt: receipt, providers: providers)
    }

    /// Publishes plain text with read tracking. Sensitive payloads also register
    /// concealed/transient pasteboard markers eagerly so `.string` read receipts
    /// still fire only when a recipient reads the actual text.
    func writeReadTrackedPlainText(_ text: String, sensitive: Bool, to pb: NSPasteboard = .general) -> PublishedPaste? {
        let receipt = PasteboardReadReceipt()
        let payload: [NSPasteboard.PasteboardType: Data] = [.string: Data(text.utf8)]
        let provider = ReadTrackedPasteboardProvider(payload: payload, receipt: receipt)
        let object = NSPasteboardItem()
        if sensitive {
            object.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            object.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            object.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        }
        object.setDataProvider(provider, forTypes: [.string])
        pb.clearContents()
        guard pb.writeObjects([object]) else { return nil }
        return PublishedPaste(changeCount: pb.changeCount, receipt: receipt, providers: [provider])
    }

    /// Writes plain text eagerly with optional concealed/transient markers.
    @discardableResult
    public func writePlainText(_ text: String, sensitive: Bool, to pb: NSPasteboard = .general) -> Int {
        let item = NSPasteboardItem()
        if sensitive {
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        }
        item.setString(text, forType: .string)
        pb.clearContents()
        guard pb.writeObjects([item]) else { return pb.changeCount }
        return pb.changeCount
    }

    @discardableResult
    public func clearPasteboardIfOwned(
        expectedChangeCount: Int,
        monitor: ClipboardMonitor,
        on pb: NSPasteboard = .general
    ) -> Bool {
        guard pb.changeCount == expectedChangeCount else { return false }
        pb.clearContents()
        monitor.suppressNextChange(changeCount: pb.changeCount)
        return true
    }

    public func cancelPendingPaste() {
        activePasteGeneration &+= 1
        let wasActive = batchTask != nil
        batchTask?.cancel(); batchTask = nil
        preparationTask?.cancel(); preparationTask = nil
        if wasActive { onBatchStateChange?(.cancelled) }
    }

    /// Writes a merged pure-text payload (never including `title`) for multiple text-compatible items.
    @discardableResult
    public func writeMergedTextToPasteboard(items: [ClipItem], separator: BatchJoinSeparator) -> Int {
        let joined = Self.mergedPlainText(for: items, separator: separator)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(joined, forType: .string)
        return pb.changeCount
    }

    public static func mergedPlainText(for items: [ClipItem], separator: BatchJoinSeparator) -> String {
        items.map { item -> String in
            if item.contentType == .file && !item.filePaths.isEmpty {
                return item.filePaths.joined(separator: "\n")
            }
            return item.plainText
        }.joined(separator: separator.rawSeparator)
    }

    func writeFileBatch(_ items: [ClipItem], to board: NSPasteboard) -> Int? {
        guard items.allSatisfy({ $0.contentType == .file }) else { return nil }
        let urls = items.flatMap { assetStore.resolvedFileURLs(for: $0) }
        guard !urls.isEmpty, urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        guard board.writeNativeFileURLs(urls) else { return nil }
        return board.changeCount
    }

    /// Prepares the entire selection off the main thread, commits it once, and
    /// posts one Command-V. The clipboard never rotates underneath the editor.
    @discardableResult
    public func pasteBatch(
        items: [ClipItem], separator: BatchJoinSeparator, plainTextOnly: Bool, copyOnly: Bool,
        into targetApp: NSRunningApplication?, monitor: ClipboardMonitor,
        target: PasteTargetWitness? = nil,
        onInterruption: ((Int, String) -> Void)? = nil
    ) -> Bool {
        cancelPendingPaste()
        guard !items.isEmpty else { return false }
        // Single items retain their native formats; validation precedes clearing.
        if items.count == 1, let single = items.first {
            let previous = NSPasteboard.general.changeCount
            let count = writeToPasteboard(item: single, plainTextOnly: plainTextOnly)
            guard count != previous else {
                let issues = unavailableItems([single], plainTextOnly: plainTextOnly)
                onBatchStateChange?(.unavailable(issues.isEmpty
                    ? [PasteItemIssue(itemID: single.id, reasons: ["无法读取原始内容，请重新复制"])] : issues))
                onInterruption?(0, "原始内容不可用，未执行粘贴")
                return false
            }
            onBatchStateChange?(.validated([single.id]))
            monitor.suppressNextChange(changeCount: count)
            let hasAttachment = single.contentType == .image || single.contentType == .file
            if copyOnly {
                onBatchStateChange?(.copied(1, hasAttachment))
                return true
            }
            if !submitAutoPaste(into: targetApp, target: target, completion: { [weak self] result in
                guard let self else { return }
                let state = result.state(count: 1, attachments: hasAttachment)
                self.onBatchStateChange?(state)
                if case .failed(let detail) = state { onInterruption?(0, detail) }
            }) {
                onBatchStateChange?(.copied(1, hasAttachment))
                return false
            }
            return true
        }
        let generation = activePasteGeneration
        let previousClipboard = NSPasteboard.general.changeCount
        let assets = assetStore
        onBatchStateChange?(.preparing(items.count))
        let preparation = Task.detached(priority: .userInitiated) {
            try BatchClipboardBuilder.build(items: items, separator: separator, plainTextOnly: plainTextOnly, assets: assets)
        }
        preparationTask = preparation
        batchTask = Task { @MainActor [weak self] in
            do {
                let payload = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
                guard let self, !Task.isCancelled, self.activePasteGeneration == generation else { return }
                guard NSPasteboard.general.changeCount == previousClipboard else {
                    throw NSError(domain: "ClipKitPaste", code: 1, userInfo: [NSLocalizedDescriptionKey: "准备期间剪贴板已改变，本次操作已取消"])
                }
                self.onBatchStateChange?(.ready(payload.count))
                guard !Task.isCancelled, self.activePasteGeneration == generation,
                      NSPasteboard.general.changeCount == previousClipboard else { throw CancellationError() }
                guard let change = payload.write(to: .general) else { throw BatchClipboardError.encodeFailed }
                monitor.suppressNextChange(changeCount: change)
                if !copyOnly, let targetApp {
                    let result = await self.sendWhenReady(into: targetApp, target: target, changeCount: change, generation: generation)
                    guard !Task.isCancelled, self.activePasteGeneration == generation else { return }
                    let state = result.state(count: payload.count, attachments: payload.containsAttachments)
                    self.onBatchStateChange?(state)
                    if case .failed(let detail) = state { onInterruption?(0, detail) }
                } else {
                    self.onBatchStateChange?(.copied(payload.count, payload.containsAttachments))
                }
                self.batchTask = nil; self.preparationTask = nil
            } catch {
                guard let self, self.activePasteGeneration == generation else { return }
                self.batchTask = nil; self.preparationTask = nil
                if error is CancellationError { self.onBatchStateChange?(.cancelled) }
                else {
                    if let failure = error as? BatchClipboardError, case .unavailable(let issues) = failure {
                        self.onBatchStateChange?(.unavailable(issues))
                    } else {
                        self.onBatchStateChange?(.failed(error.localizedDescription))
                    }
                    onInterruption?(0, error.localizedDescription)
                }
            }
        }
        return true
    }

    /// Restores `targetApp` focus (if needed) and synthesizes `⌘V` once Accessibility is granted.
    /// Missing access is reported separately from an explicit copy-only action.
    @discardableResult
    public func triggerAutoPaste(into targetApp: NSRunningApplication?, completion: ((Bool) -> Void)? = nil) -> Bool {
        submitAutoPaste(into: targetApp, target: nil) { completion?($0 == .submitted) }
    }

    @discardableResult
    func submitAutoPaste(
        into targetApp: NSRunningApplication?, target: PasteTargetWitness?,
        completion: @escaping (PasteSubmission) -> Void
    ) -> Bool {
        cancelPendingPaste()
        guard let targetApp else { return false }

        let pasteGen = activePasteGeneration
        let changeCount = NSPasteboard.general.changeCount
        batchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.sendWhenReady(into: targetApp, target: target, changeCount: changeCount, generation: pasteGen)
            guard !Task.isCancelled, self.activePasteGeneration == pasteGen else { return }
            self.batchTask = nil
            completion(result)
        }
        return true
    }

    private func sendWhenReady(
        into app: NSRunningApplication, target: PasteTargetWitness?, changeCount: Int, generation: UInt64
    ) async -> PasteSubmission {
        func stillCurrent() -> Bool {
            !Task.isCancelled && activePasteGeneration == generation &&
                NSPasteboard.general.changeCount == changeCount
        }
        guard stillCurrent() else { return .interrupted }
        guard access.check(for: app, showReminder: true) else { return .permissionDenied }
        // A nonactivating panel usually leaves the browser active. Do not
        // reactivate it needlessly or steal focus from a newly selected app.
        if let target {
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard app.processIdentifier == target.app.processIdentifier, !app.isTerminated,
                  frontPID == app.processIdentifier || frontPID == ProcessInfo.processInfo.processIdentifier
            else { return .focusUnavailable }
        }
        if !app.isActive {
            NSApp.yieldActivation(to: app)
            app.activate()
        }
        await Self.waitUntilActive(app)
        guard stillCurrent() else { return .interrupted }
        if let target {
            let confirmed = await target.restoreFocusIfNeeded()
            guard stillCurrent() else { return .interrupted }
            guard confirmed else { return .focusUnavailable }
        }
        guard app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        else { return .focusUnavailable }
        return Self.synthesizeCommandV() ? .submitted : .interrupted
    }

    static func waitUntilActive(_ targetApp: NSRunningApplication?) async {
        let isFinder = targetApp?.bundleIdentifier == "com.apple.finder"
        let settleMs = isFinder ? 110 : 55
        guard let targetApp else {
            try? await Task.sleep(for: .milliseconds(settleMs))
            return
        }
        if targetApp.isActive {
            // Allow WindowServer key-window handoff back to target app's focused view/caret
            try? await Task.sleep(for: .milliseconds(settleMs))
            return
        }
        for _ in 0..<18 {
            try? await Task.sleep(for: .milliseconds(15))
            if targetApp.isActive {
                try? await Task.sleep(for: .milliseconds(isFinder ? 95 : 40))
                return
            }
        }
    }

    @discardableResult
    func pasteSingleItemTracked(
        _ item: ClipItem,
        plainTextOnly: Bool = false,
        into targetApp: NSRunningApplication?,
        monitor: ClipboardMonitor,
        onCompleted: @escaping @MainActor (Bool, PublishedPaste?) -> Void
    ) -> Bool {
        cancelPendingPaste()
        guard canWriteSingleItem(item, plainTextOnly: plainTextOnly) else {
            let issues = unavailableItems([item], plainTextOnly: plainTextOnly)
            onBatchStateChange?(.unavailable(issues.isEmpty
                ? [PasteItemIssue(itemID: item.id, reasons: ["无法读取原始内容，请重新复制"])] : issues))
            return false
        }
        let published: PublishedPaste?
        if plainTextOnly {
            let text = (item.contentType == .file && !item.filePaths.isEmpty)
                ? item.filePaths.joined(separator: "\n")
                : item.plainText
            published = writeReadTrackedPlainText(text, sensitive: false, to: .general)
        } else {
            published = writeReadTrackedItem(item, to: .general)
        }
        guard let published else {
            let issues = unavailableItems([item], plainTextOnly: plainTextOnly)
            onBatchStateChange?(.unavailable(issues.isEmpty
                ? [PasteItemIssue(itemID: item.id, reasons: ["无法读取原始内容，请重新复制"])] : issues))
            return false
        }
        onBatchStateChange?(.validated([item.id]))
        monitor.suppressNextChange(changeCount: published.changeCount)
        let hasAttachment = item.contentType == .image || item.contentType == .file
        if !submitAutoPaste(into: targetApp, target: nil, completion: { [weak self] result in
            guard let self else { return }
            self.onBatchStateChange?(result.state(count: 1, attachments: hasAttachment))
            onCompleted(result == .submitted, published)
        }) {
            onBatchStateChange?(.copied(1, hasAttachment))
            onCompleted(false, published)
            return false
        }
        return true
    }

    public static func sendCommandV() -> Bool {
        synthesizeCommandV()
    }

    private static func synthesizeCommandV() -> Bool {
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        usleep(12_000)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// Archives a local folder into a clean `<FolderName>.zip` using macOS native `/usr/bin/ditto`
    /// on a background worker, writes the `.zip` file URL to `NSPasteboard.general`, and triggers paste.
    public func createFolderZip(for item: ClipItem) async throws -> URL {
        let resolved = assetStore.resolvedFileURLs(for: item)
        guard resolved.count == 1, let folderURL = resolved.first else {
            throw NSError(domain: "ClipKitPaste", code: 10, userInfo: [NSLocalizedDescriptionKey: "仅支持打包单个本地文件夹"])
        }
        let path = folderURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            throw NSError(domain: "ClipKitPaste", code: 11, userInfo: [NSLocalizedDescriptionKey: "原文件夹不存在或已被移动"])
        }
        guard FileManager.default.isReadableFile(atPath: path) else {
            throw NSError(domain: "ClipKitPaste", code: 12, userInfo: [NSLocalizedDescriptionKey: "无权读取该文件夹，请在「系统设置 → 文件与文件夹」中允许 ClipKit Paste"])
        }

        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("ClipKitPaste-Zips", isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)

            // Prune temporary zips older than 1 hour so temp storage stays lean.
            if let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) {
                let cutoff = Date().addingTimeInterval(-3600)
                for entry in entries {
                    if let mod = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, mod < cutoff {
                        try? fm.removeItem(at: entry)
                    }
                }
            }

            let sessionDir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
            let baseName = folderURL.lastPathComponent.isEmpty ? "Archive" : folderURL.lastPathComponent
            let zipURL = sessionDir.appendingPathComponent("\(baseName).zip")

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", path, zipURL.path]
            let errPipe = Pipe()
            process.standardError = errPipe
            try process.run()
            process.waitUntilExit()

            guard process.terminationStatus == 0, fm.fileExists(atPath: zipURL.path) else {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                try? fm.removeItem(at: sessionDir)
                throw NSError(
                    domain: "ClipKitPaste",
                    code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: (errMsg?.isEmpty == false) ? "压缩失败：\(errMsg!)" : "文件夹压缩失败，请检查读写权限"]
                )
            }
            return zipURL
        }.value
    }

    /// Publishes an already-created `.zip` URL to the clipboard and triggers paste into `targetApp`.
    @discardableResult
    public func publishZipAndPaste(
        zipURL: URL,
        into targetApp: NSRunningApplication?,
        monitor: ClipboardMonitor,
        target: PasteTargetWitness? = nil,
        onInterruption: ((String) -> Void)? = nil
    ) -> Bool {
        let pb = NSPasteboard.general
        guard pb.writeNativeFileURLs([zipURL]) else {
            onInterruption?("无法将压缩包写入剪贴板")
            return false
        }
        monitor.suppressNextChange(changeCount: pb.changeCount)
        if !submitAutoPaste(into: targetApp, target: target, completion: { [weak self] result in
            self?.onBatchStateChange?(result.state(count: 1, attachments: true))
        }) {
            onBatchStateChange?(.copied(1, true))
            return false
        }
        return true
    }
}
