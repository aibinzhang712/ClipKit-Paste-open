import AppKit
import SwiftUI

/// A quiet band on the panel's single surface.
///
/// - No card fill, no border, no per-row shadow: hover and selection are one wash.
/// - Multi-select never shifts layout: the 22pt leading slot swaps the source icon
///   for a checkbox in place.
/// - One accent only — a 2pt bar on the selected row.
public struct ClipCardRowView: View {
    public let item: ClipItem
    public let group: ClipGroup?
    public let rowIndex: Int
    public let density: CardDensityMode
    public let isInAllTab: Bool
    public let isSyncedToiCloud: Bool
    public let isSelected: Bool
    public let isKeyboardFocused: Bool
    public let isSweepHighlighted: Bool
    public let selectionBadgeIndex: Int?
    public let selectedCount: Int
    public let searchQuery: String
    public let matchReason: SearchMatchReason?
    public let appIcon: NSImage?
    public let thumbnail: NSImage?
    public let assetStore: AssetStore?
    public let assetRefreshToken: UInt64
    public let cloudState: CloudItemState?
    public let pasteIssue: PasteItemIssue?
    public let isDirectory: Bool
    public let isZipping: Bool
    public let isFollowUpExpanded: Bool
    public let isEditingTitle: Bool
    public let titleDraft: Binding<String>?
    public let quickSlotNumber: Int?
    public let onCommitTitleEdit: (() -> Void)?
    public let onCancelTitleEdit: (() -> Void)?
    public let onPinImage: (() -> Void)?
    public let onExtractOCR: ((_ copyOnly: Bool) -> Void)?
    public let onPasteAsMarkdown: (() -> Void)?
    public let onTranslate: (() -> Void)?
    public let onSaveImageAs: (() -> Void)?
    public let onShareItem: (() -> Void)?
    public let onToggleQuickSlot: ((Int) -> Void)?
    public let quickSlotSummary: ((Int) -> String?)?
    public let onZipAndPaste: (() -> Void)?
    public let onToggleFollowUpExpand: (() -> Void)?
    public let onPasteFollowUpStep: ((ClipFollowUpStep) -> Void)?
    public let onMergeIntoRelay: (() -> Void)?
    public let onSelect: () -> Void
    public let onToggleSelect: () -> Void
    public let onRangeSelect: () -> Void
    public let onPaste: (_ plainTextOnly: Bool, _ copyOnly: Bool) -> Void
    public let onStartPasteQueue: () -> Void
    public let onPreview: () -> Void
    public let onOpenInSystemPreview: (() -> Void)?
    public let onInspect: (() -> Void)?
    public let onEditTitle: () -> Void
    public let onEditContent: (() -> Void)?
    public let onRevealInFinder: (() -> Void)?
    public let onRelinkFile: (() -> Void)?
    public let onPreserveLocalCopy: (() -> Void)?
    public let onMoveGroup: () -> Void
    public let onRemoveFromGroup: () -> Void
    public let onTogglePin: () -> Void
    public let onTextTransform: (TextTransformAction) -> Void
    public let onSplitLines: () -> Void
    public let onDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.panelPointerHoverEnabled) private var pointerHoverEnabled

    @State private var pointerIsInside = false
    @State private var isPressed = false
    @State private var hoverIntentTask: Task<Void, Never>?
    private var isHovered: Bool { pointerIsInside && pointerHoverEnabled }
    @State private var loadedThumbnail: NSImage?
    @State private var revealedFollowUpStepIds: Set<UUID> = []

    public init(
        item: ClipItem,
        group: ClipGroup?,
        rowIndex: Int,
        density: CardDensityMode,
        isInAllTab: Bool,
        isSyncedToiCloud: Bool,
        isSelected: Bool,
        isKeyboardFocused: Bool = false,
        isSweepHighlighted: Bool,
        selectionBadgeIndex: Int?,
        selectedCount: Int,
        searchQuery: String = "",
        matchReason: SearchMatchReason? = nil,
        appIcon: NSImage?,
        thumbnail: NSImage?,
        assetStore: AssetStore? = nil,
        assetRefreshToken: UInt64 = 0,
        cloudState: CloudItemState? = nil,
        pasteIssue: PasteItemIssue? = nil,
        isDirectory: Bool = false,
        isZipping: Bool = false,
        isFollowUpExpanded: Bool = false,
        isEditingTitle: Bool = false,
        titleDraft: Binding<String>? = nil,
        quickSlotNumber: Int? = nil,
        onCommitTitleEdit: (() -> Void)? = nil,
        onCancelTitleEdit: (() -> Void)? = nil,
        onPinImage: (() -> Void)? = nil,
        onExtractOCR: ((_ copyOnly: Bool) -> Void)? = nil,
        onPasteAsMarkdown: (() -> Void)? = nil,
        onTranslate: (() -> Void)? = nil,
        onSaveImageAs: (() -> Void)? = nil,
        onShareItem: (() -> Void)? = nil,
        onToggleQuickSlot: ((Int) -> Void)? = nil,
        quickSlotSummary: ((Int) -> String?)? = nil,
        onZipAndPaste: (() -> Void)? = nil,
        onToggleFollowUpExpand: (() -> Void)? = nil,
        onPasteFollowUpStep: ((ClipFollowUpStep) -> Void)? = nil,
        onMergeIntoRelay: (() -> Void)? = nil,
        onSelect: @escaping () -> Void,
        onToggleSelect: @escaping () -> Void,
        onRangeSelect: @escaping () -> Void,
        onPaste: @escaping (_ plainTextOnly: Bool, _ copyOnly: Bool) -> Void,
        onStartPasteQueue: @escaping () -> Void,
        onPreview: @escaping () -> Void,
        onOpenInSystemPreview: (() -> Void)? = nil,
        onInspect: (() -> Void)? = nil,
        onEditTitle: @escaping () -> Void,
        onEditContent: (() -> Void)? = nil,
        onRevealInFinder: (() -> Void)? = nil,
        onRelinkFile: (() -> Void)? = nil,
        onPreserveLocalCopy: (() -> Void)? = nil,
        onMoveGroup: @escaping () -> Void,
        onRemoveFromGroup: @escaping () -> Void,
        onTogglePin: @escaping () -> Void,
        onTextTransform: @escaping (TextTransformAction) -> Void,
        onSplitLines: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.item = item
        self.group = group
        self.rowIndex = rowIndex
        self.density = density
        self.isInAllTab = isInAllTab
        self.isSyncedToiCloud = isSyncedToiCloud
        self.isSelected = isSelected
        self.isKeyboardFocused = isKeyboardFocused
        self.isSweepHighlighted = isSweepHighlighted
        self.selectionBadgeIndex = selectionBadgeIndex
        self.selectedCount = selectedCount
        self.searchQuery = searchQuery
        self.matchReason = matchReason
        self.appIcon = appIcon
        self.thumbnail = thumbnail
        self.assetStore = assetStore
        self.assetRefreshToken = assetRefreshToken
        self.cloudState = cloudState
        self.pasteIssue = pasteIssue
        self.isDirectory = isDirectory
        self.isZipping = isZipping
        self.isFollowUpExpanded = isFollowUpExpanded
        self.isEditingTitle = isEditingTitle
        self.titleDraft = titleDraft
        self.quickSlotNumber = quickSlotNumber
        self.onCommitTitleEdit = onCommitTitleEdit
        self.onCancelTitleEdit = onCancelTitleEdit
        self.onPinImage = onPinImage
        self.onExtractOCR = onExtractOCR
        self.onPasteAsMarkdown = onPasteAsMarkdown
        self.onTranslate = onTranslate
        self.onSaveImageAs = onSaveImageAs
        self.onShareItem = onShareItem
        self.onToggleQuickSlot = onToggleQuickSlot
        self.quickSlotSummary = quickSlotSummary
        self.onZipAndPaste = onZipAndPaste
        self.onToggleFollowUpExpand = onToggleFollowUpExpand
        self.onPasteFollowUpStep = onPasteFollowUpStep
        self.onMergeIntoRelay = onMergeIntoRelay
        self.onSelect = onSelect
        self.onToggleSelect = onToggleSelect
        self.onRangeSelect = onRangeSelect
        self.onPaste = onPaste
        self.onStartPasteQueue = onStartPasteQueue
        self.onPreview = onPreview
        self.onOpenInSystemPreview = onOpenInSystemPreview
        self.onInspect = onInspect
        self.onEditTitle = onEditTitle
        self.onEditContent = onEditContent
        self.onRevealInFinder = onRevealInFinder
        self.onRelinkFile = onRelinkFile
        self.onPreserveLocalCopy = onPreserveLocalCopy
        self.onMoveGroup = onMoveGroup
        self.onRemoveFromGroup = onRemoveFromGroup
        self.onTogglePin = onTogglePin
        self.onTextTransform = onTextTransform
        self.onSplitLines = onSplitLines
        self.onDelete = onDelete
    }

    private var effectiveSelected: Bool {
        isSelected || isSweepHighlighted
    }

    private var isMultiMode: Bool {
        selectedCount >= 2
    }

    private var verticalPadding: CGFloat {
        switch density {
        case .compact: return 6
        case .standard: return 8
        case .cozy: return 10
        }
    }

    private var rowMinHeight: CGFloat {
        Self.minimumRowHeight(density: density, isImage: item.contentType == .image)
    }

    static func minimumRowHeight(density: CardDensityMode, isImage: Bool) -> CGFloat {
        if isImage {
            switch density {
            case .compact: return 48
            case .standard: return 56
            case .cozy: return 66
            }
        }
        switch density {
        case .compact: return 44
        case .standard: return 52
        case .cozy: return 60
        }
    }

    private var imageThumbHeight: CGFloat {
        switch density {
        case .compact: return 34
        case .standard: return 42
        case .cozy: return 52
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                leadingAppIcon
                VStack(alignment: .leading, spacing: 3) {
                    centerContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let pasteIssue {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(ClipPalette.destructive)
                            Text(pasteIssue.summary)
                                .font(.system(size: 11))
                                .foregroundStyle(ClipPalette.destructive)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(pasteIssue.detail)
                        }
                    } else if let matchReason {
                        matchReasonView(matchReason)
                    }
                }
                if !isEditingTitle {
                    trailingAccessory
                }
            }
            .padding(.horizontal, ClipMetric.cardContentInset)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, minHeight: rowMinHeight, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: ClipMetric.cardRadius, style: .continuous)
                    .fill(rowFill)
            }
            .overlay {
                if pasteIssue != nil {
                    RoundedRectangle(cornerRadius: ClipMetric.cardRadius, style: .continuous)
                        .strokeBorder(ClipPalette.destructive.opacity(contrast == .increased ? 0.55 : 0.28), lineWidth: isKeyboardFocused && isMultiMode ? 1 : 0.75)
                        .allowsHitTesting(false)
                }
            }

            if isFollowUpExpanded && item.hasFollowUpSteps {
                followUpStepsDrawer
                    .padding(.leading, ClipMetric.cardContentInset + ClipMetric.iconSlot + 10)
                    .padding(.trailing, ClipMetric.cardContentInset)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
            }

            // Hairline separator — always keeps 0.5pt layout height to prevent vertical jitter on click/hover
            Rectangle()
                .fill(ClipPalette.rowSeparator(colorScheme))
                .frame(height: 0.5)
                .padding(.leading, ClipMetric.cardContentInset + ClipMetric.iconSlot + 10)
                .padding(.trailing, ClipMetric.cardContentInset)
                .opacity((!effectiveSelected && !isHovered && pasteIssue == nil) ? 1 : 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: isEditingTitle ? .contain : .combine)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityAddTraits(effectiveSelected ? [.isSelected] : [])
        // Press-down settle: 98.8% is enough to feel through the trackpad and still
        // small enough that nothing visibly moves. `maximumDistance: 4` releases it
        // the moment a press becomes a sweep, so dragging never reads as a click.
        .scaleEffect(isPressed && !reduceMotion ? 0.988 : 1, anchor: .center)
        .brightness(isPressed ? -0.012 : 0)
        .onHover { hovering in
            setHover(hovering)
        }
        .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 4, pressing: { pressing in
            if isPressed != pressing { isPressed = pressing }
        }, perform: {})
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isPressed)
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isHovered)
        .animation(ClipMotion.resolve(ClipMotion.snappy, reduceMotion: reduceMotion), value: effectiveSelected)
        .onTapGesture {
            guard !isEditingTitle else { return }
            let event = NSApp.currentEvent
            let clickCount = event?.clickCount ?? 1
            let flags = (event?.modifierFlags ?? NSEvent.modifierFlags).intersection(.deviceIndependentFlagsMask)

            if clickCount >= 2 {
                onSelect()
                onPaste(false, false)
            } else if flags.contains(.command) {
                onToggleSelect()
            } else if flags.contains(.shift) {
                onRangeSelect()
            } else {
                onSelect()
            }
        }
        .contextMenu {
            contextMenuContent
        }
        .task(id: "\(item.assetSha256 ?? ""):\(item.thumbFilename ?? ""):\(assetRefreshToken)") {
            guard item.contentType == .image, let assetStore else { return }
            let name = item.thumbFilename, sha = item.assetSha256, ext = item.assetExt ?? "png"
            let result = await Task.detached(priority: .utility) {
                ThumbnailTransfer(image: assetStore.loadThumbnail(filename: name, fallbackSha: sha, ext: ext))
            }.value
            guard !Task.isCancelled else { return }
            loadedThumbnail = result.image
        }
    }

    /// 60 ms of hover intent before a row lights up.
    ///
    /// Without it, sweeping the pointer down the list leaves a trail of rows
    /// blinking on and off — the single loudest cheap tell in the whole panel.
    /// Leaving is immediate: a light that lingers after the pointer has gone
    /// reads as lag, not as craft.
    private func setHover(_ inside: Bool) {
        hoverIntentTask?.cancel()
        guard inside else {
            pointerIsInside = false
            return
        }
        hoverIntentTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            pointerIsInside = true
        }
    }

    private var rowFill: Color {
        if pasteIssue != nil {
            return ClipPalette.rowUnavailable(colorScheme, selected: effectiveSelected, contrast: contrast)
        }
        if isMultiMode && effectiveSelected {
            return ClipPalette.rowMultiSelected(colorScheme, focused: isKeyboardFocused)
        }
        if effectiveSelected {
            return ClipPalette.rowSelected(colorScheme)
        }
        if isHovered {
            return ClipPalette.rowHover(colorScheme)
        }
        return .clear
    }

    // MARK: - Context Menu

    @ViewBuilder
    private var contextMenuContent: some View {
        if selectedCount >= 2 && isSelected {
            Button {
                onPaste(false, false)
            } label: {
                Label("粘贴已选 \(selectedCount) 项", systemImage: "doc.on.clipboard")
            }
            .keyboardShortcut(.return, modifiers: [])

            Button {
                onStartPasteQueue()
            } label: {
                Label("依次排队粘贴 \(selectedCount) 项", systemImage: "list.number")
            }
            .keyboardShortcut(.return, modifiers: [.command, .shift])

            if let onMergeIntoRelay {
                Button {
                    onMergeIntoRelay()
                } label: {
                    Label("合并为连续粘贴条目", systemImage: "arrow.triangle.turn.up.right.circle")
                }
            }

            Button {
                onMoveGroup()
            } label: {
                Label("存入分组", systemImage: "folder.badge.plus")
            }
            .keyboardShortcut("s", modifiers: .command)

            Divider()

            Button(role: .destructive) {
                onDelete()
            } label: {
                Label(
                    isInAllTab ? "从「全部」移除已选 \(selectedCount) 项" : "彻底删除已选 \(selectedCount) 项",
                    systemImage: "trash"
                )
            }
            .keyboardShortcut(.delete, modifiers: [])
        } else {
            Button {
                onPaste(false, false)
            } label: {
                Label("直接粘贴", systemImage: "doc.on.clipboard")
            }
            .keyboardShortcut(.return, modifiers: [])

            Button {
                onPaste(true, false)
            } label: {
                Label("纯文本粘贴", systemImage: "textformat")
            }
            .keyboardShortcut(.return, modifiers: [.shift])

            Button {
                onPaste(false, true)
            } label: {
                Label("仅复制到剪贴板", systemImage: "doc.on.doc")
            }
            .keyboardShortcut(.return, modifiers: [.option])

            if item.contentType == .rtf || item.contentType == .html || item.contentType == .url,
               let onPasteAsMarkdown {
                Button {
                    onPasteAsMarkdown()
                } label: {
                    Label("转为 Markdown 粘贴", systemImage: "text.badge.checkmark")
                }
            }

            if item.contentType == .image, let onExtractOCR {
                Menu {
                    Button {
                        onExtractOCR(false)
                    } label: {
                        Label("粘贴识别文字", systemImage: "doc.on.clipboard")
                    }
                    Button {
                        onExtractOCR(true)
                    } label: {
                        Label("仅复制识别文字", systemImage: "doc.on.doc")
                    }
                } label: {
                    Label("图片文字识别 (OCR)", systemImage: "text.viewfinder")
                }
            }

            if let onTranslate, item.contentType != .file {
                Button {
                    onSelect()
                    onTranslate()
                } label: {
                    Label("离线翻译", systemImage: "translate")
                }
                .keyboardShortcut("t", modifiers: .command)
            }

            Divider()

            Button {
                onSelect()
                onPreview()
            } label: {
                Label("快速预览", systemImage: "eye")
            }
            .keyboardShortcut("y", modifiers: .command)

            if item.contentType == .image, let onPinImage {
                Button {
                    onPinImage()
                } label: {
                    Label("钉在屏幕上", systemImage: "pin.square")
                }
                .keyboardShortcut("p", modifiers: .command)
            }

            if let onOpenInSystemPreview {
                Button {
                    onSelect()
                    onOpenInSystemPreview()
                } label: {
                    Label(item.contentType == .image ? "在「预览」中打开" : "用默认应用打开", systemImage: "arrow.up.forward.app")
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            if item.contentType == .image, let onSaveImageAs {
                Button {
                    onSaveImageAs()
                } label: {
                    Label("另存为…", systemImage: "square.and.arrow.down")
                }
            }

            if let onShareItem {
                Button {
                    onShareItem()
                } label: {
                    Label("共享…", systemImage: "square.and.arrow.up")
                }
            }

            if let onInspect {
                Button {
                    onSelect()
                    onInspect()
                } label: {
                    Label("查看详情", systemImage: "info.circle")
                }
                .keyboardShortcut("i", modifiers: .command)
            }

            if item.contentType == .file || item.contentType == .image {
                if let onRelinkFile, item.contentType == .file && pasteIssue != nil {
                    Button {
                        onRelinkFile()
                    } label: {
                        Label("重新关联文件…", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                if let onRevealInFinder {
                    Button {
                        onRevealInFinder()
                    } label: {
                        Label("在访达中定位", systemImage: "folder")
                    }
                }
                if let onRelinkFile, item.contentType == .file && pasteIssue == nil {
                    Button {
                        onRelinkFile()
                    } label: {
                        Label("重新关联文件…", systemImage: "link.badge.plus")
                    }
                }
                if let onPreserveLocalCopy, item.contentType == .file {
                    Button {
                        onPreserveLocalCopy()
                    } label: {
                        Label("保留本地附件副本", systemImage: "doc.badge.plus")
                    }
                }
            }

            Button {
                onEditTitle()
            } label: {
                Label(item.hasCustomTitle ? "修改标题" : "添加标题", systemImage: "pencil")
            }
            .keyboardShortcut("e", modifiers: .command)

            if item.hasFollowUpSteps, let onToggleFollowUpExpand {
                Button {
                    onToggleFollowUpExpand()
                } label: {
                    Label(
                        isFollowUpExpanded ? "收起联动步骤" : "展开联动步骤（\(item.followUpSteps.count)）",
                        systemImage: "arrow.triangle.turn.up.right.circle"
                    )
                }
            }

            if let onEditContent,
               item.contentType == .text || item.contentType == .rtf || item.contentType == .html || item.contentType == .url || item.contentType == .color {
                Button {
                    onEditContent()
                } label: {
                    Label("编辑内容…", systemImage: "square.and.pencil")
                }
                .keyboardShortcut("e", modifiers: [.command, .option])
            }

            Button {
                onMoveGroup()
            } label: {
                Label("存入分组", systemImage: "folder.badge.plus")
            }
            .keyboardShortcut("s", modifiers: .command)

            if !isInAllTab && item.groupId != nil {
                Button {
                    onRemoveFromGroup()
                } label: {
                    Label("移出此分组", systemImage: "folder.badge.minus")
                }
            }

            Button {
                onTogglePin()
            } label: {
                Label(item.isPinned ? "取消置顶记录" : "置顶记录", systemImage: item.isPinned ? "pin.slash" : "pin")
            }

            if let onToggleQuickSlot {
                Menu {
                    ForEach(1...9, id: \.self) { slot in
                        let isBoundHere = quickSlotNumber == slot
                        let otherLabel = isBoundHere ? nil : quickSlotSummary?(slot)
                        Button {
                            onToggleQuickSlot(slot)
                        } label: {
                            HStack {
                                if let otherLabel {
                                    Text("右⌘+\(slot)（已绑：\(otherLabel)）")
                                } else {
                                    Text(isBoundHere ? "右⌘+\(slot) · 已绑定（点击解绑）" : "右⌘+\(slot)")
                                }
                                if isBoundHere {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label(
                        quickSlotNumber.map { "快捷槽位（右⌘+\($0)）" } ?? "绑定快捷槽位",
                        systemImage: "square.grid.3x3"
                    )
                }
            }

            if item.contentType == .text || item.contentType == .rtf || item.contentType == .html || item.contentType == .url {
                Divider()
                Menu {
                    ForEach(TextTransformAction.allCases) { action in
                        Button {
                            onTextTransform(action)
                        } label: {
                            Label(action.label, systemImage: action.sfSymbol)
                        }
                    }
                    Divider()
                    Button {
                        onSplitLines()
                    } label: {
                        Label("按行拆分为多条记录", systemImage: "scissors")
                    }
                } label: {
                    Label("文本处理", systemImage: "wand.and.stars")
                }
            }

            if isInAllTab && item.groupId != nil && item.isInHistory {
                Divider()
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("从「全部」移除", systemImage: "eye.slash")
                }
                .keyboardShortcut(.delete, modifiers: [])
            } else if !(isInAllTab && item.groupId != nil && !item.isInHistory) {
                Divider()
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label(isInAllTab ? "删除" : "彻底删除", systemImage: "trash")
                }
                .keyboardShortcut(.delete, modifiers: [])
            }
        }
    }

    private var isMultiFileItem: Bool {
        item.contentType == .file && item.filePaths.count > 1
    }

    // MARK: - Leading Slot (fixed 24pt: source app icon / stacked multi-file icon, swaps in-place to multi-select badge with zero reflow)

    @ViewBuilder
    private var leadingAppIcon: some View {
        ZStack {
            if isMultiMode, let badge = selectionBadgeIndex {
                Text("\(badge)")
                    .font(ClipType.badge.monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .padding(.horizontal, badge >= 10 ? 4 : 0)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Color.accentColor, in: Capsule(style: .continuous))
            } else if isMultiFileItem, let cabinetIcon = appIcon {
                Image(nsImage: cabinetIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: ClipMetric.iconSlot, height: ClipMetric.iconSlot)
            } else if isMultiFileItem {
                RoundedRectangle(cornerRadius: ClipMetric.iconRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color(hex: "#4B8BFF"), Color(hex: "#2B6CE6")]
                                : [Color(hex: "#4A90FF"), Color(hex: "#256EEB")],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: ClipMetric.iconSlot, height: ClipMetric.iconSlot)
                    .overlay(
                        Image(systemName: "doc.on.doc.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClipMetric.iconRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.28), lineWidth: 0.5)
                    )
                    .shadow(color: Color(hex: "#256EEB").opacity(colorScheme == .dark ? 0.28 : 0.18), radius: 2, y: 1)
            } else if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: ClipMetric.iconSlot, height: ClipMetric.iconSlot)
                    .clipShape(RoundedRectangle(cornerRadius: ClipMetric.iconRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: ClipMetric.iconRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.10), lineWidth: 0.5)
                    )
            } else {
                RoundedRectangle(cornerRadius: ClipMetric.iconRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: ClipMetric.iconSlot, height: ClipMetric.iconSlot)
                    .overlay(
                        Image(systemName: item.contentType.sfSymbol)
                            .font(.system(size: 11, weight: .medium))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(colorScheme == .dark ? Color.secondary : Color.secondary.opacity(0.85))
                    )
            }
        }
        .frame(width: ClipMetric.iconSlot, height: ClipMetric.iconSlot)
        .accessibilityHidden(true)
    }

    // MARK: - Center Content

    @ViewBuilder
    private var centerContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            if isEditingTitle {
                inlineTitleEditor
            } else if let title = item.title, !title.isEmpty {
                titleRow(title)
            }

            switch item.contentType {
            case .image:
                if let thumbnail = thumbnail ?? loadedThumbnail {
                    borderlessImageThumbnail(thumbnail: thumbnail)
                } else {
                    plainPreviewText
                }

            case .color:
                colorBody

            case .url:
                if !item.hasCustomTitle {
                    urlBody
                } else {
                    plainPreviewText
                }

            case .file:
                if !item.hasCustomTitle {
                    fileBody
                } else {
                    plainPreviewText
                }

            case .text, .rtf, .html:
                plainPreviewText
            }
        }
    }

    private func titleRow(_ title: String) -> some View {
        HStack(spacing: 4) {
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("已置顶")
            }
            Text(title)
                .font(ClipType.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var inlineTitleEditor: some View {
        let draftBinding = titleDraft ?? .constant(item.title ?? "")
        HStack(spacing: 4) {
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("已置顶")
            }

            InlineTitleNSTextField(
                placeholder: item.hasCustomTitle ? "输入标题（留空可清除）" : "添加标题，回车保存",
                text: draftBinding,
                isStillEditing: { isEditingTitle },
                onCommit: { onCommitTitleEdit?() },
                onCancel: { onCancelTitleEdit?() }
            )
            .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(colorScheme == .dark ? Color.black.opacity(0.28) : Color.white.opacity(0.84))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1)
            )

            Button {
                onCommitTitleEdit?()
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 20, height: 20)
                    .background(
                        Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help("保存标题 (↩︎)")
            .accessibilityLabel("保存标题")

            Button {
                onCancelTitleEdit?()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help("取消 (Esc)")
            .accessibilityLabel("取消修改标题")
        }
    }

    @ViewBuilder
    private var plainPreviewText: some View {
        let showsTitleStyle = item.hasCustomTitle || isEditingTitle
        let maxLines: Int = showsTitleStyle ? density.maxTitledBodyLines : density.maxUntitledTextLines
        let text = item.cardPreviewText.isEmpty ? item.contentType.displayName : item.cardPreviewText

        highlightedText(text)
            .font(showsTitleStyle ? ClipType.rowBodyTitled : ClipType.clipboardText)
            .foregroundStyle(
                showsTitleStyle
                    ? AnyShapeStyle(Color.secondary)
                    : AnyShapeStyle(Color.primary.opacity(colorScheme == .dark ? 1.0 : 0.92))
            )
            .lineLimit(maxLines)
            .lineSpacing(1.5)
            .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private func matchReasonView(_ reason: SearchMatchReason) -> some View {
        switch reason {
        case .primaryContent:
            EmptyView()
        case .ocrSnippet(let snippet):
            HStack(alignment: .top, spacing: 4) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.85))
                    .padding(.top, 2)
                highlightedText(snippet, baseFont: .system(size: 11.5, weight: .regular))
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .lineSpacing(1.5)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
            }
            .padding(.top, 1)
        case .sourceApp, .groupName:
            if let caption = reason.captionText {
                highlightedText(caption, baseFont: ClipType.meta)
                    .font(ClipType.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func highlightedText(_ source: String, baseFont: Font = ClipType.clipboardText) -> Text {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Text(source) }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return Text(source) }
        var attributed = AttributedString(source)
        var didHighlight = false
        // Native macOS Find / Spotlight yellow marker highlight
        let findYellow = Color(nsColor: .findHighlightColor)
        let highlightBg = colorScheme == .dark ? findYellow.opacity(0.36) : findYellow.opacity(0.72)
        let highlightFg: Color = colorScheme == .dark ? .white : Color(hex: "#14181F")
        for token in tokens {
            var searchStart = attributed.startIndex
            while searchStart < attributed.endIndex,
                  let range = attributed[searchStart..<attributed.endIndex].range(of: token, options: [.caseInsensitive]) {
                attributed[range].backgroundColor = highlightBg
                attributed[range].foregroundColor = highlightFg
                attributed[range].font = baseFont.weight(.semibold)
                didHighlight = true
                searchStart = range.upperBound
            }
        }
        return didHighlight ? Text(attributed) : Text(source)
    }

    @ViewBuilder
    private var colorBody: some View {
        let hex = (item.colorHex ?? item.plainText).trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedHex = hex.hasPrefix("#") ? hex.uppercased() : "#\(hex.uppercased())"
        HStack(spacing: 8) {
            Circle()
                .fill(Color(hex: hex))
                .frame(width: 14, height: 14)
                .overlay(
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.6)
                )
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.08), radius: 1, y: 0.5)
            Text(normalizedHex)
                .font(ClipType.hex)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var urlBody: some View {
        let raw = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: raw), let host = url.host, !host.isEmpty {
            let displayHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            let remainder: String = {
                var path = url.path
                if let query = url.query, !query.isEmpty { path += "?" + query }
                return path == "/" ? "" : path
            }()

            HStack(spacing: 0) {
                Text(displayHost)
                    .font(ClipType.clipboardText)
                    .foregroundStyle(.primary)
                    .layoutPriority(1)
                if !remainder.isEmpty {
                    Text(remainder)
                        .font(ClipType.clipboardText)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .lineLimit(1)
        } else {
            plainPreviewText
        }
    }

    @ViewBuilder
    private var fileBody: some View {
        let names = fileDisplayNames
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(names.primary)
                    .font(ClipType.clipboardText)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let extraCount = names.extraCountBadge {
                    Text(extraCount)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(ClipPalette.groupChip(colorScheme), in: Capsule(style: .continuous))
                        .fixedSize()
                }
            }

            if let secondary = names.secondary {
                Text(secondary)
                    .font(ClipType.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    // MARK: - Borderless Image Thumbnail

    private var imageMetaLabel: String? {
        let ext = (item.assetExt?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()).flatMap { $0.isEmpty ? nil : $0 } ?? "PNG"
        if let w = item.imageWidth, let h = item.imageHeight, w > 0, h > 0 {
            return "\(ext) · \(w)×\(h)"
        }
        return ext
    }

    @ViewBuilder
    private func borderlessImageThumbnail(thumbnail: NSImage) -> some View {
        let viewportKind = ImageViewportKind.classify(width: item.imageWidth, height: item.imageHeight)
        let targetH = imageThumbHeight
        let rawSize = thumbnail.size
        let aspect = (rawSize.width > 0 && rawSize.height > 0) ? (rawSize.width / rawSize.height) : 1.5
        let shape = RoundedRectangle(cornerRadius: ClipMetric.thumbnailRadius, style: .continuous)

        HStack(alignment: .center, spacing: 10) {
            switch viewportKind {
            case .tallTopCrop:
                let cropW = round(targetH * 1.2)
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: cropW, height: targetH, alignment: .top)
                    .clipped()
                    .clipShape(shape)
                    .shadow(color: ClipPalette.thumbnailElevation(colorScheme), radius: 2, y: 1)
            case .wideBanner:
                let bannerH = max(28, min(targetH, round(132 / min(aspect, 4.5))))
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 124, height: bannerH, alignment: .leading)
                    .clipped()
                    .clipShape(shape)
                    .shadow(color: ClipPalette.thumbnailElevation(colorScheme), radius: 2, y: 1)
            case .standardFit:
                let fittedW = min(116, max(36, round(targetH * aspect)))
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: fittedW, height: targetH)
                    .clipShape(shape)
                    .shadow(color: ClipPalette.thumbnailElevation(colorScheme), radius: 2, y: 1)
            }

            if let meta = imageMetaLabel {
                VStack(alignment: .leading, spacing: 2) {
                    if !item.hasCustomTitle {
                        Text(item.cardPreviewText.isEmpty ? "图片" : item.cardPreviewText)
                            .font(ClipType.clipboardText)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Text(meta)
                        .font(ClipType.timestamp)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, item.hasCustomTitle ? 2 : 0)
    }

    // MARK: - Trailing Metadata (only shown when meaningful; no timestamp clutter)

    @ViewBuilder
    private var trailingAccessory: some View {
        let hasInlineRelink = pasteIssue != nil && item.contentType == .file && onRelinkFile != nil
        let hasInlineZip = isDirectory && pasteIssue == nil && onZipAndPaste != nil && !isMultiMode
        let hasIssueIcon = pasteIssue != nil && !hasInlineRelink
        let hasRelaySteps = item.hasFollowUpSteps && !isMultiMode
        let hasSlotBadge = quickSlotNumber != nil && !isMultiMode
        let hasGroupChip = isInAllTab && group != nil
        let hasCloudIcon = !isInAllTab && cloudState != nil

        if hasInlineRelink || hasInlineZip || hasIssueIcon || hasRelaySteps || hasSlotBadge || hasGroupChip || hasCloudIcon {
            HStack(spacing: 5) {
                if let pasteIssue, item.contentType == .file, let onRelinkFile {
                    Button {
                        onRelinkFile()
                    } label: {
                        Text("重新关联")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(ClipPalette.destructive)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(colorScheme == .dark ? ClipPalette.destructive.opacity(0.18) : Color.white.opacity(0.88))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(ClipPalette.destructive.opacity(0.32), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("重新定位并关联原文件（保留标题与分组）")
                    .accessibilityLabel("重新关联文件，\(pasteIssue.detail)")
                } else {
                    if let pasteIssue {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(ClipPalette.destructive)
                            .help(pasteIssue.detail)
                            .accessibilityLabel("不可用，\(pasteIssue.detail)")
                    }
                    if isInAllTab, let group {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(Color(hex: group.colorHex))
                                .frame(width: 5, height: 5)
                            Text(group.name)
                                .font(ClipType.meta)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(ClipPalette.groupChip(colorScheme), in: Capsule(style: .continuous))
                        .frame(maxWidth: 68, alignment: .trailing)
                        .help("分组 \(group.name)")
                        .accessibilityLabel("分组 \(group.name)")
                    }

                    if let slot = quickSlotNumber, !isMultiMode {
                        Text("右⌘\(slot)")
                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12), in: Capsule(style: .continuous))
                            .help("全局快捷槽位：任意应用中按 右⌘+\(slot) 直接粘贴")
                    }

                    if hasRelaySteps {
                        Button {
                            onToggleFollowUpExpand?()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: isFollowUpExpanded ? "chevron.down" : "arrow.triangle.turn.up.right.circle")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("\(item.totalRelayStepCount)步")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            }
                            .foregroundStyle(isFollowUpExpanded ? .white : Color.accentColor)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 2)
                            .background(
                                isFollowUpExpanded ? Color.accentColor : Color.accentColor.opacity(0.13),
                                in: Capsule(style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("包含 \(item.followUpSteps.count) 个后续联动粘贴步骤，点击\(isFollowUpExpanded ? "收起" : "展开")")
                        .accessibilityLabel("联动粘贴，共 \(item.totalRelayStepCount) 步")
                    }

                    if !isInAllTab, let state = cloudState {
                        Image(systemName: state == .uploaded ? "checkmark.icloud" : (state == .attachmentPending || state == .failed ? "exclamationmark.icloud" : "icloud.and.arrow.up"))
                            .font(.system(size: 10, weight: .regular))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.tertiary)
                            .help(state.label)
                            .accessibilityLabel(state.label)
                    }

                    if hasInlineZip, let onZipAndPaste {
                        InlineZipActionButton(isZipping: isZipping, action: onZipAndPaste)
                    }
                }
            }
        }
    }

    private var followUpStepsDrawer: some View {
        VStack(spacing: 4) {
            ForEach(Array(item.followUpSteps.enumerated()), id: \.element.id) { idx, step in
                let isRevealed = revealedFollowUpStepIds.contains(step.id)
                HStack(spacing: 6) {
                    Text("\(idx + 2)")
                        .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 15, height: 15)
                        .background(Color.primary.opacity(0.08), in: Circle())

                    Text(step.displayLabel(stepNumber: idx + 2))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text(step.isSensitive && !isRevealed ? "••••••" : step.text)
                        .font(.system(size: 11, weight: .regular).monospaced())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 4)

                    if step.isSensitive {
                        Button {
                            if isRevealed {
                                revealedFollowUpStepIds.remove(step.id)
                            } else {
                                revealedFollowUpStepIds.insert(step.id)
                            }
                        } label: {
                            Image(systemName: isRevealed ? "eye.slash" : "eye")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help(isRevealed ? "隐藏明文" : "查看明文")
                    }

                    Button {
                        onPasteFollowUpStep?(step)
                    } label: {
                        Text("粘贴")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.accentColor.opacity(0.12), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("单独粘贴「\(step.displayLabel(stepNumber: idx + 2))」")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
                )
            }
        }
    }

    // MARK: - Derived Presentation

    private var fileDisplayNames: (primary: String, extraCountBadge: String?, secondary: String?) {
        let paths = item.filePaths
        guard !paths.isEmpty else {
            return (item.cardPreviewText.isEmpty ? item.contentType.displayName : item.cardPreviewText, nil, nil)
        }

        if paths.count > 1 {
            let urls = paths.map { URL(fileURLWithPath: $0) }
            let primaryName = urls[0].lastPathComponent
            let extraBadge = "+\(paths.count - 1)"
            let remainingNames = urls.dropFirst().prefix(3).map(\.lastPathComponent).joined(separator: "、")
            let parents = Set(urls.map { $0.deletingLastPathComponent().lastPathComponent }.filter { !$0.isEmpty })
            let parentSuffix = parents.count == 1 ? (parents.first ?? "") : ""
            let secondary: String = {
                if !remainingNames.isEmpty && !parentSuffix.isEmpty {
                    return "\(remainingNames) · \(parentSuffix)"
                }
                if !remainingNames.isEmpty { return remainingNames }
                return parentSuffix.isEmpty ? "\(paths.count) 个文件" : parentSuffix
            }()
            return (primaryName, extraBadge, secondary)
        }

        let url = URL(fileURLWithPath: paths[0])
        let parentLabel = url.deletingLastPathComponent().lastPathComponent
        if isDirectory {
            let folderSubtitle = parentLabel.isEmpty ? "文件夹" : "文件夹 · \(parentLabel)"
            return (url.lastPathComponent, nil, folderSubtitle)
        }
        return (url.lastPathComponent, nil, parentLabel.isEmpty ? nil : parentLabel)
    }

    private var accessibilitySummary: String {
        var parts: [String] = []
        if let title = item.title, !title.isEmpty { parts.append(title) }
        parts.append(item.contentType.displayName)
        if item.isPinned { parts.append("已置顶") }
        if let group { parts.append("分组 \(group.name)") }
        parts.append(ClipTimestamp.relativeDisplay(fromMs: item.lastCopiedAt))
        if effectiveSelected { parts.append("已选中") }
        if let pasteIssue { parts.append("不可用，\(pasteIssue.detail)") }
        return parts.joined(separator: "，")
    }
}

/// Quiet native icon-only action button for folder rows: blends seamlessly into the glass
/// at rest and softly illuminates on hover, morphing into a compact spinner while archiving.
private struct InlineZipActionButton: View {
    let isZipping: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if isZipping {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.78)
                } else {
                    Image(systemName: "archivebox")
                        .font(.system(size: 12.5, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(isHovered ? Color.accentColor : Color.secondary.opacity(0.75))
                }
            }
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(backgroundColor)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isZipping)
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isHovered)
        .animation(ClipMotion.resolve(ClipMotion.quick, reduceMotion: reduceMotion), value: isZipping)
        .help("压缩为 ZIP 并直接粘贴（适合发微信/飞书/网页）")
        .accessibilityLabel(isZipping ? "正在压缩文件夹" : "压缩为 ZIP 并粘贴")
    }

    private var backgroundColor: Color {
        if isZipping {
            return Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05)
        }
        if isHovered {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12)
        }
        return .clear
    }
}

/// An immutable AppKit image crosses the worker boundary only after decoding ends.
private struct ThumbnailTransfer: @unchecked Sendable { let image: NSImage? }

/// Single-line borderless AppKit text field for inline card title editing with reliable focus and IME safety.
private struct InlineTitleNSTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let isStillEditing: () -> Bool
    let onCommit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            isStillEditing: isStillEditing,
            onCommit: onCommit,
            onCancel: onCancel
        )
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.font = .systemFont(ofSize: 13, weight: .medium)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        context.coordinator.scheduleInitialFocus(for: field)
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.isStillEditing = isStillEditing
        context.coordinator.onCommit = onCommit
        context.coordinator.onCancel = onCancel
        nsView.placeholderString = placeholder

        let hasMarkedText = (nsView.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if !hasMarkedText && nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var isStillEditing: () -> Bool
        var onCommit: () -> Void
        var onCancel: () -> Void

        private var didCompleteInitialFocus = false
        private var isFinished = false

        init(
            text: Binding<String>,
            isStillEditing: @escaping () -> Bool,
            onCommit: @escaping () -> Void,
            onCancel: @escaping () -> Void
        ) {
            self.text = text
            self.isStillEditing = isStillEditing
            self.onCommit = onCommit
            self.onCancel = onCancel
        }

        func scheduleInitialFocus(for field: NSTextField) {
            DispatchQueue.main.async { [weak self, weak field] in
                self?.attemptInitialFocus(on: field)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self, weak field] in
                self?.attemptInitialFocus(on: field)
            }
        }

        private func attemptInitialFocus(on field: NSTextField?) {
            guard let field, !didCompleteInitialFocus, !isFinished, isStillEditing() else { return }
            guard let window = field.window else { return }
            if let currentEditor = field.currentEditor(), window.firstResponder === currentEditor {
                didCompleteInitialFocus = true
                return
            }
            window.makeKeyAndOrderFront(nil)
            if window.makeFirstResponder(field) {
                field.currentEditor()?.selectAll(nil)
                didCompleteInitialFocus = true
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let control = obj.object as? NSTextField else { return }
            text.wrappedValue = control.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                text.wrappedValue = control.stringValue
                isFinished = true
                onCommit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                isFinished = true
                onCancel()
                return true
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
                text.wrappedValue = control.stringValue
                isFinished = true
                onCommit()
                return true
            default:
                return false
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard !isFinished, isStillEditing() else { return }
            if let control = obj.object as? NSTextField {
                text.wrappedValue = control.stringValue
            }
            isFinished = true
            onCommit()
        }
    }
}
