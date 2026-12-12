import XCTest
@testable import Seven

final class DevelopmentDiagnosticsTests: XCTestCase {
    func testBuildChannelControlsNavigationAndTraceOptIn() throws {
#if DEBUG || SEVEN_DEVELOPMENT
        let expected = true
#else
        let expected = false
#endif
        XCTAssertEqual(SettingsNavigationGroup.general.sections.contains { $0.rawValue == "diagnostics" }, expected,
                       "开发变体即便使用 Release 优化也应显示诊断，正式发布才隐藏")
        XCTAssertEqual(SettingsSection.allCases.contains { $0.rawValue == "diagnostics" }, expected)
        let suite = "SevenTests.DevelopmentDiagnostics.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let scroll = directory.appendingPathComponent("scroll")
        XCTAssertNil(ScreenshotScrollTrace.start(defaults: defaults, directory: scroll))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        defaults.set(true, forKey: ScreenshotScrollTrace.enabledKey)
        XCTAssertEqual(ScreenshotScrollTrace.start(defaults: defaults, directory: scroll) != nil, expected)
        XCTAssertEqual(FileManager.default.fileExists(atPath: directory.path), expected,
                       "正式包即使偏好中残留开启值，也不能创建诊断文件")
    }

#if DEBUG || SEVEN_DEVELOPMENT
    func testSelectionReadSummaryCountsRoutesAndReasonsFromTheLog() {
        let log = """
        2026-12-12T09:17:46Z [WARN] selection_read_failed reason=SelectionReadError
        2026-12-12T09:34:27Z [INFO] selection_read_succeeded characters=105 has_bounds=false route=copy
        2026-12-12T09:34:36Z [INFO] selection_read_succeeded characters=352 has_bounds=true route=accessibility
        2026-12-12T09:34:42Z [INFO] selection_read_succeeded characters=25 has_bounds=false route=copy
        2026-12-12T09:35:01Z [WARN] selection_read_failed reason=copyTimedOut
        2026-12-12T09:35:09Z [WARN] selection_read_failed reason=noSelection
        2026-12-12T09:35:12Z [WARN] selection_read_failed reason=accessibilityPermission
        2026-12-12T09:35:20Z [INFO] translation_succeeded characters=25 elapsed_ms=542 host=dict.youdao.com
        """
        let summary = SelectionReadSummary(log: log)
        XCTAssertEqual(summary.accessibility, 1)
        XCTAssertEqual(summary.copy, 2)
        XCTAssertEqual(summary.copyTimedOut, 1)
        XCTAssertEqual(summary.noSelection, 1, "Entries written before reasons were logged must not be counted")
        XCTAssertEqual(SelectionReadSummary(log: ""), SelectionReadSummary(log: "not a log line"))
    }
#endif
}
