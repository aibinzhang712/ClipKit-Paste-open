import AppKit
import SwiftUI

struct PasteRelayPillView: View {
    @Bindable var controller: PasteRelayController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            switch controller.phase {
            case .active:
                if controller.isExpanded {
                    expandedCard
                } else {
                    miniCapsule
                }
            case .completed(let clearedSensitive):
                completedPill(clearedSensitive: clearedSensitive)
            }
        }
    }

    private var currentDisplayStep: (index: Int, step: PasteRelayStep)? {
        guard !controller.steps.isEmpty else { return nil }
        if let preloaded = controller.preloadedStepIndex, controller.steps.indices.contains(preloaded) {
            return (preloaded, controller.steps[preloaded])
        }
        if controller.steps.indices.contains(controller.activeStepIndex) {
            return (controller.activeStepIndex, controller.steps[controller.activeStepIndex])
        }
        if let pending = controller.steps.indices.first(where: { !controller.steps[$0].isCompleted }) {
            return (pending, controller.steps[pending])
        }
        let lastIdx = controller.steps.count - 1
        return (lastIdx, controller.steps[lastIdx])
    }

    // MARK: - Default Compact Mini-Capsule (36pt tall, draggable info area)

    private var miniCapsule: some View {
        HStack(spacing: 6) {
            if let current = currentDisplayStep {
                let isPreloaded = controller.preloadedStepIndex == current.index

                Text("\(current.step.stepNumber)")
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Color.accentColor, in: Circle())

                Text(current.step.label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if current.step.isSensitive {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .help("敏感脱敏项，粘完自动清空剪贴板")
                }

                if isPreloaded {
                    Text("⌘V")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.6)
                        )
                } else {
                    Text("就绪")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            if let remaining = controller.remainingSeconds {
                Text("\(remaining)s")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(remaining <= 5 ? Color.orange : .secondary)
                    .help("倒计时结束后将自动取消剩余步骤并清空剪贴板中的预装内容")
            }

            RelayExpandPillButton(
                progressText: progressText,
                isExpanded: false,
                action: { controller.toggleExpanded() }
            )

            RelayCloseButton {
                controller.dismiss(clearSensitiveIfOwned: true, clearPreloadedSubStepIfOwned: true)
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 268, height: 36)
    }

    // MARK: - Expanded Multi-Step Card

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header row (draggable background)
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                Text(controller.sourceTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if let remaining = controller.remainingSeconds {
                    Text("\(remaining)s")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(remaining <= 5 ? Color.orange : .secondary)
                        .help("倒计时结束后将自动取消剩余步骤并清空剪贴板中的预装内容")
                }

                RelayExpandPillButton(
                    progressText: progressText,
                    isExpanded: true,
                    action: { controller.toggleExpanded() }
                )

                RelayCloseButton {
                    controller.dismiss(clearSensitiveIfOwned: true, clearPreloadedSubStepIfOwned: true)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)

            Rectangle()
                .fill(ClipPalette.rowSeparator(colorScheme))
                .frame(height: 0.5)

            // Step list
            VStack(spacing: 4) {
                ForEach(visibleStepIndices, id: \.self) { index in
                    let step = controller.steps[index]
                    RelayStepRow(
                        step: step,
                        isPreloaded: controller.preloadedStepIndex == index,
                        isRevealed: controller.revealedStepIds.contains(step.id),
                        onPaste: { controller.triggerDirectPaste(stepIndex: index) },
                        onToggleReveal: { controller.toggleReveal(stepId: step.id) }
                    )
                }
            }
            .padding(6)

            if controller.showsDrawerFooter {
                Rectangle()
                    .fill(ClipPalette.rowSeparator(colorScheme))
                    .frame(height: 0.5)

                HStack(spacing: 6) {
                    if controller.showsSensitiveAutoClearHint {
                        HStack(spacing: 3.5) {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 9.5, weight: .medium))
                            Text("粘完自动清空密码")
                                .font(.system(size: 10, weight: .regular))
                        }
                        .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 4)
                    if let remaining = controller.remainingSeconds {
                        HStack(spacing: 3) {
                            Image(systemName: "timer")
                                .font(.system(size: 9.5, weight: .medium))
                            Text("\(remaining)s 无操作清空")
                                .font(.system(size: 10, weight: .regular).monospacedDigit())
                        }
                        .foregroundStyle(remaining <= 5 ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.tertiary))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
        }
        .frame(width: 268)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func completedPill(clearedSensitive: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(ClipPalette.success)
            Text(clearedSensitive ? "接力完成 · 密码已清空" : "接力完成")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(width: 224)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var visibleStepIndices: [Int] {
        guard !controller.steps.isEmpty else { return [] }
        if controller.steps.first?.isCompleted == true {
            return Array(1..<controller.steps.count)
        }
        return Array(controller.steps.indices)
    }

    private var progressText: String {
        let total = max(1, controller.steps.count)
        let done = controller.steps.filter(\.isCompleted).count
        return "\(done)/\(total)"
    }
}

private struct RelayExpandPillButton: View {
    let progressText: String
    let isExpanded: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(progressText)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .foregroundStyle(isHovered ? .primary : .secondary)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(
                Color.primary.opacity(
                    isHovered
                        ? (colorScheme == .dark ? 0.14 : 0.10)
                        : (colorScheme == .dark ? 0.08 : 0.055)
                ),
                in: Capsule(style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(isExpanded ? "收起为迷你提示" : "展开全部步骤（可跳步直粘或查看明文）")
        .accessibilityLabel(isExpanded ? "收起接力详情" : "展开接力全部步骤")
    }
}

private struct RelayCloseButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: 20, height: 20)
                .background(
                    Color.primary.opacity(
                        isHovered
                            ? (colorScheme == .dark ? 0.14 : 0.10)
                            : (colorScheme == .dark ? 0.07 : 0.05)
                    ),
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("关闭接力粘贴")
        .accessibilityLabel("关闭接力粘贴")
    }
}

private struct RelayStepRow: View {
    let step: PasteRelayStep
    let isPreloaded: Bool
    let isRevealed: Bool
    let onPaste: () -> Void
    let onToggleReveal: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var valuePreview: String {
        if step.isSensitive && !isRevealed {
            return "••••••"
        }
        return step.text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onPaste) {
                HStack(spacing: 7) {
                    stepBadge

                    Text(step.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    if !valuePreview.isEmpty {
                        Text(valuePreview)
                            .font(.system(size: 11.5, weight: .regular).monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isPreloaded ? "已就绪：直接按 ⌘V 粘贴，或点击立即粘贴「\(step.label)」" : "点击直接粘贴「\(step.label)」")

            if step.isSensitive {
                Button(action: onToggleReveal) {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isRevealed ? "隐藏明文" : "查看明文")
                .accessibilityLabel(isRevealed ? "隐藏敏感内容" : "显示敏感内容")
            }

            Button(action: onPaste) {
                statusActionPill
            }
            .buttonStyle(.plain)
            .help(isPreloaded ? "已就绪，可直接按 ⌘V 或点击粘贴" : "点击粘贴「\(step.label)」")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(minHeight: 34)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(rowBackgroundFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(rowBorderColor, lineWidth: isPreloaded ? 0.9 : 0)
        )
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private var stepBadge: some View {
        if step.isCompleted {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ClipPalette.success)
                .frame(width: 18, height: 18)
        } else {
            Text("\(step.stepNumber)")
                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                .foregroundStyle(isPreloaded ? .white : .secondary)
                .frame(width: 18, height: 18)
                .background(
                    Circle()
                        .fill(isPreloaded ? Color.accentColor : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09))
                )
        }
    }

    @ViewBuilder
    private var statusActionPill: some View {
        if isPreloaded {
            Text("⌘V")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.6)
                )
        } else if step.isCompleted {
            Text(isHovered ? "重粘" : "已粘")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isHovered ? Color.accentColor : ClipPalette.success)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    (isHovered ? Color.accentColor : ClipPalette.success)
                        .opacity(colorScheme == .dark ? 0.16 : 0.11),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        } else {
            Text("粘贴")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isHovered ? Color.accentColor : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    (isHovered ? Color.accentColor : Color.primary)
                        .opacity(isHovered ? (colorScheme == .dark ? 0.18 : 0.11) : (colorScheme == .dark ? 0.08 : 0.055)),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
    }

    private var rowBackgroundFill: Color {
        if isPreloaded {
            return ClipPalette.rowSelected(colorScheme).opacity(colorScheme == .dark ? 0.85 : 0.65)
        }
        if isHovered {
            return ClipPalette.rowHover(colorScheme)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.035 : 0.025)
    }

    private var rowBorderColor: Color {
        isPreloaded ? Color.accentColor.opacity(colorScheme == .dark ? 0.45 : 0.35) : .clear
    }
}
