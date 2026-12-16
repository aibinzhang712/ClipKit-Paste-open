import AppKit
import SwiftUI
import XCTest
@testable import ClipKitCore

final class SettingsEditingTests: XCTestCase {
    @MainActor
    func testCustomHistoryLimitPersistsAndRemembersDisabledLimit() throws {
        let suite = "clipkit-settings-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.maxTemporaryItems = 2345
        XCTAssertEqual(AppSettings(defaults: defaults).maxTemporaryItems, 2345)
        settings.maxTemporaryItems = 0
        let reopened = AppSettings(defaults: defaults)
        XCTAssertEqual(reopened.maxTemporaryItems, 0)
        XCTAssertEqual(reopened.lastTemporaryItemLimit, 2345)
        settings.customPurgeHours = 13
        settings.autoPurgePreset = "customHours"
        settings.autoPurgePreset = "never"
        XCTAssertNil(AppSettings(defaults: defaults).autoPurgeOption.durationSeconds)
        XCTAssertEqual(AppSettings(defaults: defaults).rememberedAutoPurgeOption.durationSeconds, 13 * 3600)
    }

    @MainActor
    func testNumberEditCommitsOnFocusLossAndRejectsInvalidInput() async throws {
        _ = NSApplication.shared
        let suite = "clipkit-number-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let root = SettingsIntegerField(title: "最多保留", value: Binding(
            get: { settings.maxTemporaryItems }, set: { settings.maxTemporaryItems = $0 }
        ))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 100),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: root)
        window.makeKeyAndOrderFront(nil)
        defer { window.close(); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(100))
        func findField(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { findField($0) }.first
        }
        let field = try XCTUnwrap(findField(try XCTUnwrap(window.contentView)))
        func type(_ text: String) throws {
            field.selectText(nil)
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.string = text
            editor.didChangeText()
        }
        try type("2345")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(settings.maxTemporaryItems, 1000, "Intermediate edits must not trigger cleanup")
        window.makeFirstResponder(nil)
        XCTAssertEqual(settings.maxTemporaryItems, 2345, "Commit before another control changes the rule")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(AppSettings(defaults: defaults).maxTemporaryItems, 2345)
        for invalid in ["", "-1", "0", "not a number", "999999999999999999999999"] {
            try type(invalid)
            window.makeFirstResponder(nil)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(settings.maxTemporaryItems, 2345, invalid)
        }
        try type("3456")
        window.close()
        window.contentView = nil
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(AppSettings(defaults: defaults).maxTemporaryItems, 3456)
    }
}
