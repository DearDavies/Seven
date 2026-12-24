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

    /// What an entry is, whoever made it: a screenshot is an image and a recording a video, as copied ones are.
    enum Kind: String, Codable, CaseIterable, Sendable {
        case text, link, image, video, file

        init(_ kind: ScreenshotShelfStore.Kind) {
            switch kind {
            case .text: self = .text
            case .link: self = .link
            case .picture, .screenshot, .file(.image): self = .image
            case .recording, .file(.video): self = .video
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
        /// One or more extensions, any of which a file on the entry has.
        case fileExtension(String)

        /// Whether the user can save it: a text to look for, or an extension, has a word in it.
        var isComplete: Bool {
            switch self {
            case .text(let text): ScreenshotShelfSearch.terms(text) != nil
            case .fileExtension(let text): !Self.extensions(text).isEmpty
            case .kind, .app, .period: true
            }
        }

        /// "pdf", ".PDF" and "pdf, docx" all name extensions without the dot, in lowercase.
        static func extensions(_ text: String) -> Set<String> {
            let words = text.split { $0.isWhitespace || $0 == "," || $0 == "，" }
            return Set(words.map { $0.drop { $0 == "." }.lowercased() }.filter { !$0.isEmpty })
        }

        func matches(_ entry: ScreenshotShelfStore.Entry, now: Date, calendar: Calendar) -> Bool {
            switch self {
            case .kind(let kind): Kind(entry.kind) == kind
            // An app known only by name, as entries kept before identifiers were, goes by name alone.
            case .app(let bundle, let name):
                bundle.isEmpty ? entry.appName == name : entry.appBundle.map { $0 == bundle } ?? (entry.appName == name)
            case .text(let text): ScreenshotShelfSearch.terms(text).map { ScreenshotShelfSearch.matches(entry, terms: $0) } ?? false
            case .period(let period): period.contains(entry.date, now: now, calendar: calendar)
            case .fileExtension(let text):
                entry.files.contains { Self.extensions(text).contains($0.pathExtension.lowercased()) }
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

extension ScreenshotShelfStore.Entry {
    /// Screenshots and recordings were made by Seven, so they come from it as anything copied comes from its app.
    var appBundle: String? { sourceBundle ?? (isCapture ? ScreenshotShelfRule.seven.bundle : nil) }
    var appName: String? { source ?? (isCapture ? ScreenshotShelfRule.seven.name : nil) }

    private var isCapture: Bool {
        switch kind {
        case .screenshot, .recording: true
        default: false
        }
    }
}

extension ScreenshotShelfRule {
    static let seven = (bundle: Bundle.main.bundleIdentifier ?? "com.crissun.seven", name: "Seven")
}

/// The lists a shelf starts with, one per kind of content. They are smart lists like any other, which the user may change
/// or delete and later bring back; each keeps its identifier, so a list brought back is known for the one it was.
struct ScreenshotShelfPreset: Sendable {
    let id: UUID
    let nameKey: String
    let kind: ScreenshotShelfRule.Kind

    var rule: ScreenshotShelfRule { ScreenshotShelfRule(match: .all, conditions: [.kind(kind)]) }

    static let all: [ScreenshotShelfPreset] = [
        .init(id: UUID(uuid: (0x5E, 0x7E, 0x45, 0x00, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1)), nameKey: "screenshotShelf.filter.text", kind: .text),
        .init(id: UUID(uuid: (0x5E, 0x7E, 0x45, 0x00, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 2)), nameKey: "screenshotShelf.filter.links", kind: .link),
        .init(id: UUID(uuid: (0x5E, 0x7E, 0x45, 0x00, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 3)), nameKey: "screenshotShelf.filter.images", kind: .image),
        .init(id: UUID(uuid: (0x5E, 0x7E, 0x45, 0x00, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 4)), nameKey: "screenshotShelf.filter.videos", kind: .video),
        .init(id: UUID(uuid: (0x5E, 0x7E, 0x45, 0x00, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 5)), nameKey: "screenshotShelf.filter.files", kind: .file),
    ]

    /// `groups` with the presets missing from it put back, each after the presets before it that are still there, under a
    /// free name. A user's list with the preset's name keeps it.
    @MainActor
    static func restoring(_ missing: [ScreenshotShelfPreset], in groups: [ScreenshotShelfGroup]) -> [ScreenshotShelfGroup] {
        var groups = groups
        var cursor = 0
        for preset in all {
            if let index = groups.firstIndex(where: { $0.id == preset.id }) {
                cursor = index + 1
            } else if missing.contains(where: { $0.id == preset.id }) {
                let base = L10n.text(preset.nameKey)
                var name = base
                var number = 2
                while groups.contains(where: { $0.name == name }) || name == L10n.text("screenshotShelf.filter.all") {
                    name = "\(base) \(number)"
                    number += 1
                }
                groups.insert(ScreenshotShelfGroup(id: preset.id, name: name, rule: preset.rule), at: cursor)
                cursor += 1
            }
        }
        return groups
    }
}

/// What the shelf shows: everything, or a list.
enum ScreenshotShelfFilter: Hashable, Sendable {
    case all
    case group(UUID)

    var isGroup: Bool { if case .group = self { true } else { false } }

    static let builtIn: [ScreenshotShelfFilter] = [.all]

    /// The smart list this is, if it is one.
    func smartRule(in groups: [ScreenshotShelfGroup]) -> ScreenshotShelfRule? {
        guard case .group(let id) = self else { return nil }
        return groups.first { $0.id == id }?.rule
    }

    func includes(_ entry: ScreenshotShelfStore.Entry, in groups: [ScreenshotShelfGroup], now: Date = Date()) -> Bool {
        switch self {
        case .all: true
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
