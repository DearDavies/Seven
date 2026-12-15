import AppKit
import zlib

/// Writes a single continuous zlib stream in bounded IDAT chunks.
enum ScreenshotStreamingPNG {
    static func write(_ image: ScreenshotBandImage, to url: URL, bandHeight: Int = 128) throws {
        let writer = try Writer(image, to: url, bandHeight: bandHeight)
        while try writer.writeNextBand() {}
        try writer.finish()
    }

    /// Writes one band of rows per call, so a caller can pause between bands; `thumbnail` also receives each band
    /// scaled down, which avoids decoding the finished file again to make a preview.
    final class Writer {
        private let image: ScreenshotBandImage
        private let file: FileHandle
        private let rowBytes: Int
        private let heightLimit: Int
        private var stream = z_stream()
        private var streamOpen = false
        private var output = [UInt8](repeating: 0, count: 64 * 1024)
        private var input: [UInt8]
        private var top = 0
        private(set) var bytesWritten = 0
        private let checksCancellation: Bool
        let thumbnail: CGContext?
        private let thumbnailScale: CGFloat

        /// `checksCancellation` is false for an encode shared by several readers, which one reader's cancellation must not abort.
        init(_ image: ScreenshotBandImage, to url: URL, bandHeight: Int = 128, thumbnailSide: Int? = nil,
             checksCancellation: Bool = true) throws {
            self.checksCancellation = checksCancellation
            guard image.width > 0, image.height > 0,
                  let width = UInt32(exactly: image.width), let height = UInt32(exactly: image.height),
                  FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
            self.image = image
            file = try FileHandle(forWritingTo: url)
            rowBytes = image.width * 4 + 1
            heightLimit = max(1, min(bandHeight, 4 * 1024 * 1024 / rowBytes))
            input = [UInt8](repeating: 0, count: rowBytes * min(heightLimit, image.height))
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
                try write(Data([137, 80, 78, 71, 13, 10, 26, 10]))
                var header = Data()
                header.appendNetwork(width)
                header.appendNetwork(height)
                header.append(contentsOf: [8, 6, 0, 0, 0])
                try chunk("IHDR", header)
                if let profile = image.colorSpace.copyICCData() as Data? {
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
                }
                var density = Data()
                density.appendNetwork(UInt32(clamping: Int((Double(width) / Double(image.size.width) * 72 / 0.0254).rounded())))
                density.appendNetwork(UInt32(clamping: Int((Double(height) / Double(image.size.height) * 72 / 0.0254).rounded())))
                density.append(1)
                try chunk("pHYs", density)
                // PNG stays lossless at any level; the fastest level keeps long-screenshot encoding near ImageIO speed.
                guard deflateInit_(&stream, Z_BEST_SPEED, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
                else { throw CocoaError(.fileWriteUnknown) }
                streamOpen = true
            } catch {
                try? file.close()
                throw error
            }
        }

        deinit {
            if streamOpen { deflateEnd(&stream) }
            try? file.close()
        }

        /// Encodes the next band; returns whether rows remain.
        func writeNextBand() throws -> Bool {
            guard top < image.height else { return false }
            if checksCancellation { try Task.checkCancellation() }
            let end = min(top + heightLimit, image.height)
            let start = top
            try autoreleasepool {
                let first = max(0, start - image.drawMargin)
                let last = min(image.height, end + image.drawMargin)
                guard let context = image.bitmap(rows: first..<last), let bytes = context.data else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let source = bytes.assumingMemoryBound(to: UInt8.self)
                for y in 0..<(end - start) {
                    let offset = y * rowBytes
                    input[offset] = 1 // PNG Sub filter, per color channel.
                    var previous: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
                    for x in 0..<image.width {
                        let sample = source + (y + start - first) * context.bytesPerRow + x * 4
                        let alpha = sample[3]
                        let r = ScreenshotStreamingPNG.straight(sample[0], alpha: alpha)
                        let g = ScreenshotStreamingPNG.straight(sample[1], alpha: alpha)
                        let b = ScreenshotStreamingPNG.straight(sample[2], alpha: alpha), dest = offset + 1 + x * 4
                        input[dest] = r &- previous.0
                        input[dest + 1] = g &- previous.1
                        input[dest + 2] = b &- previous.2
                        input[dest + 3] = alpha &- previous.3
                        previous = (r, g, b, alpha)
                    }
                }
                if let thumbnail, let band = context.makeImage()?.cropping(to: CGRect(x: 0, y: start - first,
                                                                                      width: image.width, height: end - start)) {
                    let scale = thumbnailScale
                    let height = CGFloat(image.height)
                    thumbnail.draw(band, in: CGRect(x: 0, y: (height - CGFloat(end)) * scale,
                                                    width: CGFloat(image.width) * scale, height: CGFloat(end - start) * scale))
                }
                try input.withUnsafeMutableBufferPointer { buffer in
                    stream.next_in = buffer.baseAddress
                    stream.avail_in = uInt(rowBytes * (end - start))
                    try compress(finishing: false)
                }
            }
            top = end
            return top < image.height
        }

        func finish() throws {
            stream.next_in = nil
            stream.avail_in = 0
            try compress(finishing: true)
            try chunk("IEND", Data())
            try file.close()
        }

        private func compress(finishing: Bool) throws {
            repeat {
                let status = output.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(buffer.count)
                    return deflate(&stream, finishing ? Z_FINISH : Z_NO_FLUSH)
                }
                guard status == Z_OK || status == Z_STREAM_END else { throw CocoaError(.fileWriteUnknown) }
                let count = output.count - Int(stream.avail_out)
                if count > 0 { try chunk("IDAT", Data(output.prefix(count))) }
                if status == Z_STREAM_END { break }
            } while finishing || stream.avail_in > 0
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

    fileprivate static func straight(_ color: UInt8, alpha: UInt8) -> UInt8 {
        if alpha == 255 { return color }
        if alpha == 0 { return 0 }
        return UInt8(clamping: (Int(color) * 255 + Int(alpha) / 2) / Int(alpha))
    }
}

private extension Data {
    mutating func appendNetwork(_ number: UInt32) {
        var bigEndian = number.bigEndian
        Swift.withUnsafeBytes(of: &bigEndian) { append(contentsOf: $0) }
    }
}
