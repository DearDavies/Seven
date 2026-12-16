import AppKit
import zlib

/// Writes PNG with a per-row adaptive filter and splits the rows into segments that are filtered and deflated on
/// several cores at once. Each segment is a raw deflate run ending on a byte boundary (a full flush resets the
/// dictionary), so the segments concatenate into one valid zlib stream whose Adler-32 is combined from theirs.
enum ScreenshotStreamingPNG {
    /// zlib level 4 with the adaptive filter beats ImageIO's file size while the parallel segments keep it faster.
    static let compressionLevel: Int32 = 4

    /// Whether every pixel of an 8-bit raster is opaque; formats it cannot read count as possibly transparent.
    static func isOpaque(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return true
        case .first, .last, .premultipliedFirst, .premultipliedLast: break
        default: return false
        }
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32, let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data), CFDataGetLength(data) >= image.bytesPerRow * (image.height - 1) + image.width * 4
        else { return false }
        let alphaFirst = image.alphaInfo == .first || image.alphaInfo == .premultipliedFirst
        let offset = alphaFirst != (image.byteOrderInfo == .order32Little) ? 0 : 3
        for y in 0..<image.height {
            let row = bytes + y * image.bytesPerRow + offset
            for x in 0..<image.width where row[x * 4] != 255 { return false }
        }
        return true
    }

    static func write(_ image: ScreenshotBandImage, to url: URL, bandHeight: Int? = nil) throws {
        let writer = try Writer(image, to: url, bandHeight: bandHeight)
        while try writer.writeNextBand() {}
        try writer.finish()
    }

    /// Writes one batch of segments per call, so a caller can pause between batches; `thumbnail` also receives each
    /// segment scaled down, which avoids decoding the finished file again to make a preview.
    final class Writer {
        private let image: ScreenshotBandImage
        private let file: FileHandle
        private let rowBytes: Int
        private let segmentRows: Int
        private let parallelism: Int
        private var top = 0
        private var adler: uLong = 1
        /// 3 writes RGB for an image declared opaque; a segment that turns out to hold transparency restarts the file as RGBA.
        private var channels: Int
        private let pngWidth: UInt32
        private let pngHeight: UInt32
        private(set) var bytesWritten = 0
        private let checksCancellation: Bool
        let thumbnail: CGContext?
        private let thumbnailScale: CGFloat

        /// `bandHeight` fixes the rows per segment; nil sizes segments to about 2 MB of pixels, at most 1,024 rows.
        /// `checksCancellation` is false for an encode shared by several readers, which one reader's cancellation must not abort.
        /// sRGB and untagged color spaces get the one-byte sRGB chunk; any other RGB space is embedded as its profile.
        init(_ image: ScreenshotBandImage, to url: URL, bandHeight: Int? = nil, thumbnailSide: Int? = nil,
             checksCancellation: Bool = true) throws {
            self.checksCancellation = checksCancellation
            guard image.width > 0, image.height > 0,
                  let width = UInt32(exactly: image.width), let height = UInt32(exactly: image.height),
                  FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
            self.image = image
            pngWidth = width
            pngHeight = height
            channels = image.isOpaque ? 3 : 4
            file = try FileHandle(forWritingTo: url)
            rowBytes = image.width * 4 + 1
            segmentRows = max(1, min(image.height, bandHeight ?? min(1_024, max(16, 2 * 1024 * 1024 / rowBytes))))
            // Bands that draw on the main actor render each batch there, so their batches stay short for callers that
            // yield between them.
            parallelism = max(1, min(image.rendersOffMainActor ? 8 : 2, ProcessInfo.processInfo.activeProcessorCount))
            if let side = thumbnailSide {
                let scale = min(1, CGFloat(side) / CGFloat(max(image.width, image.height)))
                thumbnailScale = scale
                thumbnail = CGContext(data: nil, width: max(1, Int((CGFloat(image.width) * scale).rounded())),
                                      height: max(1, Int((CGFloat(image.height) * scale).rounded())), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: image.colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                thumbnail?.interpolationQuality = .high
            } else {
                thumbnailScale = 1
                thumbnail = nil
            }
            do {
                try writeHeader()
            } catch {
                try? file.close()
                throw error
            }
        }

        private func writeHeader() throws {
            try write(Data([137, 80, 78, 71, 13, 10, 26, 10]))
            var header = Data()
            header.appendNetwork(pngWidth)
            header.appendNetwork(pngHeight)
            header.append(contentsOf: [8, channels == 3 ? 2 : 6, 0, 0, 0])
            try chunk("IHDR", header)
            if !ScreenshotColorSpace.isSRGB(image.colorSpace), let profile = image.colorSpace.copyICCData() as Data? {
                let limit = Int(compressBound(uLong(profile.count)))
                var compressed = Data(count: limit)
                var length = uLongf(limit)
                let status = compressed.withUnsafeMutableBytes { out in
                    profile.withUnsafeBytes { input in
                        compress2(out.bindMemory(to: UInt8.self).baseAddress, &length,
                                  input.bindMemory(to: UInt8.self).baseAddress, uLong(profile.count), Z_DEFAULT_COMPRESSION)
                    }
                }
                if status == Z_OK {
                    var icc = Data("Screenshot".utf8)
                    icc.append(contentsOf: [0, 0])
                    icc.append(compressed.prefix(Int(length)))
                    try chunk("iCCP", icc)
                }
            } else {
                try chunk("sRGB", Data([0]))
            }
            var density = Data()
            density.appendNetwork(UInt32(clamping: Int((Double(pngWidth) / Double(image.size.width) * 72 / 0.0254).rounded())))
            density.appendNetwork(UInt32(clamping: Int((Double(pngHeight) / Double(image.size.height) * 72 / 0.0254).rounded())))
            density.append(1)
            try chunk("pHYs", density)
        }

        deinit { try? file.close() }

        /// Encodes the next batch of segments; returns whether rows remain.
        func writeNextBand() throws -> Bool {
            guard top < image.height else { return false }
            if checksCancellation { try Task.checkCancellation() }
            var ranges: [Range<Int>] = []
            var next = top
            while ranges.count < parallelism, next < image.height {
                let end = min(next + segmentRows, image.height)
                ranges.append(next..<end)
                next = end
            }
            let image = self.image
            var rendered = [Rendered?](repeating: nil, count: ranges.count)
            if image.rendersOffMainActor {
                rendered.withUnsafeMutableBufferPointer { slots in
                    let slots = UnsafeSendable(slots)
                    DispatchQueue.concurrentPerform(iterations: ranges.count) { index in
                        slots.value[index] = autoreleasepool { Rendered(image, rows: ranges[index]) }
                    }
                }
            } else {
                for index in ranges.indices { rendered[index] = autoreleasepool { Rendered(image, rows: ranges[index]) } }
            }
            var encoded = try autoreleasepool { () throws -> [Encoded?] in
                let segments = try rendered.map { try $0 ?? { throw CocoaError(.fileWriteUnknown) }() }
                rendered.removeAll()
                if let thumbnail {
                    for segment in segments { segment.drawThumbnail(into: thumbnail, scale: thumbnailScale, imageHeight: image.height) }
                }
                let finishing = next == image.height
                let channels = self.channels
                var encoded = [Encoded?](repeating: nil, count: segments.count)
                encoded.withUnsafeMutableBufferPointer { slots in
                    let slots = UnsafeSendable(slots)
                    DispatchQueue.concurrentPerform(iterations: segments.count) { index in
                        slots.value[index] = autoreleasepool { segments[index].encode(last: finishing && index == segments.count - 1,
                                                                                              channels: channels) }
                    }
                }
                return encoded
            }
            defer { encoded.removeAll() }
            if encoded.contains(where: { $0?.foundTransparency == true }) {
                try restartWithAlpha()
                return true
            }
            for (index, result) in encoded.enumerated() {
                guard let result else { throw CocoaError(.fileWriteUnknown) }
                if top == 0, index == 0 { try chunk("IDAT", Data([0x78, 0x5E])) }
                try chunk("IDAT", result.deflated)
                adler = adler32_combine(adler, result.adler, result.length)
            }
            top = next
            return top < image.height
        }

        /// An image declared opaque held a transparent pixel: rewrite the file from the start keeping the alpha channel.
        private func restartWithAlpha() throws {
            channels = 4
            try file.truncate(atOffset: 0)
            bytesWritten = 0
            top = 0
            adler = 1
            if let thumbnail { thumbnail.clear(CGRect(x: 0, y: 0, width: thumbnail.width, height: thumbnail.height)) }
            try writeHeader()
        }

        func finish() throws {
            guard top == image.height else { throw CocoaError(.fileWriteUnknown) }
            var checksum = Data()
            checksum.appendNetwork(UInt32(truncatingIfNeeded: adler))
            try chunk("IDAT", checksum)
            try chunk("IEND", Data())
            try file.close()
        }

        private func chunk(_ name: String, _ bytes: Data) throws {
            let tag = Data(name.utf8)
            var head = Data()
            head.appendNetwork(UInt32(bytes.count))
            head.append(tag)
            try write(head)
            try write(bytes)
            let seed = tag.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(tag.count)) }
            var tail = Data()
            tail.appendNetwork(UInt32(bytes.isEmpty ? seed : bytes.withUnsafeBytes {
                crc32(seed, $0.bindMemory(to: UInt8.self).baseAddress, uInt(bytes.count))
            }))
            try write(tail)
        }

        private func write(_ data: Data) throws {
            try file.write(contentsOf: data)
            bytesWritten += data.count
        }
    }

    private struct Encoded {
        var foundTransparency = false
        var deflated = Data()
        var adler: uLong = 0
        var length = 0
    }

    /// One segment's pixels, rendered with the row above it so the Up, Average and Paeth filters can look back.
    private struct Rendered: @unchecked Sendable {
        let context: CGContext
        let rows: Range<Int>
        let firstRendered: Int
        let width: Int

        init?(_ image: ScreenshotBandImage, rows: Range<Int>) {
            let first = max(0, rows.lowerBound - 1 - image.drawMargin)
            let last = min(image.height, rows.upperBound + image.drawMargin)
            guard let context = image.bitmap(rows: first..<last), context.data != nil else { return nil }
            self.context = context
            self.rows = rows
            firstRendered = first
            width = image.width
        }

        func drawThumbnail(into thumbnail: CGContext, scale: CGFloat, imageHeight: Int) {
            guard let band = context.makeImage()?.cropping(to: CGRect(x: 0, y: rows.lowerBound - firstRendered,
                                                                       width: width, height: rows.count)) else { return }
            thumbnail.draw(band, in: CGRect(x: 0, y: CGFloat(imageHeight - rows.upperBound) * scale,
                                            width: CGFloat(width) * scale, height: CGFloat(rows.count) * scale))
        }

        func encode(last: Bool, channels: Int) -> Encoded? {
            guard let data = context.data else { return nil }
            let source = data.assumingMemoryBound(to: UInt8.self)
            let stride = width * channels, rowBytes = stride + 1
            // Working memory comes straight from the kernel: segments encode on up to eight cores, and malloc would keep
            // each core's freed buffers dirty long after the copy.
            guard let filtered = ScreenshotStreamingPNG.mapPages(rowBytes * rows.count) else { return nil }
            defer { ScreenshotStreamingPNG.unmapPages(filtered, rowBytes * rows.count) }
            // Straight-alpha rows: the previous row, the current row, then five candidate filtered rows.
            guard let scratch = ScreenshotStreamingPNG.mapPages(stride * 7) else { return nil }
            defer { ScreenshotStreamingPNG.unmapPages(scratch, stride * 7) }
            var previous = scratch, current = scratch + stride
            let candidates = scratch + 2 * stride
            if rows.lowerBound > 0 {
                guard straighten(source + (rows.lowerBound - 1 - firstRendered) * context.bytesPerRow, into: previous,
                                 channels: channels) else { return Encoded(foundTransparency: true) }
            } else {
                previous.initialize(repeating: 0, count: stride)
            }
            for (offset, y) in rows.enumerated() {
                guard straighten(source + (y - firstRendered) * context.bytesPerRow, into: current, channels: channels)
                else { return Encoded(foundTransparency: true) }
                let kind = ScreenshotStreamingPNG.filter(current, previous: previous, count: stride, bytesPerPixel: channels,
                                                         candidates: candidates)
                let destination = filtered + offset * rowBytes
                destination[0] = UInt8(kind)
                (destination + 1).update(from: candidates + kind * stride, count: stride)
                swap(&previous, &current)
            }
            let length = rowBytes * rows.count
            let adler = adler32(adler32(0, nil, 0), filtered, uInt(length))
            guard let deflated = ScreenshotStreamingPNG.deflateSegment(filtered, count: length, last: last) else { return nil }
            return Encoded(deflated: deflated, adler: adler, length: length)
        }

        /// Writes straight-alpha RGBA, or RGB when `channels` is 3; returns false if RGB meets a pixel that is not opaque.
        private func straighten(_ row: UnsafePointer<UInt8>, into output: UnsafeMutablePointer<UInt8>, channels: Int) -> Bool {
            if channels == 3 {
                for x in 0..<width {
                    let pixel = row + x * 4, out = output + x * 3
                    guard pixel[3] == 255 else { return false }
                    out[0] = pixel[0]; out[1] = pixel[1]; out[2] = pixel[2]
                }
                return true
            }
            for x in 0..<width {
                let pixel = row + x * 4, out = output + x * 4
                let alpha = pixel[3]
                out[0] = ScreenshotStreamingPNG.straight(pixel[0], alpha: alpha)
                out[1] = ScreenshotStreamingPNG.straight(pixel[1], alpha: alpha)
                out[2] = ScreenshotStreamingPNG.straight(pixel[2], alpha: alpha)
                out[3] = alpha
            }
            return true
        }
    }

    /// Writes the five PNG filters of `row` into `candidates` and returns the one with the smallest sum of absolute
    /// signed bytes, the heuristic libpng and ImageIO use.
    private static func filter(_ row: UnsafePointer<UInt8>, previous: UnsafePointer<UInt8>, count: Int, bytesPerPixel: Int,
                               candidates: UnsafeMutablePointer<UInt8>) -> Int {
        let none = candidates, sub = candidates + count, up = candidates + 2 * count
        let average = candidates + 3 * count, paeth = candidates + 4 * count
        var scores = (0, 0, 0, 0, 0)
        @inline(__always) func cost(_ value: UInt8) -> Int { value < 128 ? Int(value) : 256 - Int(value) }
        for index in 0..<count {
            let x = row[index], b = previous[index]
            let a: UInt8 = index >= bytesPerPixel ? row[index - bytesPerPixel] : 0
            let c: UInt8 = index >= bytesPerPixel ? previous[index - bytesPerPixel] : 0
            let p = Int(a) + Int(b) - Int(c)
            let pa = abs(p - Int(a)), pb = abs(p - Int(b)), pc = abs(p - Int(c))
            let predictor = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
            let values = (x, x &- a, x &- b, x &- UInt8((Int(a) + Int(b)) >> 1), x &- predictor)
            none[index] = values.0; sub[index] = values.1; up[index] = values.2
            average[index] = values.3; paeth[index] = values.4
            scores.0 += cost(values.0); scores.1 += cost(values.1); scores.2 += cost(values.2)
            scores.3 += cost(values.3); scores.4 += cost(values.4)
        }
        let all = [scores.0, scores.1, scores.2, scores.3, scores.4]
        var best = 0
        for kind in 1..<all.count where all[kind] < all[best] { best = kind }
        return best
    }

    /// Raw deflate of one segment; every segment but the last ends with a full flush so the next can start fresh.
    private static func deflateSegment(_ input: UnsafeMutablePointer<UInt8>, count: Int, last: Bool) -> Data? {
        var stream = z_stream()
        stream.zalloc = { _, items, size in
            let bytes = Int(items) * Int(size) + 16
            guard let block = ScreenshotStreamingPNG.mapPages(bytes) else { return nil }
            UnsafeMutableRawPointer(block).storeBytes(of: bytes, as: Int.self)
            return UnsafeMutableRawPointer(block + 16)
        }
        stream.zfree = { _, address in
            guard let address else { return }
            let block = address.assumingMemoryBound(to: UInt8.self) - 16
            ScreenshotStreamingPNG.unmapPages(block, UnsafeRawPointer(block).load(as: Int.self))
        }
        guard deflateInit2_(&stream, compressionLevel, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION,
                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { deflateEnd(&stream) }
        let capacity = Int(deflateBound(&stream, uLong(count))) + 64
        guard let output = mapPages(capacity) else { return nil }
        defer { unmapPages(output, capacity) }
        stream.next_in = input
        stream.avail_in = uInt(count)
        stream.next_out = output
        stream.avail_out = uInt(capacity)
        let status = deflate(&stream, last ? Z_FINISH : Z_FULL_FLUSH)
        guard last ? status == Z_STREAM_END : (status == Z_OK && stream.avail_in == 0 && stream.avail_out > 0) else { return nil }
        // Only the produced bytes are kept, so segments in flight do not each hold a worst-case-sized buffer.
        return Data(bytes: output, count: capacity - Int(stream.avail_out))
    }

    /// Anonymous pages that `unmapPages` returns to the system at once, unlike malloc's per-core caches.
    fileprivate static func mapPages(_ count: Int) -> UnsafeMutablePointer<UInt8>? {
        let address = mmap(nil, max(1, count), PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
        guard let address, address != MAP_FAILED else { return nil }
        return address.assumingMemoryBound(to: UInt8.self)
    }

    fileprivate static func unmapPages(_ address: UnsafeMutablePointer<UInt8>, _ count: Int) {
        munmap(address, max(1, count))
    }

    fileprivate static func straight(_ color: UInt8, alpha: UInt8) -> UInt8 {
        if alpha == 255 { return color }
        if alpha == 0 { return 0 }
        return UInt8(clamping: (Int(color) * 255 + Int(alpha) / 2) / Int(alpha))
    }
}

/// Hands a buffer to `concurrentPerform`, whose iterations each write only their own index.
private struct UnsafeSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

private extension Data {
    mutating func appendNetwork(_ number: UInt32) {
        var bigEndian = number.bigEndian
        Swift.withUnsafeBytes(of: &bigEndian) { append(contentsOf: $0) }
    }
}
