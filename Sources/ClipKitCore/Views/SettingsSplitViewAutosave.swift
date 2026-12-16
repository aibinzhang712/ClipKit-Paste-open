import AppKit
import SwiftUI

/// Window frame autosaving does not include NavigationSplitView's divider.
/// Configure the backing split view without replacing SwiftUI's delegate or layout.
struct SettingsSplitViewAutosave: NSViewRepresentable {
    var name = "ClipKitPasteSettingsSplitView"
    var minimumWidth: CGFloat = 188
    var preferredWidth: CGFloat = 208
    var maximumWidth: CGFloat = 320

    func makeNSView(context: Context) -> ProbeView {
        ProbeView(autosaveName: name, minimumWidth: minimumWidth, preferredWidth: preferredWidth, maximumWidth: maximumWidth)
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.configureSplitView()
    }

    final class ProbeView: NSView {
        private let autosaveName: String
        private let minimumWidth: CGFloat
        private let preferredWidth: CGFloat
        private let maximumWidth: CGFloat

        init(autosaveName: String, minimumWidth: CGFloat, preferredWidth: CGFloat, maximumWidth: CGFloat) {
            self.autosaveName = autosaveName
            self.minimumWidth = minimumWidth
            self.preferredWidth = preferredWidth
            self.maximumWidth = maximumWidth
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureSplitView()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            configureSplitView()
        }

        func configureSplitView() {
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let splitView = view as? NSSplitView {
                    // Wait until the hosting window has its final size. Restoring
                    // during tree construction can scale a saved sidebar to 144 pt.
                    DispatchQueue.main.async { [weak self, weak splitView] in
                        guard let self, self.window != nil, let splitView,
                              splitView.autosaveName != self.autosaveName else { return }
                        let hasSavedFrames = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(self.autosaveName)") != nil
                        splitView.autosaveName = self.autosaveName
                        splitView.layoutSubtreeIfNeeded()
                        guard let sidebar = splitView.arrangedSubviews.first else { return }
                        let width = hasSavedFrames ? min(self.maximumWidth, max(self.minimumWidth, sidebar.frame.width)) : self.preferredWidth
                        splitView.setPosition(width, ofDividerAt: 0)
                    }
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
