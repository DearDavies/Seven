enum ThemeResolver {
    static func system(_ variant: ThemeVariant, colorRevision: UInt64 = 0) -> ThemePalette {
        ThemePalette(id: ThemePalette.systemID, variant: variant, colors: [:], systemColorRevision: colorRevision)
    }

    static func resolve(_ seed: ThemeSeed, id: String, variant: ThemeVariant) -> ThemePalette {
        let surface = seed.surface
        let contrast = min(max(seed.contrast / 100, 0), 1)
        let accent = seed.tokens[.accent] ?? seed.accent
        // Cards step toward the ink tone so they read as a separate layer on the window background.
        let block = separated(seed.tokens[.blockFill] ?? surface.mixed(with: seed.ink, fraction: 0.02 + contrast * 0.04),
                              from: surface, toward: seed.ink,
                              minimum: variant == .dark ? Separation.darkPanel : Separation.lightPanel)
        let raised = seed.tokens[.surfaceRaised] ?? surface.mixed(with: seed.ink, fraction: 0.04 + contrast * 0.1)
        // Text fields stay lighter than the cards that hold them in both appearances.
        let inset = separated(seed.tokens[.surfaceInset] ?? surface.mixed(with: seed.ink, fraction: 0.03 + contrast * 0.06),
                              from: block, toward: 0xFFFFFF, minimum: Separation.field)
        // Both appearances use a recessed dark track and a lighter thumb, adapted to card and toolbar backgrounds.
        let segmentTrack = variant == .dark
            ? surface.mixed(with: 0x000000, fraction: 0.24)
            : separated(surface.mixed(with: seed.ink, fraction: 0.10), from: block, toward: seed.ink,
                        minimum: Separation.field)
        let segmentThumb = variant == .dark
            ? raised.mixed(with: seed.ink, fraction: 0.12)
            : raised.mixed(with: 0xFFFFFF, fraction: 0.35)
        let backgrounds = [surface, block, raised, inset]
        let ink = readable(seed.ink, on: backgrounds + [segmentThumb], minimum: 4.5)
        let secondary = readable(seed.tokens[.inkSecondary] ?? ink.withOpacity(0.58 + contrast * 0.2),
                                 on: backgrounds + [segmentTrack], minimum: 4.5)
        let muted = readable(seed.tokens[.inkMuted] ?? ink.withOpacity(0.48), on: backgrounds, minimum: 3)
        let roles = accentRoles(seed, variant: variant, on: backgrounds)
        // Secondary button hover background also serves as the default sidebar selection background.
        let controlHoverFill = seed.tokens[.controlHoverFill] ?? ink.withOpacity(0.07)
        let link = roles.link
        let warning = readable(seed.semantic[.warning] ?? (variant == .dark ? 0xEBAF63 : 0x995108),
                               on: backgrounds, minimum: 4.5)
        let error = readable(seed.semantic[.error] ?? (variant == .dark ? 0xFF807C : 0xB2272D),
                             on: backgrounds, minimum: 4.5)
        let favorite = readable(seed.semantic[.favorite] ?? (variant == .dark ? 0xF2CA67 : 0x906200),
                                on: backgrounds, minimum: 3)
        let hudBackground = raised.mixed(with: accent, fraction: 0.04)
        let colors: [ThemeToken: ThemeColor] = [
            .surface: surface, .surfaceRaised: raised, .surfaceInset: inset, .blockFill: block,
            .alternateFill: seed.tokens[.alternateFill] ?? ink.withOpacity(0.035),
            .ink: ink, .inkSecondary: secondary, .inkMuted: muted, .placeholder: muted,
            .accent: accent, .accentFill: roles.fill, .accentInk: link, .onAccent: roles.onFill, .link: link,
            .separator: seed.tokens[.separator] ?? ink.withOpacity(0.12),
            .segmentFill: segmentTrack, .segmentSelectedFill: segmentThumb,
            .focusStroke: roles.focus,
            .controlHoverFill: controlHoverFill,
            .sidebarSelectionFill: controlHoverFill,
            .controlPressedFill: seed.tokens[.controlPressedFill] ?? ink.withOpacity(0.11),
            .selectionFill: roles.selection, .switchFill: roles.switchFill,
            .favorite: favorite, .warning: warning, .error: error, .captureAccent: accent,
            .hudBackground: hudBackground, .hudText: readable(ink, on: [hudBackground], minimum: 4.5),
            .hudSecondary: readable(secondary, on: [hudBackground], minimum: 4.5),
            .hudBorder: hudBackground.mixed(with: ink, fraction: 0.16),
            .hudHighlight: readable(link, on: [hudBackground], minimum: 4.5)
        ]
        let resolved = colors.merging(seed.overrides) { _, override in override }
        return ThemePalette(id: id, variant: variant, colors: resolved.mapValues(\.nsColor))
    }

    /// Settings, onboarding, and permission guides keep macOS surfaces and only carry the theme's accent.
    static func chrome(_ seed: ThemeSeed, id: String, variant: ThemeVariant) -> ThemePalette {
        let backgrounds = systemBackgrounds(variant)
        let roles = accentRoles(seed, variant: variant, on: backgrounds)
        let colors: [ThemeToken: ThemeColor] = [
            .accent: readable(seed.tokens[.accent] ?? seed.accent, on: backgrounds, minimum: 3),
            .accentFill: roles.fill, .onAccent: roles.onFill, .switchFill: roles.switchFill,
            .accentInk: roles.link, .link: roles.link, .focusStroke: roles.focus, .selectionFill: roles.selection
        ]
        return ThemePalette(id: id, variant: variant, colors: colors.mapValues(\.nsColor), nativeSurfaces: true)
    }

    private struct AccentRoles {
        let fill, onFill, switchFill, link, focus, selection: ThemeColor
    }

    /// Accent fills, switches, and focus rings mark state, so they keep at least 3:1 against every surface they sit on.
    private static func accentRoles(_ seed: ThemeSeed, variant: ThemeVariant, on backgrounds: [ThemeColor]) -> AccentRoles {
        let accent = seed.tokens[.accent] ?? seed.accent
        let fill = readable(seed.tokens[.accentFill] ?? accent, on: backgrounds, minimum: 3)
        let link = readable(seed.tokens[.accentInk] ?? accent, on: backgrounds, minimum: 4.5)
        let preferredOnFill = seed.tokens[.onAccent] ?? (variant == .dark ? 0x000000 : 0xFFFFFF)
        return AccentRoles(
            fill: fill,
            onFill: readable(preferredOnFill, on: [fill], minimum: 4.5),
            switchFill: readable(seed.tokens[.switchFill] ?? fill, on: backgrounds, minimum: 3),
            link: link,
            focus: readable(seed.tokens[.focusStroke] ?? link, on: backgrounds, minimum: 3),
            selection: seed.tokens[.selectionFill] ?? accent.withOpacity(0.25))
    }

    /// Opaque sRGB samples of the macOS window, control, and card backgrounds for one appearance.
    private static func systemBackgrounds(_ variant: ThemeVariant) -> [ThemeColor] {
        let appearance = (variant == .dark ? AppearanceMode.dark : AppearanceMode.light).appearance
        var samples: [ThemeColor] = []
        appearance?.performAsCurrentDrawingAppearance {
            let window = ThemeColor(nsColor: .windowBackgroundColor)?.withOpacity(1)
            let control = ThemeColor(nsColor: .controlBackgroundColor)?.withOpacity(1)
            let card = window.flatMap { base in ThemeColor(nsColor: .tertiarySystemFill)?.over(base) }
            samples = [window, control, card].compactMap { $0 }
        }
        return samples.isEmpty ? (variant == .dark ? [0x1E1E1E, 0x2D2D2D] : [0xFFFFFF, 0xECECEC]) : samples
    }

    /// Minimum CIE L* steps between stacked surfaces.
    enum Separation {
        static let lightPanel = 4.5
        static let darkPanel = 3.0
        static let field = 2.5
    }

    /// Keeps `color` when it already sits `minimum` L* steps past `reference` on the `target` side.
    /// Otherwise mixes toward `target` within the same hue family until it does,
    /// starting from `reference` when `color` lies on the opposite side.
    static func separated(_ color: ThemeColor, from reference: ThemeColor, toward target: ThemeColor,
                          minimum: Double) -> ThemeColor {
        let direction: Double = target.lightness >= reference.lightness ? 1 : -1
        func step(_ candidate: ThemeColor) -> Double { (candidate.lightness - reference.lightness) * direction }
        guard step(color) < minimum else { return color }
        let base = step(color) > 0 ? color : reference
        guard step(target) >= minimum else { return target }
        var lower = 0.0
        var upper = 1.0
        for _ in 0..<18 {
            let fraction = (lower + upper) / 2
            if step(base.mixed(with: target, fraction: fraction)) >= minimum { upper = fraction }
            else { lower = fraction }
        }
        return base.mixed(with: target, fraction: upper)
    }

    /// Preserves the base color, mixing in only enough black or white when needed to keep text legible across solid surfaces.
    private static func readable(_ original: ThemeColor, on backgrounds: [ThemeColor], minimum: Double) -> ThemeColor {
        func contrast(_ color: ThemeColor) -> Double {
            backgrounds.map { color.contrast(against: $0) }.min() ?? minimum
        }
        guard contrast(original) < minimum else { return original }
        let black: ThemeColor = 0x000000
        let white: ThemeColor = 0xFFFFFF
        let target = contrast(black) > contrast(white) ? black : white
        var lower = 0.0
        var upper = 1.0
        for _ in 0..<18 {
            let fraction = (lower + upper) / 2
            if contrast(original.mixed(with: target, fraction: fraction)) >= minimum { upper = fraction }
            else { lower = fraction }
        }
        return original.mixed(with: target, fraction: upper)
    }
}
