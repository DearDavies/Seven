struct ThemePreset: Identifiable {
    let id: String
    private let name: String
    let light: ThemeSeed?
    let dark: ThemeSeed?

    /// Preset names are proper nouns; only the system entry is localized, read on each access to follow the interface language.
    var title: String { id == ThemePalette.systemID ? L10n.text("theme.systemDefault") : name }

    init(id: String, title: String, light: ThemeSeed?, dark: ThemeSeed?) {
        self.id = id
        name = title
        self.light = light
        self.dark = dark
    }

    func seed(for variant: ThemeVariant) -> ThemeSeed? { variant == .light ? light : dark }

    func palette(for variant: ThemeVariant) -> ThemePalette {
        guard let seed = seed(for: variant) else { return ThemeResolver.system(variant) }
        return ThemeResolver.resolve(seed, id: id, variant: variant)
    }

    func chromePalette(for variant: ThemeVariant) -> ThemePalette {
        guard let seed = seed(for: variant) else { return ThemeResolver.system(variant) }
        return ThemeResolver.chrome(seed, id: id, variant: variant)
    }

    func swatch(for variant: ThemeVariant) -> ThemePalette.Swatch {
        guard let seed = seed(for: variant) else { return ThemeResolver.system(variant).swatch }
        return ThemePalette.Swatch(surface: seed.surface.nsColor, ink: seed.ink.nsColor, accent: seed.accent.nsColor)
    }

    static let system = ThemePreset(id: ThemePalette.systemID, title: "", light: nil, dark: nil)

    static func choices(for variant: ThemeVariant) -> [Self] {
        [system] + imported.filter { $0.seed(for: variant) != nil }
    }

    static func resolve(_ id: String?, for variant: ThemeVariant) -> Self {
        imported.first { $0.id == id && $0.seed(for: variant) != nil } ?? system
    }
}
