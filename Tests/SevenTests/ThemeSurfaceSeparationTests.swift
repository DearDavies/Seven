import XCTest
@testable import Seven

/// Stacked surfaces of every built-in theme must stay visually distinct.
final class ThemeSurfaceSeparationTests: XCTestCase {
    private typealias Separation = ThemeResolver.Separation

    func testCardsFieldsAndSegmentTracksSeparateFromTheirBackgrounds() throws {
        for preset in ThemePreset.imported {
            for variant in ThemeVariant.allCases {
                guard let seed = preset.seed(for: variant) else { continue }
                let palette = preset.palette(for: variant)
                let label = "\(preset.id) \(variant.rawValue)"
                let surface = try lightness(palette.surface)
                let block = try lightness(palette.blockFill)
                let towardInk: Double = seed.ink.lightness > seed.surface.lightness ? 1 : -1
                let panelMinimum = variant == .dark ? Separation.darkPanel : Separation.lightPanel

                XCTAssertGreaterThanOrEqual((block - surface) * towardInk, panelMinimum - 0.01,
                                            "\(label): cards blend into the window background")
                XCTAssertGreaterThanOrEqual(try lightness(palette.surfaceInset) - block, Separation.field - 0.01,
                                            "\(label): text fields blend into cards")
                if variant == .light {
                    XCTAssertGreaterThanOrEqual(block - (try lightness(palette.segmentFill)), Separation.field - 0.01,
                                                "\(label): segment track blends into cards")
                }
            }
        }
    }

    func testAccentStateColorsStandOutOnEverySurface() throws {
        for preset in ThemePreset.imported {
            for variant in ThemeVariant.allCases where preset.seed(for: variant) != nil {
                let palette = preset.palette(for: variant)
                let surfaces = try [palette.surface, palette.blockFill, palette.surfaceRaised, palette.surfaceInset]
                    .map { try XCTUnwrap(ThemeColor(nsColor: $0)) }
                for (role, color) in [("accent fill", palette.accentFill), ("switch", palette.switchFill),
                                      ("focus", palette.focusStroke)] {
                    let fill = try XCTUnwrap(ThemeColor(nsColor: color))
                    let weakest = surfaces.map { fill.contrast(against: $0) }.min() ?? 0
                    XCTAssertGreaterThanOrEqual(weakest, 2.99, "\(preset.id) \(variant.rawValue): \(role) fades into a surface")
                }
            }
        }
    }

    func testChromePaletteKeepsSystemSurfacesAndCarriesTheThemeAccent() throws {
        for preset in ThemePreset.imported {
            for variant in ThemeVariant.allCases where preset.seed(for: variant) != nil {
                let chrome = preset.chromePalette(for: variant)
                let label = "\(preset.id) \(variant.rawValue)"
                XCTAssertTrue(chrome.isSystem, "\(label): chrome surfaces must stay native")
                XCTAssertFalse(chrome.usesNativeAccent, "\(label): chrome must carry the theme accent")
                XCTAssertEqual(chrome.surface, NSColor.windowBackgroundColor, label)
                let appearance = NSAppearance(named: variant == .dark ? .darkAqua : .aqua)
                try appearance.map { appearance in
                    var window: ThemeColor?
                    appearance.performAsCurrentDrawingAppearance { window = ThemeColor(nsColor: .windowBackgroundColor) }
                    let background = try XCTUnwrap(window).withOpacity(1)
                    let fill = try XCTUnwrap(ThemeColor(nsColor: chrome.switchFill))
                    let link = try XCTUnwrap(ThemeColor(nsColor: chrome.link))
                    XCTAssertGreaterThanOrEqual(fill.contrast(against: background), 2.99, "\(label): switch on window")
                    XCTAssertGreaterThanOrEqual(link.contrast(against: background), 4.49, "\(label): link on window")
                }
            }
        }
        let system = ThemePreset.system.chromePalette(for: .light)
        XCTAssertTrue(system.isSystem)
        XCTAssertTrue(system.usesNativeAccent)
    }

    func testCheckMarksOnTheSwitchFillStayVisibleAndPreferWhite() throws {
        for preset in ThemePreset.imported {
            for variant in ThemeVariant.allCases where preset.seed(for: variant) != nil {
                for palette in [preset.palette(for: variant), preset.chromePalette(for: variant)] {
                    let fill = try XCTUnwrap(ThemeColor(nsColor: palette.switchFill))
                    let glyph = try XCTUnwrap(ThemeColor(nsColor: palette.onAccentGlyph))
                    let white: ThemeColor = 0xFFFFFF
                    let label = "\(preset.id) \(variant.rawValue)"
                    XCTAssertGreaterThanOrEqual(glyph.contrast(against: fill), 3, "\(label): check mark fades")
                    if white.contrast(against: fill) >= 3 { XCTAssertEqual(glyph, white, "\(label): check mark should be white") }
                }
            }
        }
    }

    func testSeparatedKeepsColorsThatAlreadyStandApart() {
        let surface: ThemeColor = 0xFFFFFF
        let card: ThemeColor = 0xE0E0E0
        XCTAssertEqual(ThemeResolver.separated(card, from: surface, toward: 0x000000, minimum: 4.5), card)
    }

    func testSeparatedMovesColorsOnTheWrongSideTowardTarget() {
        let surface: ThemeColor = 0xEFF1F5
        let lighterCard: ThemeColor = 0xF2F4F7
        let resolved = ThemeResolver.separated(lighterCard, from: surface, toward: 0x4C4F69, minimum: 4.5)
        XCTAssertEqual(surface.lightness - resolved.lightness, 4.5, accuracy: 0.05)
    }

    private func lightness(_ color: NSColor) throws -> Double {
        try XCTUnwrap(ThemeColor(nsColor: color)).lightness
    }
}
