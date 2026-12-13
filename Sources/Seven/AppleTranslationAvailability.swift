import Foundation
import Translation

enum AppleTranslationAvailability: Equatable, Sendable {
    case installed, unsupported
    case requiresDownload([String])
}

protocol AppleTranslationAvailabilityChecking: Sendable {
    func availability(source: String, target: String) async -> AppleTranslationAvailability
}

extension AppleTranslationAvailabilityChecking {
    /// Languages to name after a translation reports missing packs; names both sides when the pair check cannot single one out.
    func missingLanguages(source: String, target: String) async -> [String] {
        if case .requiresDownload(let missing) = await availability(source: source, target: target), !missing.isEmpty { return missing }
        return [source, target]
    }
}

enum AppleInstalledTranslation {
    /// Sessions from translationTask present the system download sheet whenever translationd answers from its not-yet-loaded cache,
    /// which happens for about 300 ms after it relaunches (observed on macOS 26.3, 2026-12-12). Installed-only sessions never present it
    /// and throw notInstalled instead, so Seven shows its own download card.
    @available(macOS 26, *)
    static func session(source: String, target: String) -> TranslationSession {
        TranslationSession(installedSource: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
    }

    /// Installed-only sessions also reject installed packs as notInstalled during that warm-up (observed on macOS 26.3, 2026-12-13),
    /// so a missing-pack answer is retried across the window before it is trusted.
    @MainActor
    static func retryingWarmUp<T>(
        interval: Duration = .milliseconds(300), limit: Int = 5, _ operation: () async throws -> T
    ) async throws -> T {
        var retries = 0
        while true {
            do { return try await operation() } catch where isLanguagePackMissing(error) && retries < limit {
                retries += 1
                try await Task.sleep(for: interval)
            }
        }
    }

    static func isLanguagePackMissing(_ error: Error) -> Bool {
        guard #available(macOS 26, *) else { return false }
        return Translation.TranslationError.notInstalled ~= error
    }
}

/// Pair status as reported by the system translation service.
enum AppleLanguagePairStatus: Equatable, Sendable {
    case installed, supported, unsupported
}

protocol AppleLanguagePairStatusReading: Sendable {
    func status(from source: Locale.Language, to target: Locale.Language) async -> AppleLanguagePairStatus
    func supportedLanguages() async -> [Locale.Language]
}

struct SystemAppleLanguagePairStatuses: AppleLanguagePairStatusReading {
    func status(from source: Locale.Language, to target: Locale.Language) async -> AppleLanguagePairStatus {
        guard #available(macOS 15, *) else { return .unsupported }
        switch await LanguageAvailability().status(from: source, to: target) {
        case .installed: return .installed
        case .supported: return .supported
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }

    func supportedLanguages() async -> [Locale.Language] {
        guard #available(macOS 15, *) else { return [] }
        return await LanguageAvailability().supportedLanguages
    }
}

struct SystemAppleTranslationAvailability: AppleTranslationAvailabilityChecking {
    private let statuses: AppleLanguagePairStatusReading
    private let recheckInterval: Duration
    private let recheckLimit: Int

    init(
        statuses: AppleLanguagePairStatusReading = SystemAppleLanguagePairStatuses(),
        recheckInterval: Duration = .milliseconds(300),
        recheckLimit: Int = 5
    ) {
        self.statuses = statuses
        self.recheckInterval = recheckInterval
        self.recheckLimit = recheckLimit
    }

    func availability(source: String, target: String) async -> AppleTranslationAvailability {
        let from = Locale.Language(identifier: source), to = Locale.Language(identifier: target)
        switch await confirmedStatus(from: from, to: to) {
        case .installed: return .installed
        case .unsupported: return .unsupported
        case .supported:
            // A cancelled caller discards the answer, so skip the endpoint scan instead of querying translationd for nothing.
            guard !Task.isCancelled else { return .requiresDownload([]) }
            // The system only reports pair status; an installed edge proves both endpoints are installed.
            // When no installed pair is found, conservatively list unverified languages in the current pair without reading private system files.
            let languages = await statuses.supportedLanguages()
            var missing: [String] = []
            for code in [source, target] {
                let language = Locale.Language(identifier: code)
                var installed = false
                for other in languages where other != language {
                    guard !Task.isCancelled else { return .requiresDownload([]) }
                    if await statuses.status(from: language, to: other) == .installed { installed = true; break }
                }
                if !installed && !missing.contains(code) { missing.append(code) }
            }
            return .requiresDownload(missing)
        }
    }

    /// For roughly 300 ms after translationd relaunches it reports installed pairs as supported (observed on macOS 26.3, 2026-12-12).
    /// Re-reads a supported answer until it turns installed or stays supported past that warm-up window; installed answers are never false.
    private func confirmedStatus(from: Locale.Language, to: Locale.Language) async -> AppleLanguagePairStatus {
        var status = await statuses.status(from: from, to: to)
        var rechecks = 0
        while status == .supported, rechecks < recheckLimit {
            do { try await Task.sleep(for: recheckInterval) } catch { break }
            rechecks += 1
            status = await statuses.status(from: from, to: to)
        }
        return status
    }
}
