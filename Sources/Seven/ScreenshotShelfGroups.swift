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
    case all, text, media
    case group(UUID)

    var isGroup: Bool { if case .group = self { true } else { false } }

    static let builtIn: [ScreenshotShelfFilter] = [.all, .text, .media]

    func includes(_ entry: ScreenshotShelfStore.Entry) -> Bool {
        switch self {
        case .all: true
        case .text: entry.isText
        case .media: !entry.isText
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
        case .media: L10n.text("screenshotShelf.filter.media")
        case .group(let id): groups.first { $0.id == id }?.name ?? ""
        }
    }
}
