import AppKit
import Carbon.HIToolbox
import CoreGraphics
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

private enum RetentionUnit: String, CaseIterable, Identifiable {
    case hours, days
    var id: String { rawValue }
    var suffix: String { self == .hours ? "小时" : "天" }
}

/// Native sidebar navigation with one focused task per grouped settings pane.
public struct SettingsRootView: View {
    @Bindable public var viewModel: ClipStoreViewModel
    @Bindable public var settings: AppSettings
    public let onHotkeyChanged: (HotkeyBinding) -> Bool
    public let onPreviewNotch: (() -> Bool)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("clipkit.settings.selectedPane") private var selectedPaneRaw = SettingsPane.general.rawValue
    @State private var settingsSearch = ""
    @State private var retentionUnit: RetentionUnit = .days
    @State private var accessibilityTrusted = false
    @State private var inputMonitoringTrusted = false
    @State private var quickSlotTapStatus: QuickSlotTapStatus = .needsAccessibility
    @State private var pasteboardAccessBehavior = NSPasteboard.general.accessBehavior
    @State private var launchAtLoginEnabled = false
    @State private var launchAtLoginNeedsApproval = false
    @State private var confirmClearHistory = false
    @State private var newGroupName = ""
    @State private var renamingGroupId: UUID? = nil
    @FocusState private var focusedGroupName: UUID?
    @State private var renameGroupDraft = ""
    @State private var newBundleId = ""
    @State private var isRecordingHotkey = false
    @State private var hotkeyHint = false
    @State private var hotkeyError: String?
    @State private var hotkeyRecorderMonitor: Any?
    @State private var hotkeyRecordingWindowNumber: Int?
    @State private var localCopiesUsageText: String = "计算中…"
    @State private var isBackupBusy = false
    @State private var showSyncIssuesList = false

    public init(
        viewModel: ClipStoreViewModel,
        onHotkeyChanged: @escaping (HotkeyBinding) -> Bool,
        onPreviewNotch: (() -> Bool)? = nil
    ) {
        self.viewModel = viewModel
        self.settings = viewModel.settings
        self.onHotkeyChanged = onHotkeyChanged
        self.onPreviewNotch = onPreviewNotch
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: paneSelection) {
                sidebarSection("偏好设置", panes: [.general, .appearance, .notifications, .history])
                sidebarSection("内容与同步", panes: [.groups, .iCloud, .privacy])
                sidebarSection(nil, panes: [.about])
                if !SettingsPane.allCases.contains(where: { $0.matches(settingsSearch) }) {
                    Text("没有匹配的设置")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $settingsSearch, placement: .sidebar, prompt: "搜索设置")
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text(sidebarFooterVersion)
                        .font(.system(size: 11, weight: .regular).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 204, max: 240)
            .background(SettingsSplitViewAutosave(name: "ClipKitPasteSettingsSplitView.v2", minimumWidth: 180, preferredWidth: 204, maximumWidth: 240))
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detailContent(for: selectedPane)
                .frame(maxWidth: 760, maxHeight: .infinity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .navigationTitle(selectedPane.title)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 640, minHeight: 440)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notice in
            if let window = notice.object as? NSWindow, window.windowNumber == hotkeyRecordingWindowNumber {
                stopRecordingHotkey()
            }
        }
        .onChange(of: selectedPaneRaw) { _, _ in
            stopRecordingHotkey()
        }
        .onDisappear {
            stopRecordingHotkey()
        }
        .overlay(alignment: .bottom) {
            if let toast = viewModel.statusToast {
                Text(toast)
                    .font(.callout)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(16)
                    .allowsHitTesting(false)
            }
        }
    }

    private var selectedPane: SettingsPane { SettingsPane.restored(from: selectedPaneRaw) }

    private var sidebarFooterVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        if let short, !short.isEmpty { return "ClipKit Paste \(short)" }
        return "ClipKit Paste"
    }

    @ViewBuilder
    private func sidebarSection(_ title: String?, panes: [SettingsPane]) -> some View {
        let matching = panes.filter { $0.matches(settingsSearch) }
        if !matching.isEmpty {
            Section {
                ForEach(matching) { pane in
                    HStack(spacing: 6) {
                        Label(pane.title, systemImage: pane.symbol)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        sidebarAccessory(for: pane)
                    }
                    .tag(pane)
                }
            } header: {
                if let title { Text(title) }
            }
        }
    }

    @ViewBuilder
    private func sidebarAccessory(for pane: SettingsPane) -> some View {
        switch pane {
        case .groups where !viewModel.groups.isEmpty:
            Text("\(viewModel.groups.count)")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.07), in: Capsule(style: .continuous))
        case .iCloud where settings.iCloudSyncEnabled:
            Circle()
                .fill((viewModel.syncEngine.lastError != nil || !viewModel.cloudSyncIssues.isEmpty) ? Color(nsColor: .systemOrange) : Color(nsColor: .systemGreen))
                .frame(width: 6.5, height: 6.5)
                .accessibilityHidden(true)
        default:
            EmptyView()
        }
    }

    private var paneSelection: Binding<SettingsPane?> {
        Binding(
            get: { selectedPane },
            set: {
                guard let pane = $0, pane != selectedPane else { return }
                NSApp.keyWindow?.makeFirstResponder(nil)
                selectedPaneRaw = pane.rawValue
            }
        )
    }

    @ViewBuilder
    private func detailContent(for pane: SettingsPane) -> some View {
        switch pane {
        case .general: generalTab
        case .appearance: appearanceTab
        case .notifications: notificationsTab
        case .history: historyTab
        case .groups: groupsTab
        case .iCloud: iCloudTab
        case .privacy: privacyTab
        case .about: aboutTab
        }
    }

    private var generalTab: some View {
        Form {
            Section {
                Toggle("登录时打开 ClipKit Paste", isOn: Binding(
                    get: { launchAtLoginEnabled },
                    set: {
                        settings.launchAtLogin = $0
                        refreshLoginItem()
                    }
                ))
                if let error = settings.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                if launchAtLoginEnabled && launchAtLoginNeedsApproval {
                    Button("在系统设置中允许登录项…") {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
            } header: {
                Text("启动")
            } footer: {
                Text("启动后在后台运行，不占用 Dock。")
            }

            Section {
                Toggle("在菜单栏显示图标", isOn: $settings.showMenuBarIcon)
            } header: {
                Text("菜单栏")
            } footer: {
                Text("关闭后不再占用菜单栏空间。随时可用 \(settings.hotkey.displayString) 呼出面板，设置在面板右上角的齿轮里。")
            }

            Section {
                LabeledContent("呼出面板") {
                    Button {
                        if isRecordingHotkey { stopRecordingHotkey() }
                        else { startRecordingHotkey() }
                    } label: {
                        Text(isRecordingHotkey ? "请按组合键…" : settings.hotkey.displayString)
                            .monospaced()
                            .frame(minWidth: 76)
                    }
                    .tint(isRecordingHotkey ? .accentColor : nil)
                    .accessibilityLabel("录制快捷键，当前为 \(settings.hotkey.displayString)")
                    Button("恢复默认") {
                        stopRecordingHotkey()
                        if onHotkeyChanged(.defaultCommandGrave) {
                            settings.hotkey = .defaultCommandGrave
                            hotkeyError = nil
                            viewModel.hotkeyRegistrationError = nil
                        } else { hotkeyError = "快捷键不可用，已保留原设置。" }
                    }
                    .controlSize(.small)
                }
                if let error = hotkeyError ?? viewModel.hotkeyRegistrationError {
                    Text(error).font(.caption).foregroundStyle(.red)
                    Button("重试") {
                        stopRecordingHotkey()
                        if onHotkeyChanged(settings.hotkey) {
                            hotkeyError = nil
                            viewModel.hotkeyRegistrationError = nil
                        } else { hotkeyError = "快捷键仍不可用，请尝试其他组合。" }
                    }
                } else if hotkeyHint {
                    Text("请包含 Command、Option 或 Control 键。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("快捷键")
            } footer: {
                Text(isRecordingHotkey ? "按下组合键即可保存，按 Esc 取消。" : "点击当前快捷键可更改。")
            }

            Section {
                Toggle(isOn: $settings.relayAutoPreloadNext) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("粘贴后自动预装下一步")
                        Text("粘完第 1 步后自动准备下一步到剪贴板，切框直接按 ⌘V 即可继续")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $settings.relayAutoClearSensitive) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("接力完成后自动清空敏感密码")
                        Text("包含脱敏步骤的接力结束或关闭后，自动清除剪贴板中的密码残留")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $settings.relayDefaultCollapsed) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("默认以迷你提示显示")
                        Text("仅显示当前就绪步骤，需要跳步或查看全部时再点展开")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: Binding(
                    get: { settings.relayIdleTimeoutSeconds > 0 },
                    set: { settings.relayIdleTimeoutSeconds = $0 ? settings.lastRelayIdleTimeoutSeconds : 0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("超时自动清空未粘子步骤")
                        Text("倒计时结束仍未继续粘贴时，自动取消剩余子步骤并清空预装的剪贴板内容")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if settings.relayIdleTimeoutSeconds > 0 {
                    SettingsIntegerField(title: "无操作倒计时", value: $settings.relayIdleTimeoutSeconds, range: 5...600, suffix: "秒")
                }
                LabeledContent("接力浮窗位置") {
                    Text(settings.savedRelayPosition != nil ? "已记住自定义位置" : "默认（顶部居中，拖动可记住位置）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("恢复默认") {
                        settings.savedRelayPosition = nil
                    }
                    .controlSize(.small)
                    .disabled(settings.savedRelayPosition == nil)
                }
            } header: {
                Text("联动接力粘贴")
            } footer: {
                Text("带刘海的 MacBook 自动融入顶部灵动岛；外接或无刘海屏显示浮窗并记住拖动位置。多选排队粘贴（⇧⌘↩︎）同步复用此引擎。")
            }

            Section {
                Toggle(isOn: $settings.enableQuickSlots) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启用全局快捷槽位（右 ⌘ + 1~9）")
                        Text("按住右 ⌘ 从顶部灵动岛展开九宫格拨盘（无刘海屏在主面板内显示）；任意应用中按 右⌘+数字 直接盲打粘贴（左 ⌘+1~9 不受影响）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: settings.enableQuickSlots) { _, enabled in
                    refreshPermissions()
                    if enabled {
                        HapticService.alignment()
                    }
                }
                if settings.enableQuickSlots {
                    quickSlotPermissionBanner
                    quickSlotsGridSection
                }
            } header: {
                HStack {
                    Text("全局快捷槽位")
                    Spacer()
                    if !settings.quickSlotBindings.isEmpty {
                        Button("清空全部") {
                            viewModel.clearAllQuickSlots()
                        }
                        .controlSize(.small)
                    }
                }
            } footer: {
                Text("需先授予「辅助功能」与「输入监控」权限；带刘海 MacBook 按住右 ⌘ 会在顶部灵动岛展开拨盘，也可直接点击上方槽位绑定记录。")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            refreshLoginItem()
            refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginItem()
            refreshPermissions()
        }
    }

    @ViewBuilder
    private var quickSlotPermissionBanner: some View {
        if quickSlotTapStatus == .active {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
                Text("全局监听已就绪 · 点击下方任意槽位即可直接选择记录绑定")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text(quickSlotPermissionDiagnosticText)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button("申请辅助功能权限") {
                        _ = PasteService.isAccessibilityTrusted(prompt: true)
                        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                    }
                    .controlSize(.small)

                    if quickSlotTapStatus == .needsInputMonitoring || quickSlotTapStatus == .tapCreateFailed {
                        Button("申请输入监控权限") {
                            _ = CGRequestListenEventAccess()
                            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
                        }
                        .controlSize(.small)
                    }

                    Spacer()

                    Button("重新检测") {
                        refreshPermissions()
                        HapticService.alignment()
                    }
                    .controlSize(.small)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
            )
        }
    }

    private var quickSlotPermissionDiagnosticText: String {
        switch quickSlotTapStatus {
        case .active:
            return ""
        case .needsAccessibility:
            return "尚未获得「辅助功能」权限，全局快捷键（右 ⌘+1~9）暂无法生效。"
        case .needsInputMonitoring:
            return "尚未获得「输入监控」权限，全局快捷键（右 ⌘+1~9）暂无法监听后台按键。"
        case .tapCreateFailed:
            return "系统权限签名已失效（常见于覆盖安装新版后）：即使系统设置里开关仍是打开状态，也请先关闭再重新打开（或点「-」移除后重加），然后点「重新检测」。"
        }
    }

    private var quickSlotCandidateItems: [ClipItem] {
        Array(viewModel.allItems.prefix(24))
    }

    private func quickSlotItemLabel(_ item: ClipItem) -> String {
        let raw: String
        if let t = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            raw = t
        } else {
            let preview = item.cardPreviewText
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            raw = preview.isEmpty ? item.contentType.displayName : preview
        }
        if raw.count > 28 {
            return String(raw.prefix(28)) + "…"
        }
        return raw
    }

    private var quickSlotsGridSection: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
        let candidates = quickSlotCandidateItems
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(1...9, id: \.self) { slot in
                let bound = viewModel.itemForQuickSlot(slot)
                HStack(spacing: 4) {
                    Menu {
                        if bound != nil {
                            Button("解绑当前内容", role: .destructive) {
                                viewModel.clearQuickSlot(slot)
                            }
                            Divider()
                        }
                        if candidates.isEmpty {
                            Text("暂无可绑定的剪贴板记录")
                        } else {
                            ForEach(candidates) { item in
                                let boundSlot = viewModel.quickSlotNumber(for: item.id)
                                Button {
                                    if boundSlot != slot {
                                        viewModel.toggleQuickSlot(slot, for: item.id)
                                    }
                                } label: {
                                    if boundSlot == slot {
                                        Label(quickSlotItemLabel(item), systemImage: "checkmark")
                                    } else if let other = boundSlot {
                                        Text("\(quickSlotItemLabel(item))  (右⌘\(other))")
                                    } else {
                                        Text(quickSlotItemLabel(item))
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text("右⌘\(slot)")
                                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(bound != nil ? Color.accentColor : .secondary)
                            Text(bound.map(quickSlotItemLabel) ?? "点击绑定")
                                .font(.system(size: 11))
                                .foregroundStyle(bound != nil ? .primary : .tertiary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            if bound == nil {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)

                    if bound != nil {
                        Button {
                            viewModel.clearQuickSlot(slot)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("解绑槽位 \(slot)")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(bound != nil ? 0.07 : 0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(bound != nil ? 0.12 : 0.06), lineWidth: 0.5)
                )
            }
        }
        .padding(.vertical, 4)
    }

    private func refreshLoginItem() {
        launchAtLoginEnabled = settings.launchAtLogin
        launchAtLoginNeedsApproval = settings.launchAtLoginNeedsApproval
    }

    private var appearanceTab: some View {
        Form {
            Section {
                GlassMaterialPreview(transparency: settings.glassTransparency)
                    .frame(height: 108)
                    .accessibilityHidden(true)

                LabeledContent("玻璃透明度") {
                    // Quantize binding to 1% precision without macOS 26+ slider tick marks.
                    Slider(value: Binding(
                        get: { settings.glassTransparency },
                        set: { settings.glassTransparency = ($0 * 100).rounded() / 100 }
                    ), in: 0...1)
                        .frame(minWidth: 110, maxWidth: 190)
                        .disabled(reduceTransparency)
                        .accessibilityLabel("玻璃透明度")
                        .accessibilityValue("\(Int((settings.glassTransparency * 100).rounded()))%")
                    Text("\(Int((settings.glassTransparency * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                    Button("恢复默认") { settings.glassTransparency = AppSettings.defaultGlassTransparency }
                        .controlSize(.small)
                        .disabled(abs(settings.glassTransparency - AppSettings.defaultGlassTransparency) < 0.005)
                }

                LabeledContent("列表密度") {
                    Picker("列表密度", selection: $settings.cardDensity) {
                        ForEach(CardDensityMode.allCases) { Text($0.settingsTitle).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 200)
                }
            } header: {
                Text("玻璃材质与实时预览")
            } footer: {
                Text(reduceTransparency
                    ? "系统已开启“减少透明度”，当前使用实底背景。"
                    : "100% 为系统原生玻璃效果。透明度仅影响背景，文字和图标保持清晰。")
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("主面板呼出位置")
                        .font(.system(size: 13, weight: .medium))

                    HStack(spacing: 10) {
                        placementOptionCard(
                            mode: .cursor,
                            title: "鼠标旁边",
                            subtitle: "距指针 16pt"
                        )
                        placementOptionCard(
                            mode: .caret,
                            title: "输入光标旁",
                            subtitle: "自动回退鼠标"
                        )
                        placementOptionCard(
                            mode: .lastPosition,
                            title: "上次位置",
                            subtitle: "固定上次坐标"
                        )
                    }
                }
                .padding(.vertical, 4)

                LabeledContent("当前窗口尺寸") {
                    Text("\(Int(settings.panelWidth)) × \(Int(settings.panelHeight)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("恢复默认") { settings.resetPanelSizeToDefault() }
                        .controlSize(.small)
                        .disabled(
                            Int(settings.panelWidth) == Int(WindowAnchorCalculator.mainPanelSize.width)
                            && Int(settings.panelHeight) == Int(WindowAnchorCalculator.mainPanelSize.height)
                        )
                }
            } header: {
                Text("呼出位置与窗口尺寸")
            } footer: {
                Text("固定窗口保持原位；靠近屏幕边缘时自动调整显示位置。拖动边缘可调整尺寸。")
            }
        }
        .formStyle(.grouped)
    }

    private func placementOptionCard(mode: PanelPositionMode, title: String, subtitle: String) -> some View {
        let isSelected = settings.panelPositionMode == mode
        return Button {
            settings.panelPositionMode = mode
        } label: {
            HStack(spacing: 12) {
                placementDiagram(mode: mode, isSelected: isSelected)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.08)
                            : Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.025)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12),
                        lineWidth: isSelected ? 1.5 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)，\(subtitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func placementDiagram(mode: PanelPositionMode, isSelected: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.92))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                )

            if mode == .cursor {
                HStack(spacing: 4) {
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .offset(y: -3)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.22), lineWidth: 0.75)
                        )
                        .frame(width: 14, height: 18)
                }
            } else if mode == .caret {
                HStack(spacing: 3) {
                    Text("|")
                        .font(.system(size: 14, weight: .bold).monospaced())
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.22), lineWidth: 0.75)
                        )
                        .frame(width: 14, height: 18)
                }
            } else {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.22), lineWidth: 0.75)
                        )
                        .frame(width: 18, height: 18)
                    Image(systemName: "pin.fill")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .offset(x: 4, y: -4)
                }
            }
        }
        .frame(width: 44, height: 32)
        .accessibilityHidden(true)
    }

    private var notificationsTab: some View {
        Form {
            Section {
                Toggle("复制成功", isOn: $settings.notchCopySuccess)
                Toggle("粘贴成功", isOn: $settings.notchPasteSuccess)
                Toggle("粘贴报错", isOn: $settings.notchPasteError)
            } header: {
                HStack {
                    Text("顶部刘海屏双翼通知")
                    Spacer()
                    Button("试看效果") {
                        if let onPreviewNotch {
                            if !onPreviewNotch() {
                                viewModel.showToast("当前屏幕无刘海，请在 MacBook 内置屏查看效果")
                            }
                        } else {
                            viewModel.showToast("已触发刘海通知预览")
                        }
                    }
                    .controlSize(.small)
                }
            } footer: {
                Text("在内置屏幕的刘海两侧无缝展开，统一承载复制/粘贴通知、接力排队、快捷槽位拨盘、离线翻译与暂停恢复控制。")
            }
            Section {
                Toggle("复制时播放提示音", isOn: $settings.playCopySound)
                if settings.playCopySound {
                    LabeledContent("提示音") {
                        Picker("提示音", selection: $settings.copySoundStyle) {
                            ForEach(CopySoundStyle.allCases) { Text($0.displayName).tag($0.rawValue) }
                        }
                        .labelsHidden()
                        .onChange(of: settings.copySoundStyle) { _, style in
                            SoundService.shared.playCopySuccess(styleRaw: style)
                        }
                        Button("试听") { SoundService.shared.playCopySuccess(styleRaw: settings.copySoundStyle) }
                    }
                }
                Toggle(isOn: $settings.enableHaptics) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mac 触控板震动反馈（Force Touch）")
                        Text("通过触控板硬件 Taptic Engine 在切换分组、推进接力、绑定槽位、钉图贴边与 100% 缩放时输出真实物理震感")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: settings.enableHaptics) { _, enabled in
                    if enabled {
                        HapticService.previewStrength()
                    }
                }

                if settings.enableHaptics {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("震动强度") {
                            HStack(spacing: 8) {
                                Picker("", selection: $settings.hapticStrength) {
                                    ForEach(HapticStrength.allCases) { strength in
                                        Text(strength.displayName).tag(strength)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 228)

                                Button("试震") {
                                    HapticService.previewStrength()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        Text(settings.hapticStrength.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .onChange(of: settings.hapticStrength) { _, _ in
                        HapticService.previewStrength()
                    }
                }
            } header: {
                Text("声音与触觉反馈")
            }
        }
        .formStyle(.grouped)
    }

    private var historyTab: some View {
        Form {
            Section {
                Toggle("自动清理临时记录", isOn: Binding(
                    get: { settings.autoPurgePreset != "never" },
                    set: { settings.autoPurgePreset = $0 ? settings.lastAutoPurgePreset : "never" }
                ))
                if settings.autoPurgePreset != "never" {
                    if retentionUnit == .hours {
                        SettingsIntegerField(title: "保留时间", value: $settings.customPurgeHours, range: 1...8760,
                                             unitSelection: retentionUnitLabelBinding, unitChoices: ["小时", "天"])
                    } else {
                        SettingsIntegerField(title: "保留时间", value: $settings.customPurgeDays, range: 1...365,
                                             unitSelection: retentionUnitLabelBinding, unitChoices: ["小时", "天"])
                    }
                }
                Toggle("限制记录数量", isOn: Binding(
                    get: { settings.maxTemporaryItems > 0 },
                    set: { settings.maxTemporaryItems = $0 ? settings.lastTemporaryItemLimit : 0 }
                ))
                if settings.maxTemporaryItems > 0 {
                    SettingsIntegerField(title: "最多保留", value: $settings.maxTemporaryItems, suffix: "条")
                }
                LabeledContent("当前规则", value: retentionSummary)
                    .foregroundStyle(.secondary)
                Button("立即按规则清理") { viewModel.runManualPurge() }
                    .disabled(settings.autoPurgePreset == "never" && settings.maxTemporaryItems == 0)
            } header: {
                Text("自动清理")
            } footer: {
                Text("分组与置顶记录不会被自动清理。")
            }

            Section {
                Toggle("识别图片中的文字", isOn: $settings.enableOCR)
            } header: {
                Text("图片文字识别")
            } footer: {
                Text("识别新复制图片中的文字，方便搜索。")
            }

            Section {
                Button("清空临时记录…", role: .destructive) { confirmClearHistory = true }
            } header: {
                Text("管理记录")
            } footer: {
                Text("清空临时记录不会影响分组与置顶内容。")
            }
        }
        .formStyle(.grouped)
        .onAppear { loadRetentionSettings() }
        .confirmationDialog("清空临时记录？", isPresented: $confirmClearHistory) {
            Button("清空临时记录", role: .destructive) { viewModel.clearAllTemporaryHistory() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("此操作无法撤销。分组与置顶记录会保留。")
        }
    }

    private var retentionUnitBinding: Binding<RetentionUnit> {
        Binding(get: { retentionUnit }, set: { unit in
            NSApp.keyWindow?.makeFirstResponder(nil)
            if unit == .hours { settings.customPurgeHours = min(8760, settings.customPurgeDays * 24) }
            else { settings.customPurgeDays = min(365, (settings.customPurgeHours + 23) / 24) }
            retentionUnit = unit
            settings.autoPurgePreset = unit == .hours ? "customHours" : "custom"
        })
    }

    private var retentionUnitLabelBinding: Binding<String> {
        Binding(get: { retentionUnit.suffix }, set: { label in
            retentionUnitBinding.wrappedValue = label == "小时" ? .hours : .days
        })
    }

    private var retentionSummary: String {
        var rules: [String] = []
        if let seconds = settings.autoPurgeOption.durationSeconds {
            rules.append(retentionUnit == .hours ? "保留 \(Int(seconds / 3600)) 小时" : "保留 \(Int(seconds / 86400)) 天")
        }
        if settings.maxTemporaryItems > 0 { rules.append("最多 \(settings.maxTemporaryItems) 条") }
        return rules.isEmpty ? "不限时间和条数" : rules.joined(separator: " · ")
    }

    private func loadRetentionSettings() {
        let option = settings.rememberedAutoPurgeOption
        switch option {
        case .oneHour, .twentyFourHours, .customHours: retentionUnit = .hours
        default: retentionUnit = .days
        }
        // Normalize legacy presets once so the editable field shows the existing duration.
        let seconds = option.durationSeconds ?? 7 * 86400
        if retentionUnit == .hours { settings.customPurgeHours = Int(seconds / 3600) }
        else { settings.customPurgeDays = Int(seconds / 86400) }
        let preset = retentionUnit == .hours ? "customHours" : "custom"
        if settings.autoPurgePreset != "never" { settings.autoPurgePreset = preset }
        else { settings.lastAutoPurgePreset = preset }
    }

    private var pasteboardBehaviorDescription: String {
        switch pasteboardAccessBehavior {
        case .alwaysAllow:
            return "始终允许"
        case .alwaysDeny:
            return "不允许"
        case .ask:
            return "每次询问"
        default:
            return "由系统管理"
        }
    }

    private func startRecordingHotkey() {
        guard let window = NSApp.keyWindow else { return }
        window.makeFirstResponder(nil)
        hotkeyRecordingWindowNumber = window.windowNumber
        hotkeyHint = false
        hotkeyError = nil
        isRecordingHotkey = true
        hotkeyRecorderMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window?.windowNumber == hotkeyRecordingWindowNumber,
                  event.window?.isKeyWindow == true,
                  !(event.window?.firstResponder is NSTextView) else {
                stopRecordingHotkey()
                return event
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command && [kVK_ANSI_W, kVK_ANSI_Q].contains(Int(event.keyCode)) {
                stopRecordingHotkey()
                return event
            }
            var carbonMods: UInt32 = 0
            if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
            if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
            if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
            if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }

            if Int(event.keyCode) == kVK_Escape {
                stopRecordingHotkey()
                return nil
            }
            guard carbonMods & UInt32(cmdKey | optionKey | controlKey) != 0 else {
                hotkeyHint = true
                return nil
            }

            let binding = HotkeyBinding(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
            if onHotkeyChanged(binding) {
                viewModel.settings.hotkey = binding
                hotkeyError = nil
                viewModel.hotkeyRegistrationError = nil
            } else { hotkeyError = "这个快捷键不可用，已保留原设置。" }
            stopRecordingHotkey()
            return nil
        }
    }

    private func stopRecordingHotkey() {
        isRecordingHotkey = false
        hotkeyRecordingWindowNumber = nil
        hotkeyHint = false
        if let monitor = hotkeyRecorderMonitor {
            NSEvent.removeMonitor(monitor)
            hotkeyRecorderMonitor = nil
        }
    }

    // MARK: - Pane 3: Persistent Groups

    private var groupsTab: some View {
        let counts = viewModel.allItems.reduce(into: [UUID: Int]()) { result, item in
            if let id = item.groupId { result[id, default: 0] += 1 }
        }
        return Form {
            Section {
                if viewModel.groups.isEmpty {
                    Label("还没有分组", systemImage: "folder")
                        .foregroundStyle(.secondary)
                }
                ForEach(viewModel.groups) { group in
                    HStack(spacing: 10) {
                        Image(systemName: group.icon)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(Color(hex: group.colorHex))
                            .frame(width: 22)
                        if renamingGroupId == group.id {
                            TextField("分组名称", text: $renameGroupDraft)
                                .textFieldStyle(.roundedBorder)
                                .focused($focusedGroupName, equals: group.id)
                                .onSubmit { commitGroupRename(group) }
                                .onExitCommand { renamingGroupId = nil }
                            Button("完成") { commitGroupRename(group) }
                                .disabled(renameGroupDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("取消") { renamingGroupId = nil }
                        } else {
                            Text(group.name).lineLimit(2)
                            Spacer()
                            Text("\(counts[group.id, default: 0]) 条")
                                .monospacedDigit().foregroundStyle(.secondary)
                            Menu {
                                groupActions(group)
                            } label: {
                                Image(systemName: "ellipsis")
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .frame(width: 22)
                            .help("分组操作")
                            .accessibilityLabel("分组“\(group.name)”的操作")
                        }
                    }
                    .contextMenu { groupActions(group) }
                }
            } header: {
                Text("我的分组")
            } footer: {
                Text("分组中的记录会保留，不受自动清理规则影响。")
            }
            Section {
                HStack {
                    TextField("分组名称", text: $newGroupName, prompt: Text("分组名称"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { createGroup() }
                    Button("新建") { createGroup() }
                        .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("新建分组")
            } footer: {
                Text("删除分组后，其中的记录会移回历史记录。")
            }

            Section {
                Toggle("分组与置顶文件保留本地副本", isOn: $settings.keepLocalCopyForGroupedFiles)
                LabeledContent("本地副本占用", value: localCopiesUsageText)
                    .foregroundStyle(.secondary)
            } header: {
                Text("文件附件保护")
            } footer: {
                Text("将文件归入分组或置顶时，在单文件大小上限内自动留存本地副本，避免原文件移动或删除后失效。")
            }

            Section {
                HStack(spacing: 10) {
                    Button("导出完整备份…") { exportBackup(group: nil) }
                        .disabled(isBackupBusy)
                    Button("从备份恢复…") { importBackup() }
                        .disabled(isBackupBusy)
                    if isBackupBusy {
                        ProgressView().controlSize(.small)
                    }
                }
            } header: {
                Text("本地备份与恢复")
            } footer: {
                Text("导出内容包含分组、正文、图片与有效文件附件。恢复时自动去重并保留本机原有记录。")
            }
        }
        .formStyle(.grouped)
        .task {
            let assets = viewModel.assetStore
            let bytes = await Task.detached(priority: .utility) {
                assets.localFileCopiesDiskUsageBytes()
            }.value
            localCopiesUsageText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
    }

    @ViewBuilder
    private func groupActions(_ group: ClipGroup) -> some View {
        Button("重命名…", systemImage: "pencil") {
            renamingGroupId = group.id
            renameGroupDraft = group.name
            DispatchQueue.main.async { focusedGroupName = group.id }
        }
        Button("导出此分组…", systemImage: "square.and.arrow.up") {
            exportBackup(group: group)
        }
        Divider()
        Button("删除分组…", systemImage: "trash", role: .destructive) {
            viewModel.deleteGroup(id: group.id, surface: .settings)
        }
    }

    private func exportBackup(group: ClipGroup?) {
        let panel = NSSavePanel()
        panel.title = group.map { "导出分组「\($0.name)」" } ?? "导出 ClipKit Paste 完整备份"
        let dateStamp: String = {
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmm"
            return f.string(from: Date())
        }()
        let baseName = group.map { "ClipKit-分组-\($0.name)-\(dateStamp)" } ?? "ClipKit-Backup-\(dateStamp)"
        panel.nameFieldStringValue = "\(baseName).\(BackupArchiveService.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: BackupArchiveService.fileExtension) ?? .data]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            isBackupBusy = true
            let store = viewModel.store
            let assets = viewModel.assetStore
            let limits = settings.fileSyncLimits
            let gid = group?.id
            Task {
                let result = await Task.detached(priority: .userInitiated) {
                    Result {
                        try BackupArchiveService.exportBackup(
                            to: url,
                            groupId: gid,
                            store: store,
                            assetStore: assets,
                            fileLimits: limits
                        )
                    }
                }.value
                await MainActor.run {
                    isBackupBusy = false
                    switch result {
                    case .success(let summary):
                        viewModel.showToast("已导出 \(summary.groupCount) 个分组、\(summary.itemCount) 条记录")
                    case .failure(let error):
                        viewModel.showToast("导出失败：\(error.localizedDescription)")
                    }
                }
            }
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.title = "选择 ClipKit Paste 备份文件"
        panel.prompt = "恢复备份"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: BackupArchiveService.fileExtension) ?? .data]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            isBackupBusy = true
            let store = viewModel.store
            let assets = viewModel.assetStore
            Task {
                let result = await Task.detached(priority: .userInitiated) {
                    Result {
                        try BackupArchiveService.importBackup(from: url, store: store, assetStore: assets)
                    }
                }.value
                await MainActor.run {
                    isBackupBusy = false
                    switch result {
                    case .success(let summary):
                        viewModel.reloadFromDisk()
                        viewModel.showToast("已恢复 \(summary.importedGroups) 个分组、\(summary.importedItems) 条记录（跳过重复 \(summary.skippedDuplicates) 条）")
                    case .failure(let error):
                        viewModel.showToast("恢复失败：\(error.localizedDescription)")
                    }
                }
            }
        }
    }

    private func createGroup() {
        if viewModel.createGroup(name: newGroupName) != nil { newGroupName = "" }
    }

    private func commitGroupRename(_ group: ClipGroup) {
        let clean = renameGroupDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var updated = group
        updated.name = clean
        viewModel.updateGroup(updated)
        renamingGroupId = nil
    }

    // MARK: - Pane 4: iCloud Drive

    private var iCloudTab: some View {
        Form {
            Section {
                Toggle("使用 iCloud 同步", isOn: $settings.iCloudSyncEnabled)
                LabeledContent("iCloud 云盘") {
                    Label(viewModel.syncEngine.isAvailable ? "可用" : "不可用",
                          systemImage: viewModel.syncEngine.isAvailable ? "checkmark.circle" : "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                }
                Picker("同步内容", selection: $settings.syncScope) {
                    ForEach(SyncScope.allCases) { Text($0.settingsTitle).tag($0) }
                }
                .disabled(!settings.iCloudSyncEnabled)
                if let failure = viewModel.syncEngine.lastError {
                    Text(failure).font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("同步")
            } footer: {
                Text("在登录同一 Apple 账户并开启 iCloud 云盘的 Mac 之间同步。")
            }

            Section {
                SettingsIntegerField(title: "单张图片", value: $settings.maxSyncImageMB, range: 1...5120, suffix: "MB")
                SettingsIntegerField(title: "单个文件", value: $settings.maxSyncFileMB, range: 1...5120, suffix: "MB")
                SettingsIntegerField(title: "每条文件记录总量", value: $settings.maxSyncRecordMB, range: 1...10240, suffix: "MB")
            } header: {
                Text("附件大小上限")
            } footer: {
                Text("超出上限的附件会暂停同步，本地内容保留。每条最多包含 5,000 个文件和文件夹。调整上限后会重新尝试。")
            }
            .disabled(!settings.iCloudSyncEnabled)

            Section {
                if let summary = viewModel.lastSyncSummary {
                    LabeledContent("最近同步", value: ClipTimestamp.fullDisplay(fromMs: Int64(summary.completedAt.timeIntervalSince1970 * 1000)))
                    if summary.pendingAttachments > 0 {
                        LabeledContent("待传输附件", value: "\(summary.pendingAttachments) 项")
                    }
                } else {
                    LabeledContent("最近同步", value: "尚无同步记录")
                }
                let issues = viewModel.cloudSyncIssues
                if !issues.isEmpty {
                    DisclosureGroup("待传输或失败条目（\(issues.count)）", isExpanded: $showSyncIssuesList) {
                        ForEach(issues) { issue in
                            let item = viewModel.allItems.first(where: { $0.id == issue.id })
                            let title = item?.title?.isEmpty == false
                                ? item!.title!
                                : (item?.cardPreviewText.isEmpty == false ? item!.cardPreviewText : "远端记录 \(issue.id.uuidString.prefix(8))")
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(title)
                                        .font(.callout)
                                        .lineLimit(1)
                                    Text("\(issue.state.label) · \(issue.reason)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 8)
                                Button("重试") {
                                    viewModel.retrySyncItem(issue.id)
                                }
                                .controlSize(.small)
                                .disabled(viewModel.isSyncing)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                HStack {
                    Button("打开同步文件夹") {
                        guard viewModel.syncEngine.isAvailable else { return }
                        try? FileManager.default.createDirectory(at: viewModel.syncEngine.rootURL, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(viewModel.syncEngine.rootURL)
                    }
                    .disabled(!viewModel.syncEngine.isAvailable)
                    Spacer()
                    if viewModel.isSyncing { ProgressView().controlSize(.small) }
                    Button(viewModel.isSyncing ? "正在同步…" : "立即同步") { viewModel.triggerSyncNow() }
                        .disabled(viewModel.isSyncing || !settings.iCloudSyncEnabled || !viewModel.syncEngine.isAvailable)
                }
            } header: {
                Text("同步状态")
            } footer: {
                Text("“已上传至 iCloud”表示本机已完成云盘上传；其他 Mac 将在各自在线同步时拉取。")
            }
        }
        .formStyle(.grouped)
    }

    private var privacyTab: some View {
        Form {
            Section {
                LabeledContent("剪贴板访问") {
                    Text(pasteboardBehaviorDescription).foregroundStyle(.secondary)
                    Button("系统设置…") {
                        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy")
                    }
                }
                LabeledContent("辅助功能") {
                    Text(accessibilityTrusted ? "已允许" : "未允许").foregroundStyle(.secondary)
                    Button(accessibilityTrusted ? "系统设置…" : "申请权限…") {
                        _ = PasteService.isAccessibilityTrusted(prompt: true)
                        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                    }
                }
                LabeledContent("输入监控") {
                    Text(inputMonitoringTrusted ? "已允许" : "未允许").foregroundStyle(.secondary)
                    Button(inputMonitoringTrusted ? "系统设置…" : "申请权限…") {
                        _ = CGRequestListenEventAccess()
                        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
                    }
                }
                LabeledContent("文件与文件夹") {
                    Text("下载 / 桌面 / 文稿").foregroundStyle(.secondary)
                    Button("系统设置…") {
                        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
                    }
                }
            } header: {
                Text("系统权限")
            } footer: {
                Text("剪贴板访问用于记录复制内容；辅助功能用于向其他应用粘贴；输入监控用于支持全局快捷槽位（右 ⌘+1~9）的后台按键监听；文件与文件夹权限用于读取并粘贴下载、桌面及文稿中的文件。")
            }

            Section {
                Toggle("记录剪贴板历史", isOn: Binding(
                    get: { !viewModel.isCapturePaused },
                    set: { enabled in
                        if enabled { viewModel.resumeCapture() }
                        else { viewModel.pauseCapture(forMinutes: nil) }
                    }
                ))
                Toggle("忽略敏感内容", isOn: $settings.ignoreConcealed)
                Picker("忽略过短文本", selection: $settings.ignoreShortTextMinLength) {
                    Text("关闭").tag(0)
                    Text("1 字及以下（单字符误触）").tag(1)
                    Text("2 字及以下").tag(2)
                }
                Picker("忽略超大图片", selection: $settings.maxCaptureImageMB) {
                    Text("不限制").tag(0)
                    Text("超过 10 MB").tag(10)
                    Text("超过 20 MB").tag(20)
                    Text("超过 50 MB").tag(50)
                }
            } header: {
                Text("记录范围")
            } footer: {
                Text("开启“忽略敏感内容”后，跳过被密码管理器标记为敏感的复制内容；过短文本与超大图片过滤可减少无效噪声。")
            }

            Section {
                if settings.ignoredBundleIds.isEmpty {
                    Text("未排除任何应用").foregroundStyle(.secondary)
                }
                ForEach(settings.ignoredBundleIds, id: \.self) { bundleID in
                    SettingsIgnoredApplicationRow(bundleID: bundleID) {
                        settings.ignoredBundleIds.removeAll { $0 == bundleID }
                    }
                }
                Button("添加应用…") { chooseIgnoredApplication() }
                DisclosureGroup("按应用标识添加") {
                    HStack {
                        TextField("应用标识", text: $newBundleId, prompt: Text("com.example.app"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { addIgnoredBundleId() }
                        Button("添加") { addIgnoredBundleId() }
                            .disabled(!canAddIgnoredBundleId)
                    }
                }
            } header: {
                Text("不记录的应用")
            } footer: {
                Text("这些应用复制的内容不会进入历史记录。")
            }
        }
        .formStyle(.grouped)
        .onAppear { refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshPermissions() }
    }

    private func refreshPermissions() {
        accessibilityTrusted = PasteService.isAccessibilityTrusted(prompt: false)
        inputMonitoringTrusted = CGPreflightListenEventAccess()
        quickSlotTapStatus = QuickSlotManager.shared.refreshTapPermissionState()
        pasteboardAccessBehavior = viewModel.monitor.pasteboardAccessBehavior
    }

    private func openSystemSettings(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    private var aboutTab: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().interpolation(.high)
                        .frame(width: 72, height: 72)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ClipKit Paste").font(.title2.weight(.semibold))
                        Text("剪贴板历史与快捷粘贴").foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 8)
                LabeledContent("版本", value: appVersion)
            }
            Section {
                LabeledContent("呼出面板", value: settings.hotkey.displayString)
                LabeledContent("粘贴所选内容", value: "回车")
                LabeledContent("预览所选内容", value: "空格")
                LabeledContent("打开设置", value: "⌘,")
            } header: {
                Text("使用提示")
            } footer: {
                Text("在面板中直接输入即可搜索历史记录。")
            }
        }
        .formStyle(.grouped)
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }

    private var canAddIgnoredBundleId: Bool {
        let clean = newBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        return !clean.isEmpty && clean.contains(".") && !clean.contains(where: \.isWhitespace)
            && !settings.ignoredBundleIds.contains(clean)
    }

    private func addIgnoredBundleId() {
        guard canAddIgnoredBundleId else { return }
        settings.ignoredBundleIds.append(newBundleId.trimmingCharacters(in: .whitespacesAndNewlines))
        newBundleId = ""
    }

    private func chooseIgnoredApplication() {
        let panel = NSOpenPanel()
        panel.title = "选择不记录剪贴板内容的应用"
        panel.prompt = "添加应用"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls {
                guard let id = Bundle(url: url)?.bundleIdentifier, !settings.ignoredBundleIds.contains(id) else { continue }
                settings.ignoredBundleIds.append(id)
            }
        }
    }

}
