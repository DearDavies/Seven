import AppKit

/// Password managers, which lists of apps Seven leaves alone include until the user removes them. A removal is kept by
/// identifier, so a password manager installed later still joins the list, and one the user took out never comes back.
enum SensitiveApplications {
    /// Lowercased, since bundle identifiers compare without case.
    static let bundleIDs: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.agilebits.onepassword-osx",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.lastpass.lastpassmacdesktop",
        "com.dashlane.dashlanephonefinal", "in.sinew.enpass-desktop", "com.apple.passwords",
        "com.apple.keychainaccess", "com.siber.roboform.mac", "com.nordpass.macos.nordpass",
        "me.proton.pass.electron"
    ]

    static func contains(_ bundleID: String?) -> Bool {
        bundleID.map { bundleIDs.contains(key($0)) } ?? false
    }

    static func key(_ bundleID: String) -> String { bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// The password managers on this Mac, under their own identifiers.
    static func installed() -> Set<String> {
        Set(bundleIDs.compactMap { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).flatMap { Bundle(url: $0)?.bundleIdentifier }
        })
    }

    /// What a list shows: the apps the user added, then the password managers here that they have not taken out.
    static func listed(_ chosen: Set<String>, allowed: Set<String>, installed: Set<String> = installed()) -> Set<String> {
        let chosenKeys = Set(chosen.map(key))
        return chosen.union(installed.filter { !allowed.contains(key($0)) && !chosenKeys.contains(key($0)) })
    }

    static func excludes(_ bundleID: String?, chosen: Set<String>, allowed: Set<String>) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        let id = key(bundleID)
        return chosen.contains { key($0) == id } || bundleIDs.contains(id) && !allowed.contains(id)
    }
}
