import Combine
import Darwin
import Foundation
import Sparkle

enum AppUpdateArchitecture: String, Equatable {
    case arm64
    case x86_64

    static var currentHost: Self {
        #if arch(arm64)
        return .arm64
        #else
        // Under Rosetta 2 on Apple Silicon, route legacy universal builds to the native arm64 feed.
        var translated: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) == 0, translated == 1 {
            return .arm64
        }
        return .x86_64
        #endif
    }

    var feedFileName: String {
        "appcast-\(rawValue).xml"
    }
}

struct AppUpdateConfiguration {
    static let repositoryURL = URL(string: "https://github.com/crismakes/Seven")!

    enum Availability: Equatable {
        case supported
        case development
        case unconfigured
    }

    let availability: Availability
    let releaseNotesURL: URL
    let feedURL: URL?

    init(bundleIdentifier: String?, isDevelopmentBuild: Bool, version: String?, feed: String?,
         publicKey: String?, architecture: AppUpdateArchitecture = .currentHost) {
        let releases = Self.repositoryURL.appendingPathComponent("releases")
        // Only the official main bundle uses Sparkle; all other builds fall back to the releases list.
        let development = isDevelopmentBuild || bundleIdentifier != AppDataPaths.bundleIdentifier
        let releaseURL: URL
        if !development, let version, version.range(of: #"^[0-9]+(\.[0-9]+){1,2}$"#, options: .regularExpression) != nil {
            releaseURL = releases.appendingPathComponent("tag").appendingPathComponent("v\(version)")
        } else {
            releaseURL = releases
        }
        releaseNotesURL = releaseURL

        if development {
            availability = .development
            feedURL = nil
        } else if let feed, let url = URL(string: feed), url.scheme == "https", url.host?.isEmpty == false,
                  let publicKey, let key = Data(base64Encoded: publicKey), key.count == 32, key.contains(where: { $0 != 0 }) {
            availability = .supported
            feedURL = Self.resolvedFeedURL(from: url, architecture: architecture)
        } else {
            availability = .unconfigured
            feedURL = nil
        }
    }

    static func resolvedFeedURL(from url: URL, architecture: AppUpdateArchitecture) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        let legacySuffix = "/appcast.xml"
        guard components.path.hasSuffix(legacySuffix) else {
            return url
        }
        components.path = String(components.path.dropLast(legacySuffix.count)) + "/\(architecture.feedFileName)"
        return components.url ?? url
    }

    static var current: Self {
        #if DEBUG || SEVEN_DEVELOPMENT
        let isDevelopmentBuild = true
        #else
        let isDevelopmentBuild = false
        #endif
        let bundle = Bundle.main
        return Self(
            bundleIdentifier: bundle.bundleIdentifier,
            isDevelopmentBuild: isDevelopmentBuild,
            version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            feed: bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
            publicKey: bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        )
    }
}

@MainActor
protocol AppUpdateBackend: AnyObject {
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var onChange: ((AppUpdateEvent) -> Void)? { get set }

    func start() throws
    func checkForUpdates()
}

enum AppUpdateEvent {
    case canCheck(Bool)
    case availableVersion(String?)
    case automaticDownloadsChanged(Bool)
}

@MainActor
final class AppUpdater: ObservableObject {
    private let defaults: UserDefaults
    private var backend: (any AppUpdateBackend)?
    private static let legacyAutomaticKey = "updates.automatic.v1"
    static let automaticDownloadsKey = "updates.automaticDownloads.v1"

    static func storedAutomaticDownloads(in defaults: UserDefaults?) -> Bool {
        (defaults?.object(forKey: automaticDownloadsKey) as? Bool)
            ?? (defaults?.object(forKey: legacyAutomaticKey) as? Bool) ?? false
    }

    @Published private(set) var availability: AppUpdateConfiguration.Availability
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var availableVersion: String?
    @Published var automaticDownloadsEnabled: Bool {
        didSet {
            guard automaticDownloadsEnabled != oldValue else { return }
            defaults.set(automaticDownloadsEnabled, forKey: Self.automaticDownloadsKey)
            syncAutomaticDownloads()
        }
    }
    let releaseNotesURL: URL

    var showsUpdateShortcut: Bool { availability == .supported && availableVersion != nil }
    var isChecking: Bool { availability == .supported && !canCheckForUpdates }

    init(defaults: UserDefaults, configuration: AppUpdateConfiguration, makeBackend: () -> any AppUpdateBackend) {
        self.defaults = defaults
        availability = configuration.availability
        releaseNotesURL = configuration.releaseNotesURL
        let downloads = Self.storedAutomaticDownloads(in: defaults)
        automaticDownloadsEnabled = downloads
        if defaults.object(forKey: Self.automaticDownloadsKey) as? Bool == nil,
           defaults.object(forKey: Self.legacyAutomaticKey) is Bool {
            defaults.set(downloads, forKey: Self.automaticDownloadsKey)
        }

        guard configuration.availability == .supported else { return }
        let backend = makeBackend()
        self.backend = backend
        if !backend.automaticallyChecksForUpdates {
            backend.automaticallyChecksForUpdates = true
        }
        syncAutomaticDownloads()
        do {
            try backend.start()
        } catch {
            self.backend = nil
            availability = .unconfigured
            return
        }
        canCheckForUpdates = backend.canCheckForUpdates
        backend.onChange = { [weak self] event in self?.receive(event) }
    }

    static func makeForCurrentApp(defaults: UserDefaults) -> AppUpdater {
        let configuration = AppUpdateConfiguration.current
        return AppUpdater(defaults: defaults, configuration: configuration) {
            SparkleUpdateBackend(feedURL: configuration.feedURL)
        }
    }

    func checkForUpdates() {
        guard let backend, backend.canCheckForUpdates else { return }
        backend.checkForUpdates()
        canCheckForUpdates = backend.canCheckForUpdates
    }

    func installAvailableUpdate() {
        guard showsUpdateShortcut else { return }
        checkForUpdates()
    }

    private func receive(_ event: AppUpdateEvent) {
        switch event {
        case .canCheck(let allowed):
            canCheckForUpdates = allowed
        case .availableVersion(let version):
            availableVersion = version
        case .automaticDownloadsChanged(let enabled):
            if enabled != automaticDownloadsEnabled { automaticDownloadsEnabled = enabled }
        }
    }

    private func syncAutomaticDownloads() {
        guard let backend, backend.automaticallyDownloadsUpdates != automaticDownloadsEnabled else { return }
        backend.automaticallyDownloadsUpdates = automaticDownloadsEnabled
    }
}

@MainActor
private final class SparkleUpdateBackend: NSObject, AppUpdateBackend, SPUUpdaterDelegate {
    private let feedURL: URL?
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
    )
    private var checkObservation: NSKeyValueObservation?
    private var downloadsObservation: NSKeyValueObservation?
    var onChange: ((AppUpdateEvent) -> Void)?

    init(feedURL: URL?) {
        self.feedURL = feedURL
        super.init()
    }

    var canCheckForUpdates: Bool { controller.updater.canCheckForUpdates }
    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }
    var automaticallyDownloadsUpdates: Bool {
        get { controller.updater.automaticallyDownloadsUpdates }
        set { controller.updater.automaticallyDownloadsUpdates = newValue }
    }

    func start() throws {
        // Start the underlying updater directly so configuration errors surface in the About pane status banner.
        try controller.updater.start()
        checkObservation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.onChange?(.canCheck(self.canCheckForUpdates))
            }
        }
        downloadsObservation = controller.updater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.onChange?(.automaticDownloadsChanged(self.automaticallyDownloadsUpdates))
            }
        }
    }

    func checkForUpdates() {
        // Sparkle resumes an already-downloaded update or brings an existing install prompt to the front.
        controller.updater.checkForUpdates()
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        feedURL?.absoluteString
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        onChange?(.availableVersion(item.isInformationOnlyUpdate ? nil : item.displayVersionString))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        onChange?(.availableVersion(nil))
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip { onChange?(.availableVersion(nil)) }
    }
}
