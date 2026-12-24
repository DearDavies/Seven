import XCTest
@testable import Seven

@MainActor final class SettingsSeparationTests: XCTestCase {
    func testRecordingInheritsExistingChoicesOnceAndCanThenDiverge() throws {
        let suite = "RecordingMigration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defaults.set("folder", forKey: ScreenshotSavePreferences.locationKey)
        defaults.set(folder.fileSystemPath, forKey: ScreenshotSavePreferences.folderKey)
        defaults.set(false, forKey: ScreenshotCapturePreferences.completionSoundKey)
        RecordingOutputPreferences.migrate(in: defaults)
        defaults.set("ask", forKey: ScreenshotSavePreferences.locationKey)
        defaults.set("", forKey: ScreenshotSavePreferences.folderKey)
        defaults.set(true, forKey: ScreenshotCapturePreferences.completionSoundKey)
        RecordingOutputPreferences.migrate(in: defaults)

        XCTAssertNil(ScreenshotSavePreferences(defaults: defaults).directory)
        XCTAssertEqual(ScreenshotSavePreferences.recording(in: defaults).directory, folder)
        XCTAssertFalse(RecordingOutputPreferences.soundEnabled(in: defaults))
        XCTAssertTrue(ScreenshotCapturePreferences(defaults: defaults).completionSound)
    }

    func testHistoryShortcutSurvivesMenuHidingAndClearsIndependentlyOfHistorySaving() throws {
        let suite = "HistoryShortcut.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HistoryStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(suite), defaults: defaults)
        store.isEnabled = false
        let historyKey = HotKeyManager.openHistory(defaults: defaults, scope: .local)
        XCTAssertTrue(historyKey.update(.inputDefault))
        var menu = StatusMenuPreferences.recommended
        menu[.history] = false
        defaults.set(menu.rawValue, forKey: StatusMenuPreferences.key)

        let restored = HotKeyManager.openHistory(defaults: defaults, scope: .local)
        XCTAssertEqual(restored.shortcut, .inputDefault)
        var calls = 0
        restored.onHotKey = { calls += 1 }
        restored.suspend()
        restored.fire()
        XCTAssertEqual(calls, 0)
        restored.resume()
        restored.fire()
        XCTAssertEqual(calls, 1)
        restored.clear()
        restored.fire()
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(HotKeyManager.openHistory(defaults: defaults, scope: .local).isEnabled)
        XCTAssertFalse(store.isEnabled)
        XCTAssertEqual(defaults.string(forKey: StatusMenuPreferences.key), menu.rawValue)
    }

    func testRegionRecordingDefaultsToControlOptionRUntilCleared() throws {
        let suite = "RecordingShortcut.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = ImageEntryShortcuts(defaults: defaults).record
        XCTAssertTrue(initial.isEnabled)
        XCTAssertEqual(initial.shortcut, .screenRecordingDefault)
        XCTAssertEqual(initial.shortcut.displayName, "⌃⌥R")
        initial.clear()
        XCTAssertFalse(ImageEntryShortcuts(defaults: defaults).record.isEnabled)
    }

    func testMenuChoicesAcrossPanesSurviveIndependentChanges() {
        var choices = StatusMenuPreferences(rawValue: "")
        let selected: Set<StatusCommand> = [.input, .fullScreen, .record, .previousArea, .silentOCR, .shelf]
        for command in selected {
            choices[command] = true
            choices = StatusMenuPreferences(rawValue: choices.rawValue)
        }
        choices[.clipboard] = true
        choices[.previousArea] = false
        let restored = StatusMenuPreferences(rawValue: choices.rawValue)
        let visible = Set(StatusCommand.allCases.filter { restored.includes($0, shelfEnabled: true) })
        XCTAssertEqual(visible, selected.subtracting([.previousArea]).union([.clipboard]))
    }

    func testMenuMigrationPreservesUserEditsAndTemporaryShelfHiding() throws {
        let suite = "StatusMenuMigration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        StatusMenuPreferences.installIfNeeded(in: defaults)
        var choices = StatusMenuPreferences(rawValue: try XCTUnwrap(defaults.string(forKey: StatusMenuPreferences.key)))
        XCTAssertTrue(StatusCommand.allCases.allSatisfy { choices.includes($0, shelfEnabled: true) },
                      "New and upgraded installs start with every menu command visible.")
        choices[.replace] = false
        choices[.shelf] = true
        defaults.set(choices.rawValue, forKey: StatusMenuPreferences.key)
        StatusMenuPreferences.installIfNeeded(in: defaults)
        let restored = StatusMenuPreferences(rawValue: try XCTUnwrap(defaults.string(forKey: StatusMenuPreferences.key)))
        XCTAssertEqual(restored, choices)
        XCTAssertFalse(restored.includes(.shelf, shelfEnabled: false))
        XCTAssertTrue(restored.includes(.shelf, shelfEnabled: true))
        XCTAssertTrue(StatusMenuPreferences(rawValue: "").includes(.shelf, shelfEnabled: true),
                      "The shelf's command follows the shelf switch alone, whatever an earlier menu choice saved.")
        for command in StatusCommand.allCases { choices[command] = false }
        XCTAssertEqual(StatusMenuPreferences(rawValue: choices.rawValue), choices)
    }
}
