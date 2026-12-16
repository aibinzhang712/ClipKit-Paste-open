import SwiftUI

/// 3×3 Liquid Glass Quick Slot Dial HUD shown while holding Right `⌘` inside the main panel.
struct QuickSlotDialView: View {
    @Bindable var viewModel: ClipStoreViewModel

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredSlot: Int? = nil
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 7), count: 3)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.3x3.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("快捷槽位 · 右⌘ + 1~9")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("点击或按数字绑定")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: columns, spacing: 7) {
                ForEach(1...9, id: \.self) { slot in
                    let boundItem = viewModel.itemForQuickSlot(slot)
                    let isCurrentSelected = boundItem != nil && boundItem?.id == viewModel.selectedItem?.id
                    let isHovered = hoveredSlot == slot
                    Button {
                        if let selected = viewModel.selectedItem {
                            viewModel.toggleQuickSlot(slot, for: selected.id)
                            viewModel.showQuickSlotDial = false
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Text("\(slot)")
                                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(boundItem != nil ? .white : .secondary)
                                    .frame(width: 17, height: 17)
                                    .background(
                                        boundItem != nil ? Color.accentColor : Color.primary.opacity(0.08),
                                        in: Circle()
                                    )
                                Spacer(minLength: 2)
                                if isCurrentSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            Text(slotTitle(for: boundItem))
                                .font(.system(size: 10.5, weight: boundItem != nil ? .medium : .regular))
                                .foregroundStyle(boundItem != nil ? .primary : .tertiary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(
                                    isCurrentSelected
                                        ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14)
                                        : Color.primary.opacity(isHovered ? (colorScheme == .dark ? 0.11 : 0.08) : (colorScheme == .dark ? 0.06 : 0.045))
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    isCurrentSelected
                                        ? Color.accentColor.opacity(0.55)
                                        : (isHovered ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.08)),
                                    lineWidth: 0.7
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
        .padding(11)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            ClipPalette.batchBarTopHighlight(colorScheme),
                            ClipPalette.batchBarStroke(colorScheme)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
        )
        .clipElevation(.floating, scheme: colorScheme)
    }

    private func slotTitle(for item: ClipItem?) -> String {
        guard let item else { return "空槽位" }
        if let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return item.cardPreviewText.isEmpty ? item.contentType.displayName : item.cardPreviewText
    }
}
