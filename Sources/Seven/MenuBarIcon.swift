import AppKit

enum MenuBarIcon: String, CaseIterable, Identifiable {
    case standard
    case logo1
    case logo2
    case logo4
    case logo5
    case logo6

    static let storageKey = "menuBarIcon.v1"

    var id: Self { self }

    var title: String {
        switch self {
        case .standard: return L10n.text("menuBarIcon.default")
        case .logo1: return L10n.format("menuBarIcon.numbered", "1")
        case .logo2: return L10n.format("menuBarIcon.numbered", "2")
        case .logo4: return L10n.format("menuBarIcon.numbered", "4")
        case .logo5: return L10n.format("menuBarIcon.numbered", "5")
        case .logo6: return L10n.format("menuBarIcon.numbered", "6")
        }
    }

    private var assetName: NSImage.Name {
        switch self {
        case .standard: return "SevenMenu"
        case .logo1: return "SevenMenuLogo1"
        case .logo2: return "SevenMenuLogo2"
        case .logo4: return "SevenMenuLogo4"
        case .logo5: return "SevenMenuLogo5"
        case .logo6: return "SevenMenuLogo6"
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
