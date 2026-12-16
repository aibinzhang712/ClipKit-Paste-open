import AppKit
import SwiftUI
@preconcurrency import Translation

// Two-wing MacBook notch HUD and Dynamic Island drawers.
// Notch geometry primitives credit Usage Assistant (Agent-Usage-Monitoring-open)
// NotchUsage.swift (Apache-2.0).
struct ClipboardNotchView: View {
    @Bindable var controller: ClipboardNotchController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animation: Animation? {
        guard !reduceMotion else { return nil }
        return controller.isExpanded
            ? .spring(response: 0.44, dampingFraction: 0.75, blendDuration: 0.08)
            : .spring(response: 0.36, dampingFraction: 0.91, blendDuration: 0.08)
    }

    private var activeRelay: PasteRelayController? {
        guard let relay = controller.relayController, relay.isVisible else { return nil }
        return relay
    }

    private var hasExpandedDrawer: Bool {
        if controller.isQuickSlotDialActive { return true }
        if controller.activeTranslationItem != nil { return true }
        guard let relay = activeRelay, case .active = relay.phase else { return false }
        return relay.isExpanded
    }

    private var totalExpandedWidth: CGFloat {
        controller.notchSize.width + controller.wingWidth * 2
    }

    private var currentWidth: CGFloat {
        controller.notchSize.width + (controller.isExpanded ? controller.wingWidth * 2 : 0)
    }

    private var currentHeight: CGFloat {
        let drawer = (controller.isExpanded && hasExpandedDrawer) ? controller.relayDrawerHeight : 0
        return controller.notchSize.height + drawer
    }

    var body: some View {
        ZStack(alignment: .top) {
            ClipboardNotchBackdrop(cameraWidth: controller.notchSize.width).fill(.black)

            if controller.isQuickSlotDialActive, let vm = controller.viewModel {
                quickSlotDialNotchBody(vm)
            } else if let item = controller.activeTranslationItem, let vm = controller.viewModel {
                NotchTranslationBodyView(
                    item: item,
                    viewModel: vm,
                    controller: controller,
                    totalExpandedWidth: totalExpandedWidth,
                    wingBuilder: { towardCenter, content in
                        AnyView(wing(towardCenter: towardCenter, content: content))
                    }
                )
            } else if let relay = activeRelay {
                relayNotchBody(relay)
            } else if let notice = controller.notice {
                noticeBody(notice)
            }
        }
        .frame(width: currentWidth, height: currentHeight, alignment: .top)
        .clipShape(ClipboardNotchSilhouette(bottomRadius: hasExpandedDrawer ? 16 : 10))
        .environment(\.colorScheme, .dark)
        .animation(animation, value: controller.isExpanded)
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84), value: controller.relayDrawerHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Standard Copy / Paste Notice

    private func noticeBody(_ notice: ClipboardNotice) -> some View {
        HStack(spacing: 0) {
            wing(towardCenter: 1) {
                HStack(spacing: 7) {
                    statusIcon(notice)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(notice.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(height: 15)
                        Text(notice.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                            .truncationMode(.middle)
                            .frame(height: 13)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .accessibilityElement(children: .combine)
            }
            Color.clear.frame(width: controller.notchSize.width)
            wing(towardCenter: -1) {
                HStack {
                    Spacer(minLength: 0)
                    if notice.kind == .pasteError {
                        Button { controller.revealError() } label: {
                            Label("查看原因", systemImage: "exclamationmark.bubble")
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.white.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("打开 ClipKit 查看粘贴错误")
                    } else if notice.kind == .capturePaused {
                        Button { controller.resumeCaptureFromNotch() } label: {
                            Label("立即恢复", systemImage: "play.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(Color.orange.opacity(0.32), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.orange.opacity(0.55), lineWidth: 0.7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("立即恢复剪贴板监听")
                    } else if notice.kind == .captureResumed {
                        Label("监听中", systemImage: "checkmark")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                    } else {
                        Label("\(notice.count) 项", systemImage: notice.kind == .copySuccess ? "doc.on.clipboard" : "checkmark")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                    }
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.trailing, 12)
            }
        }
        .frame(width: totalExpandedWidth, height: controller.notchSize.height)
    }

    // MARK: - Relay Dynamic Island

    @ViewBuilder
    private func relayNotchBody(_ relay: PasteRelayController) -> some View {
        switch relay.phase {
        case .completed(let clearedSensitive):
            HStack(spacing: 0) {
                wing(towardCenter: 1) {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                        VStack(alignment: .leading, spacing: 0) {
                            Text("接力完成")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(height: 15)
                            Text(relay.sourceTitle)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.55))
                                .truncationMode(.tail)
                                .frame(height: 13)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 6)
                }
                Color.clear.frame(width: controller.notchSize.width)
                wing(towardCenter: -1) {
                    HStack {
                        Spacer(minLength: 0)
                        Text(clearedSensitive ? "密码已清空" : "全部完成")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(.trailing, 14)
                }
            }
            .frame(width: totalExpandedWidth, height: controller.notchSize.height)

        case .active:
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    wing(towardCenter: 1) {
                        relayLeftWing(relay)
                    }
                    Color.clear.frame(width: controller.notchSize.width)
                    wing(towardCenter: -1) {
                        relayRightWing(relay)
                    }
                }
                .frame(width: totalExpandedWidth, height: controller.notchSize.height)

                if relay.isExpanded {
                    relayExpandedDrawer(relay)
                }
            }
            .frame(width: totalExpandedWidth, alignment: .top)
        }
    }

    @ViewBuilder
    private func relayLeftWing(_ relay: PasteRelayController) -> some View {
        if relay.isExpanded {
            HStack(spacing: 7) {
                Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 0) {
                    Text(relay.sourceTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .truncationMode(.tail)
                        .frame(height: 15)
                    Text("联动接力")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(height: 13)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
        } else if let current = currentDisplayStep(for: relay) {
            let isPreloaded = relay.preloadedStepIndex == current.index
            HStack(spacing: 7) {
                Text("\(current.step.stepNumber)")
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Color.accentColor, in: Circle())

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Text(current.step.label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if current.step.isSensitive {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.68))
                        }
                        if isPreloaded {
                            Text("⌘V")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    .frame(height: 15)

                    Text(relay.sourceTitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(height: 13)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
        }
    }

    private func relayRightWing(_ relay: PasteRelayController) -> some View {
        HStack(spacing: 5) {
            Spacer(minLength: 0)

            if let remaining = relay.remainingSeconds {
                Text("\(remaining)s")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(remaining <= 5 ? Color(nsColor: .systemOrange) : .white.opacity(0.55))
                    .help("倒计时结束后将自动取消剩余步骤并清空剪贴板中的预装内容")
            }

            Button {
                relay.toggleExpanded()
            } label: {
                HStack(spacing: 3) {
                    Text(progressText(for: relay))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    Image(systemName: relay.isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(.white.opacity(0.14), in: Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .help(relay.isExpanded ? "收起接力步骤" : "展开全部接力步骤（可跳步直粘或查看明文）")
            .accessibilityLabel(relay.isExpanded ? "收起接力详情" : "展开接力全部步骤")

            Button {
                relay.dismiss(clearSensitiveIfOwned: true, clearPreloadedSubStepIfOwned: true)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 22, height: 22)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .help("关闭接力粘贴")
            .accessibilityLabel("关闭接力粘贴")
        }
        .padding(.trailing, 12)
    }

    private func relayExpandedDrawer(_ relay: PasteRelayController) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(.white.opacity(0.12))
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            VStack(spacing: 4) {
                ForEach(visibleStepIndices(for: relay), id: \.self) { index in
                    let step = relay.steps[index]
                    NotchRelayStepRow(
                        step: step,
                        isPreloaded: relay.preloadedStepIndex == index,
                        isRevealed: relay.revealedStepIds.contains(step.id),
                        onPaste: { relay.triggerDirectPaste(stepIndex: index) },
                        onToggleReveal: { relay.toggleReveal(stepId: step.id) }
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, relay.showsDrawerFooter ? 4 : 10)

            if relay.showsDrawerFooter {
                HStack(spacing: 6) {
                    if relay.showsSensitiveAutoClearHint {
                        HStack(spacing: 4) {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 9.5))
                            Text("粘完自动清空密码")
                                .font(.system(size: 10))
                        }
                        .foregroundStyle(.white.opacity(0.5))
                    }
                    Spacer(minLength: 4)
                    if let remaining = relay.remainingSeconds {
                        HStack(spacing: 3.5) {
                            Image(systemName: "timer")
                                .font(.system(size: 9.5))
                            Text("\(remaining)s 无操作清空")
                                .font(.system(size: 10).monospacedDigit())
                        }
                        .foregroundStyle(remaining <= 5 ? Color(nsColor: .systemOrange) : .white.opacity(0.5))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
        }
        .frame(width: totalExpandedWidth, alignment: .topLeading)
    }

    private func currentDisplayStep(for relay: PasteRelayController) -> (index: Int, step: PasteRelayStep)? {
        guard !relay.steps.isEmpty else { return nil }
        if let preloaded = relay.preloadedStepIndex, relay.steps.indices.contains(preloaded) {
            return (preloaded, relay.steps[preloaded])
        }
        if relay.steps.indices.contains(relay.activeStepIndex) {
            return (relay.activeStepIndex, relay.steps[relay.activeStepIndex])
        }
        if let pending = relay.steps.indices.first(where: { !relay.steps[$0].isCompleted }) {
            return (pending, relay.steps[pending])
        }
        let lastIdx = relay.steps.count - 1
        return (lastIdx, relay.steps[lastIdx])
    }

    private func visibleStepIndices(for relay: PasteRelayController) -> [Int] {
        guard !relay.steps.isEmpty else { return [] }
        if relay.steps.first?.isCompleted == true {
            return Array(1..<relay.steps.count)
        }
        return Array(relay.steps.indices)
    }

    private func progressText(for relay: PasteRelayController) -> String {
        let total = max(1, relay.steps.count)
        let done = relay.steps.filter(\.isCompleted).count
        return "\(done)/\(total)"
    }

    @ViewBuilder
    private func quickSlotDialNotchBody(_ vm: ClipStoreViewModel) -> some View {
        let isPanelOpen = controller.isMainPanelVisible?() ?? false
        let boundCount = vm.settings.quickSlotBindings.count
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                wing(towardCenter: 1) {
                    HStack(spacing: 7) {
                        Image(systemName: "square.grid.3x3.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("快捷槽位")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(height: 15)
                            Text(isPanelOpen ? "右⌘+数字 绑定选中项" : "右⌘+数字 全局盲打")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.60))
                                .frame(height: 13)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 6)
                }
                Color.clear.frame(width: controller.notchSize.width)
                wing(towardCenter: -1) {
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        Text("\(boundCount)/9 已绑")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.12), in: Capsule())
                        Text("松开收起")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .padding(.trailing, 12)
                }
            }
            .frame(width: totalExpandedWidth, height: controller.notchSize.height)

            Rectangle()
                .fill(.white.opacity(0.12))
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            NotchQuickSlotGrid(
                viewModel: vm,
                isPanelOpen: isPanelOpen,
                onPickSlot: { slot in
                    vm.showQuickSlotDial = false
                    if isPanelOpen, let selected = vm.selectedItem {
                        vm.toggleQuickSlot(slot, for: selected.id)
                    } else {
                        controller.onBlindPasteSlot?(slot)
                    }
                }
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .frame(width: totalExpandedWidth, alignment: .topLeading)
    }

    // MARK: - Helpers

    private func wing<Content: View>(towardCenter: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(width: controller.wingWidth, height: controller.notchSize.height)
            .modifier(ClipboardWingReveal(progress: controller.isExpanded ? 1 : 0, towardCenter: towardCenter, width: controller.wingWidth))
            .clipped()
    }

    @ViewBuilder
    private func statusIcon(_ notice: ClipboardNotice) -> some View {
        let iconColor: Color = {
            switch notice.kind {
            case .pasteError: return Color(nsColor: .systemRed)
            case .capturePaused: return Color(nsColor: .systemOrange)
            case .copySuccess, .pasteSuccess, .captureResumed: return Color(nsColor: .systemGreen)
            }
        }()
        let icon = Image(systemName: notice.symbol)
            .font(.system(size: 18))
            .foregroundStyle(iconColor)
        if reduceMotion { icon }
        else { icon.symbolEffect(.bounce, value: notice.id) }
    }
}

private struct NotchQuickSlotGrid: View {
    @Bindable var viewModel: ClipStoreViewModel
    let isPanelOpen: Bool
    let onPickSlot: (Int) -> Void

    @State private var hoveredSlot: Int? = nil
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(1...9, id: \.self) { slot in
                let boundItem = viewModel.itemForQuickSlot(slot)
                let isCurrentSelected = isPanelOpen && boundItem != nil && boundItem?.id == viewModel.selectedItem?.id
                let isHovered = hoveredSlot == slot
                Button {
                    onPickSlot(slot)
                } label: {
                    HStack(spacing: 6) {
                        Text("\(slot)")
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(
                                boundItem != nil ? Color.accentColor : .white.opacity(0.14),
                                in: Circle()
                            )
                        Text(slotTitle(for: boundItem))
                            .font(.system(size: 11, weight: boundItem != nil ? .medium : .regular))
                            .foregroundStyle(boundItem != nil ? .white.opacity(0.94) : .white.opacity(0.38))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                        if isCurrentSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                isCurrentSelected
                                    ? Color.accentColor.opacity(0.28)
                                    : (isHovered ? .white.opacity(0.14) : .white.opacity(0.07))
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isCurrentSelected
                                    ? Color.accentColor.opacity(0.65)
                                    : (isHovered ? .white.opacity(0.22) : .clear),
                                lineWidth: 0.75
                            )
                    )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredSlot = hovering ? slot : (hoveredSlot == slot ? nil : hoveredSlot)
                }
            }
        }
    }

    private func slotTitle(for item: ClipItem?) -> String {
        guard let item else { return "空槽位" }
        if let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return item.cardPreviewText.isEmpty ? item.contentType.displayName : item.cardPreviewText
    }
}

private struct NotchTranslationBodyView: View {
    let item: ClipItem
    @Bindable var viewModel: ClipStoreViewModel
    let controller: ClipboardNotchController
    let totalExpandedWidth: CGFloat
    let wingBuilder: (CGFloat, @escaping () -> AnyView) -> AnyView

    @State private var targetChoice: TranslationTargetChoice = .auto
    @State private var sourceText: String = ""
    @State private var translatedText: String = ""
    @State private var errorMessage: String? = nil
    @State private var isLoading: Bool = false
    @State private var resolvedDirectionLabel: String = ""
    @State private var translationConfig: TranslationSession.Configuration? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                wingBuilder(1) {
                    AnyView(
                        HStack(spacing: 7) {
                            Image(systemName: "translate")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 0) {
                                Text("离线翻译")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(height: 15)
                                Text(resolvedDirectionLabel.isEmpty ? "Apple 本机框架" : resolvedDirectionLabel)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .frame(height: 13)
                            }
                            .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 6)
                    )
                }
                Color.clear.frame(width: controller.notchSize.width)
                wingBuilder(-1) {
                    AnyView(
                        HStack(spacing: 5) {
                            Spacer(minLength: 0)
                            Menu {
                                ForEach(TranslationTargetChoice.allCases) { choice in
                                    Button {
                                        targetChoice = choice
                                        HapticService.alignment()
                                    } label: {
                                        HStack {
                                            Text(choice.label)
                                            if targetChoice == choice {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(targetChoice.label)
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 8))
                                }
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(.white.opacity(0.14), in: Capsule(style: .continuous))
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()

                            Button {
                                viewModel.translatingItemId = nil
                                HapticService.alignment()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .frame(width: 22, height: 22)
                                    .background(.white.opacity(0.12), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help("关闭翻译 (Esc)")
                        }
                        .padding(.trailing, 12)
                    )
                }
            }
            .frame(width: totalExpandedWidth, height: controller.notchSize.height)

            Rectangle()
                .fill(.white.opacity(0.12))
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            VStack(alignment: .leading, spacing: 8) {
                if isLoading && translatedText.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(item.contentType == .image && (item.ocrText ?? "").isEmpty ? "正在识别图片文字并离线翻译…" : "正在本机离线翻译…")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.72))
                        Spacer()
                    }
                    .frame(maxHeight: .infinity)
                } else if let errorMessage {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("无法完成翻译", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color(nsColor: .systemOrange))
                        Text(errorMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.7))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if !sourceText.isEmpty {
                                Text(sourceText)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Rectangle().fill(.white.opacity(0.10)).frame(height: 0.5)
                            Text(translatedText.isEmpty ? "等待翻译结果…" : translatedText)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.white.opacity(0.96))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(9)
                    }
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                HStack(spacing: 8) {
                    Text("Apple 本机离线框架")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.45))

                    Spacer(minLength: 4)

                    Button {
                        controller.onPasteTranslatedText?(translatedText, item, true)
                    } label: {
                        Text("仅复制译文")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)

                    Button {
                        controller.onPasteTranslatedText?(translatedText, item, false)
                    } label: {
                        Text("直接粘贴译文")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4)
                            .background(Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .frame(height: 204)
        }
        .frame(width: totalExpandedWidth, alignment: .topLeading)
        .translationTask(translationConfig) { session in
            let text = await MainActor.run { sourceText }
            guard !text.isEmpty else { return }
            do {
                let joined = try await ClipOfflineTranslator.translateLines(text, using: session)
                await MainActor.run {
                    translatedText = joined
                    isLoading = false
                    errorMessage = nil
                    HapticService.levelChange()
                }
            } catch is CancellationError {
                // Cancelled on close or language switch
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorMessage = "请确认系统「设置 → 通用 → 语言与地区 → 翻译语言」已下载对应离线包。（\(error.localizedDescription)）"
                }
            }
        }
        .task(id: "\(item.id.uuidString)-\(targetChoice.rawValue)") {
            await prepareTranslation()
        }
    }

    @MainActor
    private func prepareTranslation() async {
        errorMessage = nil
        translatedText = ""
        isLoading = true

        switch await ClipOfflineTranslator.prepareSourceText(for: item, viewModel: viewModel) {
        case .failure(let prepError):
            isLoading = false
            errorMessage = prepError.message
            return
        case .success(let textToTranslate):
            sourceText = textToTranslate
            let (sourceLang, targetLang, directionDesc) = ClipOfflineTranslator.resolveLanguages(for: textToTranslate, choice: targetChoice)
            resolvedDirectionLabel = directionDesc
            if translationConfig?.source == sourceLang && translationConfig?.target == targetLang {
                translationConfig?.invalidate()
            } else {
                translationConfig = TranslationSession.Configuration(source: sourceLang, target: targetLang)
            }
        }
    }
}

private struct NotchRelayStepRow: View {
    let step: PasteRelayStep
    let isPreloaded: Bool
    let isRevealed: Bool
    let onPaste: () -> Void
    let onToggleReveal: () -> Void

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
        HStack(spacing: 8) {
            Button(action: onPaste) {
                HStack(spacing: 8) {
                    if step.isCompleted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                            .frame(width: 18, height: 18)
                    } else {
                        Text("\(step.stepNumber)")
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(
                                Circle()
                                    .fill(isPreloaded ? Color.accentColor : .white.opacity(0.16))
                            )
                    }

                    Text(step.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    if !valuePreview.isEmpty {
                        Text(valuePreview)
                            .font(.system(size: 11.5, weight: .regular).monospaced())
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if step.isSensitive {
                Button(action: onToggleReveal) {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isRevealed ? "隐藏明文" : "查看明文")
            }

            Button(action: onPaste) {
                if isPreloaded {
                    Text("⌘V")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                } else if step.isCompleted {
                    Text(isHovered ? "重粘" : "已粘")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isHovered ? .white : Color(nsColor: .systemGreen))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            (isHovered ? Color.accentColor : Color(nsColor: .systemGreen)).opacity(0.2),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                } else {
                    Text("粘贴")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isPreloaded ? Color.accentColor.opacity(0.24) : (isHovered ? .white.opacity(0.10) : .white.opacity(0.06)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isPreloaded ? Color.accentColor.opacity(0.55) : .clear, lineWidth: 0.75)
        )
        .onHover { isHovered = $0 }
    }
}

private struct ClipboardWingReveal: AnimatableModifier {
    nonisolated var progress: CGFloat
    let towardCenter: CGFloat
    let width: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let travel = progress - 0.035 * sin(.pi * progress)
        content.offset(x: towardCenter * width * (1 - travel)).opacity(min(max(progress, 0), 1))
    }
}

private struct ClipboardNotchBackdrop: Shape {
    let cameraWidth: CGFloat
    func path(in rect: CGRect) -> Path {
        rect.width > cameraWidth + 0.001 ? Path(rect) : Path()
    }
}

/// Continuous silhouette with 3pt top bezel shoulders and rounded bottom corners.
private struct ClipboardNotchSilhouette: Shape {
    var bottomRadius: CGFloat = 10

    func path(in rect: CGRect) -> Path {
        let shoulder = min(3, rect.height / 2, rect.width / 4)
        let left = rect.minX + shoulder
        let right = rect.maxX - shoulder
        let radius = min(bottomRadius, rect.height - shoulder, (right - left) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.minY + shoulder), control: CGPoint(x: left, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: left, y: rect.maxY), tangent2End: CGPoint(x: right, y: rect.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: right, y: rect.maxY), tangent2End: CGPoint(x: right, y: rect.minY + shoulder), radius: radius)
        path.addLine(to: CGPoint(x: right, y: rect.minY + shoulder))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
