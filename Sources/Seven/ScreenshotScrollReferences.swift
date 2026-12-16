import Foundation
import ScrollRegistrationCore

/// Retains only grayscale viewports in memory, with no extra full-size RGBA copies. Coarse thumbnails only rank candidates; the full kernel still validates final matches.
struct ScreenshotScrollReferences {
    private struct Snapshot {
        let position: Int
        let gray: [UInt8]
        let sketch: [UInt8]
    }
    private var snapshots: [Snapshot] = []
    private let width: Int
    private let height: Int
    private let sketchWidth: Int
    private let sketchHeight: Int
    private let capacity: Int
    var count: Int { snapshots.count }

    init(width: Int, height: Int) {
        self.width = min(512, width); self.height = height
        sketchWidth = min(32, width); sketchHeight = min(64, height)
        // 24MiB grayscale budget and at most 64 references; thin sparsely by position while always keeping both endpoints.
        capacity = min(64, 24 * 1024 * 1024 / max(1, self.width * height + sketchWidth * sketchHeight))
    }
    private func reduced(_ gray: [UInt8], sourceWidth: Int, targetWidth: Int) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: targetWidth * height)
        gray.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                seven_scroll_reduce(source.baseAddress, target.baseAddress, Int32(sourceWidth), Int32(targetWidth), Int32(height))
            }
        }
        return output
    }
    private func sketch(_ gray: [UInt8]) -> [UInt8] {
        let rows = reduced(gray, sourceWidth: width, targetWidth: sketchWidth)
        var result = [UInt8](repeating: 0, count: sketchWidth * sketchHeight)
        for y in 0..<sketchHeight {
            let start = y * height / sketchHeight, end = (y + 1) * height / sketchHeight
            for x in 0..<sketchWidth {
                var sum = 0
                for row in start..<end { sum += Int(rows[row * sketchWidth + x]) }
                result[y * sketchWidth + x] = UInt8(sum / max(1, end - start))
            }
        }
        return result
    }
    mutating func remember(_ frame: ScreenshotScrollFrame, position: Int, lower: Int, upper: Int) {
        guard capacity > 0 else { return }
        guard !snapshots.contains(where: { $0.position == position }) else { return }
        let spacing = max(1, height / 4)
        if snapshots.contains(where: { abs($0.position - position) < spacing }) {
            // Track the endpoint separately to the latest position; once far enough from the previous anchor, promote the old endpoint to an intermediate reference.
            if position == upper {
                if snapshots.count > 1, snapshots[snapshots.count-1].position - snapshots[snapshots.count-2].position < spacing { snapshots.removeLast() }
            } else if position == lower {
                if snapshots.count > 1, snapshots[1].position - snapshots[0].position < spacing { snapshots.removeFirst() }
            } else { return }
        }
        let gray = frame.gray
        snapshots.append(Snapshot(position: position, gray: gray, sketch: sketch(gray)))
        snapshots.sort { $0.position < $1.position }
        if snapshots.count > capacity {
            if capacity == 1 { snapshots.removeFirst(); return }
            let index = (1..<(snapshots.count - 1)).min {
                snapshots[$0 + 1].position - snapshots[$0 - 1].position < snapshots[$1 + 1].position - snapshots[$1 - 1].position
            }
            if let index { snapshots.remove(at: index) }
        }
    }
    struct Located {
        let position: Int
        let match: SevenScrollMatch
        let agreement: ScreenshotScrollAgreement?
    }
    /// Finds a collected viewport for the frame. `current` is the latest live viewport, used to set aside fixed bars that never scroll.
    /// `rejected` reports the strongest candidate that whole-row verification turned down when none is returned.
    func locate(_ frame: ScreenshotScrollFrame, current: ScreenshotScrollFrame) -> (found: Located?, rejected: Located?) {
        guard !snapshots.isEmpty else { return (nil, nil) }
        let gray = frame.gray
        // Match exact revisits first so sticky headers or coarse pruning cannot pick a false offset.
        if let exact = snapshots.first(where: { $0.gray == gray }) {
            return (Located(position: exact.position, match: SevenScrollMatch(), agreement: nil), nil)
        }
        let query = sketch(gray)
        let ranked = snapshots.map { snapshot -> (Snapshot, Float) in
            let score = snapshot.sketch.withUnsafeBufferPointer { old in
                query.withUnsafeBufferPointer { next in
                    seven_scroll_match(old.baseAddress, next.baseAddress, Int32(sketchWidth), Int32(sketchHeight)).score
                }
            }
            return (snapshot, score)
        }.sorted { $0.1 < $1.1 }
        let margins = ScreenshotScrollAgreement.fixedMargins(current.gray, gray, width: width, height: height)
        let columns = ScreenshotScrollAgreement.scrollingColumns(current.gray, gray, width: width, height: height, margins: margins)
        // Thumbnails do not decide the final offset; they pick only three candidates to avoid serially scanning dozens of full-height frames on a miss.
        var best: Located?, rejected: Located?
        for (snapshot, _) in ranked.prefix(3) {
            let match = snapshot.gray.withUnsafeBufferPointer { old in
                gray.withUnsafeBufferPointer { next in
                    seven_scroll_match_viewport(old.baseAddress, next.baseAddress, Int32(width), Int32(height))
                }
            }
            // Cursor or scrollbar flicker in the same viewport can create a tiny ROI; reuse the kernel's zero-offset check,
            // so an already-captured position is not discarded merely because pixels are not byte-identical.
            guard match.status == 0 || match.status == 1 else { continue }
            // The kernel can settle on a few shared rows, such as the avatar and action bar every feed card repeats.
            // Accept a collected viewport only when its rows agree across the whole overlap, apart from regions that are playing.
            let agreement = ScreenshotScrollAgreement(old: snapshot.gray, new: gray, width: width, height: height,
                                                      offset: Int(match.offset), margins: margins, columns: columns)
            let candidate = Located(position: snapshot.position - Int(match.offset), match: match, agreement: agreement)
            guard agreement.accepted else {
                if agreement.agreedRows > (rejected?.agreement?.agreedRows ?? -1) { rejected = candidate }
                continue
            }
            if match.score < (best?.match.score ?? .greatestFiniteMagnitude) { best = candidate }
        }
        return (best, best == nil ? rejected : nil)
    }
}

/// Row-level evidence that a frame shows a collected viewport at a given offset.
struct ScreenshotScrollAgreement: Sendable {
    let agreedRows: Int
    let informativeRows: Int
    /// The longest run of disagreeing rows, with untextured rows not breaking it.
    let largestDisagreement: Int
    /// Agreeing rows needed, tied to the viewport height so a short overlap or a few shared rows cannot pass.
    let requiredRows: Int

    /// Rows count only when nearly every scrolling column agrees, so a row that shares an avatar but not its text does not count.
    /// A real revisit disagrees only where something plays, which is one block; set that aside and the rest must agree.
    /// A shared card bar agrees on a few rows and leaves disagreement on both sides of it, or covers too little of the viewport.
    var accepted: Bool {
        let remaining = informativeRows - largestDisagreement
        return informativeRows > 0 && agreedRows >= requiredRows && agreedRows * 100 >= remaining * 85 && agreedRows * 5 >= informativeRows
    }

    /// Leading and trailing rows identical in two live viewports at the same place: fixed bars that never scroll.
    /// Blank rows extend a bar only up to its last textured row, so plain margins never hide content.
    static func fixedMargins(_ a: [UInt8], _ b: [UInt8], width: Int, height: Int) -> (top: Int, bottom: Int) {
        guard a.count == width * height, b.count == a.count else { return (0, 0) }
        let columns = Array(0..<width)
        return a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                let limit = height / 3
                var top = 0, bottom = 0, row = 0
                while row < limit, rowAgrees(a, row, b, row, width, columns) {
                    row += 1
                    if textured(a, row - 1, width, columns) { top = row }
                }
                row = 0
                while row < limit, rowAgrees(a, height - 1 - row, b, height - 1 - row, width, columns) {
                    row += 1
                    if textured(a, height - row, width, columns) { bottom = row }
                }
                return (top, bottom)
            }
        }
    }

    /// Columns whose pixels change between two live viewports; sidebars that stay put while the page moves are left out.
    static func scrollingColumns(_ a: [UInt8], _ b: [UInt8], width: Int, height: Int, margins: (top: Int, bottom: Int)) -> [Int] {
        let all = Array(0..<width)
        guard a.count == width * height, b.count == a.count, height - margins.bottom > margins.top else { return all }
        let rows = margins.top..<(height - margins.bottom)
        let moving = all.filter { x in
            var changed = 0
            for y in rows where abs(Int(a[y * width + x]) - Int(b[y * width + x])) > 10 { changed += 1 }
            return changed * 50 > rows.count
        }
        return moving.count * 4 >= width ? moving : all
    }

    init(old: [UInt8], new: [UInt8], width: Int, height: Int, offset: Int, margins: (top: Int, bottom: Int), columns: [Int]? = nil) {
        var agreed = 0, informative = 0, run = 0, largest = 0
        requiredRows = max(min(24, height / 4), height / 8)
        let columns = columns ?? Array(0..<width)
        if old.count == width * height, new.count == old.count, !columns.isEmpty {
            // Old row y shows the same content as new row y + offset.
            let first = max(margins.top, margins.top - offset, 0)
            let end = min(height - margins.bottom, height - margins.bottom - offset, height)
            old.withUnsafeBufferPointer { a in
                new.withUnsafeBufferPointer { b in
                    for y in first..<max(first, end) {
                        guard Self.textured(a, y, width, columns) || Self.textured(b, y + offset, width, columns) else { continue }
                        informative += 1
                        if Self.rowAgrees(a, y, b, y + offset, width, columns) {
                            agreed += 1; run = 0
                        } else {
                            run += 1; largest = max(largest, run)
                        }
                    }
                }
            }
        }
        agreedRows = agreed
        informativeRows = informative
        largestDisagreement = largest
    }

    static func textured(_ pixels: UnsafeBufferPointer<UInt8>, _ y: Int, _ width: Int, _ columns: [Int]) -> Bool {
        var low = UInt8.max, high = UInt8.min
        for x in columns {
            let value = pixels[y * width + x]
            low = min(low, value); high = max(high, value)
            if high - low >= 20 { return true }
        }
        return false
    }

    static func rowAgrees(_ a: UnsafeBufferPointer<UInt8>, _ ay: Int, _ b: UnsafeBufferPointer<UInt8>, _ by: Int, _ width: Int,
                          _ columns: [Int]) -> Bool {
        let allowed = columns.count / 16
        var bad = 0
        for x in columns where abs(Int(a[ay * width + x]) - Int(b[by * width + x])) > 10 {
            bad += 1
            if bad > allowed { return false }
        }
        return true
    }
}
