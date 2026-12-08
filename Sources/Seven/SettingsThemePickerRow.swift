import AppKit
import SwiftUI

/// Light and dark appearances each pick from the same catalog, with swatches previewed in their respective variant.
struct SettingsThemePickerRow: View {
    /// Titles are read in `body`; observing the language re-renders the row, and through it the menu, on a switch.
    @ObservedObject private var interfaceLanguage = InterfaceLanguageState.shared
    let variant: ThemeVariant
    let manager: ThemeManager

    var body: some View {
        let title = L10n.text(variant == .light ? "theme.lightTheme" : "theme.darkTheme")
        LabeledContent {
            SettingsThemeMenu(title: title, variant: variant, selection: manager.themeID(for: variant)) {
                manager.selectTheme($0, for: variant)
            }
            .id(variant)
            .fixedSize()
        } label: {
            Text(title).font(Design.Settings.rowFont)
        }
    }
}

/// Color mode chosen from thumbnails of the translation panel in the selected light and dark themes.
/// The settings window keeps macOS surfaces, so these thumbnails are where the full theme shows.
struct SettingsAppearanceModeRow: View {
    @ObservedObject private var interfaceLanguage = InterfaceLanguageState.shared
    let manager: ThemeManager

    var body: some View {
        let title = L10n.text("colorMode")
        let light = ThemePreset.resolve(manager.themeID(for: .light), for: .light).palette(for: .light)
        let dark = ThemePreset.resolve(manager.themeID(for: .dark), for: .dark).palette(for: .dark)
        LabeledContent {
            HStack(alignment: .top, spacing: Design.Space.m) {
                ForEach(AppearanceMode.allCases) { mode in
                    AppearanceModeTile(mode: mode, title: mode.title, light: light, dark: dark,
                                       isSelected: manager.appearanceMode == mode) {
                        manager.selectAppearanceMode(mode)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
        } label: {
            Text(title).font(Design.Settings.rowFont)
        }
        .settingsSmartTarget("AXRow")
    }
}

private struct AppearanceModeTile: View {
    @Environment(\.theme) private var theme
    let mode: AppearanceMode
    /// Passed in so a language switch reaches the tile as a changed input.
    let title: String
    let light: ThemePalette
    let dark: ThemePalette
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        let ring = Design.Settings.appearanceTileRing
        Button(action: select) {
            VStack(spacing: Design.Space.xs) {
                thumbnail
                    .padding(ring + 1)
                    .overlay {
                        RoundedRectangle(cornerRadius: Design.Radius.control + ring + 1)
                            .strokeBorder(isSelected ? selectionColor : Color.clear, lineWidth: ring)
                    }
                Text(title)
                    .font(Design.Text.note.font.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? ThemeStyle.nativePrimary : ThemeStyle.nativeSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var selectionColor: Color { theme.usesNativeAccent ? .accentColor : theme.swiftUI.accentFill }

    @ViewBuilder private var thumbnail: some View {
        switch mode {
        case .light:
            ThemePanelPreview(palette: light).environment(\.colorScheme, .light)
        case .dark:
            ThemePanelPreview(palette: dark).environment(\.colorScheme, .dark)
        case .system:
            ThemePanelPreview(palette: light).environment(\.colorScheme, .light)
                .overlay {
                    ThemePanelPreview(palette: dark).environment(\.colorScheme, .dark)
                        .mask(TrailingDiagonalHalf())
                }
        }
    }
}

/// The half below the diagonal from the top-trailing corner to the bottom-leading corner.
private struct TrailingDiagonalHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// Decorative sketch of the translation panel: window surface, input card, and a result card with an accent mark.
private struct ThemePanelPreview: View {
    let palette: ThemePalette

    var body: some View {
        let colors = palette.swiftUI
        let size = Design.Settings.appearanceTileSize
        let unit = size.width / 64
        let card = RoundedRectangle(cornerRadius: 3 * unit)
        VStack(alignment: .leading, spacing: 3 * unit) {
            card.fill(colors.blockFill)
                .overlay(alignment: .leading) { line(colors.inkMuted, width: 18, unit: unit).padding(.leading, 4 * unit) }
                .frame(height: 11 * unit)
            card.fill(colors.blockFill)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 3 * unit) {
                        HStack(spacing: 3 * unit) {
                            Circle().fill(colors.accentFill).frame(width: 5 * unit, height: 5 * unit)
                            line(colors.ink, width: 22, unit: unit)
                        }
                        line(colors.inkSecondary, width: 34, unit: unit)
                    }
                    .padding(4 * unit)
                }
        }
        .padding(4 * unit)
        .frame(width: size.width, height: size.height)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: Design.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.control).strokeBorder(colors.separator))
        .accessibilityHidden(true)
    }

    private func line(_ color: Color, width: CGFloat, unit: CGFloat) -> some View {
        Capsule().fill(color).frame(width: width * unit, height: 2.5 * unit)
    }
}

struct SettingsThemeMenu: NSViewRepresentable {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let variant: ThemeVariant
    let selection: String
    let onSelect: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = Self.makeButton(variant: variant)
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.onSelect = onSelect
        button.isEnabled = isEnabled
        button.setAccessibilityLabel(title)
        // Reuse the environment palette only when it is the system theme itself; chrome palettes carry a custom accent.
        let systemPalette = theme.isSystem && theme.usesNativeAccent && theme.variant == variant
            ? theme : ThemeResolver.system(variant)
        Self.refresh(button, selection: selection, systemSwatch: systemPalette.swatch)
    }

    /// Builds the closed button and one item per catalog choice, each carrying its preset id.
    static func makeButton(variant: ThemeVariant) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.font = Design.Text.settingsRow.nsFont
        // The closed button shows its own copy of the selection so its swatch can carry menu-like spacing.
        (button.cell as? NSPopUpButtonCell)?.usesItemFromMenu = false
        for preset in ThemePreset.choices(for: variant) {
            button.addItem(withTitle: preset.title)
            button.lastItem?.representedObject = preset.id
            button.lastItem?.image = swatchImage(preset.swatch(for: variant))
        }
        return button
    }

    /// Refreshes what can change after creation: the system entry's swatch and localized title, and the selection.
    static func refresh(_ button: NSPopUpButton, selection: String, systemSwatch: ThemePalette.Swatch) {
        let systemItem = button.itemArray.first { ($0.representedObject as? String) == ThemePalette.systemID }
        systemItem?.image = swatchImage(systemSwatch)
        systemItem?.title = ThemePreset.system.title
        guard let item = selectedItem(in: button, selection: selection) else { return }
        button.select(item)
        let display = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
        display.image = buttonSwatch(item.image)
        (button.cell as? NSPopUpButtonCell)?.menuItem = display
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView button: NSPopUpButton, context: Context) -> CGSize? {
        guard let item = Self.selectedItem(in: button, selection: selection) else { return nil }
        // AppKit sizes pop-up buttons to the widest menu item by default; measure the current selection with a single-item native cell.
        let cell = NSPopUpButtonCell(textCell: item.title, pullsDown: false)
        cell.controlSize = button.controlSize
        cell.font = button.font
        cell.selectedItem?.image = Self.buttonSwatch(item.image)
        return cell.cellSize
    }

    private static func selectedItem(in button: NSPopUpButton, selection: String) -> NSMenuItem? {
        button.itemArray.first { ($0.representedObject as? String) == selection } ?? button.itemArray.first
    }

    /// The pop-up button leaves almost no gap after its image, unlike the menu's image column; pad the closed button's swatch to match.
    private static func buttonSwatch(_ swatch: NSImage?) -> NSImage? {
        guard let swatch else { return nil }
        let size = NSSize(width: swatch.size.width + Design.Settings.themeSwatchButtonGap, height: swatch.size.height)
        return NSImage(size: size, flipped: false) { _ in
            swatch.draw(in: NSRect(origin: .zero, size: swatch.size))
            return true
        }
    }

    private static func swatchImage(_ colors: ThemePalette.Swatch) -> NSImage {
        let size = NSSize(width: Design.Settings.themeSwatchWidth, height: Design.Settings.themeSwatchHeight)
        return NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                                    xRadius: Design.Radius.control, yRadius: Design.Radius.control)
            colors.surface.setFill()
            path.fill()
            colors.border.setStroke()
            path.stroke()
            let text = NSAttributedString(string: "Aa", attributes: [
                .font: Design.Text.note.nsFont, .foregroundColor: colors.accent
            ])
            let textSize = text.size()
            text.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
            return true
        }
    }

    final class Coordinator: NSObject {
        var onSelect: (String) -> Void

        init(onSelect: @escaping (String) -> Void) { self.onSelect = onSelect }

        @objc func choose(_ button: NSPopUpButton) {
            guard let id = button.selectedItem?.representedObject as? String else { return }
            onSelect(id)
        }
    }
}
