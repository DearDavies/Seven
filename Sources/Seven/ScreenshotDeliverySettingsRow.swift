import AppKit
import SwiftUI

enum ScreenshotDeliverySuggestions {
    private static let hiddenByDefault: Set<String> = [
        "com.apple.ActivityMonitor",
        "com.apple.AppStore",
        "com.apple.Console",
        "com.apple.Dictionary",
        "com.apple.DiskUtility",
        "com.apple.Preview",
        "com.apple.SystemProfiler",
        "com.apple.audio.AudioMIDISetup",
        "com.apple.calculator",
        "com.apple.clock",
        "com.apple.finder",
        "com.apple.iCal",
        "com.apple.stocks",
        "com.apple.systempreferences",
        "com.apple.weather",
    ]

    static func includes(_ bundleID: String, allowed: Set<String>) -> Bool {
        !allowed.contains(bundleID) && !hiddenByDefault.contains(bundleID)
    }
}

struct ScreenshotDeliveryIntroduction: View {
    @Environment(\.theme) private var theme
    private static let guide = URL(string: "https://appseven.top/features/#quick-paste")!

    private var introduction: AttributedString {
        var text = AttributedString(L10n.text("capture.deliver.explanation") + " ")
        var link = AttributedString(L10n.text("capture.deliver.learnMore"))
        link.link = Self.guide
        text.append(link)
        return text
    }

    var body: some View {
        HStack(alignment: .top, spacing: Design.Space.m) {
            SettingsSection.delivery.sidebarIcon
                .scaleEffect(Design.Icon.cardActionSize / Design.Settings.sidebarIconSize)
                .frame(width: Design.Icon.cardActionSize, height: Design.Icon.cardActionSize)
                .padding(.top, Design.Settings.deliveryIconTopInset)
            VStack(alignment: .leading, spacing: Design.Space.xxs) {
                Text(L10n.text("capture.deliver.group")).font(Design.Settings.rowFont)
                Text(introduction)
                    .font(Design.Text.note.font)
                    .foregroundStyle(ThemeStyle.inkSecondary)
                    .tint(theme.usesNativeAccent ? nil : theme.swiftUI.link)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@MainActor
struct ScreenshotDeliverySettingsRow: View {
    let preferences: ScreenshotDeliveryPreferences

    var body: some View {
        SettingsApplicationList(
            bundleIDs: preferences.allowedBundleIDs,
            title: L10n.text("capture.deliver.setting"),
            explanation: L10n.text("capture.deliver.pickerExplanation"),
            emptyMessage: L10n.text("capture.deliver.empty"),
            suggests: { ScreenshotDeliverySuggestions.includes($0, allowed: preferences.allowedBundleIDs) },
            add: { if preferences.isEnabled { preferences.allow($0) } },
            remove: { preferences.setAllowed(false, bundleID: $0) }
        )
        .disabled(!preferences.isEnabled)
    }
}
