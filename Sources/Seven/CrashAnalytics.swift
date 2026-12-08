import Combine
import Foundation
import Sentry

struct CrashAnalyticsConfiguration: Equatable {
    static let infoPlistDSNKey = "SevenSentryDSN"

    enum Availability: Equatable {
        case supported
        case development
        case unconfigured
    }

    let availability: Availability
    let dsn: String?
    let releaseName: String?
    let environment: String

    init(
        bundleIdentifier: String?,
        isDevelopmentBuild: Bool,
        version: String?,
        build: String?,
        dsn: String?
    ) {
        let development = isDevelopmentBuild || bundleIdentifier != AppDataPaths.bundleIdentifier
        if let bundleIdentifier, !bundleIdentifier.isEmpty, let version, !version.isEmpty {
            if let build, !build.isEmpty {
                releaseName = "\(bundleIdentifier)@\(version)+\(build)"
            } else {
                releaseName = "\(bundleIdentifier)@\(version)"
            }
        } else {
            releaseName = nil
        }
        environment = development ? "development" : "production"

        if development {
            availability = .development
            self.dsn = nil
        } else if let trimmed = dsn?.trimmingCharacters(in: .whitespacesAndNewlines),
                  Self.isValidSentryDSN(trimmed) {
            availability = .supported
            self.dsn = trimmed
        } else {
            availability = .unconfigured
            self.dsn = nil
        }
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
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
            dsn: bundle.object(forInfoDictionaryKey: Self.infoPlistDSNKey) as? String
        )
    }

    static func isValidSentryDSN(_ value: String) -> Bool {
        guard let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              let user = url.user, !user.isEmpty else {
            return false
        }
        let segments = url.pathComponents.filter { $0 != "/" }
        guard let projectID = segments.last,
              !projectID.isEmpty,
              projectID.allSatisfy(\.isASCII),
              projectID.allSatisfy(\.isNumber) else {
            return false
        }
        return true
    }
}

enum CrashAnalyticsPrivacy {
    private static let userPathRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"/(?:private/)?Users/[^/\s:,;)\]"']+"#,
        options: []
    )

    static func sanitizeString(_ value: String) -> String {
        guard let regex = userPathRegex, !value.isEmpty else { return value }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.stringByReplacingMatches(in: value, options: [], range: range, withTemplate: "/Users/<redacted>")
    }

    static func sanitizeEvent(_ event: Event) -> Event {
        event.user = nil
        event.request = nil
        event.breadcrumbs = nil
        event.serverName = nil
        event.extra = nil

        if let message = event.message {
            let sanitized = SentryMessage(formatted: sanitizeString(message.formatted))
            if let raw = message.message {
                sanitized.message = sanitizeString(raw)
            }
            if let params = message.params {
                sanitized.params = params.map(sanitizeString)
            }
            event.message = sanitized
        }

        if let exceptions = event.exceptions {
            for exception in exceptions {
                if let value = exception.value {
                    exception.value = sanitizeString(value)
                }
                sanitizeStacktrace(exception.stacktrace)
            }
        }

        if let threads = event.threads {
            for thread in threads {
                sanitizeStacktrace(thread.stacktrace)
            }
        }

        sanitizeStacktrace(event.stacktrace)

        if let debugMeta = event.debugMeta {
            for image in debugMeta {
                if let codeFile = image.codeFile {
                    image.codeFile = sanitizeString(codeFile)
                }
            }
        }

        return event
    }

    private static func sanitizeStacktrace(_ stacktrace: SentryStacktrace?) {
        guard let frames = stacktrace?.frames else { return }
        for frame in frames {
            if let fileName = frame.fileName {
                frame.fileName = sanitizeString(fileName)
            }
            if let package = frame.package {
                frame.package = sanitizeString(package)
            }
        }
    }
}

@MainActor
protocol CrashAnalyticsBackend: AnyObject {
    func start(configuration: CrashAnalyticsConfiguration)
    func stop()
    func rolloverDailySession()
}

@MainActor
final class CrashAnalyticsController: ObservableObject {
    static let enabledKey = "diagnostics.crashReportingEnabled.v1"
    static let lastActiveDayKey = "diagnostics.lastActiveDay.v1"

    private let defaults: UserDefaults
    private let configuration: CrashAnalyticsConfiguration
    private let makeBackend: () -> any CrashAnalyticsBackend
    private let calendar: Calendar
    private let now: () -> Date
    private var backend: (any CrashAnalyticsBackend)?
    private var sessionDay: String?

    var availability: CrashAnalyticsConfiguration.Availability { configuration.availability }
    private(set) var isRunning = false

    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled {
                startIfEligible()
            } else {
                stopIfRunning()
            }
        }
    }

    init(
        defaults: UserDefaults,
        configuration: CrashAnalyticsConfiguration,
        calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init,
        makeBackend: @escaping () -> any CrashAnalyticsBackend
    ) {
        self.defaults = defaults
        self.configuration = configuration
        self.calendar = calendar
        self.now = now
        self.makeBackend = makeBackend
        self.isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    static func makeForCurrentApp(defaults: UserDefaults) -> CrashAnalyticsController {
        CrashAnalyticsController(defaults: defaults, configuration: .current) {
            SentryCrashAnalyticsBackend()
        }
    }

    func startIfEligible() {
        guard configuration.availability == .supported, isEnabled, !isRunning else { return }
        let backend = self.backend ?? makeBackend()
        self.backend = backend
        backend.start(configuration: configuration)
        isRunning = true
        sessionDay = Self.dayString(for: now(), calendar: calendar)
    }

    func stopIfRunning() {
        guard isRunning else { return }
        backend?.stop()
        isRunning = false
        sessionDay = nil
    }

    /// Rolls over the Sentry Release Health session once per local calendar day when the resident menu-bar app
    /// is actively used on a new day, avoiding both missed DAU and duplicate sessions on launch day.
    func recordCoreFeatureUsage() {
        guard isRunning else { return }
        let today = Self.dayString(for: now(), calendar: calendar)
        if defaults.string(forKey: Self.lastActiveDayKey) == today {
            return
        }
        defaults.set(today, forKey: Self.lastActiveDayKey)
        if sessionDay != today {
            backend?.rolloverDailySession()
            sessionDay = today
        }
    }

    static func dayString(for date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 0
        let month = components.month ?? 0
        let day = components.day ?? 0
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}

@MainActor
private final class SentryCrashAnalyticsBackend: CrashAnalyticsBackend {
    func start(configuration: CrashAnalyticsConfiguration) {
        SentrySDK.start { options in
            options.dsn = configuration.dsn
            options.debug = false
            options.releaseName = configuration.releaseName
            options.environment = configuration.environment
            options.sendDefaultPii = false
            options.enableAutoSessionTracking = true
            options.enableMetricKit = true
            options.enableMetricKitRawPayload = false
            options.enableNetworkBreadcrumbs = false
            options.enableAutoBreadcrumbTracking = false
            options.tracesSampleRate = 0
            options.beforeSend = { event in
                CrashAnalyticsPrivacy.sanitizeEvent(event)
            }
        }
    }

    func stop() {
        SentrySDK.close()
    }

    func rolloverDailySession() {
        SentrySDK.endSession()
        SentrySDK.startSession()
    }
}
