import AppKit
import SwiftUI

private struct CardFramePreferenceKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct GroupTabFramePreferenceKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct SingleRectPreferenceKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Non-observable reference box holding layout geometry for drag-to-group & sweep hit-testing.
/// Mutating these frames NEVER invalidates `ClipMainPanelView.body`, breaking the 120 Hz GeometryReader feedback loop.
@MainActor
private final class PanelLayoutGeometry {
    var cardFrames: [UUID: CGRect] = [:]
    var groupTabFrames: [UUID: CGRect] = [:]
    var groupBarFrame: CGRect = .zero
    var listViewportFrame: CGRect = .zero
    weak var enclosingScrollView: NSScrollView?
    var autoScrollTask: Task<Void, Never>?
    var autoScrollDirection: Int = 0 // -1 up, 0 idle, +1 down
    var autoScrollPointsPerSecond: CGFloat = 240
    var sweepCurrentEndIndex: Int? = nil
}

/// Lightweight AppKit bridge placed inside SwiftUI's `ScrollView` to grab its backing `NSScrollView`
/// for buttery 60fps pixel-level edge auto-scrolling during drag-sweep selection.
private struct ScrollViewAccessor: NSViewRepresentable {
    let onResolve: (NSScrollView) -> Void

    func makeNSView(context: Context) -> ScrollViewProbeView {
        let view = ScrollViewProbeView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: ScrollViewProbeView, context: Context) {
        nsView.onResolve = onResolve
        nsView.reportIfReady()
    }

    @MainActor
    final class ScrollViewProbeView: NSView {
        var onResolve: ((NSScrollView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportIfReady()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            reportIfReady()
        }
        func reportIfReady() {
            if let sv = enclosingScrollView {
                onResolve?(sv)
            }
        }
    }
}

@inline(__always)
private func snapRect(_ r: CGRect) -> CGRect {
    CGRect(
        x: (r.origin.x * 2).rounded() / 2,
        y: (r.origin.y * 2).rounded() / 2,
        width: (r.size.width * 2).rounded() / 2,
        height: (r.size.height * 2).rounded() / 2
    )
}

/// Native macOS 27 flat-to-tonal toolbar button style.
private struct PanelToolStyle: ButtonStyle {
    var isSelected: Bool = false
    var size: CGFloat = ClipMetric.toolbarButton

    func makeBody(configuration: Configuration) -> some View {
        PanelToolButtonBody(
            configuration: configuration,
            isSelected: isSelected,
            size: size
        )
    }
}

private struct PanelToolButtonBody: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let configuration: ButtonStyle.Configuration
    let isSelected: Bool
    let size: CGFloat
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            .frame(width: size, height: size)
            .background(backgroundColor, in: Circle())
            .contentShape(Circle())
            .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isHovered)
            .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isSelected)
            .onHover { hovering in
                isHovered = hovering
            }
    }

    private var backgroundColor: Color {
        if configuration.isPressed {
            return isSelected ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.10)
        }
        if isSelected {
            return Color.accentColor.opacity(0.12)
        }
        if isHovered {
            return Color.primary.opacity(0.060)
        }
        return .clear
    }
}

/// Empty-state action chip. The system `.bordered` button was the only control in
/// the app wearing stock chrome — it broke the panel's recessed-well language on
/// exactly the screen a new user sees first.
private struct EmptyStateAction: View {
    let title: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.accentColor.opacity(isHovered ? 0.18 : 0.12))
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isHovered)
    }
}

/// Native macOS 27 capsule group tab.
/// The active pill is a plain SwiftUI `Capsule` that travels between tabs via
/// `matchedGeometryEffect` — never `.glassEffect`, so there is zero double refraction.
/// Inactive hover and drop-target states stay quieter than the active pill.
private struct GroupTabButton: View {
    let title: String
    let colorHex: String?
    let isActive: Bool
    let isDropTarget: Bool
    let capsuleNamespace: Namespace.ID
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let colorHex {
                    Circle()
                        .fill(Color(hex: colorHex))
                        .frame(width: 5.5, height: 5.5)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: isActive ? .medium : .regular))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .frame(height: ClipMetric.groupTabHeight)
            .background {
                ZStack {
                    if isDropTarget {
                        Capsule(style: .continuous)
                            .fill(Color.accentColor.opacity(0.18))
                    } else if isActive {
                        Capsule(style: .continuous)
                            .fill(ClipPalette.tabFill(colorScheme, active: true, hovered: false))
                            .matchedGeometryEffect(id: "activeGroupCapsule", in: capsuleNamespace)
                    } else if isHovered {
                        Capsule(style: .continuous)
                            .fill(ClipPalette.tabFill(colorScheme, active: false, hovered: true))
                    }
                }
            }
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(isDropTarget ? 0.6 : 0), lineWidth: isDropTarget ? 1 : 0)
            )
            .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isDropTarget)
            .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isHovered)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityLabel("分组 \(title)")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var textColor: Color {
        if isDropTarget { return Color.accentColor }
        if isActive { return .primary }
        return .secondary
    }
}

/// AppKit drag strip placed exclusively at the top edge above the search box so only that strip moves the panel.
@MainActor
private final class TopDragNSView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
        (window as? FloatingGlassPanel)?.onUserMoved?()
    }
}

private struct TopWindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> TopDragNSView { TopDragNSView() }
    func updateNSView(_ nsView: TopDragNSView, context: Context) {}
}

/// Native macOS 27 Clipboard Panel (airy borderless cards, default search focus, unified drag-to-group + sweep).
public struct ClipMainPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Bindable public var viewModel: ClipStoreViewModel
    @FocusState private var isSearchFieldFocused: Bool
    @Namespace private var groupCapsuleNamespace

    @State private var showNewGroupPopover = false
    @State private var editingGroup: ClipGroup? = nil
    @State private var showNewSnippetPopover = false
    @State private var isSearchWellHovered = false
    @State private var openingPointer = NSEvent.mouseLocation
    @State private var pointerMovedSinceOpen = false
    @State private var breathing = false

    @State private var newGroupName = ""
    @State private var newGroupIcon = "folder.fill"
    @State private var newGroupColor = "#007AFF"

    @State private var editGroupName = ""
    @State private var editGroupIcon = "folder.fill"
    @State private var editGroupColor = "#007AFF"

    @State private var newSnippetGroupId: UUID? = nil
    @State private var titleDraft = ""
    @State private var expandedFollowUpItemIds: Set<UUID> = []
    @State private var groupPickerSearch = ""

    // Unified "panelSpace" geometry for drag-to-group & drag-sweep multi-select (non-observed to avoid body re-renders)
    @State private var layoutGeometry = PanelLayoutGeometry()

    @State private var isDraggingGesture = false
    @State private var dragStartItemId: UUID? = nil
    @State private var dragMultiCarryIds: [UUID]? = nil
    @State private var dragCurrentPoint: CGPoint = .zero
    @State private var dragSweptOrderedIds: [UUID] = []
    @State private var dragRect: CGRect? = nil
    @State private var hoveredDropGroupId: UUID? = nil

    private let iconChoices = [
        "folder.fill", "building.2.fill", "star.fill", "terminal.fill",
        "text.bubble.fill", "key.fill", "photo.fill", "bookmark.fill"
    ]
    private let colorChoices = [
        "#007AFF", "#34C759", "#FF9500", "#FF3B30", "#AF52DE", "#00C7BE", "#5856D6", "#FF2D55"
    ]

    public init(viewModel: ClipStoreViewModel) {
        self.viewModel = viewModel
    }

    private var activeDragPayloadIds: [UUID] {
        if let carry = dragMultiCarryIds {
            return carry
        }
        if let start = dragStartItemId {
            return [start]
        }
        return []
    }

    private var isDropModeActive: Bool {
        guard isDraggingGesture, !activeDragPayloadIds.isEmpty else { return false }
        if dragMultiCarryIds != nil { return true }
        if hoveredDropGroupId != nil { return true }
        if layoutGeometry.groupBarFrame != .zero && dragCurrentPoint.y <= layoutGeometry.groupBarFrame.maxY + 2 { return true }
        return dragSweptOrderedIds.count <= 1
    }

    private var isShowingInlineAuth: Bool {
        viewModel.authService.session(for: .mainPanel) != nil
    }

    private var hasBottomActionBar: Bool {
        guard !isShowingInlineAuth else { return false }
        if viewModel.isAutomaticPasteActive && viewModel.automaticPasteStatus != nil { return true }
        if viewModel.pasteQueueProgress != nil { return true }
        return viewModel.isMultiSelecting && !isDraggingGesture
    }

    public var body: some View {
        VStack(spacing: 0) {
            TopWindowDragHandle()
                .frame(maxWidth: .infinity)
                .frame(height: ClipMetric.headerTopInset)

            searchToolbar
            groupBar
            if viewModel.isCapturePaused {
                pausedCaptureBanner
            }
            if let warning = viewModel.pasteService.access.warning, !isShowingInlineAuth {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(ClipPalette.warning)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(warning).fontWeight(.medium)
                        Text("按 ⌥↩ 仅复制，再到目标位置按 ⌘V").foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("系统设置…") { viewModel.pasteService.access.openSettings() }
                        .controlSize(.small)
                }
                .font(.system(size: 12))
                .padding(10)
                .background(ClipPalette.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, ClipMetric.headerInset)
                .padding(.bottom, 6)
            }
            if let notice = viewModel.pasteFailureNotice, !isShowingInlineAuth, !viewModel.isAutomaticPasteActive {
                let actionItem = viewModel.currentUnavailableActionItem()
                PasteFailureBanner(
                    detail: notice,
                    unavailableCount: viewModel.pasteFailureUnavailableCount,
                    canSelectAvailable: viewModel.canSelectAvailablePasteItems,
                    canRevealInFinder: actionItem.map { viewModel.canRevealInFinder($0) } ?? false,
                    canRelinkFile: actionItem?.contentType == .file,
                    onLocate: { viewModel.revealNextUnavailablePasteItem() },
                    onSelectAvailable: { viewModel.selectAvailablePasteItems() },
                    onRevealInFinder: {
                        if let item = viewModel.currentUnavailableActionItem() {
                            viewModel.revealInFinder(item)
                        }
                    },
                    onRelinkFile: {
                        if let item = viewModel.currentUnavailableActionItem(), item.contentType == .file {
                            viewModel.promptRelinkFiles(for: item.id)
                        }
                    },
                    onDismiss: { viewModel.dismissPasteFailureNotice() }
                )
            }
            mainListArea
                .disabled(isShowingInlineAuth)
                .opacity(isShowingInlineAuth ? 0.50 : 1.0)
        }
        .coordinateSpace(name: "panelSpace")
        .environment(\.panelPointerHoverEnabled, pointerMovedSinceOpen)
        .onAppear {
            openingPointer = NSEvent.mouseLocation
            pointerMovedSinceOpen = false
        }
        .onContinuousHover { phase in
            guard !pointerMovedSinceOpen, case .active = phase else { return }
            let pointer = NSEvent.mouseLocation
            if abs(pointer.x - openingPointer.x) > 1 || abs(pointer.y - openingPointer.y) > 1 {
                pointerMovedSinceOpen = true
            }
        }
        .onPreferenceChange(CardFramePreferenceKey.self) { layoutGeometry.cardFrames = $0 }
        .onPreferenceChange(GroupTabFramePreferenceKey.self) { layoutGeometry.groupTabFrames = $0 }
        .onPreferenceChange(SingleRectPreferenceKey.self) { layoutGeometry.groupBarFrame = $0 }
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity
        )
        .overlay(alignment: .bottom) {
            if !isShowingInlineAuth {
                if viewModel.isAutomaticPasteActive, let status = viewModel.automaticPasteStatus {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(status)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("停止") { viewModel.stopPasteOperations() }
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ClipMetric.batchBarRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: ClipMetric.batchBarRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .clipElevation(.bar, scheme: colorScheme)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let progress = viewModel.pasteQueueProgress {
                    HStack(spacing: 8) {
                        Text(progress)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button("准备下一项") { viewModel.onConfirmPasteQueue?() }
                            .controlSize(.small)
                        Button { viewModel.stopPasteOperations() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.secondary)
                                .frame(width: 20, height: 20)
                                .background(Color.primary.opacity(0.05), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("停止逐项粘贴")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ClipMetric.batchBarRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: ClipMetric.batchBarRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .clipElevation(.bar, scheme: colorScheme)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if viewModel.isMultiSelecting && !isDraggingGesture {
                    embeddedBatchBar
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if !viewModel.isNotchIslandAvailable {
                    if let translatingId = viewModel.translatingItemId,
                       let translatingItem = viewModel.allItems.first(where: { $0.id == translatingId }) {
                        InlineTranslationOverlayView(item: translatingItem, viewModel: viewModel) {
                            viewModel.translatingItemId = nil
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if viewModel.showQuickSlotDial {
                        QuickSlotDialView(viewModel: viewModel)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 10)
                            .transition(.scale(scale: 0.96).combined(with: .opacity))
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if isShowingInlineAuth {
                TouchIDAuthCardView(auth: viewModel.authService, surface: .mainPanel)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let toast = viewModel.statusToast {
                HStack(spacing: 8) {
                    Text(toast)
                        .font(ClipType.toast)
                        .foregroundStyle(.primary)
                    if viewModel.showUndoInToast {
                        Button("撤销 (⌘Z)") {
                            viewModel.undoLastDelete()
                        }
                        .buttonStyle(.plain)
                        .font(ClipType.toast.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ClipMetric.toastRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: ClipMetric.toastRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
                .clipElevation(.floating, scheme: colorScheme)
                .padding(.bottom, hasBottomActionBar ? 74 : 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: viewModel.statusToast)
        .animation(ClipMotion.resolve(ClipMotion.present, reduceMotion: reduceMotion), value: viewModel.isMultiSelecting)
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: viewModel.editingTitleItemId)
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: viewModel.translatingItemId)
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: viewModel.showQuickSlotDial)
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: viewModel.isCapturePaused)
        .popover(isPresented: Binding(
            get: { viewModel.editingContentItemId != nil },
            set: { if !$0 { viewModel.editingContentItemId = nil } }
        )) {
            editContentPopover
        }
        .popover(isPresented: Binding(
            get: { viewModel.inspectingItemId != nil },
            set: { if !$0 { viewModel.inspectingItemId = nil } }
        )) {
            itemInspectorPopover
        }
        .popover(isPresented: Binding(
            get: { viewModel.movingGroupItemId != nil },
            set: { if !$0 { viewModel.movingGroupItemId = nil } }
        )) {
            moveGroupPopover
        }
        .popover(isPresented: Binding(
            get: { editingGroup != nil },
            set: { if !$0 { editingGroup = nil } }
        )) {
            editGroupPopover
        }
        .onChange(of: viewModel.editingTitleItemId) { _, newId in
            if let newId, let item = viewModel.allItems.first(where: { $0.id == newId }) {
                isSearchFieldFocused = false
                titleDraft = item.title ?? ""
                if viewModel.selectedItem?.id != newId || viewModel.isMultiSelecting {
                    viewModel.selectSingle(newId)
                }
                viewModel.keyboardScrollTargetId = newId
            }
        }
        .onChange(of: viewModel.requestNewSnippetPopover) { _, requested in
            if requested {
                viewModel.requestNewSnippetPopover = false
                openNewSnippetPopover()
            }
        }
        .onAppear {
            if viewModel.isSearchFocusedDesired {
                isSearchFieldFocused = true
            }
        }
        .onChange(of: viewModel.searchFocusToken) { _, _ in
            if viewModel.isSearchFocusedDesired {
                isSearchFieldFocused = true
            }
        }
        .onChange(of: viewModel.isSearchFocusedDesired) { _, desired in
            isSearchFieldFocused = desired
        }
    }

    // MARK: - 1. Recessed Liquid Glass Search Box + Utility Controls

    private var searchToolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(ClipType.searchIcon)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.secondary)

                TextField("", text: $viewModel.searchText)
                    .textFieldStyle(.plain)
                    .font(ClipType.searchField)
                    .foregroundStyle(.primary)
                    .tint(Color(nsColor: .secondaryLabelColor))
                    .autocorrectionDisabled(true)
                    .focusEffectDisabled()
                    .focused($isSearchFieldFocused)
                    .accessibilityLabel("搜索剪贴板")

                if viewModel.isFiltering {
                    ProgressView()
                        .controlSize(.mini)
                        .allowsHitTesting(false)
                }

                if let filterChip = viewModel.activeFilterSummaryChip {
                    Button {
                        viewModel.resetStructuredFilters()
                        isSearchFieldFocused = true
                        HapticService.alignment()
                    } label: {
                        HStack(spacing: 3) {
                            Text(filterChip)
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.accentColor.opacity(0.13), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("清除筛选条件 (Esc)")
                    .accessibilityLabel("清除筛选 \(filterChip)")
                }

                if !viewModel.searchText.isEmpty {
                    Button {
                        viewModel.searchText = ""
                        isSearchFieldFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12.5))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("清除搜索 (Esc)")
                    .accessibilityLabel("清除搜索")
                    .transition(.opacity)
                }

                searchFilterMenu
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: ClipMetric.searchWellHeight)
            .background(
                RoundedRectangle(cornerRadius: ClipMetric.searchWellRadius, style: .continuous)
                    .fill(
                        ClipPalette.searchWellFill(
                            colorScheme,
                            hovered: isSearchWellHovered
                        )
                    )
                    .shadow(color: ClipPalette.searchWellInnerHighlight(colorScheme), radius: 0, x: 0, y: 0.75)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClipMetric.searchWellRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                ClipPalette.searchWellStroke(colorScheme, contrast: contrast).opacity(1.2),
                                ClipPalette.searchWellStroke(colorScheme, contrast: contrast).opacity(0.65)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: ClipMetric.searchWellRadius, style: .continuous))
            .onHover { hovering in
                isSearchWellHovered = hovering
            }
            .onTapGesture {
                isSearchFieldFocused = true
            }

            HStack(spacing: 2) {
                Button {
                    viewModel.isWindowPinned.toggle()
                    HapticService.alignment()
                } label: {
                    Image(systemName: viewModel.isWindowPinned ? "pin.fill" : "pin")
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(PanelToolStyle(isSelected: viewModel.isWindowPinned))
                .help(viewModel.isWindowPinned ? "取消保持显示" : "保持窗口显示")
                .accessibilityLabel(viewModel.isWindowPinned ? "取消保持窗口显示" : "保持窗口显示")

                Button {
                    viewModel.onOpenSettings?()
                } label: {
                    Image(systemName: "gearshape")
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(PanelToolStyle())
                .help("设置 (⌘,)")
            }
        }
        .frame(height: ClipMetric.headerHeight)
        .padding(.horizontal, ClipMetric.headerInset)
        .padding(.bottom, 5)
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isSearchWellHovered)
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: viewModel.searchText.isEmpty)
    }

    private var searchFilterMenu: some View {
        Menu {
            Section("内容类型") {
                ForEach(ContentFilter.allCases) { option in
                    Button {
                        viewModel.contentFilter = option
                        HapticService.alignment()
                    } label: {
                        HStack {
                            Label(option.label, systemImage: option.sfSymbol)
                            if viewModel.contentFilter == option {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            Section("时间范围") {
                ForEach(TimeFilter.allCases) { option in
                    Button {
                        viewModel.timeFilter = option
                        HapticService.alignment()
                    } label: {
                        HStack {
                            Text(option.label)
                            if viewModel.timeFilter == option {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            let apps = viewModel.availableSourceApps
            if !apps.isEmpty {
                Section("来源应用") {
                    Button {
                        viewModel.sourceAppBundleIdFilter = nil
                        HapticService.alignment()
                    } label: {
                        HStack {
                            Text("全部应用")
                            if viewModel.sourceAppBundleIdFilter == nil {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    ForEach(apps, id: \.bundleId) { app in
                        Button {
                            viewModel.sourceAppBundleIdFilter = app.bundleId
                            HapticService.alignment()
                        } label: {
                            HStack {
                                Text("\(app.name) (\(app.count))")
                                if viewModel.sourceAppBundleIdFilter == app.bundleId {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            if viewModel.hasActiveStructuredFilter {
                Divider()
                Button("清除所有筛选") {
                    viewModel.resetStructuredFilters()
                    HapticService.alignment()
                }
            }
        } label: {
            Image(systemName: viewModel.hasActiveStructuredFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 13))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(viewModel.hasActiveStructuredFilter ? Color.accentColor : Color.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("按类型、时间与来源应用筛选")
        .accessibilityLabel("筛选条件")
    }

    // MARK: - 2. Native Capsule Group Strip (Drop Targets + Add/Edit Group + Overflow Jumper + Manual Create)

    private var groupBar: some View {
        HStack(spacing: 6) {
            ScrollViewReader { groupProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        GroupTabButton(
                            title: "全部",
                            colorHex: nil,
                            isActive: viewModel.selectedGroupId == nil,
                            isDropTarget: false,
                            capsuleNamespace: groupCapsuleNamespace
                        ) {
                            withAnimation(ClipMotion.resolve(ClipMotion.capsuleSlide, reduceMotion: reduceMotion)) {
                                viewModel.selectedGroupId = nil
                            }
                            HapticService.alignment()
                        }
                        .id("groupTabAll")
                        .contextMenu { createGroupMenuItem }

                        ForEach(Array(viewModel.groups.enumerated()), id: \.element.id) { groupIdx, group in
                            GroupTabButton(
                                title: group.name,
                                colorHex: group.colorHex,
                                isActive: viewModel.selectedGroupId == group.id,
                                isDropTarget: hoveredDropGroupId == group.id,
                                capsuleNamespace: groupCapsuleNamespace
                            ) {
                                withAnimation(ClipMotion.resolve(ClipMotion.capsuleSlide, reduceMotion: reduceMotion)) {
                                    viewModel.selectedGroupId = group.id
                                }
                                HapticService.alignment()
                            }
                            .id(group.id)
                            .background(
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: GroupTabFramePreferenceKey.self,
                                        value: [group.id: snapRect(geo.frame(in: .named("panelSpace")))]
                                    )
                                }
                            )
                            .contextMenu {
                                createGroupMenuItem
                                Divider()
                                Button {
                                    viewModel.selectedGroupId = group.id
                                    openNewSnippetPopover(forGroupId: group.id)
                                } label: {
                                    Label("在此分组新建内容", systemImage: "square.and.pencil")
                                }
                                Button {
                                    beginEditingGroup(group)
                                } label: {
                                    Label("修改分组名称与颜色", systemImage: "pencil")
                                }
                                if groupIdx > 0 {
                                    Button {
                                        viewModel.reorderGroup(id: group.id, delta: -1)
                                    } label: {
                                        Label("向左移动分组", systemImage: "arrow.left")
                                    }
                                }
                                if groupIdx < viewModel.groups.count - 1 {
                                    Button {
                                        viewModel.reorderGroup(id: group.id, delta: 1)
                                    } label: {
                                        Label("向右移动分组", systemImage: "arrow.right")
                                    }
                                }
                                Divider()
                                Button(role: .destructive) {
                                    viewModel.deleteGroup(id: group.id)
                                } label: {
                                    Label("删除分组「\(group.name)」（需触控 ID）", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onChange(of: viewModel.selectedGroupId) { _, newId in
                    if viewModel.editingTitleItemId != nil {
                        commitEditTitle()
                    }
                    withAnimation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion)) {
                        if let newId {
                            groupProxy.scrollTo(newId, anchor: .center)
                        } else {
                            groupProxy.scrollTo("groupTabAll", anchor: .leading)
                        }
                    }
                }
            }

            if viewModel.groups.count >= 4 {
                Button {
                    groupPickerSearch = ""
                    viewModel.showGroupPickerPopover.toggle()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: ClipMetric.groupTabHeight)
                        .background(Color.primary.opacity(0.055), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .help("更多分组")
                .accessibilityLabel("更多分组")
                .popover(isPresented: $viewModel.showGroupPickerPopover) {
                    groupPickerPopover
                }
            }

            Button {
                openNewSnippetPopover(forGroupId: viewModel.selectedGroupId)
            } label: {
                Label("新建", systemImage: "square.and.pencil")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 9)
                    .frame(height: ClipMetric.groupTabHeight)
                    .background(Color.accentColor.opacity(0.12), in: Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .opacity(viewModel.selectedGroupId == nil ? 0 : 1)
            .allowsHitTesting(viewModel.selectedGroupId != nil)
            .accessibilityHidden(viewModel.selectedGroupId == nil)
            .help("在当前分组新建内容 (⌘N)")
            .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: viewModel.selectedGroupId)
            .popover(isPresented: $showNewSnippetPopover) {
                newSnippetPopover
            }
        }
        .padding(.horizontal, ClipMetric.headerInset)
        .frame(height: ClipMetric.groupBarHeight)
        .contentShape(Rectangle())
        .contextMenu { createGroupMenuItem }
        .popover(isPresented: $showNewGroupPopover) { newGroupPopover }
        .padding(.bottom, 0)
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: SingleRectPreferenceKey.self,
                    value: snapRect(geo.frame(in: .named("panelSpace")))
                )
            }
        )
    }

    // MARK: - 3. Regimented List Stream with Unified Drag-to-Group & Sweep Select

    private var mainListArea: some View {
        let items = viewModel.filteredItems
        let sweptSet = Set(dragSweptOrderedIds)
        let isSweepingMulti = !isDropModeActive && dragSweptOrderedIds.count >= 2
        let liveSweepBadgeMap: [UUID: Int] = isSweepingMulti
            ? Dictionary(uniqueKeysWithValues: dragSweptOrderedIds.enumerated().map { ($0.element, $0.offset + 1) })
            : [:]
        let isInAllTab = viewModel.selectedGroupId == nil

        return Group {
            if items.isEmpty {
                emptyStateView
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 0) {
                            Color.clear
                                .frame(height: 0)
                                .background(
                                    ScrollViewAccessor { scrollView in
                                        layoutGeometry.enclosingScrollView = scrollView
                                    }
                                )
                                .id("scrollTopOrigin")

                            ZStack(alignment: .topLeading) {
                                LazyVStack(spacing: ClipMetric.cardSpacing) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    cardRowContainer(
                                        item: item,
                                        index: index,
                                        isInAllTab: isInAllTab,
                                        sweptSet: sweptSet,
                                        liveSweepBadgeMap: liveSweepBadgeMap,
                                        isSweepingMulti: isSweepingMulti
                                    )
                                    // Rows ease in and out of the viewport instead of
                                    // being clipped flat by its edge — this is what turns
                                    // a scrolling list into something with depth.
                                    .scrollTransition(.interactive, axis: .vertical) { content, phase in
                                        content
                                            .opacity(phase.isIdentity ? 1 : 0.55)
                                            .scaleEffect(phase.isIdentity ? 1 : 0.986, anchor: .center)
                                    }
                                }
                            }
                            .padding(.horizontal, ClipMetric.cardHorizontalInset)
                            .padding(.top, ClipMetric.listVerticalInset)
                            .padding(.bottom, (viewModel.isMultiSelecting || isSweepingMulti) ? 92 : 14)
                        }
                        .contentShape(Rectangle())
                        }
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 4, coordinateSpace: .named("panelSpace"))
                                .onChanged { value in
                                    handleUnifiedDragChanged(value, items: items, scrollProxy: proxy)
                                }
                                .onEnded { _ in
                                    handleUnifiedDragEnded()
                                },
                            isEnabled: viewModel.editingTitleItemId == nil
                        )
                    }
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear {
                                    layoutGeometry.listViewportFrame = snapRect(geo.frame(in: .named("panelSpace")))
                                }
                                .onChange(of: geo.frame(in: .named("panelSpace"))) { _, newFrame in
                                    layoutGeometry.listViewportFrame = snapRect(newFrame)
                                }
                        }
                    )
                    .onDisappear {
                        stopSweepAutoScroll()
                    }
                    .onChange(of: viewModel.keyboardScrollTargetId) { _, targetId in
                        if let targetId {
                            if targetId == viewModel.filteredItems.first?.id {
                                proxy.scrollTo("scrollTopOrigin", anchor: .top)
                            } else {
                                proxy.scrollTo(targetId)
                            }
                        }
                    }
                    .onChange(of: viewModel.scrollResetToken) { _, _ in
                        proxy.scrollTo("scrollTopOrigin", anchor: .top)
                    }
                    .onChange(of: viewModel.pasteIssueRevealToken) { _, _ in
                        if let id = viewModel.revealedPasteIssueID {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            let backing = ClipPalette.listContentBacking(
                colorScheme,
                glassTransparency: viewModel.settings.glassTransparency,
                reduceTransparency: reduceTransparency
            )
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: backing, location: 0.045),
                    .init(color: backing, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func cardRowContainer(
        item: ClipItem,
        index: Int,
        isInAllTab: Bool,
        sweptSet: Set<UUID>,
        liveSweepBadgeMap: [UUID: Int],
        isSweepingMulti: Bool
    ) -> some View {
        let isLocalFolder = viewModel.isLocalDirectoryItem(item)
        let isMultiFile = item.contentType == .file && item.filePaths.count > 1
        let resolvedRowIcon: NSImage? = {
            if isLocalFolder {
                return viewModel.folderIcon(for: item) ?? viewModel.appIcon(for: item.sourceAppBundleId)
            }
            if isMultiFile {
                return viewModel.multiFileIcon() ?? viewModel.primaryFileIcon(for: item) ?? viewModel.appIcon(for: item.sourceAppBundleId)
            }
            return viewModel.appIcon(for: item.sourceAppBundleId)
        }()

        ClipCardRowView(
            item: item,
            group: viewModel.group(for: item.groupId),
            rowIndex: index,
            density: viewModel.settings.cardDensity,
            isInAllTab: isInAllTab,
            isSyncedToiCloud: viewModel.isItemSyncedToiCloud(item.id),
            isSelected: viewModel.isItemSelected(item.id),
            isKeyboardFocused: viewModel.selectedItem?.id == item.id,
            isSweepHighlighted: !isDropModeActive && sweptSet.contains(item.id),
            selectionBadgeIndex: liveSweepBadgeMap[item.id] ?? viewModel.selectionOrderBadge(for: item.id),
            selectedCount: isSweepingMulti ? max(viewModel.selectedItemIds.count, dragSweptOrderedIds.count) : viewModel.selectedItemIds.count,
            searchQuery: viewModel.searchText,
            matchReason: viewModel.searchMatchReasons[item.id],
            appIcon: resolvedRowIcon,
            thumbnail: nil,
            assetStore: viewModel.assetStore,
            assetRefreshToken: viewModel.assetRefreshToken,
            cloudState: viewModel.cloudState(for: item.id),
            pasteIssue: viewModel.pasteItemIssues[item.id],
            isDirectory: isLocalFolder,
            isZipping: viewModel.zippingItemId == item.id,
            isFollowUpExpanded: expandedFollowUpItemIds.contains(item.id),
            isEditingTitle: viewModel.editingTitleItemId == item.id,
            titleDraft: viewModel.editingTitleItemId == item.id ? $titleDraft : nil,
            quickSlotNumber: viewModel.quickSlotNumber(for: item.id),
            onCommitTitleEdit: {
                commitEditTitle()
            },
            onCancelTitleEdit: {
                cancelEditTitle()
            },
            onPinImage: item.contentType == .image ? {
                viewModel.onPinImage?(item)
            } : nil,
            onExtractOCR: item.contentType == .image ? { copyOnly in
                viewModel.extractAndPasteOCRText(for: item, copyOnly: copyOnly)
            } : nil,
            onPasteAsMarkdown: (item.contentType == .rtf || item.contentType == .html || item.contentType == .url) ? {
                viewModel.pasteAsMarkdown(item, copyOnly: false)
            } : nil,
            onTranslate: item.contentType != .file ? {
                viewModel.translatingItemId = item.id
                HapticService.alignment()
            } : nil,
            onSaveImageAs: item.contentType == .image ? {
                viewModel.saveImageAs(item)
            } : nil,
            onShareItem: {
                viewModel.onShareItem?(item)
            },
            onToggleQuickSlot: { slot in
                viewModel.toggleQuickSlot(slot, for: item.id)
            },
            quickSlotSummary: { slot in
                guard let existing = viewModel.itemForQuickSlot(slot) else { return nil }
                if let title = existing.title, !title.isEmpty { return title }
                return CardPresentationMetrics.analyzeText(existing.cardPreviewText, maxPreviewChars: 10).previewText
            },
            onZipAndPaste: isLocalFolder ? {
                viewModel.zipAndPasteFolder(item)
            } : nil,
            onToggleFollowUpExpand: item.hasFollowUpSteps ? {
                withAnimation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion)) {
                    if expandedFollowUpItemIds.contains(item.id) {
                        expandedFollowUpItemIds.remove(item.id)
                    } else {
                        expandedFollowUpItemIds.insert(item.id)
                    }
                }
                HapticService.alignment()
            } : nil,
            onPasteFollowUpStep: item.hasFollowUpSteps ? { step in
                viewModel.onRequestSingleStepPaste?(step)
            } : nil,
            onMergeIntoRelay: {
                if let combined = viewModel.mergeSelectedItemsIntoRelayItem() {
                    viewModel.editingContentItemId = combined.id
                }
            },
            onSelect: {
                if let editingId = viewModel.editingTitleItemId, editingId != item.id {
                    commitEditTitle()
                }
                isSearchFieldFocused = false
                viewModel.selectSingle(item.id)
            },
            onToggleSelect: {
                if let editingId = viewModel.editingTitleItemId, editingId != item.id {
                    commitEditTitle()
                }
                isSearchFieldFocused = false
                viewModel.toggleSelection(item.id)
            },
            onRangeSelect: {
                if let editingId = viewModel.editingTitleItemId, editingId != item.id {
                    commitEditTitle()
                }
                isSearchFieldFocused = false
                viewModel.selectRange(to: item.id)
            },
            onPaste: { plainOnly, copyOnly in
                if viewModel.editingTitleItemId != nil {
                    commitEditTitle()
                }
                if viewModel.isMultiSelecting && viewModel.isItemSelected(item.id) {
                    viewModel.pasteSelectedItems(plainTextOnly: plainOnly, copyOnly: copyOnly)
                } else {
                    viewModel.pasteItem(item, plainTextOnly: plainOnly, copyOnly: copyOnly)
                }
            },
            onStartPasteQueue: {
                viewModel.startSequentialPasteQueue()
            },
            onPreview: {
                viewModel.selectSingle(item.id)
                viewModel.onTogglePreview?()
            },
            onOpenInSystemPreview: {
                viewModel.selectSingle(item.id)
                viewModel.onOpenInSystemPreview?()
            },
            onInspect: {
                viewModel.selectSingle(item.id)
                viewModel.inspectingItemId = item.id
            },
            onEditTitle: {
                beginEditTitle(for: item)
            },
            onEditContent: {
                viewModel.editingContentItemId = item.id
            },
            onRevealInFinder: viewModel.canRevealInFinder(item) ? {
                viewModel.revealInFinder(item)
            } : nil,
            onRelinkFile: item.contentType == .file ? {
                viewModel.promptRelinkFiles(for: item.id)
            } : nil,
            onPreserveLocalCopy: item.contentType == .file ? {
                viewModel.preserveLocalFileCopy(for: item.id)
            } : nil,
            onMoveGroup: {
                if !viewModel.isItemSelected(item.id) {
                    viewModel.selectSingle(item.id)
                }
                viewModel.movingGroupItemId = item.id
            },
            onRemoveFromGroup: {
                viewModel.moveItem(item.id, toGroupId: nil)
            },
            onTogglePin: {
                viewModel.togglePin(item.id)
            },
            onTextTransform: { action in
                viewModel.applyTextTransform(action, to: item, pasteImmediately: true)
            },
            onSplitLines: {
                _ = viewModel.splitItemIntoClips(item)
            },
            onDelete: {
                if viewModel.isMultiSelecting && viewModel.isItemSelected(item.id) {
                    viewModel.deleteSelectedItems()
                } else {
                    viewModel.deleteItem(item.id)
                }
            }
        )
        .background {
            if index == 0 { FirstPanelRowAnchor() }
        }
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: CardFramePreferenceKey.self,
                    value: [item.id: snapRect(geo.frame(in: .named("panelSpace")))]
                )
            }
        )
        .id(item.id)
    }

    private func resolveAnchorItemIndex(nearY y: CGFloat, items: [ClipItem]) -> Int? {
        let viewport = layoutGeometry.listViewportFrame
        let visibleIndices: [(index: Int, frame: CGRect)] = items.enumerated().compactMap { idx, item in
            guard let frame = layoutGeometry.cardFrames[item.id] else { return nil }
            if viewport.height > 0 && (frame.maxY < viewport.minY - 60 || frame.minY > viewport.maxY + 60) {
                return nil
            }
            return (idx, frame)
        }
        // Tolerant Y-band hit (covers the 6pt card spacing gap and horizontal margins)
        if let direct = visibleIndices.first(where: { y >= $0.frame.minY - 4 && y <= $0.frame.maxY + 4 }) {
            return direct.index
        }
        // Fallback to nearest visible card so starting on padding/gap never drops the gesture
        return visibleIndices.min(by: { abs($0.frame.midY - y) < abs($1.frame.midY - y) })?.index
    }

    private func handleUnifiedDragChanged(_ value: DragGesture.Value, items: [ClipItem], scrollProxy: ScrollViewProxy) {
        guard viewModel.editingTitleItemId == nil else { return }
        if !isDraggingGesture {
            isDraggingGesture = true
            let startIdx = resolveAnchorItemIndex(nearY: value.startLocation.y, items: items)
            let hitStart = startIdx.map { items[$0].id }
            dragStartItemId = hitStart
            layoutGeometry.sweepCurrentEndIndex = startIdx
            if let hitStart, viewModel.isMultiSelecting && viewModel.isItemSelected(hitStart) {
                dragMultiCarryIds = viewModel.orderedSelectedItems().map(\.id)
            } else {
                dragMultiCarryIds = nil
            }
        } else if dragStartItemId == nil {
            // Lazy recovery if cardFrames arrived one frame after gesture start
            if let startIdx = resolveAnchorItemIndex(nearY: value.startLocation.y, items: items) {
                dragStartItemId = items[startIdx].id
                layoutGeometry.sweepCurrentEndIndex = startIdx
            }
        }

        dragCurrentPoint = value.location

        // Check group drop targets in "panelSpace"
        var matchedGroupId: UUID? = nil
        for (gid, rect) in layoutGeometry.groupTabFrames {
            if rect.insetBy(dx: -3, dy: -4).contains(value.location) {
                matchedGroupId = gid
                break
            }
        }
        if hoveredDropGroupId != matchedGroupId {
            hoveredDropGroupId = matchedGroupId
            if matchedGroupId != nil {
                HapticService.alignment()
            }
        }
        let inGroupZone = (matchedGroupId != nil)
            || (layoutGeometry.groupBarFrame != .zero && value.location.y <= layoutGeometry.groupBarFrame.maxY + 2)

        if inGroupZone || dragMultiCarryIds != nil {
            stopSweepAutoScroll()
            dragSweptOrderedIds = []
            dragRect = nil
            return
        }

        // Cross-screen index-range sweep selection (never drops off-screen anchor items when scrolling)
        guard let startId = dragStartItemId,
              let startIdx = items.firstIndex(where: { $0.id == startId }) else {
            stopSweepAutoScroll()
            return
        }

        let viewport = layoutGeometry.listViewportFrame
        let pointerY = value.location.y

        // Determine the edge auto-scroll zone and smooth quadratic speed curve (pt/s)
        var desiredDirection = 0
        var pointsPerSecond: CGFloat = 0
        if viewport.height > 80 {
            let bottomZone: CGFloat = (viewModel.isMultiSelecting || dragSweptOrderedIds.count >= 2) ? 96 : 58
            let topZone: CGFloat = 46
            if pointerY >= viewport.maxY - bottomZone {
                desiredDirection = 1
                let depth = min(max((pointerY - (viewport.maxY - bottomZone)) / max(bottomZone, 1), 0), 1)
                pointsPerSecond = 170 + pow(depth, 1.55) * 760 // 170 pt/s gentle -> 930 pt/s brisk
            } else if pointerY <= viewport.minY + topZone && dragSweptOrderedIds.count >= 2 {
                desiredDirection = -1
                let depth = min(max(((viewport.minY + topZone) - pointerY) / max(topZone, 1), 0), 1)
                pointsPerSecond = 170 + pow(depth, 1.55) * 760
            }
        }

        // Resolve the currently pointed item index among visible cards
        updateSweepHitIndex(items: items, startIndex: startIdx, pointerY: pointerY, desiredDirection: desiredDirection)
        updateSweepAutoScroll(direction: desiredDirection, pointsPerSecond: pointsPerSecond, scrollProxy: scrollProxy)
    }

    private func updateSweepHitIndex(items: [ClipItem], startIndex: Int, pointerY: CGFloat, desiredDirection: Int) {
        let viewport = layoutGeometry.listViewportFrame
        let visibleIndices: [(index: Int, frame: CGRect)] = items.enumerated().compactMap { idx, item in
            guard let frame = layoutGeometry.cardFrames[item.id] else { return nil }
            if viewport.height > 0 && (frame.maxY < viewport.minY - 40 || frame.minY > viewport.maxY + 40) {
                return nil
            }
            return (idx, frame)
        }

        var nextEnd = layoutGeometry.sweepCurrentEndIndex
        if let directHit = visibleIndices.first(where: { pointerY >= $0.frame.minY - 3 && pointerY <= $0.frame.maxY + 3 }) {
            nextEnd = directHit.index
        } else if let nearest = visibleIndices.min(by: { abs($0.frame.midY - pointerY) < abs($1.frame.midY - pointerY) }) {
            if desiredDirection == 0 {
                nextEnd = nearest.index
            } else if desiredDirection > 0 {
                nextEnd = max(nextEnd ?? nearest.index, nearest.index)
            } else {
                nextEnd = min(nextEnd ?? nearest.index, nearest.index)
            }
        }

        if let endIdx = nextEnd {
            layoutGeometry.sweepCurrentEndIndex = endIdx
            applySweepRange(items: items, startIndex: startIndex, endIndex: endIdx)
        }
    }

    private func applySweepRange(items: [ClipItem], startIndex: Int, endIndex: Int) {
        guard !items.isEmpty else { return }
        let clampedStart = min(max(startIndex, 0), items.count - 1)
        let clampedEnd = min(max(endIndex, 0), items.count - 1)
        let targetIds: [UUID] = clampedStart <= clampedEnd
            ? items[clampedStart...clampedEnd].map(\.id)
            : items[clampedEnd...clampedStart].reversed().map(\.id)
        if dragSweptOrderedIds != targetIds {
            dragSweptOrderedIds = targetIds
            if targetIds.count >= 2 {
                HapticService.alignment()
            }
        }
    }

    private func updateSweepAutoScroll(direction: Int, pointsPerSecond: CGFloat, scrollProxy: ScrollViewProxy) {
        layoutGeometry.autoScrollPointsPerSecond = pointsPerSecond
        guard direction != 0 else {
            stopSweepAutoScroll()
            return
        }
        if layoutGeometry.autoScrollDirection == direction && layoutGeometry.autoScrollTask != nil {
            return
        }
        stopSweepAutoScroll()
        layoutGeometry.autoScrollDirection = direction
        layoutGeometry.autoScrollTask = Task { @MainActor in
            let frameIntervalNs: UInt64 = 16_000_000 // ~60fps continuous pixel scroll
            var lastTick = ContinuousClock.now
            while !Task.isCancelled && isDraggingGesture && layoutGeometry.autoScrollDirection == direction {
                let now = ContinuousClock.now
                let elapsed = lastTick.duration(to: now)
                lastTick = now
                let dt = min(max(Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18, 0.004), 0.05)

                let currentItems = viewModel.filteredItems
                guard let startId = dragStartItemId,
                      let startIdx = currentItems.firstIndex(where: { $0.id == startId }),
                      !currentItems.isEmpty else {
                    break
                }

                if let scrollView = layoutGeometry.enclosingScrollView,
                   let documentView = scrollView.documentView {
                    let clipView = scrollView.contentView
                    let docHeight = documentView.bounds.height
                    let visibleHeight = clipView.bounds.height
                    let maxY = max(0, docHeight - visibleHeight)
                    let currentY = clipView.bounds.origin.y
                    let delta = CGFloat(dt) * layoutGeometry.autoScrollPointsPerSecond * CGFloat(direction)
                    let targetY = min(max(currentY + delta, 0), maxY)

                    if abs(targetY - currentY) > 0.25 {
                        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: targetY))
                        scrollView.reflectScrolledClipView(clipView)
                    } else if (direction > 0 && currentY >= maxY - 0.5) || (direction < 0 && currentY <= 0.5) {
                        // Reached the very end of the list — snap selection to the terminal item and stop.
                        let terminalIdx = direction > 0 ? currentItems.count - 1 : 0
                        layoutGeometry.sweepCurrentEndIndex = terminalIdx
                        applySweepRange(items: currentItems, startIndex: startIdx, endIndex: terminalIdx)
                        break
                    }

                    updateSweepHitIndex(
                        items: currentItems,
                        startIndex: startIdx,
                        pointerY: dragCurrentPoint.y,
                        desiredDirection: direction
                    )
                    try? await Task.sleep(nanoseconds: frameIntervalNs)
                } else {
                    // Fallback if backing NSScrollView is unavailable
                    let currentEnd = layoutGeometry.sweepCurrentEndIndex ?? startIdx
                    let nextIdx = min(max(currentEnd + direction, 0), currentItems.count - 1)
                    if nextIdx != currentEnd {
                        layoutGeometry.sweepCurrentEndIndex = nextIdx
                        applySweepRange(items: currentItems, startIndex: startIdx, endIndex: nextIdx)
                        scrollProxy.scrollTo(currentItems[nextIdx].id, anchor: direction > 0 ? .bottom : .top)
                    } else {
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(90))
                }
            }
        }
    }

    private func stopSweepAutoScroll() {
        layoutGeometry.autoScrollTask?.cancel()
        layoutGeometry.autoScrollTask = nil
        layoutGeometry.autoScrollDirection = 0
    }

    private func handleUnifiedDragEnded() {
        stopSweepAutoScroll()
        let payload = activeDragPayloadIds
        if let targetGroupId = hoveredDropGroupId, !payload.isEmpty {
            viewModel.archiveItems(payload, toGroupId: targetGroupId)
        } else if dragSweptOrderedIds.count >= 2 {
            isSearchFieldFocused = false
            let additive = NSEvent.modifierFlags.contains(.command)
            viewModel.applyDragSweepSelection(orderedIds: dragSweptOrderedIds, additive: additive)
        }

        isDraggingGesture = false
        dragStartItemId = nil
        layoutGeometry.sweepCurrentEndIndex = nil
        dragMultiCarryIds = nil
        dragSweptOrderedIds = []
        dragRect = nil
        hoveredDropGroupId = nil
    }

    // MARK: - 4. Compact Two-Tier Embedded Batch Bar (Only Shown During Multi-Select)

    private var embeddedBatchBar: some View {
        let summary = viewModel.batchSelectionSummary
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text("\(summary.compositionText) · \(summary.deliveryModeText)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let target = summary.targetLabel {
                    Text(target)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                if summary.unavailableCount > 0 {
                    Text("\(summary.unavailableCount) 项不可用")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ClipPalette.destructive)
                        .fixedSize()
                }
            }

            HStack(spacing: 6) {
                Button {
                    viewModel.showBatchSelectionPopover.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Text("已选 \(summary.totalCount) 项")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .contentTransition(.numericText())
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("查看已选条目与输出顺序")
                .popover(isPresented: $viewModel.showBatchSelectionPopover) {
                    batchSelectionPopover
                }

                Spacer(minLength: 4)

                if summary.hasTextItems {
                    batchSeparatorMenu
                } else {
                    batchOrderButton
                }

                batchOverflowMenu

                Button {
                    viewModel.pasteSelectedItems(plainTextOnly: false, copyOnly: false)
                } label: {
                    Text("粘贴 \(summary.totalCount) 项")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .shadow(color: Color.accentColor.opacity(0.24), radius: 3, y: 1)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("粘贴已选 \(summary.totalCount) 项")

                Button {
                    viewModel.deselectToSingle()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 20, height: 20)
                        .background(Color.primary.opacity(0.05), in: Circle())
                }
                .buttonStyle(.plain)
                .help("退出多选 (Esc)")
                .accessibilityLabel("退出多选")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ClipMetric.batchBarRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ClipMetric.batchBarRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            ClipPalette.batchBarTopHighlight(colorScheme),
                            ClipPalette.batchBarStroke(colorScheme)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
        )
        .clipElevation(.bar, scheme: colorScheme)
    }

    private var batchSelectionPopover: some View {
        let items = viewModel.orderedSelectedItems()
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本次输出顺序 · \(items.count) 项")
                    .font(ClipType.popoverTitle)
                Spacer()
                Button {
                    viewModel.toggleBatchPasteOrder()
                } label: {
                    Label(viewModel.batchPasteOrder.shortLabel, systemImage: viewModel.batchPasteOrder.sfSymbol)
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        HStack(spacing: 6) {
                            Text("\(idx + 1)")
                                .font(ClipType.badge.monospacedDigit())
                                .foregroundStyle(.white)
                                .frame(minWidth: 17, minHeight: 17)
                                .background(
                                    viewModel.pasteItemIssues[item.id] != nil ? ClipPalette.destructive : Color.accentColor,
                                    in: Capsule(style: .continuous)
                                )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title?.isEmpty == false ? item.title! : (item.cardPreviewText.isEmpty ? item.contentType.displayName : item.cardPreviewText))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let issue = viewModel.pasteItemIssues[item.id] {
                                    Text(issue.summary)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(ClipPalette.destructive)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)

                            if idx > 0 {
                                Button {
                                    viewModel.moveSelectedOrderItem(from: idx, delta: -1)
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 18, height: 18)
                                        .background(Color.primary.opacity(0.05), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .help("上移一项")
                            }
                            if idx < items.count - 1 {
                                Button {
                                    viewModel.moveSelectedOrderItem(from: idx, delta: 1)
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 18, height: 18)
                                        .background(Color.primary.opacity(0.05), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .help("下移一项")
                            }

                            Button {
                                viewModel.toggleSelection(item.id)
                                if !viewModel.isMultiSelecting {
                                    viewModel.showBatchSelectionPopover = false
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 18, height: 18)
                                    .background(Color.primary.opacity(0.05), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help("从本次选择中移出")
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 3)
                    }
                }
            }
            .frame(maxHeight: 240)

            let previewJoined = items
                .map { $0.cardPreviewText.isEmpty ? $0.contentType.displayName : $0.cardPreviewText }
                .joined(separator: viewModel.batchSeparator.rawSeparator)
            if !previewJoined.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    Text("拼接预览（分隔：\(viewModel.batchSeparator.shortTag)）")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(previewJoined)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
        .padding(12)
        .frame(width: 316)
    }

    private var batchOrderButton: some View {
        Button {
            withAnimation(.snappy(duration: 0.16)) {
                viewModel.toggleBatchPasteOrder()
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: viewModel.batchPasteOrder.sfSymbol)
                    .font(.system(size: 10))
                Text(viewModel.batchPasteOrder.shortLabel)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private var batchSeparatorMenu: some View {
        Menu {
            ForEach(BatchJoinSeparator.allCases) { sep in
                Button {
                    viewModel.batchSeparator = sep
                    HapticService.alignment()
                } label: {
                    HStack {
                        Text(sep.label)
                        if viewModel.batchSeparator == sep {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 2) {
                Text(viewModel.batchSeparator.shortTag)
                    .font(.system(size: 11, weight: .medium))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var batchQueueButton: some View {
        Button {
            viewModel.startSequentialPasteQueue()
        } label: {
            Image(systemName: "list.number")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("依次排队粘贴（面板内 ⌘⇧↩）")
    }

    private var batchSaveGroupButton: some View {
        Button {
            if let first = viewModel.orderedSelectedItems().first {
                viewModel.movingGroupItemId = first.id
            }
        } label: {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("批量存入永久分组 (⌘S)")
    }

    private var batchDeleteButton: some View {
        Button {
            viewModel.deleteSelectedItems()
        } label: {
            Image(systemName: "trash")
                .font(.system(size: 11.5))
                .foregroundStyle(.red)
                .frame(width: 24, height: 24)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(viewModel.selectedGroupId == nil ? "从「全部」移除已选 (⌫)" : "彻底删除已选 (⌫)")
    }

    private var batchOverflowMenu: some View {
        Menu {
            Button {
                viewModel.toggleBatchPasteOrder()
            } label: {
                Label("顺序：\(viewModel.batchPasteOrder.shortLabel)", systemImage: viewModel.batchPasteOrder.sfSymbol)
            }

            Menu("分隔符（\(viewModel.batchSeparator.shortTag)）") {
                ForEach(BatchJoinSeparator.allCases) { sep in
                    Button {
                        viewModel.batchSeparator = sep
                        HapticService.alignment()
                    } label: {
                        HStack {
                            Text(sep.label)
                            if viewModel.batchSeparator == sep {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            Divider()

            Button {
                viewModel.pasteSelectedItems(plainTextOnly: true, copyOnly: false)
            } label: {
                Label("纯文本粘贴 (⇧↩)", systemImage: "textformat")
            }

            Button {
                viewModel.pasteSelectedItems(plainTextOnly: false, copyOnly: true)
            } label: {
                Label("仅复制到剪贴板 (⌥↩)", systemImage: "doc.on.doc")
            }

            Button {
                viewModel.startSequentialPasteQueue()
            } label: {
                Label("依次排队粘贴 (⌘⇧↩)", systemImage: "list.number")
            }

            Button {
                if let combined = viewModel.mergeSelectedItemsIntoRelayItem() {
                    viewModel.editingContentItemId = combined.id
                }
            } label: {
                Label("合并为连续粘贴条目", systemImage: "arrow.triangle.turn.up.right.circle")
            }

            Button {
                if let first = viewModel.orderedSelectedItems().first {
                    viewModel.movingGroupItemId = first.id
                }
            } label: {
                Label("存入分组 (⌘S)", systemImage: "folder.badge.plus")
            }

            Divider()

            Button(role: .destructive) {
                viewModel.deleteSelectedItems()
            } label: {
                Label(
                    viewModel.selectedGroupId == nil ? "从「全部」移除已选 (⌫)" : "彻底删除已选 (⌫)",
                    systemImage: "trash"
                )
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多批量操作")
        .accessibilityLabel("更多批量操作")
    }

    // MARK: - Minimal Empty State (Zero Verbose Explanations)

    @ViewBuilder
    private var emptyStateView: some View {
        VStack(spacing: 12) {
            if !viewModel.searchText.isEmpty || viewModel.hasActiveStructuredFilter {
                emptyGlyph("magnifyingglass")
                emptyTitle("无匹配结果")
                HStack(spacing: 8) {
                    if !viewModel.searchText.isEmpty {
                        EmptyStateAction(title: "清除搜索") {
                            viewModel.searchText = ""
                        }
                    }
                    if viewModel.hasActiveStructuredFilter {
                        EmptyStateAction(title: "清除筛选") {
                            viewModel.resetStructuredFilters()
                        }
                    }
                }
            } else if viewModel.selectedGroupId != nil {
                emptyGlyph("folder")
                emptyTitle("分组暂无内容")
                EmptyStateAction(title: "新建内容") {
                    openNewSnippetPopover(forGroupId: viewModel.selectedGroupId)
                }
            } else {
                emptyGlyph("doc.on.clipboard")
                emptyTitle("暂无剪贴记录")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
    }

    /// Neutral, sunken medallion that reads as an optical surface rather than a big gray glyph.
    ///
    /// The 6.4-second breath is deliberately below the threshold of "an animation is
    /// happening" — it keeps an otherwise dead panel from looking switched off.
    private func emptyGlyph(_ symbol: String) -> some View {
        ZStack {
            Circle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.055))
                .frame(width: 54, height: 54)
            Image(systemName: symbol)
                .font(.system(size: 23, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.secondary)
        }
        .scaleEffect(breathing ? 1.035 : 1.0)
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 3.2).repeatForever(autoreverses: true),
            value: breathing
        )
        .onAppear {
            guard !reduceMotion else { return }
            breathing = true
        }
        .accessibilityHidden(true)
    }

    private func emptyTitle(_ text: String) -> some View {
        Text(text)
            .font(ClipType.emptyTitle)
            .foregroundStyle(Color.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Popovers (Concise, Zero Clutter)

    private func openNewSnippetPopover(forGroupId groupId: UUID? = nil) {
        newSnippetGroupId = groupId ?? viewModel.selectedGroupId ?? viewModel.groups.first?.id
        showNewSnippetPopover = true
    }

    private func beginEditingGroup(_ group: ClipGroup) {
        editGroupName = group.name
        editGroupIcon = group.icon
        editGroupColor = group.colorHex
        editingGroup = group
    }

    private var createGroupMenuItem: some View {
        Button {
            newGroupName = ""
            newGroupIcon = "folder.fill"
            newGroupColor = "#007AFF"
            showNewGroupPopover = true
        } label: {
            Label("创建分组", systemImage: "folder.badge.plus")
        }
    }

    private var newGroupPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            ClipPopoverHeader(title: "新建分组")

            ClipPopoverTextField(placeholder: "分组名称", text: $newGroupName) { commitNewGroup() }

            ClipIconPicker(choices: iconChoices, selection: $newGroupIcon)
            ClipColorSwatchPicker(choices: colorChoices, selection: $newGroupColor)

            HStack {
                Spacer()
                Button("取消") {
                    showNewGroupPopover = false
                }
                Button("创建") { commitNewGroup() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .frame(width: ClipMetric.popoverWidth)
    }

    private func commitNewGroup() {
        let clean = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        _ = viewModel.createGroup(name: clean, icon: newGroupIcon, colorHex: newGroupColor)
        showNewGroupPopover = false
    }

    private var editGroupPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            ClipPopoverHeader(title: "修改分组")

            ClipPopoverTextField(placeholder: "分组名称", text: $editGroupName) { commitEditGroup() }

            ClipIconPicker(choices: iconChoices, selection: $editGroupIcon)
            ClipColorSwatchPicker(choices: colorChoices, selection: $editGroupColor)

            HStack {
                Spacer()
                Button("取消") { editingGroup = nil }
                Button("保存") { commitEditGroup() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(editGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .frame(width: ClipMetric.popoverWidth)
    }

    private func commitEditGroup() {
        let clean = editGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var group = editingGroup, !clean.isEmpty else { return }
        group.name = clean
        group.icon = editGroupIcon
        group.colorHex = editGroupColor
        viewModel.updateGroup(group)
        editingGroup = nil
        viewModel.showToast("已更新分组「\(clean)」")
    }

    private var newSnippetPopover: some View {
        let initialGroupId = newSnippetGroupId ?? viewModel.selectedGroupId ?? viewModel.groups.first?.id
        return ClipContentEditorPopoverView(
            mode: .create(initialGroupId: initialGroupId),
            groups: viewModel.groups,
            onCancel: {
                showNewSnippetPopover = false
            },
            onSaveNew: { title, text, groupId, steps in
                viewModel.createManualSnippet(
                    title: title,
                    text: text,
                    inGroupId: groupId ?? viewModel.selectedGroupId,
                    followUpSteps: steps
                )
                showNewSnippetPopover = false
            }
        )
    }

    private func beginEditTitle(for item: ClipItem) {
        if let currentId = viewModel.editingTitleItemId, currentId != item.id {
            commitEditTitle()
        }
        isSearchFieldFocused = false
        titleDraft = item.title ?? ""
        viewModel.selectSingle(item.id)
        viewModel.editingTitleItemId = item.id
        viewModel.keyboardScrollTargetId = item.id
        HapticService.alignment()
    }

    private func commitEditTitle() {
        guard let id = viewModel.editingTitleItemId else { return }
        let clean = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = viewModel.allItems
            .first(where: { $0.id == id })?
            .title?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        viewModel.editingTitleItemId = nil
        if clean != existing {
            viewModel.updateTitle(for: id, newTitle: clean)
            HapticService.levelChange()
        }
    }

    private func cancelEditTitle() {
        viewModel.editingTitleItemId = nil
    }

    private var moveGroupPopover: some View {
        let isBatch = viewModel.isMultiSelecting
        let currentGroupId: UUID? = viewModel.movingGroupItemId.flatMap { id in
            viewModel.allItems.first(where: { $0.id == id })?.groupId
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text(isBatch ? "存入分组 · \(viewModel.selectedItemIds.count) 项" : "存入分组")
                .font(ClipType.popoverTitle)
                .padding(.horizontal, 7)
                .padding(.bottom, 4)

            ForEach(viewModel.groups) { group in
                ClipPopoverRow(
                    icon: group.icon,
                    iconColor: Color(hex: group.colorHex),
                    title: group.name,
                    isChecked: !isBatch && currentGroupId == group.id
                ) {
                    if isBatch {
                        viewModel.archiveItems(viewModel.orderedSelectedItems().map(\.id), toGroupId: group.id)
                    } else if let id = viewModel.movingGroupItemId {
                        viewModel.archiveItems([id], toGroupId: group.id)
                    }
                    viewModel.movingGroupItemId = nil
                }
            }

            Divider().padding(.vertical, 3)

            ClipPopoverRow(icon: "clock", title: "移出分组（仅留历史记录）") {
                if isBatch {
                    viewModel.moveSelectedItems(toGroupId: nil)
                } else if let id = viewModel.movingGroupItemId {
                    viewModel.moveItem(id, toGroupId: nil)
                }
                viewModel.movingGroupItemId = nil
            }
        }
        .padding(8)
        .frame(width: 240)
    }

    private var groupPickerPopover: some View {
        let counts = viewModel.allItems.reduce(into: [UUID: Int]()) { acc, item in
            if let gid = item.groupId { acc[gid, default: 0] += 1 }
        }
        let trimmed = groupPickerSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matchedGroups = trimmed.isEmpty ? viewModel.groups : viewModel.groups.filter { grp in
            grp.name.lowercased().contains(trimmed)
                || grp.namePinyinInitials.contains(trimmed)
                || grp.namePinyinFull.contains(trimmed)
        }
        return VStack(alignment: .leading, spacing: 6) {
            if viewModel.groups.count >= 6 {
                ClipPopoverTextField(placeholder: "搜索分组…", text: $groupPickerSearch)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if trimmed.isEmpty {
                        ClipPopoverRow(
                            icon: "tray.full",
                            title: "全部",
                            isChecked: viewModel.selectedGroupId == nil
                        ) {
                            viewModel.selectedGroupId = nil
                            viewModel.showGroupPickerPopover = false
                        }
                        Divider().padding(.vertical, 2)
                    }
                    ForEach(matchedGroups) { group in
                        ClipPopoverRow(
                            icon: group.icon,
                            iconColor: Color(hex: group.colorHex),
                            title: "\(group.name)（\(counts[group.id, default: 0])）",
                            isChecked: viewModel.selectedGroupId == group.id
                        ) {
                            viewModel.selectedGroupId = group.id
                            viewModel.showGroupPickerPopover = false
                        }
                    }
                    if matchedGroups.isEmpty {
                        Text("无匹配分组")
                            .font(ClipType.popoverCaption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(10)
        .frame(width: 232)
    }

    @ViewBuilder
    private var editContentPopover: some View {
        if let id = viewModel.editingContentItemId,
           let item = viewModel.allItems.first(where: { $0.id == id }) {
            ClipContentEditorPopoverView(
                mode: .edit(item: item),
                groups: viewModel.groups,
                onCancel: {
                    viewModel.editingContentItemId = nil
                },
                onSaveNew: { title, text, groupId, steps in
                    viewModel.createManualSnippet(
                        title: title,
                        text: text,
                        inGroupId: groupId,
                        followUpSteps: steps
                    )
                    viewModel.editingContentItemId = nil
                },
                onUpdateCurrent: { itemId, title, text, groupId, steps in
                    _ = viewModel.updateItemTextContent(
                        for: itemId,
                        newTitle: title,
                        newText: text,
                        groupId: groupId,
                        followUpSteps: steps
                    )
                    viewModel.editingContentItemId = nil
                }
            )
            .id(item.id)
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private var itemInspectorPopover: some View {
        if let id = viewModel.inspectingItemId,
           let item = viewModel.allItems.first(where: { $0.id == id }) {
            let groupName = viewModel.group(for: item.groupId)?.name
            let syncState = viewModel.cloudState(for: item.id)
            let syncError = viewModel.cloudSyncError(for: item.id)
            let pasteIssue = viewModel.pasteItemIssues[item.id]
            let hasCopy = item.contentType == .file && viewModel.assetStore.hasLocalFileCopy(for: item)
            let byteText = ByteCountFormatter.string(fromByteCount: Int64(max(0, item.byteSize)), countStyle: .file)

            VStack(alignment: .leading, spacing: 10) {
                ClipPopoverHeader(
                    title: item.hasCustomTitle ? (item.title ?? item.contentType.displayName) : "\(item.contentType.displayName)详情",
                    caption: item.sourceAppName.map { "来自 \($0)" }
                )

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    inspectorRow("类型", item.contentType.displayName)
                    if let w = item.imageWidth, let h = item.imageHeight, item.contentType == .image {
                        inspectorRow("分辨率", "\(w) × \(h) px")
                    }
                    if item.contentType == .text || item.contentType == .rtf || item.contentType == .html || item.contentType == .url {
                        let metrics = CardPresentationMetrics.analyzeText(item.plainText)
                        inspectorRow("字数与行数", "\(metrics.totalCharCount) 字 · \(metrics.totalLineCount) 行")
                    }
                    if item.byteSize > 0 {
                        inspectorRow("大小", byteText)
                    }
                    inspectorRow("复制时间", ClipTimestamp.fullDisplay(fromMs: item.lastCopiedAt))
                    if item.copyCount > 1 {
                        inspectorRow("复制次数", "\(item.copyCount) 次")
                    }
                    if let groupName {
                        inspectorRow("所属分组", groupName)
                    }
                    if item.isPinned {
                        inspectorRow("置顶状态", "已置顶")
                    }
                    if item.contentType == .file {
                        inspectorRow("本地副本", hasCopy ? "已保留副本" : "仅引用原路径")
                    }
                    if let syncState {
                        inspectorRow("iCloud 状态", syncState.label)
                    }
                }

                if let syncError {
                    Text("同步说明：\(syncError)")
                        .font(ClipType.meta)
                        .foregroundStyle(ClipPalette.destructive)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if item.contentType == .file && !item.filePaths.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("文件列表（\(item.filePaths.count)）")
                            .font(ClipType.sectionLabel)
                            .tracking(0.36)
                            .foregroundStyle(.secondary)
                        ForEach(item.filePaths.prefix(5), id: \.self) { path in
                            let isMissing = pasteIssue?.missingPaths.contains(path) == true
                            Text(URL(fileURLWithPath: path).lastPathComponent)
                                .font(ClipType.meta)
                                .foregroundStyle(isMissing ? ClipPalette.destructive : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(path)
                        }
                        if item.filePaths.count > 5 {
                            Text("另有 \(item.filePaths.count - 5) 个文件…")
                                .font(ClipType.meta)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if item.contentType == .image {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("图片识别文字 (OCR)", systemImage: "text.viewfinder")
                                .font(ClipType.sectionLabel)
                                .tracking(0.36)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if viewModel.isExtractingOCRItemId == item.id {
                                ProgressView().controlSize(.mini)
                            }
                        }
                        if let ocr = item.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                            ScrollView {
                                Text(ocr)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 92)
                            .padding(7)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                            HStack(spacing: 6) {
                                Button("复制识别文字") {
                                    viewModel.extractAndPasteOCRText(for: item, copyOnly: true)
                                    viewModel.inspectingItemId = nil
                                }
                                .controlSize(.small)
                                Button("粘贴文字") {
                                    viewModel.extractAndPasteOCRText(for: item, copyOnly: false)
                                    viewModel.inspectingItemId = nil
                                }
                                .controlSize(.small)
                                Spacer()
                                Button("重识别") {
                                    viewModel.runOCRNow(for: item)
                                }
                                .controlSize(.small)
                            }
                        } else {
                            HStack(spacing: 8) {
                                Text("尚未提取文字")
                                    .font(ClipType.meta)
                                    .foregroundStyle(.tertiary)
                                Spacer()
                                Button("立即识别文字") {
                                    viewModel.runOCRNow(for: item)
                                }
                                .controlSize(.small)
                                .disabled(viewModel.isExtractingOCRItemId == item.id)
                            }
                        }
                    }
                }

                if viewModel.canRevealInFinder(item) || item.contentType == .file {
                    Divider()
                    HStack(spacing: 8) {
                        if viewModel.canRevealInFinder(item) {
                            Button("在访达中定位") {
                                viewModel.inspectingItemId = nil
                                viewModel.revealInFinder(item)
                            }
                            .controlSize(.small)
                        }
                        if item.contentType == .file {
                            Button("重新关联…") {
                                viewModel.inspectingItemId = nil
                                viewModel.promptRelinkFiles(for: item.id)
                            }
                            .controlSize(.small)
                        }
                        Spacer()
                    }
                }
            }
            .padding(14)
            .frame(width: 292)
        } else {
            EmptyView()
        }
    }

    private var pausedCaptureBanner: some View {
        HStack(spacing: 7) {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(ClipPalette.warning)
            Text(pausedBannerText)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("立即恢复") {
                viewModel.resumeCapture()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ClipPalette.warning.opacity(colorScheme == .dark ? 0.16 : 0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(ClipPalette.warning.opacity(0.28), lineWidth: 0.75)
        )
        .padding(.horizontal, ClipMetric.headerInset)
        .padding(.bottom, 4)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var pausedBannerText: String {
        if let date = viewModel.capturePauseResumeDate {
            let mins = max(1, Int(ceil(date.timeIntervalSinceNow / 60.0)))
            return "已暂停剪贴板记录 · 约 \(mins) 分钟后自动恢复"
        }
        return "已暂停剪贴板记录"
    }

    private func inspectorRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(ClipType.meta)
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(ClipType.meta)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }
}
