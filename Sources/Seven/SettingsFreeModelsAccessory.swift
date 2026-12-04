import AppKit
import SwiftUI

final class SettingsFreeModelsAccessory: NSTitlebarAccessoryViewController {
    struct Presentation: Equatable {
        let isVisible: Bool
        let title: String
        let palette: ThemePalette
    }

    private let host = NSHostingView(rootView: SettingsFreeModelsButton(title: "", palette: .system))

    init() {
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .right
        view = host
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(_ presentation: Presentation) {
        if presentation.isVisible {
            host.rootView = SettingsFreeModelsButton(title: presentation.title, palette: presentation.palette)
            host.frame.size.width = host.fittingSize.width
        }
        isHidden = !presentation.isVisible
    }
}

private struct SettingsFreeModelsButton: View {
    let title: String
    let palette: ThemePalette

    var body: some View {
        Button {
            NSWorkspace.shared.open(FreeModelsGuide.url(for: L10n.language))
        } label: {
            let label = Label(title, systemImage: "arrow.up.right").labelStyle(.titleAndIcon)
            if palette.isSystem {
                label
            } else {
                label.foregroundStyle(palette.swiftUI.onAccent)
            }
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(palette.swiftUI.accentFill)
        .help(title)
        .padding(.trailing, Design.Settings.pageHorizontalInset)
        .fixedSize()
    }
}
