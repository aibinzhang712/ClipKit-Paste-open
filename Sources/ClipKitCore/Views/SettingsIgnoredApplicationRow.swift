import AppKit
import SwiftUI

struct SettingsIgnoredApplicationRow: View {
    let bundleID: String
    let onRemove: () -> Void
    @State private var appName: String?
    @State private var icon: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let icon { Image(nsImage: icon).resizable() }
                else { Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary) }
            }
            .scaledToFit().frame(width: 24, height: 24)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(appName ?? bundleID).lineLimit(1)
                if appName != nil {
                    Text(bundleID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Button(action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("移出排除列表")
            .accessibilityLabel("重新记录 \(appName ?? bundleID) 的复制内容")
        }
        .task(id: bundleID) {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                appName = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                icon = NSWorkspace.shared.icon(forFile: url.path)
            }
        }
    }
}
