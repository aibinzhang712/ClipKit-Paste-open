import SwiftUI

/// Commit numeric edits on Return, focus loss or closing the pane. Never save
/// intermediate digits: changing 1000 to 2000 must not briefly impose a 2-item cap.
struct SettingsIntegerField: View {
    let title: String
    @Binding var value: Int
    var range: ClosedRange<Int> = 1...Int.max
    var suffix = ""
    var unitSelection: Binding<String>?
    var unitChoices: [String] = []
    @State private var draft = ""
    @State private var original = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer(minLength: 16)
                TextField(title, text: $draft, onEditingChanged: { editing in
                    if !editing { commit() }
                })
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 84)
                    .focused($focused)
                    .onSubmit { commit(); focused = false }
                    .accessibilityLabel(title)
                if let unitSelection {
                    Picker("时间单位", selection: unitSelection) {
                        ForEach(unitChoices, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 72)
                } else if !suffix.isEmpty {
                    Text(suffix).foregroundStyle(.secondary).frame(minWidth: 24, alignment: .leading)
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
        .onAppear { reload() }
        .onChange(of: focused) { _, active in if !active { commit() } }
        .onChange(of: value) { _, _ in if !focused { reload() } }
        .onChange(of: draft) { _, _ in error = nil }
        .onDisappear { commit() }
    }

    private func reload() {
        draft = String(value)
        original = draft
    }

    private func commit() {
        guard draft != original else { return }
        // A switch may disable/reset this setting while its field is disappearing.
        guard value == Int(original) else { reload(); return }
        guard let number = Int(draft.trimmingCharacters(in: .whitespacesAndNewlines)), range.contains(number) else {
            error = range.upperBound == Int.max ? "请输入大于 0 的整数，当前设置未更改。" : "请输入 \(range.lowerBound)～\(range.upperBound) 的整数，当前设置未更改。"
            return
        }
        value = number
        reload()
        error = nil
    }
}
