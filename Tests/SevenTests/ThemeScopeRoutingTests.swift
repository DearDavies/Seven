import AppKit
import SwiftUI
import XCTest
@testable import Seven

/// Views in settings-style windows get macOS surfaces with the theme accent; other windows get the full theme.
@MainActor
final class ThemeScopeRoutingTests: XCTestCase {
    private final class Probe: NSView, ThemeApplying {
        private(set) var received: ThemePalette?
        func applyTheme(_ palette: ThemePalette) { received = palette }
    }

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "ThemeScopeRoutingTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testWindowDecidesBetweenChromeAndFullPaletteAndBothFollowThemeChanges() throws {
        let manager = ThemeManager(defaults: defaults)
        manager.selectAppearanceMode(.light)
        manager.selectTheme("catppuccin", for: .light)
        let chromeWindow = makeWindow()
        let contentWindow = makeWindow()
        defer { chromeWindow.close(); contentWindow.close() }
        manager.useChromePalette(in: chromeWindow)
        let settingsView = Probe()
        let panelView = Probe()
        chromeWindow.contentView?.addSubview(settingsView)
        contentWindow.contentView?.addSubview(panelView)

        manager.register(settingsView)
        manager.register(panelView)
        let chrome = try XCTUnwrap(settingsView.received)
        let full = try XCTUnwrap(panelView.received)
        XCTAssertTrue(chrome.isSystem)
        XCTAssertFalse(chrome.usesNativeAccent)
        XCTAssertFalse(full.isSystem)
        XCTAssertEqual(chrome.id, "catppuccin")
        XCTAssertEqual(full.id, "catppuccin")

        manager.selectTheme("github", for: .light)
        XCTAssertEqual(settingsView.received?.id, "github")
        XCTAssertEqual(settingsView.received?.isSystem, true)
        XCTAssertEqual(panelView.received?.isSystem, false)

        manager.selectTheme(ThemePalette.systemID, for: .light)
        XCTAssertEqual(settingsView.received?.usesNativeAccent, true)
        XCTAssertEqual(panelView.received?.isSystem, true)
    }

    /// Real controls register with the shared manager, so these tests switch it to a custom theme and restore it after.
    func testAppKitControlInsideChromeHostingViewReceivesChromePalette() {
        withSharedCustomTheme {
            let window = makeWindow()
            defer { window.close() }
            let hosting = ChromeHostingView(content: Color.clear)
            let control = SlidingSegmentedControl(size: .regular)
            hosting.addSubview(control)
            XCTAssertEqual(control.palette.isSystem, false, "registers in init before joining any window")

            window.contentView = hosting
            XCTAssertEqual(control.palette.isSystem, true)
            XCTAssertEqual(control.palette.usesNativeAccent, false)

            let contentWindow = makeWindow()
            defer { contentWindow.close() }
            let panelControl = SlidingSegmentedControl(size: .regular)
            contentWindow.contentView?.addSubview(panelControl)
            XCTAssertEqual(panelControl.palette.isSystem, false)
        }
    }

    func testControlCreatedBySwiftUIInsideChromeHostingViewReceivesChromePalette() throws {
        try withSharedCustomTheme {
            let window = makeWindow()
            defer { window.close() }
            let hosting = ChromeHostingView(content: SegmentedRepresentable().frame(width: 80, height: 24))
            window.contentView = hosting
            hosting.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
            hosting.layoutSubtreeIfNeeded()
            let control = try XCTUnwrap(firstSegmentedControl(in: hosting))
            XCTAssertEqual(control.palette.isSystem, true)
            XCTAssertEqual(control.palette.usesNativeAccent, false)
        }
    }

    private struct SegmentedRepresentable: NSViewRepresentable {
        func makeNSView(context: Context) -> SlidingSegmentedControl { SlidingSegmentedControl(size: .regular) }
        func updateNSView(_ control: SlidingSegmentedControl, context: Context) {}
    }

    private func firstSegmentedControl(in view: NSView) -> SlidingSegmentedControl? {
        if let control = view as? SlidingSegmentedControl { return control }
        return view.subviews.lazy.compactMap { self.firstSegmentedControl(in: $0) }.first
    }

    private func withSharedCustomTheme(_ body: () throws -> Void) rethrows {
        _ = NSApplication.shared
        let manager = ThemeManager.shared
        let keys = [AppearanceMode.storageKey, ThemeManager.lightThemeKey, ThemeManager.darkThemeKey]
        let stored = keys.map { UserDefaults.standard.object(forKey: $0) }
        let mode = manager.appearanceMode
        let light = manager.themeID(for: .light)
        defer {
            manager.selectTheme(light, for: .light)
            manager.selectAppearanceMode(mode)
            for (key, value) in zip(keys, stored) { UserDefaults.standard.set(value, forKey: key) }
        }
        manager.selectAppearanceMode(.light)
        manager.selectTheme("catppuccin", for: .light)
        try body()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }
}
