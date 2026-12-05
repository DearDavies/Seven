import AppKit
import SwiftUI
import XCTest
@testable import Seven

@MainActor
final class SettingsThemeMenuTests: XCTestCase {
    func testSystemEntryFollowsInterfaceLanguageAfterCreation() throws {
        let swatch = ThemeResolver.system(.light).swatch
        let button = L10n.$languageOverride.withValue(.english) {
            SettingsThemeMenu.makeButton(variant: .light)
        }
        let system = try XCTUnwrap(button.itemArray.first { ($0.representedObject as? String) == ThemePalette.systemID })
        XCTAssertEqual(system.title, "System Default")

        L10n.$languageOverride.withValue(.simplifiedChinese) {
            SettingsThemeMenu.refresh(button, selection: ThemePalette.systemID, systemSwatch: swatch)
        }
        XCTAssertEqual(system.title, "系统默认")
        let display = try XCTUnwrap((button.cell as? NSPopUpButtonCell)?.menuItem)
        XCTAssertEqual(display.title, "系统默认", "closed button keeps the previous language")
    }

    /// The rows read their titles inside `body`; with unchanged inputs only an observed language change re-renders them.
    /// After switching, the rows must draw exactly like rows created in the new language.
    func testThemeRowsFollowInterfaceLanguageChangesInPlace() async throws {
        _ = NSApplication.shared
        let language = InterfaceLanguageState.shared
        let stored = UserDefaults.standard.object(forKey: InterfaceLanguage.preferenceKey)
        let original = language.selection
        defer {
            language.select(original)
            UserDefaults.standard.set(stored, forKey: InterfaceLanguage.preferenceKey)
        }
        language.select(.simplifiedChinese)
        let switched = makeRows()
        defer { switched.window?.close() }
        try await settle(switched)

        language.select(.english)
        try await settle(switched)
        let fresh = makeRows()
        defer { fresh.window?.close() }
        try await settle(fresh)

        XCTAssertEqual(try systemItemTitle(in: switched), "System Default")
        XCTAssertEqual(try popUp(in: switched).accessibilityLabel(), "Light Theme")
        XCTAssertEqual(try pixels(of: switched), try pixels(of: fresh), "rows keep titles from the previous language")
    }

    private func makeRows() -> NSView {
        let manager = ThemeManager.shared
        let host = NSHostingView(rootView: VStack {
            SettingsAppearanceModeRow(manager: manager)
            SettingsThemePickerRow(variant: .light, manager: manager)
        }.frame(width: 520, height: 160))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 160),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        return host
    }

    private func settle(_ host: NSView) async throws {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func pixels(of view: NSView) throws -> Data {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try XCTUnwrap(rep.tiffRepresentation)
    }

    private func popUp(in view: NSView) throws -> NSPopUpButton {
        func find(_ view: NSView) -> NSPopUpButton? {
            (view as? NSPopUpButton) ?? view.subviews.lazy.compactMap(find).first
        }
        return try XCTUnwrap(find(view))
    }

    private func systemItemTitle(in view: NSView) throws -> String? {
        try popUp(in: view).itemArray.first { ($0.representedObject as? String) == ThemePalette.systemID }?.title
    }

    func testRefreshSelectsTheStoredPresetAndFallsBackToSystem() throws {
        let swatch = ThemeResolver.system(.dark).swatch
        let button = SettingsThemeMenu.makeButton(variant: .dark)
        let preset = try XCTUnwrap(ThemePreset.choices(for: .dark).last)

        SettingsThemeMenu.refresh(button, selection: preset.id, systemSwatch: swatch)
        XCTAssertEqual(button.selectedItem?.representedObject as? String, preset.id)

        SettingsThemeMenu.refresh(button, selection: "missing", systemSwatch: swatch)
        XCTAssertEqual(button.selectedItem?.representedObject as? String, ThemePalette.systemID)
    }
}
