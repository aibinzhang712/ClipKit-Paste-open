import AppKit
import SwiftUI
import XCTest
@testable import ClipKitCore

final class SettingsSplitViewTests: XCTestCase {
    @MainActor
    func testDividerRestoresAfterRecreatingSettingsView() async throws {
        _ = NSApplication.shared
        let name = "ClipKitSettingsTest-\(UUID().uuidString)"
        let key = "NSSplitView Subview Frames \(name)"
        defer { UserDefaults.standard.removeObject(forKey: key) }

        func makeWindow() -> NSWindow {
            let root = NavigationSplitView {
                List { Text("通用"); Text("快捷键与权限") }
                    .listStyle(.sidebar)
                    .navigationSplitViewColumnWidth(min: 188, ideal: 208, max: 320)
                    .background(SettingsSplitViewAutosave(name: name))
            } detail: {
                Text("设置内容").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.orderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            return window
        }

        func findSplitView(in view: NSView?) -> NSSplitView? {
            guard let view else { return nil }
            if let split = view as? NSSplitView { return split }
            return view.subviews.lazy.compactMap { findSplitView(in: $0) }.first
        }

        let first = makeWindow()
        try await Task.sleep(for: .milliseconds(100))
        let split = try XCTUnwrap(findSplitView(in: first.contentView))
        XCTAssertEqual(split.autosaveName, name)
        split.setPosition(205, ofDividerAt: 0)
        split.layoutSubtreeIfNeeded()
        let width = try XCTUnwrap(split.arrangedSubviews.first).frame.width
        XCTAssertEqual(width, 205, accuracy: 1)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNotNil(UserDefaults.standard.object(forKey: key))
        first.close()
        first.contentView = nil

        let second = makeWindow()
        defer { second.close(); second.contentView = nil }
        try await Task.sleep(for: .milliseconds(100))
        let restored = try XCTUnwrap(findSplitView(in: second.contentView))
        XCTAssertEqual(try XCTUnwrap(restored.arrangedSubviews.first).frame.width, width, accuracy: 1)
        restored.setPosition(196, ofDividerAt: 0)
        second.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        second.close()
        second.contentView = nil
        let third = makeWindow()
        defer { third.close(); third.contentView = nil }
        third.setContentSize(NSSize(width: 1100, height: 720))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try XCTUnwrap(findSplitView(in: third.contentView)?.arrangedSubviews.first).frame.width, 196, accuracy: 1)
    }
}
