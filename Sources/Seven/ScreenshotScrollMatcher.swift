import CoreGraphics
import Foundation
import ScrollRegistrationCore

/// Screenshot-specific grayscale frame; pixels are used only for in-memory stitching and never written to diagnostics.
/// Frames whose bytes already equal their RGBA rendering are read in place instead of being copied into a second buffer.
struct ScreenshotScrollFrame {
    /// Layouts read in place. Each draws into an RGBA context of the same color space byte for byte (BGRX drops its
    /// unused fourth byte as opaque), so the grayscale and the identity check equal those of the rendered copy.
    private enum Layout { case bgrx, rgba }

    let image: CGImage
    let width: Int
    let height: Int
    let gray: [UInt8]
    let grayWidth: Int
    private let layout: Layout?

    init(image: CGImage) throws {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { throw ScreenshotTranslationError.captureFailed }
        let grayWidth = min(512, width)
        var grayscale = [UInt8](repeating: 0, count: grayWidth * height)
        let layout = Self.layout(of: image)
        if let layout, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
            let (red, green, blue): (Int32, Int32, Int32) = layout == .bgrx ? (2, 1, 0) : (0, 1, 2)
            grayscale.withUnsafeMutableBufferPointer { destination in
                withExtendedLifetime(data) {
                    seven_scroll_grayscale_strided(bytes, image.bytesPerRow, Int32(width), Int32(grayWidth), Int32(height),
                                                   red, green, blue, destination.baseAddress)
                }
            }
            self.layout = layout
        } else {
            let pixels = try Self.rendered(image)
            pixels.withUnsafeBufferPointer { source in
                grayscale.withUnsafeMutableBufferPointer { destination in
                    seven_scroll_grayscale(source.baseAddress, destination.baseAddress, Int32(width), Int32(grayWidth), Int32(height))
                }
            }
            self.layout = nil
        }
        self.image = image; self.width = width; self.height = height
        self.grayWidth = grayWidth
        gray = grayscale
    }

    var readsInPlace: Bool { layout != nil }

    /// The frame drawn into premultiplied RGBA of its own color space.
    var pixels: [UInt8] { (try? Self.rendered(image)) ?? [] }

    /// Whether both frames hold the same RGBA rendering. Equal pixels imply equal grayscale, so a grayscale mismatch
    /// answers first without touching the full frames.
    func isIdentical(to other: ScreenshotScrollFrame) -> Bool {
        guard width == other.width, height == other.height, gray == other.gray else { return false }
        if let layout, layout == other.layout, let left = image.dataProvider?.data, let right = other.image.dataProvider?.data,
           let a = CFDataGetBytePtr(left), let b = CFDataGetBytePtr(right) {
            return withExtendedLifetime((left, right)) {
                seven_scroll_pixels_equal(a, image.bytesPerRow, b, other.image.bytesPerRow, Int32(width), Int32(height),
                                          layout == .rgba ? 1 : 0) != 0
            }
        }
        return pixels == other.pixels
    }

    private static func layout(of image: CGImage) -> Layout? {
        let width = image.width, height = image.height, bytesPerRow = image.bytesPerRow
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.decode == nil,
              !image.bitmapInfo.contains(.floatComponents), bytesPerRow >= width * 4,
              let space = image.colorSpace, space == ScreenshotColorSpace.output(for: space),
              let data = image.dataProvider?.data,
              CFDataGetLength(data) >= (height - 1) * bytesPerRow + width * 4 else { return nil }
        switch (image.alphaInfo, image.byteOrderInfo) {
        case (.noneSkipFirst, .order32Little): return .bgrx
        case (.premultipliedLast, .order32Big), (.premultipliedLast, .orderDefault): return .rgba
        default: return nil
        }
    }

    private static func rendered(_ image: CGImage) throws -> [UInt8] {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        // Matching needs only consistent values, so keep the frame's own space and skip a per-frame color conversion.
        let space = ScreenshotColorSpace.output(for: image)
        let rendered = pixels.withUnsafeMutableBytes { storage -> Bool in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space,
                                          bitmapInfo: .init(alpha: .premultipliedLast, byteOrder: .order32Big)) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { throw ScreenshotTranslationError.captureFailed }
        return pixels
    }
}

enum ScreenshotScrollSample: Equatable, Sendable {
    case unchanged, movedWithinRange, noMatch, limitReached
    case addedPixels(Int)
}

/// Diagnostics pass only numbers, fixed categories, and relative coordinates; never screenshot pixels or page text.
struct ScreenshotScrollMatchInfo: Codable, Sendable {
    enum Reason: String, Codable { case initial, identical, sizeChanged, noFeatures, noCandidate, overlapRejected, withinRange, inPlaceChange, extendedTop, extendedBottom, pixelLimit, heightLimit, allocationFailed }
    enum Reference: String, Codable { case previousFrame, collectedImage, collectedViewport }
    struct Stage: Codable, Sendable {
        let width: Int
        let candidates: Int
        let survivors: Int
        let displacement: Int
        let bestMismatch: Double?
        let cutoffMismatch: Double?
    }
    var stageHistory: [Stage]?
    var stages: Int?
    var validPixels: Int?
    var badPixels: Int?
    /// Unchanged textured rows of the scrolling area beside an in-place change, and all of its textured rows.
    var stillRows: Int?
    var scrollingRows: Int?
    /// The collected viewport tried after a failed previous-frame match, whether verified or turned down.
    var relocation: Relocation?
    struct Relocation: Codable, Sendable {
        let position: Int
        let accepted: Bool
        let mismatch: Double?
        let agreedRows: Int?
        let informativeRows: Int?
        let largestDisagreement: Int?
    }
    var roiWidth: Int?
    var roiHeight: Int?
    var reason: Reason = .initial
    var reference: Reference = .previousFrame
    var referencePosition: Int?
    var directionHint = 0
    var displacement: Int?
    var featureRows = 0
    var candidates = 0
    var bestMismatch: Double?
    var overlap = 0
    var position = 0
    var lower = 0
    var upper = 0
}

/// Matches scroll frames via changed regions, mask scoring, and staged pruning, then stitches new frames onto existing strips.
/// Raw screenshot pixels are kept in memory only.
struct ScreenshotScrollMatcher {
    private let width: Int
    private let height: Int
    private var current: ScreenshotScrollFrame
    private typealias Tile = ScreenshotScrollPreviewContent.Tile
    private var tiles: [Tile]
    private var references: ScreenshotScrollReferences
    var referenceCount: Int { references.count }
    private let maximumPixels: Int
    private let maximumHeight: Int
    /// Fixed by the first frame, so a display profile change mid-capture never mixes spaces among the tiles.
    let colorSpace: CGColorSpace
    private(set) var position = 0
    private(set) var lower = 0, upper = 0
    private(set) var acceptedFrames = 1
    private(set) var matchInfo = ScreenshotScrollMatchInfo()
    /// Grayscale rows and columns that have changed while the page scrolled, which excludes fixed bars and sidebars.
    private var scrollingRows: Range<Int>?, scrollingColumns: Range<Int>?
    var addedHeight: Int { upper-lower }
    var outputHeight: Int { height+addedHeight }

    init(initial:ScreenshotScrollFrame,maximumPixels:Int = ScreenshotScrollPolicy.maximumPixels,
         maximumHeight:Int = ScreenshotScrollPolicy.maximumHeight) {
        width=initial.width;height=initial.height;current=initial;self.maximumPixels=maximumPixels;self.maximumHeight=maximumHeight
        colorSpace=ScreenshotColorSpace.output(for:initial.image)
        tiles=[Tile(origin:0,image:initial.image)]
        references = ScreenshotScrollReferences(width: initial.width, height: initial.height)
        references.remember(initial, position: 0, lower: 0, upper: 0)
    }
    mutating func consume(_ frame:ScreenshotScrollFrame,directionHint:Int = 0)->ScreenshotScrollSample {
        matchInfo = .init(directionHint:directionHint,position:position,lower:lower,upper:upper)
        guard frame.width==width,frame.height==height else {matchInfo.reason = .sizeChanged;return .noMatch}
        if frame.isIdentical(to: current) {matchInfo.reason = .identical;matchInfo.displacement=0;return .unchanged}
        var found=current.gray.withUnsafeBufferPointer { old in
            frame.gray.withUnsafeBufferPointer { next in seven_scroll_match_viewport(old.baseAddress,next.baseAddress,Int32(frame.grayWidth),Int32(frame.height)) }
        }
        var referencePosition = position
        // A video or animation playing on a page that has not moved changes too much of the viewport to count as a small change,
        // yet the rest of the scrolling area is still exactly where it was; that is not scrolling, so do not look elsewhere for it.
        if found.status == 2, let still = stillRows(beside: found, in: frame) {
            matchInfo.stillRows = still.still; matchInfo.scrollingRows = still.total
            if still.still >= 24, still.still * 4 >= still.total {
                current = frame; matchInfo.reason = .inPlaceChange; matchInfo.displacement = 0
                return .unchanged
            }
        }
        // Repeating rows can give the previous frame a plausible but wrong offset; also compare against historical viewports,
        // preferring exact revisits or lower-error captured positions rather than recovering only after the previous frame fails outright.
        if found.status != 0, found.feature_rows == 0, found.score > 0 {
            let located = references.locate(frame, current: current)
            if let tried = located.found ?? located.rejected {
                let agreement = tried.agreement
                matchInfo.relocation = .init(position: tried.position, accepted: located.found != nil,
                                             mismatch: tried.match.score.isFinite && tried.match.score < .greatestFiniteMagnitude ? Double(tried.match.score) : nil,
                                             agreedRows: agreement?.agreedRows, informativeRows: agreement?.informativeRows,
                                             largestDisagreement: agreement?.largestDisagreement)
            }
            if let relocated = located.found, found.status != 1 || relocated.match.status == 0 || relocated.match.score < found.score {
                found = relocated.match
                referencePosition = relocated.position + Int(found.offset)
                matchInfo.reference = .collectedViewport
                matchInfo.referencePosition = referencePosition
            }
        }
        var history=found.history
        matchInfo.stageHistory=withUnsafeBytes(of:&history) { storage in
            storage.bindMemory(to:SevenScrollStage.self).prefix(Int(found.stages)).map { stage in
                .init(width:Int(stage.width),candidates:Int(stage.candidates),survivors:Int(stage.survivors),displacement:-Int(stage.best_offset),
                      bestMismatch:stage.best_score<Float.greatestFiniteMagnitude ? Double(stage.best_score):nil,
                      cutoffMismatch:stage.cutoff_score<Float.greatestFiniteMagnitude ? Double(stage.cutoff_score):nil)
            }
        }
        matchInfo.candidates=Int(found.candidates);matchInfo.stages=Int(found.stages);matchInfo.featureRows=Int(found.feature_rows)
        matchInfo.validPixels=Int(found.valid_pixels);matchInfo.badPixels=Int(found.bad_pixels)
        matchInfo.roiWidth=Int(found.roi_width);matchInfo.roiHeight=Int(found.roi_height)
        matchInfo.overlap=max(0,Int(found.roi_height)-abs(Int(found.offset)))
        if found.score.isFinite,found.score<Float.greatestFiniteMagnitude {matchInfo.bestMismatch=Double(found.score)}
        // The kernel compares A[y] with B[y+d], so the logical viewport delta is negated. Record rejected candidates too without mixing error/overlap from another reference.
        let next = referencePosition - Int(found.offset)
        let movement = next - position
        matchInfo.displacement = -Int(found.offset)
        if found.status==0 && matchInfo.reference == .previousFrame {
            current=frame;matchInfo.reason = .withinRange
            return .unchanged
        }
        guard found.status == 1 || (found.status == 0 && matchInfo.reference == .collectedViewport) else {
            matchInfo.reason = found.status==3 ? .allocationFailed : found.valid_pixels==0 ? .noFeatures : .overlapRejected
            return .noMatch
        }
        let newLower=min(lower,next),newUpper=max(upper,next)
        let added=newUpper-newLower-addedHeight
        let pixelHeightLimit = maximumPixels/max(1,frame.width)
        guard frame.height+newUpper-newLower<=min(maximumHeight,pixelHeightLimit) else {
            matchInfo.reason = maximumHeight < pixelHeightLimit ? .heightLimit : .pixelLimit
            return .limitReached
        }
        if added>0 {
            let movingUp = next < lower
            let bodyTop = Int(found.roi_y)
            let bodyBottom = bodyTop + Int(found.roi_height)
            let shift = -Int(found.offset)
            let overlapTop = bodyTop + max(0, -shift)
            let overlapBottom = bodyBottom - max(0, shift)
            // Choose a seam on verified shared body rows, away from fixed chrome on either viewport.
            let preferredSeam = found.verified_seam == 0 ? frame.height / 2 : Int(found.verified_seam - 1)
            let seam = min(max(preferredSeam, overlapTop), overlapBottom)
            let sourceTop = movingUp ? 0 : seam
            let count = movingUp ? seam : frame.height - seam
            let origin = next + sourceTop
            guard overlapTop < overlapBottom,
                  origin <= upper + frame.height, origin + count >= lower,
                  let image=compact(frame.image,top:sourceTop,count:count),
                  let updated=contact(Tile(origin:origin,image:image)) else {matchInfo.reason = .allocationFailed;return .noMatch}
            tiles=updated
        }
        if movement != 0, matchInfo.reference == .previousFrame, found.roi_width > 0, found.roi_height > 0 {
            let rows = Int(found.roi_y)..<Int(found.roi_y + found.roi_height), columns = Int(found.roi_x)..<Int(found.roi_x + found.roi_width)
            scrollingRows = scrollingRows.map { min($0.lowerBound, rows.lowerBound)..<max($0.upperBound, rows.upperBound) } ?? rows
            scrollingColumns = scrollingColumns.map { min($0.lowerBound, columns.lowerBound)..<max($0.upperBound, columns.upperBound) } ?? columns
        }
        current=frame;position=next;lower=newLower;upper=newUpper
        references.remember(frame, position: position, lower: lower, upper: upper)
        matchInfo.position=position;matchInfo.lower=lower;matchInfo.upper=upper
        matchInfo.reason=added>0 ? (movement<0 ? .extendedTop:.extendedBottom):.withinRange
        if movement != 0 {acceptedFrames+=1}
        return added>0 ? .addedPixels(added):.movedWithinRange
    }
    /// Counts textured rows of the learned scrolling area outside the rows that changed since the previous frame; those rows are unchanged.
    private func stillRows(beside found: SevenScrollMatch, in frame: ScreenshotScrollFrame) -> (still: Int, total: Int)? {
        guard let rows = scrollingRows, let columns = scrollingColumns, found.roi_height > 0 else { return nil }
        let changed = Int(found.roi_y)..<Int(found.roi_y + found.roi_height)
        let width = frame.grayWidth
        guard columns.upperBound <= width, rows.upperBound <= frame.height else { return nil }
        var still = 0, total = 0
        frame.gray.withUnsafeBufferPointer { gray in
            for y in rows {
                var low = UInt8.max, high = UInt8.min
                for x in columns {
                    let value = gray[y * width + x]
                    low = min(low, value); high = max(high, value)
                }
                guard high - low >= 20 else { continue }
                total += 1
                if !changed.contains(y) { still += 1 }
            }
        }
        return (still, total)
    }
    /// Overwrites matching logical row ranges segment by segment while preserving uncovered flanks; never fabricates gaps.
    private func contact(_ incoming:Tile)->[Tile]? {
        var result:[Tile]=[]
        for tile in tiles {
            if tile.end<=incoming.origin || tile.origin>=incoming.end {result.append(tile);continue}
            if tile.origin<incoming.origin {
                guard let image=compact(tile.image,top:0,count:incoming.origin-tile.origin) else {return nil}
                result.append(Tile(origin:tile.origin,image:image))
            }
            if tile.end>incoming.end {
                guard let image=compact(tile.image,top:incoming.end-tile.origin,count:tile.end-incoming.end) else {return nil}
                result.append(Tile(origin:incoming.end,image:image))
            }
        }
        result.append(incoming);result.sort {$0.origin<$1.origin}
        for i in result.indices.dropFirst() where result[i-1].end != result[i].origin {return nil}
        return result
    }
    private func compact(_ image:CGImage,top:Int,count:Int)->CGImage? {
        guard count>0,top>=0,top+count<=image.height,
              let crop=image.cropping(to:CGRect(x:0,y:top,width:image.width,height:count)),
              let context=CGContext(data:nil,width:image.width,height:count,bitsPerComponent:8,bytesPerRow:image.width*4,
                space:colorSpace,bitmapInfo: .init(alpha: .premultipliedLast)) else {return nil}
        context.draw(crop,in:CGRect(x:0,y:0,width:image.width,height:count));return context.makeImage()
    }
    var preview: ScreenshotScrollPreviewContent {
        .init(size: CGSize(width: width, height: outputHeight), origin: lower, tiles: tiles, colorSpace: colorSpace)
    }
    var image: CGImage? {
        let height = outputHeight
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace, bitmapInfo: .init(alpha: .premultipliedLast)) else { return nil }
        preview.draw(in: context, rows: 0..<CGFloat(height))
        return context.makeImage()
    }
}

struct ScreenshotScrollPreviewContent: Sendable {
    struct Tile: Sendable {
        let origin: Int
        let image: CGImage
        var end: Int { origin + image.height }
    }

    let size: CGSize
    let origin: Int
    let tiles: [Tile]
    var colorSpace = ScreenshotColorSpace.sRGB

    /// The native scroll view supplies a dirty rect. Find the first visible strip
    /// without traversing or flattening the growing screenshot.
    func draw(in context: CGContext, rows: Range<CGFloat>) {
        context.saveGState()
        defer { context.restoreGState() }
        // Fractional tile edges otherwise blend with each other and expose the background.
        // Keep image interpolation enabled while rasterizing the tile edges without antialiasing.
        context.setShouldAntialias(false)
        var start = 0, end = tiles.count
        while start < end {
            let middle = (start + end) / 2
            if CGFloat(tiles[middle].end - origin) <= rows.lowerBound { start = middle + 1 }
            else { end = middle }
        }
        for tile in tiles[start...] {
            let top = CGFloat(tile.origin - origin)
            if top >= rows.upperBound { break }
            let height = CGFloat(tile.image.height)
            context.draw(tile.image, in: CGRect(x: 0, y: size.height - top - height, width: size.width, height: height))
        }
    }
}

/// Sampling cadence and image budgets are capture policy, not visual styling.
enum ScreenshotScrollPolicy {
    static let sampleInterval:TimeInterval=0.10
    /// Cadence is timed from sample start; after 108ms of processing, capture the latest frame immediately instead of waiting for the next 200ms tick.
    static func delayUntilNextSample(elapsed:TimeInterval)->TimeInterval { max(0,sampleInterval-elapsed) }
    static let activityTimeout:TimeInterval=3
    static let failureNoticeDelay:TimeInterval=3 // After continuous match failures reach this duration, show the inline recovery prompt.
    static let maximumPixels=80_000_000
    /// Caps the stitched height on its own as well, which keeps every long screenshot within JPEG's 65,535-pixel side.
    static let maximumHeight=60_000
}
