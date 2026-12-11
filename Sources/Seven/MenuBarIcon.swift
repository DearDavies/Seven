import AppKit

enum MenuBarIcon: String, CaseIterable, Identifiable {
    case standard
    case logo1
    case logo2
    case logo3

    static let storageKey = "menuBarIcon.v1"

    var id: Self { self }

    var title: String {
        switch self {
        case .standard: return L10n.text("menuBarIcon.default")
        case .logo1: return L10n.format("menuBarIcon.numbered", "1")
        case .logo2: return L10n.format("menuBarIcon.numbered", "2")
        case .logo3: return L10n.format("menuBarIcon.numbered", "3")
        }
    }

    private var assetName: NSImage.Name {
        switch self {
        case .standard: return "SevenMenu"
        case .logo1: return "SevenMenuLogo1"
        case .logo2: return "SevenMenuLogo2"
        case .logo3: return "SevenMenuLogo3"
        }
    }

    @MainActor var image: NSImage? {
        let image = NSImage(named: assetName)
            ?? NSImage(named: MenuBarIcon.standard.assetName)
            ?? NSImage(systemSymbolName: "character.bubble", accessibilityDescription: "Seven")
        image?.isTemplate = true
        return image
    }
}
