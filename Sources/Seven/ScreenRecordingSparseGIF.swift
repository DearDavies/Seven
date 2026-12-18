import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Stream opaque ImageIO patches into a GIF89a canvas without retaining a full recording in RAM.
enum ScreenRecordingSparseGIF {
    static let maximumFrameCount = 600

    /// Caps effective GIF frame rate so long recordings stay within the 600-frame memory budget.
    static func effectiveFramesPerSecond(requestedFPS: Double, clipSeconds: Double) -> Double {
        let safeLength = max(0.25, clipSeconds)
        let capFPS = Double(maximumFrameCount) / safeLength
        return max(1.0, min(requestedFPS, capFPS))
    }

    /// Computes the minimal bounding box where two equal-sized 32-bit BGRA/RGBA buffers differ, or nil if identical.
    static func changedRect(current: Data, previous: Data, width: Int, height: Int) -> CGRect? {
        let rowBytes = width * 4
        guard current.count >= rowBytes * height, previous.count >= rowBytes * height, width > 0, height > 0 else {
            return CGRect(x: 0, y: 0, width: width, height: height)
        }
        return current.withUnsafeBytes { a in
            previous.withUnsafeBytes { b in
                guard let aBase = a.baseAddress, let bBase = b.baseAddress else {
                    return CGRect(x: 0, y: 0, width: width, height: height)
                }
                var minX = width
                var maxX = -1
                var minY = height
                var maxY = -1

                for y in 0..<height {
                    let rowOffset = y * rowBytes
                    if memcmp(aBase.advanced(by: rowOffset), bBase.advanced(by: rowOffset), rowBytes) == 0 {
                        continue
                    }
                    var x = 0
                    while x < minX {
                        let off = rowOffset + x * 4
                        if a.loadUnaligned(fromByteOffset: off, as: UInt32.self)
                            != b.loadUnaligned(fromByteOffset: off, as: UInt32.self) {
                            break
                        }
                        x += 1
                    }
                    if x < minX { minX = x }

                    var rx = width - 1
                    while rx > maxX {
                        let off = rowOffset + rx * 4
                        if a.loadUnaligned(fromByteOffset: off, as: UInt32.self)
                            != b.loadUnaligned(fromByteOffset: off, as: UInt32.self) {
                            break
                        }
                        rx -= 1
                    }
                    if rx > maxX { maxX = rx }

                    if y < minY { minY = y }
                    maxY = y
                }

                guard maxX >= minX, maxY >= minY else { return nil }
                return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            }
        }
    }

    /// Delay is known only when the next changed frame arrives. Keep one comparison raster
    /// and a compressed patch, then immediately append the finished frame to disk.
    final class Stream {
        private let file: FileHandle
        private let width: Int
        private let height: Int
        private var previous: Data?
        private var pending = Data()
        private var startTick = 0
        private var count = 0

        init(url: URL, width: Int, height: Int) throws {
            self.width = width
            self.height = height
            guard (1...65535).contains(width), (1...65535).contains(height),
                  FileManager.default.createFile(atPath: url.fileSystemPath, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw ScreenRecordingError.exportFailed }
            file = try FileHandle(forWritingTo: url)
            var header = Data("GIF89a".utf8)
            header.append(contentsOf: Self.word(width) + Self.word(height))
            header.append(contentsOf: [0x70, 0, 0, 0x21, 0xff, 11])
            header.append(contentsOf: "NETSCAPE2.0".utf8)
            header.append(contentsOf: [3, 1, 0, 0, 0])
            try file.write(contentsOf: header)
        }

        func append(image: CGImage, rgba: Data, tick: Int) throws {
            try Task.checkCancellation()
            let rect: CGRect
            if let previous {
                guard tick >= startTick + 2, count < maximumFrameCount,
                      let change = changedRect(current: rgba, previous: previous, width: width, height: height) else { return }
                rect = change
                try flush(until: tick)
                startTick = tick
            } else {
                rect = CGRect(x: 0, y: 0, width: width, height: height)
            }
            guard let patch = image.cropping(to: rect) else { throw ScreenRecordingError.exportFailed }
            pending = try Self.compress(patch, x: Int(rect.minX), y: Int(rect.minY))
            previous = rgba
            count += 1
        }

        func finish(at tick: Int) throws {
            try Task.checkCancellation()
            guard count > 0 else { throw ScreenRecordingError.exportFailed }
            try flush(until: tick)
            try file.write(contentsOf: Data([0x3b]))
            try file.close()
        }

        private func flush(until tick: Int) throws {
            let delay = max(2, tick - startTick)
            guard delay <= 65535 else { throw ScreenRecordingError.exportFailed }
            // Disposal 1 preserves the previous canvas outside the changed rectangle.
            try file.write(contentsOf: Data([0x21, 0xf9, 4, 4] + Self.word(delay) + [0, 0]))
            try file.write(contentsOf: pending)
        }

        private static func word(_ value: Int) -> [UInt8] {
            [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
        }

        /// Convert ImageIO's single-image palette to a local palette and reuse its LZW blocks.
        private static func compress(_ image: CGImage, x: Int, y: Int) throws -> Data {
            let buffer = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(buffer, UTType.gif.identifier as CFString, 1, nil)
            else { throw ScreenRecordingError.exportFailed }
            CGImageDestinationAddImage(output, image, nil)
            guard CGImageDestinationFinalize(output) else { throw ScreenRecordingError.exportFailed }
            let bytes = buffer as Data
            guard bytes.count >= 14, bytes.starts(with: "GIF".utf8) else { throw ScreenRecordingError.exportFailed }
            var flags = bytes[10]
            var palette = 13
            func tableSize(_ packed: UInt8) -> Int { packed & 0x80 == 0 ? 0 : 6 << Int(packed & 7) }
            var offset = 13 + tableSize(flags)
            while offset < bytes.count, bytes[offset] == 0x21 {
                offset += 2
                while offset < bytes.count, bytes[offset] != 0 { offset += 1 + Int(bytes[offset]) }
                offset += 1
            }
            guard offset + 11 < bytes.count, bytes[offset] == 0x2c, bytes.last == 0x3b else {
                throw ScreenRecordingError.exportFailed
            }
            let descriptor = bytes[offset + 9]
            offset += 10
            if descriptor & 0x80 != 0 {
                flags = descriptor
                palette = offset
                offset += tableSize(flags)
            }
            guard tableSize(flags) > 0, offset + 1 < bytes.count else { throw ScreenRecordingError.exportFailed }
            var result = Data([0x2c] + word(x) + word(y))
            result.append(contentsOf: word(image.width) + word(image.height))
            result.append(0x80 | (descriptor & 0x40) | (flags & 7))
            result.append(bytes[palette..<(palette + tableSize(flags))])
            result.append(bytes[offset..<(bytes.count - 1)])
            return result
        }
    }
}
