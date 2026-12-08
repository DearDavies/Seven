import AppKit
import Combine

@MainActor
final class ContentFontSize: ObservableObject {
    static let shared = ContentFontSize(defaults: .standard)
    static let range: ClosedRange<Double> = 13...18
    static let preferenceKey = "contentFontSize.v1"
    private static let legacyOCRKey = "ocr.fontSize.v1"

    private let defaults: UserDefaults?
    @Published private(set) var points: Double

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        let saved = defaults?.object(forKey: Self.preferenceKey) as? NSNumber
        let legacy = defaults?.object(forKey: Self.legacyOCRKey) as? NSNumber
        points = Self.clamped(saved?.doubleValue ?? legacy?.doubleValue)
    }

    var sliderValue: Double {
        get { points }
        set {
            let size = Self.clamped(newValue)
            guard size != points else { return }
            defaults?.set(size, forKey: Self.preferenceKey)
            points = size
        }
    }

    func adjust(by steps: Int) {
        sliderValue = points + Double(steps)
    }

    private static func clamped(_ size: Double?) -> Double {
        guard let size, size.isFinite else { return Double(Design.Text.content.size) }
        return min(range.upperBound, max(range.lowerBound, size.rounded()))
    }
}

extension NSTextView {
    func applyContentFont(_ font: NSFont) {
        guard self.font != font else { return }
        let ranges = selectedRanges
        let affinity = selectionAffinity
        let undo = undoManager
        undo?.disableUndoRegistration()
        self.font = font
        setSelectedRanges(ranges, affinity: affinity, stillSelecting: false)
        undo?.enableUndoRegistration()
    }
}
