import AppKit

/// Tells what Seven itself puts on a clipboard, or makes another app put there for a moment, from what the user copies.
enum ClipboardOwnership {
    private struct State {
        var writes: [NSPasteboard.Name: [Int]] = [:]
        var loans: [NSPasteboard.Name: Int] = [:]
    }

    /// Only the latest writes matter: a change count never comes back.
    private static let remembered = 8
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    private static func update<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }

    fileprivate static func noteWrite(_ count: Int, on name: NSPasteboard.Name) {
        update { $0.writes[name] = Array(($0.writes[name, default: []] + [count]).suffix(remembered)) }
    }

    static func wroteCurrentContents(of pasteboard: NSPasteboard) -> Bool {
        let name = pasteboard.name, count = pasteboard.changeCount
        return update { $0.writes[name]?.contains(count) == true }
    }

    static func isBorrowed(_ pasteboard: NSPasteboard) -> Bool {
        let name = pasteboard.name
        return update { $0.loans[name, default: 0] > 0 }
    }

    /// Held while Seven has another app copy its selection and until the earlier contents are back.
    final class Loan: Sendable {
        private let name: NSPasteboard.Name

        init(_ pasteboard: NSPasteboard) {
            let name = pasteboard.name
            self.name = name
            ClipboardOwnership.update { $0.loans[name, default: 0] += 1 }
        }

        deinit {
            let name = name
            ClipboardOwnership.update { $0.loans[name, default: 1] -= 1 }
        }
    }
}

extension NSPasteboard {
    /// Starts one of Seven's own writes. Every write goes through here, so the shelf does not collect it as a copy.
    @discardableResult
    func clearForOwnWrite() -> Int {
        let count = clearContents()
        ClipboardOwnership.noteWrite(count, on: name)
        return count
    }
}
