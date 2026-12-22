import Foundation

/// A group the user made. What is put in it stays until the user deletes it.
struct ScreenshotShelfGroup: Codable, Identifiable, Equatable, Sendable {
    static let nameLimit = 40
    let id: UUID
    var name: String

    /// The name as kept: one line without surrounding space; nil when nothing is left.
    static func cleaned(_ name: String) -> String? {
        let name = String(name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(nameLimit))
        return name.isEmpty ? nil : name
    }
}

/// What the shelf shows: everything, one kind of content, or a group.
enum ScreenshotShelfFilter: Hashable, Sendable {
    case all, text, links, media, files
    case group(UUID)

    var isGroup: Bool { if case .group = self { true } else { false } }

    static let builtIn: [ScreenshotShelfFilter] = [.all, .text, .links, .media, .files]

    func includes(_ entry: ScreenshotShelfStore.Entry) -> Bool {
        switch self {
        case .all: true
        case .text: entry.kind == .text
        case .links: entry.kind == .link
        case .media: entry.isMedia
        case .files: entry.isFile
        case .group(let id): entry.group == id
        }
    }

    /// What clearing this view removes: groups keep their contents unless one of them is the view being cleared.
    func clears(_ entry: ScreenshotShelfStore.Entry) -> Bool {
        if case .group = self { includes(entry) } else { includes(entry) && entry.group == nil }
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
