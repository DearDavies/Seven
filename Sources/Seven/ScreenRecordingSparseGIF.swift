import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Differential-rectangle GIF encoder built on ImageIO.
/// Crops frames after the first to their changed bounding box and patches each GIF89a image descriptor
/// origin plus disposal mode (keep canvas), shrinking UI screen-recording GIFs without external binaries.
enum ScreenRecordingSparseGIF {
    static let maximumFrameCount = 600

    /// Caps effective GIF frame rate so long recordings stay within the 600-frame memory budget.
    static func effectiveFramesPerSecond(requestedFPS: Double, clipSeconds: Double) -> Double {
        let safeLength = max(0.25, clipSeconds)
        let capFPS = Double(maximumFrameCount) / safeLength
        return max(1.0, min(requestedFPS, capFPS))
    }

    struct RasterFrame {
        let image: CGImage
        let rgba: Data
        let width: Int
        let height: Int
        var delaySeconds: Double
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

    /// Encodes a sequence of frames using differential dirty rectangles and returns GIF89a data, or nil if fallback is needed.
    static func encode(_ frames: [RasterFrame]) -> Data? {
        guard let first = frames.first else { return nil }
        let fullRect = CGRect(x: 0, y: 0, width: first.width, height: first.height)

        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            buffer, UTType.gif.identifier as CFString, frames.count, nil
        ) else { return nil }

        let headerProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
                kCGImagePropertyGIFHasGlobalColorMap: false
            ]
        ]
        CGImageDestinationSetProperties(destination, headerProps as CFDictionary)

        var regions: [CGRect] = []
        regions.reserveCapacity(frames.count)
        var previousRGBA: Data?

        for (index, frame) in frames.enumerated() {
            let rect: CGRect
            if index == 0 {
                rect = fullRect
            } else if let prev = previousRGBA, let diff = changedRect(current: frame.rgba, previous: prev, width: frame.width, height: frame.height) {
                rect = diff
            } else {
                rect = CGRect(x: 0, y: 0, width: 1, height: 1)
            }

            let patch: CGImage
            if rect == fullRect {
                patch = frame.image
            } else if let cropped = frame.image.cropping(to: rect) {
                patch = cropped
            } else {
                return nil
            }

            let clampedDelay = max(0.02, min(4.0, frame.delaySeconds))
            let frameProps: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: clampedDelay,
                    kCGImagePropertyGIFUnclampedDelayTime: clampedDelay
                ]
            ]
            CGImageDestinationAddImage(destination, patch, frameProps as CFDictionary)
            regions.append(rect)
            previousRGBA = frame.rgba
        }

        guard CGImageDestinationFinalize(destination) else { return nil }
        var data = buffer as Data
        guard patchFrameOriginsAndDisposal(in: &data, regions: regions) else { return nil }
        return data
    }

    /// Rewrites each frame's GIF89a image descriptor (left, top) and sets GCE disposal method 1 (do not dispose).
    static func patchFrameOriginsAndDisposal(in bytes: inout Data, regions: [CGRect]) -> Bool {
        guard bytes.count >= 13, bytes.starts(with: "GIF".utf8) else { return false }
        func colorTableSize(_ packedFlags: UInt8) -> Int {
            (packedFlags & 0x80) == 0 ? 0 : 3 << (Int(packedFlags & 0x07) + 1)
        }
        func readWord(_ index: Int) -> Int {
            Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
        }

        var offset = 13 + colorTableSize(bytes[10])
        var frameIndex = 0
        var gcePackedOffset: Int?

        while offset < bytes.count {
            switch bytes[offset] {
            case 0x3B: // Trailer
                return frameIndex == regions.count && offset == bytes.count - 1
            case 0x21: // Extension block
                guard offset + 2 < bytes.count else { return false }
                if bytes[offset + 1] == 0xF9 {
                    guard bytes[offset + 2] == 4, offset + 7 < bytes.count else { return false }
                    gcePackedOffset = offset + 3
                }
                offset += 2
            case 0x2C: // Image descriptor
                guard offset + 10 < bytes.count, frameIndex < regions.count, let packedOffset = gcePackedOffset else {
                    return false
                }
                let rect = regions[frameIndex]
                guard readWord(offset + 1) == 0,
                      readWord(offset + 3) == 0,
                      readWord(offset + 5) == Int(rect.width),
                      readWord(offset + 7) == Int(rect.height) else { return false }
                let x = Int(rect.minX)
                let y = Int(rect.minY)
                bytes[offset + 1] = UInt8(truncatingIfNeeded: x)
                bytes[offset + 2] = UInt8(truncatingIfNeeded: x >> 8)
                bytes[offset + 3] = UInt8(truncatingIfNeeded: y)
                bytes[offset + 4] = UInt8(truncatingIfNeeded: y >> 8)
                // Set disposal method bits (4..2) to 1 (leave previous canvas in place).
                bytes[packedOffset] = (bytes[packedOffset] & ~0x1C) | 0x04
                frameIndex += 1
                gcePackedOffset = nil
                offset += 11 + colorTableSize(bytes[offset + 9])
            default:
                return false
            }

            // Skip length-prefixed sub-blocks terminated by a 0-length block.
            while offset < bytes.count && bytes[offset] != 0 {
                offset += 1 + Int(bytes[offset])
            }
            guard offset < bytes.count else { return false }
            offset += 1
        }
        return false
    }
}
