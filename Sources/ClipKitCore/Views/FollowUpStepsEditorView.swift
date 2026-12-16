import AppKit
import SwiftUI

struct ClipContentEditorPopoverView: View {
    enum Mode {
        case create(initialGroupId: UUID?)
        case edit(item: ClipItem)
    }

    let mode: Mode
    let groups: [ClipGroup]
    let onCancel: () -> Void
    let onSaveNew: (String, String, UUID?, [ClipFollowUpStep]) -> Void
    let onUpdateCurrent: ((UUID, String, String, UUID?, [ClipFollowUpStep]) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var titleDraft: String
    @State private var textDraft: String
    @State private var selectedGroupId: UUID?
    @State private var followUpSteps: [ClipFollowUpStep]
    @State private var validationError: String? = nil

    init(
        mode: Mode,
        groups: [ClipGroup],
        onCancel: @escaping () -> Void,
        onSaveNew: @escaping (String, String, UUID?, [ClipFollowUpStep]) -> Void,
        onUpdateCurrent: ((UUID, String, String, UUID?, [ClipFollowUpStep]) -> Void)? = nil
    ) {
        self.mode = mode
        self.groups = groups
        self.onCancel = onCancel
        self.onSaveNew = onSaveNew
        self.onUpdateCurrent = onUpdateCurrent

        switch mode {
        case .create(let initialGroupId):
            _titleDraft = State(initialValue: "")
            _textDraft = State(initialValue: "")
            _selectedGroupId = State(initialValue: initialGroupId ?? groups.first?.id)
            _followUpSteps = State(initialValue: [])
        case .edit(let item):
            _titleDraft = State(initialValue: item.title ?? "")
            _textDraft = State(initialValue: item.plainText)
            _selectedGroupId = State(initialValue: item.groupId)
            _followUpSteps = State(initialValue: item.followUpSteps)
        }
    }

    private var isEditMode: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var editingItemId: UUID? {
        if case .edit(let item) = mode { return item.id }
        return nil
    }

    private var isPrimaryTextEmpty: Bool {
        textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ClipPopoverHeader(
                title: isEditMode ? "编辑内容" : "新建内容",
                caption: "可只填第 1 步，也可添加第 2、3 步实现粘完自动接力"
            )

            HStack(spacing: 8) {
                if !groups.isEmpty {
                    Picker("分组", selection: $selectedGroupId) {
                        if isEditMode {
                            Text("保留当前位置").tag(Optional<UUID>.none)
                        }
                        ForEach(groups) { grp in
                            Text(grp.name).tag(Optional(grp.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 132)
                }

                ClipPopoverTextField(placeholder: "卡片名称（选填，如 测试环境登录）", text: $titleDraft)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text("1")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(Color.accentColor, in: Circle())
                    Text("第 1 步粘贴内容（主内容）")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                TextEditor(text: $textDraft)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 76)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.8), lineWidth: 0.5)
                    )
                    .onChange(of: textDraft) { _, _ in
                        if validationError != nil { validationError = nil }
                    }
            }

            FollowUpStepsEditorSection(
                steps: $followUpSteps,
                onStepsEdited: {
                    if validationError != nil { validationError = nil }
                }
            )

            if let validationError {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text(validationError)
                        .font(.system(size: 11, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(ClipPalette.destructive)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(ClipPalette.destructive.opacity(0.10))
                )
            }

            HStack(spacing: 8) {
                Button("取消", action: onCancel)
                Spacer()
                if isEditMode {
                    Button("另存为新记录") {
                        guard validateInputs() else { return }
                        onSaveNew(titleDraft, textDraft, selectedGroupId, followUpSteps)
                    }
                    .disabled(isPrimaryTextEmpty)

                    Button("保存更新") {
                        guard validateInputs(), let itemId = editingItemId else { return }
                        onUpdateCurrent?(itemId, titleDraft, textDraft, selectedGroupId, followUpSteps)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isPrimaryTextEmpty)
                } else {
                    Button("保存") {
                        guard validateInputs() else { return }
                        onSaveNew(titleDraft, textDraft, selectedGroupId, followUpSteps)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isPrimaryTextEmpty)
                }
            }
        }
        .padding(14)
        .frame(width: 396)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func validateInputs() -> Bool {
        if isPrimaryTextEmpty {
            validationError = "第 1 步主内容不能为空"
            return false
        }
        for (idx, step) in followUpSteps.enumerated() {
            if step.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                validationError = "第 \(idx + 2) 步的「粘贴内容」还未填写，请填写或点右侧删除"
                return false
            }
        }
        validationError = nil
        return true
    }
}

struct FollowUpStepsEditorSection: View {
    @Binding var steps: [ClipFollowUpStep]
    var onStepsEdited: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var manualSensitivityIds: Set<UUID> = []
    @State private var revealedStepIds: Set<UUID> = []
    @FocusState private var focusedStepContentId: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("粘完第 1 步后，自动接力粘贴", systemImage: "arrow.triangle.turn.up.right.circle")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    let isFirstFollowUp = steps.isEmpty
                    let newStep = ClipFollowUpStep(
                        label: isFirstFollowUp ? "密码" : "",
                        text: "",
                        isSensitive: isFirstFollowUp
                    )
                    steps.append(newStep)
                    onStepsEdited?()
                    focusedStepContentId = newStep.id
                } label: {
                    Label("加一步", systemImage: "plus")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
            }

            if steps.isEmpty {
                Text("例如：第 1 步填账号，点「+ 加一步」把第 2 步设为密码")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if steps.count <= 3 {
                    stepsListContent
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView {
                        stepsListContent
                    }
                    .frame(height: 248)
                }

                Text("开启「脱敏」后界面显示 ••••••，粘完自动清空剪贴板")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var stepsListContent: some View {
        VStack(spacing: 7) {
            ForEach(Array(steps.indices), id: \.self) { idx in
                stepCard(at: idx)
            }
        }
    }

    private func stepCard(at index: Int) -> some View {
        let step = steps[index]
        let isRevealed = revealedStepIds.contains(step.id)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text("\(index + 2)")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Color.accentColor, in: Circle())

                Text("第 \(index + 2) 步")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)

                Text("备注")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)

                TextField("如：密码 / 用户名", text: labelBinding(at: index))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .frame(width: 108)

                Button {
                    manualSensitivityIds.insert(step.id)
                    steps[index].isSensitive.toggle()
                    onStepsEdited?()
                } label: {
                    Label(step.isSensitive ? "已脱敏" : "脱敏", systemImage: step.isSensitive ? "lock.fill" : "lock.open")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(step.isSensitive ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(step.isSensitive ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help("开启后界面显示 ••••••，接力完成后自动清空剪贴板")
                .accessibilityLabel(step.isSensitive ? "已启用脱敏保护" : "未启用脱敏保护")

                Spacer(minLength: 2)

                if steps.count > 1 {
                    if index > 0 {
                        Button {
                            steps.swapAt(index, index - 1)
                            onStepsEdited?()
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help("上移")
                    }

                    if index + 1 < steps.count {
                        Button {
                            steps.swapAt(index, index + 1)
                            onStepsEdited?()
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 20)
                        }
                        .buttonStyle(.plain)
                        .help("下移")
                    }
                }

                Button(role: .destructive) {
                    let removedId = step.id
                    manualSensitivityIds.remove(removedId)
                    revealedStepIds.remove(removedId)
                    steps.remove(at: index)
                    onStepsEdited?()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(ClipPalette.destructive)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help("删除此步骤")
            }

            HStack(spacing: 6) {
                Text("粘贴内容")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 50, alignment: .leading)

                if step.isSensitive && !isRevealed {
                    SecureField("输入第 \(index + 2) 步要粘贴的内容", text: textBinding(at: index))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12).monospaced())
                        .focused($focusedStepContentId, equals: step.id)
                } else {
                    TextField("输入第 \(index + 2) 步要粘贴的内容", text: textBinding(at: index))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .focused($focusedStepContentId, equals: step.id)
                }

                if step.isSensitive {
                    Button {
                        if isRevealed {
                            revealedStepIds.remove(step.id)
                        } else {
                            revealedStepIds.insert(step.id)
                        }
                    } label: {
                        Image(systemName: isRevealed ? "eye.slash" : "eye")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help(isRevealed ? "隐藏内容" : "显示内容")
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.5)
        )
    }

    private func labelBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { steps.indices.contains(index) ? steps[index].label : "" },
            set: { newValue in
                guard steps.indices.contains(index) else { return }
                steps[index].label = newValue
                let stepId = steps[index].id
                if !manualSensitivityIds.contains(stepId) {
                    steps[index].isSensitive = ClipFollowUpStep.suggestsSensitive(forLabel: newValue)
                }
                onStepsEdited?()
            }
        )
    }

    private func textBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { steps.indices.contains(index) ? steps[index].text : "" },
            set: { newValue in
                guard steps.indices.contains(index) else { return }
                steps[index].text = newValue
                onStepsEdited?()
            }
        )
    }
}
