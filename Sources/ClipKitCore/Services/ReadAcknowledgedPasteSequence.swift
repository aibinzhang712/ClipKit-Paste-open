import AppKit
import Foundation

/// AppKit may request promised clipboard data outside the main actor.
final class PasteboardReadReceipt: @unchecked Sendable {
    private let lock = NSLock()
    private var read = false

    var hasBeenRead: Bool { lock.withLock { read } }
    func markRead() { lock.withLock { read = true } }
}

final class ReadTrackedPasteboardProvider: NSObject, NSPasteboardItemDataProvider {
    let payload: [NSPasteboard.PasteboardType: Data]
    let receipt: PasteboardReadReceipt

    init(payload: [NSPasteboard.PasteboardType: Data], receipt: PasteboardReadReceipt) {
        self.payload = payload
        self.receipt = receipt
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        if let data = payload[type], item.setData(data, forType: type) {
            receipt.markRead()
        }
    }
}

struct PublishedPaste {
    let changeCount: Int
    let receipt: PasteboardReadReceipt
    // Keep promises alive for the entire read/settle period.
    let providers: [ReadTrackedPasteboardProvider]
}

/// Serializes clipboard ownership and key events. A key event being posted does
/// not mean the recipient has read the clipboard (image imports can be delayed).
@MainActor
enum ReadAcknowledgedPasteSequence {
    enum StopReason: Equatable {
        case cancelled, focusChanged, clipboardChanged, unread, unavailable, eventFailed, unconfirmed
    }

    enum Result: Equatable {
        case completed
        case stopped(completed: Int, reason: StopReason)
    }

    static func run(
        items: [ClipItem],
        minimumHold: Duration = .milliseconds(600),
        readSettle: Duration = .milliseconds(150),
        readTimeout: Duration = .seconds(5),
        isCancelled: () -> Bool,
        isTargetActive: () -> Bool,
        publish: (ClipItem) -> PublishedPaste?,
        ownsClipboard: (Int) -> Bool,
        sendPaste: () -> Bool,
        confirmInsertion: (ClipItem) -> PasteConfirmation = { _ in .unsupported }
    ) async -> Result {
        let clock = ContinuousClock()
        for (index, item) in items.enumerated() {
            if isCancelled() { return .stopped(completed: index, reason: .cancelled) }
            guard isTargetActive() else { return .stopped(completed: index, reason: .focusChanged) }
            guard let published = publish(item) else { return .stopped(completed: index, reason: .unavailable) }
            guard sendPaste() else { return .stopped(completed: index, reason: .eventFailed) }
            let sentAt = clock.now
            var readAt: ContinuousClock.Instant?
            while true {
                if isCancelled() { return .stopped(completed: index, reason: .cancelled) }
                guard isTargetActive() else { return .stopped(completed: index, reason: .focusChanged) }
                guard ownsClipboard(published.changeCount) else {
                    return .stopped(completed: index, reason: .clipboardChanged)
                }
                let now = clock.now
                if published.receipt.hasBeenRead, readAt == nil { readAt = now }
                let confirmed = confirmInsertion(item)
                if let readAt, now - sentAt >= minimumHold, now - readAt >= readSettle, confirmed == .accepted { break }
                if now - sentAt >= readTimeout {
                    return .stopped(completed: index, reason: published.receipt.hasBeenRead ? .unconfirmed : .unread)
                }
                do { try await Task.sleep(for: .milliseconds(20)) }
                catch { return .stopped(completed: index, reason: .cancelled) }
            }
            withExtendedLifetime(published) {}
        }
        return .completed
    }
}
