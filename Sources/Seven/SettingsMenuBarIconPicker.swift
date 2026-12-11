import AppKit
import SwiftUI

/// Keeps accessibility names separate from the image-only titles shown by the native popup.
struct SettingsMenuBarIconPicker: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    @Binding var selection: MenuBarIcon

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        for icon in MenuBarIcon.allCases {
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            item.image = icon.image
            item.representedObject = icon
            // Adding directly to the menu allows each choice to have the same empty title.
            button.menu?.addItem(item)
        }
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        button.isEnabled = isEnabled
        for item in button.itemArray {
            guard let icon = item.representedObject as? MenuBarIcon else { continue }
            item.setAccessibilityLabel(icon.title)
            if icon == selection { button.select(item) }
        }
        button.setAccessibilityLabel(title)
        button.setAccessibilityValue(selection.title)
    }

    final class Coordinator: NSObject {
        var selection: Binding<MenuBarIcon>

        init(selection: Binding<MenuBarIcon>) {
            self.selection = selection
        }

        @objc func choose(_ button: NSPopUpButton) {
            guard let icon = button.selectedItem?.representedObject as? MenuBarIcon else { return }
            selection.wrappedValue = icon
        }
    }
}
