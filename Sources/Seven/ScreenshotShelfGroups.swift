import Foundation

/// A list the user made. A regular list holds what is put in it until the user deletes it; a smart list holds nothing
/// and shows whatever on the shelf meets its rule, which leaves with the shelf's limits like anything else.
struct ScreenshotShelfGroup: Codable, Identifiable, Equatable, Sendable {
    static let nameLimit = 40
    let id: UUID
    var name: String
    /// Present only for a smart list.
    var rule: ScreenshotShelfRule?

    var isSmart: Bool { rule != nil }

    init(id: UUID, name: String, rule: ScreenshotShelfRule? = nil) {
        self.id = id
        self.name = name
        self.rule = rule
    }

    /// A rule this version cannot read leaves the list in place rather than losing every list's name.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        rule = container.contains(.rule) ? (try? container.decode(ScreenshotShelfRule.self, forKey: .rule)) ?? .unreadable : nil
    }

    /// The name as kept: one line without surrounding space; nil when nothing is left.
    static func cleaned(_ name: String) -> String? {
        let name = String(name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(nameLimit))
        return name.isEmpty ? nil : name
    }
}

/// What a smart list shows: entries that meet all of its conditions, or any one of them.
struct ScreenshotShelfRule: Codable, Equatable, Sendable {
    enum Match: String, Codable, CaseIterable, Sendable { case all, any }

    /// What an entry is, finer than the shelf's own views: what Seven captured apart from what was copied.
    enum Kind: String, Codable, CaseIterable, Sendable {
        case text, link, picture, screenshot, recording, video, file

        init(_ kind: ScreenshotShelfStore.Kind) {
            switch kind {
            case .text: self = .text
            case .link: self = .link
            case .picture, .file(.image): self = .picture
            case .screenshot: self = .screenshot
            case .recording: self = .recording
            case .file(.video): self = .video
            case .file(.document), .file(.folder): self = .file
            }
        }
    }

    /// When an entry came onto the shelf, by the calendar.
    enum Period: String, Codable, CaseIterable, Sendable {
        case today, yesterday, thisWeek, thisMonth, thisYear

        func contains(_ date: Date, now: Date, calendar: Calendar) -> Bool {
            switch self {
            case .today: calendar.isDate(date, inSameDayAs: now)
            case .yesterday: calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } ?? false
            case .thisWeek: calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear)
            case .thisMonth: calendar.isDate(date, equalTo: now, toGranularity: .month)
            case .thisYear: calendar.isDate(date, equalTo: now, toGranularity: .year)
            }
        }
    }

    enum Condition: Codable, Equatable, Sendable {
        case kind(Kind)
        /// An app by its bundle identifier, and the name it had when chosen, for entries kept before identifiers were.
        case app(bundle: String, name: String)
        /// Found the way a search finds it.
        case text(String)
        case period(Period)

        /// Whether the user can save it: a text to look for has a word in it.
        var isComplete: Bool {
            if case .text(let text) = self { ScreenshotShelfSearch.terms(text) != nil } else { true }
        }

        func matches(_ entry: ScreenshotShelfStore.Entry, now: Date, calendar: Calendar) -> Bool {
            switch self {
            case .kind(let kind): Kind(entry.kind) == kind
            case .app(let bundle, let name): entry.sourceBundle.map { $0 == bundle } ?? (entry.source == name)
            case .text(let text): ScreenshotShelfSearch.terms(text).map { ScreenshotShelfSearch.matches(entry, terms: $0) } ?? false
            case .period(let period): period.contains(entry.date, now: now, calendar: calendar)
            }
        }
    }

    var match: Match = .all
    var conditions: [Condition]

    /// Written by a later version in a way this one cannot read: the list stays, showing nothing, until its rule is edited.
    static let unreadable = ScreenshotShelfRule(match: .any, conditions: [])

    var isComplete: Bool { !conditions.isEmpty && conditions.allSatisfy(\.isComplete) }

    func matches(_ entry: ScreenshotShelfStore.Entry, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch match {
        case .all: !conditions.isEmpty && conditions.allSatisfy { $0.matches(entry, now: now, calendar: calendar) }
        case .any: conditions.contains { $0.matches(entry, now: now, calendar: calendar) }
        }
    }
}

/// What the shelf shows: everything, one kind of content, or a list.
enum ScreenshotShelfFilter: Hashable, Sendable {
    case all, text, links, media, files
    case group(UUID)

    var isGroup: Bool { if case .group = self { true } else { false } }

    static let builtIn: [ScreenshotShelfFilter] = [.all, .text, .links, .media, .files]

    /// The smart list this is, if it is one.
    func smartRule(in groups: [ScreenshotShelfGroup]) -> ScreenshotShelfRule? {
        guard case .group(let id) = self else { return nil }
        return groups.first { $0.id == id }?.rule
    }

    func includes(_ entry: ScreenshotShelfStore.Entry, in groups: [ScreenshotShelfGroup], now: Date = Date()) -> Bool {
        switch self {
        case .all: true
        case .text: entry.kind == .text
        case .links: entry.kind == .link
        case .media: entry.isMedia
        case .files: entry.isFile
        case .group(let id): smartRule(in: groups).map { $0.matches(entry, now: now) } ?? (entry.group == id)
        }
    }

    /// What clearing this view removes: regular lists keep their contents unless one of them is the view being cleared.
    func clears(_ entry: ScreenshotShelfStore.Entry, in groups: [ScreenshotShelfGroup], now: Date = Date()) -> Bool {
        guard includes(entry, in: groups, now: now) else { return false }
        return isGroup && smartRule(in: groups) == nil || entry.group == nil
    }

    @MainActor
    func title(in groups: [ScreenshotShelfGroup]) -> String {
        switch self {
        case .all: L10n.text("screenshotShelf.filter.all")
        case .text: L10n.text("screenshotShelf.filter.text")
        case .links: L10n.text("screenshotShelf.filter.links")
        case .media: L10n.text("screenshotShelf.filter.media")
        case .files: L10n.text("screenshotShelf.filter.files")
        case .group(let id): groups.first { $0.id == id }?.name ?? ""
        }
    }
}

/// Finds entries by what the user can read on them: the start of a text, a link's page and address, files' names, and the
/// app something was copied in. Screenshots and recordings carry no words, so only their source app finds them.
enum ScreenshotShelfSearch {
    /// Nil when there is nothing to look for, so that everything shows.
    static func terms(_ query: String) -> [String]? {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return terms.isEmpty ? nil : terms
    }

    /// Every term must appear somewhere, in any case and with or without accents.
    static func matches(_ entry: ScreenshotShelfStore.Entry, terms: [String]) -> Bool {
        let fields = [entry.excerpt, entry.title, entry.source].compactMap { $0 } + entry.files.map(\.lastPathComponent)
        return terms.allSatisfy { term in fields.contains { $0.localizedStandardContains(term) } }
    }
}
