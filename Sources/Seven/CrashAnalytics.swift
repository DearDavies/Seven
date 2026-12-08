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
    private static let allowedContextKeys: Set<String> = ["app", "device", "os", "runtime"]
    private static let blockedDeviceKeys: Set<String> = ["name"]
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
        event.tags = nil
        event.message = nil
        event.transaction = nil

        if let exceptions = event.exceptions {
            for exception in exceptions {
                // Free-text exception values (NSException.reason, NSError.localizedDescription, crash_info_messages)
                // can contain user text, window titles, OCR results, or local paths; retain only technical type/module/stack.
                exception.value = nil
                if let mechanism = exception.mechanism {
                    mechanism.desc = nil
                    mechanism.data = nil
                    mechanism.helpLink = nil
                }
                sanitizeStacktrace(exception.stacktrace)
            }
        }

        if let threads = event.threads {
            for thread in threads {
                thread.name = nil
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

        if let context = event.context {
            var filtered: [String: [String: Any]] = [:]
            for (key, value) in context where allowedContextKeys.contains(key) {
                var sanitizedSection: [String: Any] = [:]
                for (field, fieldValue) in value {
                    if key == "device" && blockedDeviceKeys.contains(field) {
                        continue
                    }
                    sanitizedSection[field] = sanitizeContextValue(fieldValue)
                }
                if !sanitizedSection.isEmpty {
                    filtered[key] = sanitizedSection
                }
            }
            event.context = filtered.isEmpty ? nil : filtered
        }

        return event
    }

    private static func sanitizeContextValue(_ value: Any) -> Any {
        if let string = value as? String {
            return sanitizeString(string)
        }
        if let array = value as? [Any] {
            return array.map(sanitizeContextValue)
        }
        if let dict = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (k, v) in dict {
                result[k] = sanitizeContextValue(v)
            }
            return result
        }
        return value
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
            frame.vars = nil
            frame.contextLine = nil
            frame.preContext = nil
            frame.postContext = nil
        }
    }
}

final class CrashAnalyticsTransportGate: @unchecked Sendable {
    static let shared = CrashAnalyticsTransportGate()
    static let tokenHeader = "X-Seven-Crash-Session-Token"

    private let lock = NSLock()
    private var activeToken: String?
    private var forwardSession: URLSession?
    /// Test hook invoked just before acquiring the lock to create a forwarded dataTask, enabling deterministic opt-out race tests.
    var beforeCreateTask: (@Sendable () -> Void)?

    func activate(forwardSession: URLSession) -> String {
        let token = UUID().uuidString
        lock.lock()
        let previousSession = self.forwardSession
        activeToken = token
        self.forwardSession = forwardSession
        lock.unlock()
        previousSession?.invalidateAndCancel()
        return token
    }

    func revoke(token: String) {
        lock.lock()
        let shouldCancel = (activeToken == token)
        if shouldCancel {
            activeToken = nil
        }
        let session = shouldCancel ? forwardSession : nil
        if shouldCancel {
            forwardSession = nil
        }
        lock.unlock()
        // Safe: any createDataTask() that passed the token check already finished calling dataTask(with:) under `lock`.
        session?.invalidateAndCancel()
    }

    func isAllowed(token: String?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let token else { return false }
        return token == activeToken
    }

    /// Atomically checks the token and creates the URLSessionDataTask under the same lock as revoke(),
    /// guaranteeing dataTask(with:) can never be called on an invalidated URLSession.
    func createDataTask(
        token: String?,
        request: URLRequest,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> URLSessionDataTask? {
        beforeCreateTask?()
        lock.lock()
        defer { lock.unlock() }
        guard let token, token == activeToken, let session = forwardSession else {
            return nil
        }
        return session.dataTask(with: request, completionHandler: completionHandler)
    }
}

final class CrashAnalyticsTransportURLProtocol: URLProtocol, @unchecked Sendable {
    private let stateLock = NSRecursiveLock()
    private var forwardedTask: URLSessionDataTask?
    private var isStopped = false

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let token = request.value(forHTTPHeaderField: CrashAnalyticsTransportGate.tokenHeader)
        var sanitizedRequest = request
        sanitizedRequest.setValue(nil, forHTTPHeaderField: CrashAnalyticsTransportGate.tokenHeader)

        let task = CrashAnalyticsTransportGate.shared.createDataTask(
            token: token,
            request: sanitizedRequest
        ) { [weak self] data, response, error in
            guard let self else { return }
            self.finish(token: token, data: data, response: response, error: error)
        }

        guard let task else {
            deliverCancellationIfActive()
            return
        }

        stateLock.lock()
        let alreadyStopped = isStopped
        if !alreadyStopped {
            forwardedTask = task
        }
        stateLock.unlock()

        if alreadyStopped {
            task.cancel()
        } else {
            task.resume()
        }
    }

    override func stopLoading() {
        stateLock.lock()
        isStopped = true
        let task = forwardedTask
        forwardedTask = nil
        stateLock.unlock()
        task?.cancel()
    }

    private func deliverCancellationIfActive() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isStopped else { return }
        isStopped = true
        forwardedTask = nil
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }

    private func finish(token: String?, data: Data?, response: URLResponse?, error: Error?) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isStopped else { return }
        forwardedTask = nil

        guard CrashAnalyticsTransportGate.shared.isAllowed(token: token) else {
            isStopped = true
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        if let error {
            isStopped = true
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            guard !isStopped else { return }
        }
        if let data {
            client?.urlProtocol(self, didLoad: data)
            guard !isStopped else { return }
        }
        isStopped = true
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
protocol CrashAnalyticsBackend: AnyObject {
    func start(configuration: CrashAnalyticsConfiguration, consentGenerationID: String)
    func stop(retiredGenerationID: String?)
    func purgeRetiredGenerations(_ generationIDs: [String], activeGenerationID: String?) -> [String]
    func startDailySession()
    func endDailySession()
}

@MainActor
final class CrashAnalyticsController: ObservableObject {
    static let enabledKey = "diagnostics.crashReportingEnabled.v1"
    static let consentGenerationKey = "diagnostics.crashConsentGeneration.v1"
    static let retiredGenerationsKey = "diagnostics.retiredCrashGenerations.v1"

    private let defaults: UserDefaults
    private let configuration: CrashAnalyticsConfiguration
    private let makeBackend: () -> any CrashAnalyticsBackend
    private let calendar: Calendar
    private let now: () -> Date
    private var backend: (any CrashAnalyticsBackend)?
    private var sessionDay: String?

    var availability: CrashAnalyticsConfiguration.Availability { configuration.availability }
    private(set) var isRunning = false
    var activeConsentGenerationID: String? {
        Self.validatedGenerationID(defaults.string(forKey: Self.consentGenerationKey))
    }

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
        guard configuration.availability == .supported else { return }
        if !isEnabled {
            // If a previous opt-out was interrupted before cleanup finished, retire any lingering generation and retry purge.
            let retired = retireCurrentGeneration()
            purgePendingRetiredGenerations(extra: retired.map { [$0] } ?? [], activeGenerationID: nil)
            return
        }
        guard !isRunning else { return }
        let generationID = ensureConsentGenerationID()
        let backend = self.backend ?? makeBackend()
        self.backend = backend
        purgePendingRetiredGenerations(using: backend, activeGenerationID: generationID)
        backend.start(configuration: configuration, consentGenerationID: generationID)
        isRunning = true
        sessionDay = nil
    }

    func stopIfRunning() {
        // Persist retirement of the consent generation BEFORE stopping transport so even if disk deletion fails
        // or the process is interrupted mid-opt-out, a future re-enable never reuses pre-opt-out cache data.
        let retired = retireCurrentGeneration()
        if isRunning {
            backend?.stop(retiredGenerationID: retired)
            isRunning = false
            sessionDay = nil
        }
        purgePendingRetiredGenerations(extra: retired.map { [$0] } ?? [], activeGenerationID: nil)
    }

    private func ensureConsentGenerationID() -> String {
        let retired = Set(validatedRetiredGenerations())
        if let existing = Self.validatedGenerationID(defaults.string(forKey: Self.consentGenerationKey)),
           !retired.contains(existing) {
            return existing
        }
        let fresh = UUID().uuidString
        defaults.set(fresh, forKey: Self.consentGenerationKey)
        return fresh
    }

    private func retireCurrentGeneration() -> String? {
        guard let raw = defaults.string(forKey: Self.consentGenerationKey) else {
            return nil
        }
        guard let existing = Self.validatedGenerationID(raw) else {
            defaults.removeObject(forKey: Self.consentGenerationKey)
            return nil
        }
        // Write to the retired queue BEFORE removing the active key so a crash between writes still marks `existing` retired.
        var retired = validatedRetiredGenerations()
        if !retired.contains(existing) {
            retired.append(existing)
            defaults.set(retired, forKey: Self.retiredGenerationsKey)
        }
        defaults.removeObject(forKey: Self.consentGenerationKey)
        return existing
    }

    private func purgePendingRetiredGenerations(
        using explicitBackend: (any CrashAnalyticsBackend)? = nil,
        extra: [String] = [],
        activeGenerationID: String?
    ) {
        var retired = validatedRetiredGenerations()
        for id in extra.compactMap(Self.validatedGenerationID) where !retired.contains(id) {
            retired.append(id)
        }
        let targetBackend = explicitBackend ?? self.backend ?? makeBackend()
        self.backend = targetBackend
        let remaining = targetBackend.purgeRetiredGenerations(retired, activeGenerationID: activeGenerationID)
        if remaining.isEmpty {
            defaults.removeObject(forKey: Self.retiredGenerationsKey)
        } else {
            defaults.set(remaining, forKey: Self.retiredGenerationsKey)
        }
    }

    private func validatedRetiredGenerations() -> [String] {
        (defaults.stringArray(forKey: Self.retiredGenerationsKey) ?? []).compactMap(Self.validatedGenerationID)
    }

    static func validatedGenerationID(_ value: String?) -> String? {
        guard let value, let uuid = UUID(uuidString: value),
              value.caseInsensitiveCompare(uuid.uuidString) == .orderedSame else {
            return nil
        }
        return uuid.uuidString
    }

    /// Ends the current active session cleanly on normal application termination.
    func endSessionIfActive() {
        guard isRunning, sessionDay != nil else { return }
        backend?.endDailySession()
        sessionDay = nil
    }

    /// Sole owner of Sentry Release Health sessions (`enableAutoSessionTracking = false`):
    /// starts a session on the first core feature usage of each process run and rolls it over once per local calendar day
    /// for long-lived resident runs. Same-day restarts still receive a live session so subsequent crashes are attributed
    /// correctly while Sentry deduplicates active users by pseudonymous installation ID.
    func recordCoreFeatureUsage() {
        guard isRunning else { return }
        let today = Self.dayString(for: now(), calendar: calendar)
        if sessionDay == today {
            return
        }
        if sessionDay != nil {
            backend?.endDailySession()
        }
        backend?.startDailySession()
        sessionDay = today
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
final class SentryCrashAnalyticsBackend: CrashAnalyticsBackend {
    private let cacheDirectory: URL
    private let makeForwardSession: () -> URLSession
    private var activeSession: URLSession?
    private var activeToken: String?

    init(
        cacheDirectory: URL? = nil,
        makeForwardSession: @escaping () -> URLSession = {
            URLSession(configuration: .ephemeral)
        }
    ) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let variant = AppDataPaths.variant(bundleIdentifier: Bundle.main.bundleIdentifier)
            self.cacheDirectory = AppDataPaths.directory(variant: variant)
                .appending(path: "SentryCache", directoryHint: .isDirectory)
        }
        self.makeForwardSession = makeForwardSession
    }

    func start(configuration: CrashAnalyticsConfiguration, consentGenerationID: String) {
        guard !Self.isSymlink(cacheDirectory),
              let generationDirectory = directory(forGenerationID: consentGenerationID),
              !Self.isSymlink(generationDirectory) else {
            return
        }
        let forwardSession = makeForwardSession()
        let token = CrashAnalyticsTransportGate.shared.activate(forwardSession: forwardSession)
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [CrashAnalyticsTransportURLProtocol.self]
        sessionConfig.httpAdditionalHeaders = [CrashAnalyticsTransportGate.tokenHeader: token]
        let controlledSession = URLSession(configuration: sessionConfig)
        activeSession = controlledSession
        activeToken = token

        // Use a stable private cache subdirectory per consent generation so crashes replay and INSTALLATION stays stable
        // across restarts during the same consent period, while re-enabling after opt-out always starts in a fresh root.
        try? FileManager.default.createDirectory(at: generationDirectory, withIntermediateDirectories: true)
        guard Self.isRealDirectory(cacheDirectory), Self.isRealDirectory(generationDirectory) else {
            CrashAnalyticsTransportGate.shared.revoke(token: token)
            activeToken = nil
            activeSession = nil
            return
        }

        let cachePath = generationDirectory.path
        SentrySDK.start { options in
            options.dsn = configuration.dsn
            options.debug = false
            options.releaseName = configuration.releaseName
            options.environment = configuration.environment
            options.cacheDirectoryPath = cachePath
            options.urlSession = controlledSession
            options.sendDefaultPii = false
            options.enableAutoSessionTracking = false
            options.enableCaptureFailedRequests = false
            options.enableNetworkTracking = false
            options.enableNetworkBreadcrumbs = false
            options.enableAutoBreadcrumbTracking = false
            options.enableAutoPerformanceTracing = false
            options.enableFileIOTracing = false
            options.enableAppHangTracking = false
            options.enableMetricKit = false
            options.enableMetricKitRawPayload = false
            options.tracesSampleRate = 0
            options.beforeSend = { event in
                CrashAnalyticsPrivacy.sanitizeEvent(event)
            }
        }
    }

    func stop(retiredGenerationID: String?) {
        // Revoke the transport token first so in-flight and close-triggered uploads (including exited session envelopes)
        // are rejected locally without invalidating the session Sentry's async queue may still reference during close().
        if let token = activeToken {
            CrashAnalyticsTransportGate.shared.revoke(token: token)
            activeToken = nil
        }
        activeSession?.getAllTasks { tasks in
            for task in tasks {
                task.cancel()
            }
        }
        activeSession = nil
        SentrySDK.close()
        if let retiredGenerationID {
            _ = purgeRetiredGenerations([retiredGenerationID], activeGenerationID: nil)
        }
    }

    func purgeRetiredGenerations(_ generationIDs: [String], activeGenerationID: String?) -> [String] {
        let manager = FileManager.default
        let normalizedActive = CrashAnalyticsController.validatedGenerationID(activeGenerationID)
        var candidates: [String] = []
        for id in generationIDs.compactMap(CrashAnalyticsController.validatedGenerationID)
        where id != normalizedActive && !candidates.contains(id) {
            candidates.append(id)
        }

        // Refuse to follow a symlinked cache root; never enumerate or delete anything through a symlink.
        var rootStat = stat()
        if lstat(cacheDirectory.path, &rootStat) != 0 {
            if errno == ENOENT {
                return []
            }
            return candidates
        }
        guard (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return candidates
        }

        // Also sweep any orphaned real UUID generation subdirectories left behind by an interrupted opt-out.
        if let entries = try? manager.contentsOfDirectory(atPath: cacheDirectory.path) {
            for entry in entries {
                if let valid = CrashAnalyticsController.validatedGenerationID(entry),
                   valid != normalizedActive,
                   !candidates.contains(valid) {
                    candidates.append(valid)
                }
            }
        }

        var remaining: [String] = []
        for id in candidates {
            guard let directory = directory(forGenerationID: id) else { continue }
            var childStat = stat()
            if lstat(directory.path, &childStat) != 0 {
                if errno == ENOENT {
                    continue
                }
                remaining.append(id)
                continue
            }
            // Only remove real direct subdirectories; never follow or remove unexpected symlinks/files.
            guard (childStat.st_mode & S_IFMT) == S_IFDIR else {
                continue
            }
            do {
                try manager.removeItem(at: directory)
            } catch let error as NSError where Self.isNotFoundError(error) {
                continue
            } catch {
                remaining.append(id)
            }
        }
        return remaining
    }

    private func directory(forGenerationID id: String) -> URL? {
        guard let valid = CrashAnalyticsController.validatedGenerationID(id) else { return nil }
        let root = cacheDirectory.standardizedFileURL
        let candidate = root.appending(path: valid, directoryHint: .isDirectory).standardizedFileURL
        guard candidate.deletingLastPathComponent().path == root.path else { return nil }
        return candidate
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func isNotFoundError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == CocoaError.fileNoSuchFile.rawValue {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isNotFoundError(underlying)
        }
        return false
    }

    func startDailySession() {
        SentrySDK.startSession()
    }

    func endDailySession() {
        SentrySDK.endSession()
    }
}
