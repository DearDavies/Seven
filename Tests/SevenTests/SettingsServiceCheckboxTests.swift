import AppKit
import SwiftUI
import XCTest
@testable import Seven

@MainActor
final class SettingsServiceCheckboxTests: XCTestCase {
    func testServiceCheckboxUsesThemeTintInInactiveWindowAndTracksToggle() throws {
        _ = NSApplication.shared
        let theme = ThemePreset.resolve("catppuccin", for: .light).palette(for: .light)
        var toggled: [Bool] = []
        let host = NSHostingView(rootView: SettingsSecondaryList(
            items: [
                SettingsSecondaryItem(id: "service", title: "Service", enabled: true),
                SettingsSecondaryItem(id: "built-in", title: "Built-in service", enabled: true, allowsToggle: false)
            ],
            selection: .constant("service"),
            toggle: { _, enabled in toggled.append(enabled) }
        )
        .environment(\.theme, theme))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 140),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isKeyWindow)

        let table = try XCTUnwrap(screenshotDescendants(of: host).compactMap { $0 as? NSTableView }.first)
        let active = try checkbox(in: table, row: 0)
        let locked = try checkbox(in: table, row: 1)
        let swatch = try bitmap(size: NSSize(width: 1, height: 1)) { rect in
            theme.switchFill.setFill()
            rect.fill()
        }
        let fill = try XCTUnwrap(swatch.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))

        XCTAssertTrue(usesTint(fill, in: try drawnColors(of: active)))
        let lockedColors = try drawnColors(of: locked)
        XCTAssertFalse(usesTint(fill, in: lockedColors))
        XCTAssertTrue(usesDimmedTint(fill, in: lockedColors), "Locked services dim the theme fill")
        active.performClick(nil)
        XCTAssertEqual(toggled, [false])
        let uncheckedColors = try drawnColors(of: active)
        XCTAssertFalse(uncheckedColors.isEmpty)
        XCTAssertFalse(usesTint(fill, in: uncheckedColors))
        active.performClick(nil)
        XCTAssertEqual(toggled, [false, true])
        XCTAssertTrue(usesTint(fill, in: try drawnColors(of: active)))
        locked.performClick(nil)
        XCTAssertEqual(toggled, [false, true])
    }

    private func checkbox(in table: NSTableView, row: Int) throws -> NSButton {
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))
        cell.layoutSubtreeIfNeeded()
        return try XCTUnwrap(cell.subviews.compactMap { $0 as? NSButton }.first)
    }

    private func drawnColors(of button: NSButton) throws -> [NSColor] {
        let bitmap = try bitmap(size: button.bounds.size, flipped: button.isFlipped) { button.draw($0) }
        return (0..<bitmap.pixelsHigh).flatMap { y in
            (0..<bitmap.pixelsWide).compactMap { x in
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      pixel.alphaComponent > 0.04 else { return nil }
                return pixel
            }
        }
    }

    private func bitmap(size: NSSize, flipped: Bool = false, draw: @escaping (NSRect) -> Void) throws -> NSBitmapImageRep {
        let image = NSImage(size: size, flipped: flipped) { rect in
            draw(rect)
            return true
        }
        return try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
    }

    private func usesDimmedTint(_ tint: NSColor, in colors: [NSColor]) -> Bool {
        colors.contains { pixel in
            abs(pixel.alphaComponent - Design.Opacity.disabled) < 0.08
                && abs(pixel.redComponent - tint.redComponent) < 0.05
                && abs(pixel.greenComponent - tint.greenComponent) < 0.05
                && abs(pixel.blueComponent - tint.blueComponent) < 0.05
        }
    }

    private func usesTint(_ tint: NSColor, in colors: [NSColor]) -> Bool {
        colors.contains { pixel in
            pixel.alphaComponent > 0.9 && abs(pixel.redComponent - tint.redComponent) < 0.03
                && abs(pixel.greenComponent - tint.greenComponent) < 0.03
                && abs(pixel.blueComponent - tint.blueComponent) < 0.03
        }
    }
}
