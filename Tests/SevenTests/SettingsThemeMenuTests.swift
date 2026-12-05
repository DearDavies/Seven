import AppKit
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
