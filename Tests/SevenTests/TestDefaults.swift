import Foundation
import XCTest

extension XCTestCase {
    func isolatedDefaults(suiteName: String = "SevenTests." + UUID().uuidString) -> UserDefaults? {
        guard let defaults = UserDefaults(suiteName: suiteName) else { return nil }
        addTeardownBlock { Self.discardDefaults(defaults, suiteName: suiteName) }
        return defaults
    }

    /// Emptying a suite leaves its file in the user's preferences, one more for every run, so the file goes too.
    static func discardDefaults(_ defaults: UserDefaults, suiteName: String) {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: preferencesFile(suiteName))
    }

    static func preferencesFile(_ suiteName: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Preferences/\(suiteName).plist")
    }
}
