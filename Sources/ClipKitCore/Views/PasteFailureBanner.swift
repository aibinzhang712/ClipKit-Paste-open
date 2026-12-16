import SwiftUI

/// Persistent, nonmodal feedback on the same material as the panel. No popup,
/// countdown, confirmation gate, or automatic retry is attached to this view.
struct PasteFailureBanner: View {
    let detail: String
    let unavailableCount: Int
    let canSelectAvailable: Bool
    var canRevealInFinder: Bool = false
    var canRelinkFile: Bool = false
    let onLocate: () -> Void
    let onSelectAvailable: () -> Void
    var onRevealInFinder: (() -> Void)? = nil
    var onRelinkFile: (() -> Void)? = nil
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(ClipPalette.destructive)
                Text(unavailableCount > 0 ? "\(unavailableCount) 项内容不可用" : "本次操作未完成")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("收起提示，保留条目标记")
                .accessibilityLabel("收起粘贴错误提示")
            }
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(detail)
            if unavailableCount > 0 {
                HStack(spacing: 10) {
                    Button(action: onLocate) {
                        Label("定位条目", systemImage: "scope")
                    }
                    if canRevealInFinder, let onRevealInFinder {
                        Button("在访达中定位", action: onRevealInFinder)
                    }
                    if canRelinkFile, let onRelinkFile {
                        Button("重新关联…", action: onRelinkFile)
                    }
                    if canSelectAvailable {
                        Button("移出不可用项", action: onSelectAvailable)
                            .help("仅从当前选择中移出不可用项，不删除记录，也不会自动粘贴")
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(ClipPalette.destructive.opacity(0.065), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(ClipPalette.destructive.opacity(0.14), lineWidth: 0.5)
        }
        .padding(.horizontal, ClipMetric.cardHorizontalInset)
        .padding(.bottom, 6)
    }
}
