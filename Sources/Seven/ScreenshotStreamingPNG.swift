import AppKit
import zlib

/// Writes a single continuous zlib stream in bounded IDAT chunks.
@MainActor enum ScreenshotStreamingPNG {
    static func write(_ image: ScreenshotBandImage, to url: URL, bandHeight: Int = 128) throws {
        guard image.width > 0, image.height > 0,
              let width = UInt32(exactly: image.width), let height = UInt32(exactly: image.height),
              FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.write(contentsOf: Data([137, 80, 78, 71, 13, 10, 26, 10]))
        var header = Data()
        header.appendNetwork(width)
        header.appendNetwork(height)
        header.append(contentsOf: [8, 6, 0, 0, 0])
        try chunk("IHDR", header, to: file)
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
                try chunk("iCCP", icc, to: file)
            }
        }
        var density = Data()
        density.appendNetwork(UInt32(clamping: Int((Double(width) / Double(image.size.width) * 72 / 0.0254).rounded())))
        density.appendNetwork(UInt32(clamping: Int((Double(height) / Double(image.size.height) * 72 / 0.0254).rounded())))
        density.append(1)
        try chunk("pHYs", density, to: file)

        var stream = z_stream()
        guard deflateInit_(&stream, Z_DEFAULT_COMPRESSION, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw CocoaError(.fileWriteUnknown) }
        defer { deflateEnd(&stream) }
        var output = [UInt8](repeating: 0, count: 64 * 1024)
        let rowBytes = image.width * 4 + 1
        let halo = image.drawMargin
        let heightLimit = max(1, min(bandHeight, 4 * 1024 * 1024 / rowBytes))
        var input = [UInt8](repeating: 0, count: rowBytes * min(heightLimit, image.height))
        for top in stride(from: 0, to: image.height, by: heightLimit) {
            try Task.checkCancellation()
            let end = min(top + heightLimit, image.height)
            try autoreleasepool {
                let first = max(0, top - halo)
                let last = min(image.height, end + halo)
                guard let context = image.bitmap(rows: first..<last), let bytes = context.data else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let source = bytes.assumingMemoryBound(to: UInt8.self)
                for y in 0..<(end - top) {
                    let offset = y * rowBytes
                    input[offset] = 1 // PNG Sub filter, per color channel.
                    var previous: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
                    for x in 0..<image.width {
                        let sample = source + (y + top - first) * context.bytesPerRow + x * 4
                        let alpha = sample[3]
                        let r = straight(sample[0], alpha: alpha), g = straight(sample[1], alpha: alpha)
                        let b = straight(sample[2], alpha: alpha), dest = offset + 1 + x * 4
                        input[dest] = r &- previous.0
                        input[dest + 1] = g &- previous.1
                        input[dest + 2] = b &- previous.2
                        input[dest + 3] = alpha &- previous.3
                        previous = (r, g, b, alpha)
                    }
                }
                try input.withUnsafeMutableBufferPointer { buffer in
                    stream.next_in = buffer.baseAddress
                    stream.avail_in = uInt(rowBytes * (end - top))
                    try compress(&stream, output: &output, finishing: false, file: file)
                }
            }
        }
        stream.next_in = nil
        stream.avail_in = 0
        try compress(&stream, output: &output, finishing: true, file: file)
        try chunk("IEND", Data(), to: file)
        try file.close()
    }

    private static func straight(_ color: UInt8, alpha: UInt8) -> UInt8 {
        if alpha == 255 { return color }
        if alpha == 0 { return 0 }
        return UInt8(clamping: (Int(color) * 255 + Int(alpha) / 2) / Int(alpha))
    }

    private static func compress(_ stream: inout z_stream, output: inout [UInt8], finishing: Bool, file: FileHandle) throws {
        repeat {
            let status = output.withUnsafeMutableBufferPointer { buffer in
                stream.next_out = buffer.baseAddress
                stream.avail_out = uInt(buffer.count)
                return deflate(&stream, finishing ? Z_FINISH : Z_NO_FLUSH)
            }
            guard status == Z_OK || status == Z_STREAM_END else { throw CocoaError(.fileWriteUnknown) }
            let count = output.count - Int(stream.avail_out)
            if count > 0 { try chunk("IDAT", Data(output.prefix(count)), to: file) }
            if status == Z_STREAM_END { break }
        } while finishing || stream.avail_in > 0
    }

    private static func chunk(_ name: String, _ bytes: Data, to file: FileHandle) throws {
        let tag = Data(name.utf8)
        var head = Data()
        head.appendNetwork(UInt32(bytes.count))
        head.append(tag)
        try file.write(contentsOf: head)
        try file.write(contentsOf: bytes)
        let seed = tag.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(tag.count)) }
        var tail = Data()
        tail.appendNetwork(UInt32(bytes.isEmpty ? seed : bytes.withUnsafeBytes {
            crc32(seed, $0.bindMemory(to: UInt8.self).baseAddress, uInt(bytes.count))
        }))
        try file.write(contentsOf: tail)
    }
}

private extension Data {
    mutating func appendNetwork(_ number: UInt32) {
        var bigEndian = number.bigEndian
        Swift.withUnsafeBytes(of: &bigEndian) { append(contentsOf: $0) }
    }
}
