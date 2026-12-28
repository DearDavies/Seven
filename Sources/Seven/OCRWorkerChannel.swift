import CoreGraphics
import Foundation

/// Sent by the app. A message without an operation cancels the earlier one with the same ID.
struct OCRWorkerRequest: Codable {
    struct Work: Codable {
        let operation: OCROperation
        /// Its pixels follow the message.
        let image: OCRWorkerImage
    }
    let id: UInt32
    var work: Work?
}

/// Sent by the worker. A missing reply means Vision could not process the image, or confirms a cancellation.
struct OCRWorkerResponse: Codable {
    let id: UInt32
    let reply: OCRReply?
}

/// Blocking, length-prefixed messages over the socket shared by the app and its worker.
enum OCRWorkerChannel {
    static let maximumMessageBytes: UInt32 = 64 * 1_024 * 1_024
    /// On a socket with a send timeout, this many timeouts in a row without progress mean the reader has stopped.
    static let stalledWaits = 20

    static func send<T: Encodable>(_ message: T, to socket: Int32, maximumBytes: UInt32 = maximumMessageBytes) -> Bool {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let body = try? encoder.encode(message), let count = UInt32(exactly: body.count),
              count <= maximumBytes else { return false }
        let frame = withUnsafeBytes(of: count) { Data($0) } + body
        return frame.withUnsafeBytes { write($0, to: socket) }
    }

    /// Returns `nil` once the other side is gone.
    static func receive<T: Decodable>(_ type: T.Type, from socket: Int32) -> T? {
        var count: UInt32 = 0
        guard withUnsafeMutableBytes(of: &count, { read(into: $0, from: socket) }), count <= maximumMessageBytes else { return nil }
        var body = Data(count: Int(count))
        guard body.withUnsafeMutableBytes({ read(into: $0, from: socket) }) else { return nil }
        return try? PropertyListDecoder().decode(type, from: body)
    }

    static func write(_ bytes: UnsafeRawBufferPointer, to socket: Int32) -> Bool {
        var sent = 0, waits = 0
        while sent < bytes.count {
            let count = Darwin.write(socket, bytes.baseAddress?.advanced(by: sent), bytes.count - sent)
            if count > 0 {
                sent += count
                waits = 0
            } else if count < 0, errno == EAGAIN {
                waits += 1
                if waits == stalledWaits { return false }
            } else if count == 0 || errno != EINTR { return false }
        }
        return true
    }

    static func read(into bytes: UnsafeMutableRawBufferPointer, from socket: Int32) -> Bool {
        var received = 0
        while received < bytes.count {
            let count = Darwin.read(socket, bytes.baseAddress?.advanced(by: received), bytes.count - received)
            if count > 0 { received += count } else if count == 0 || errno != EINTR { return false }
        }
        return true
    }
}

/// Describes pixels sent row by row, so the app never holds a second full copy of a large screenshot.
/// The source color space and depth are kept because converting them can change what Vision reads.
struct OCRWorkerImage: Codable {
    private static let stripBytes = 4 * 1_024 * 1_024

    let width: Int
    let height: Int
    let bitsPerComponent: Int
    let bitsPerPixel: Int
    let bytesPerRow: Int
    let bitmapInfo: UInt32
    let colorSpace: Data

    private var stripRows: Int { min(height, max(1, Self.stripBytes / bytesPerRow)) }

    init?(_ image: CGImage) {
        guard let description = Self.formats(for: image).lazy.compactMap({ Self(image, as: $0) }).first else { return nil }
        self = description
    }

    private init?(_ image: CGImage, as format: Format) {
        guard let space = Self.encode(format.space) else { return nil }
        width = image.width
        height = image.height
        bitsPerComponent = format.depth
        bitsPerPixel = format.depth * format.channels
        // Core Graphics draws fastest into rows aligned to 64 bytes.
        bytesPerRow = (image.width * bitsPerPixel / 8 + 63) / 64 * 64
        bitmapInfo = format.info
        colorSpace = space
        guard strip() != nil else { return nil }
    }

    func send(_ image: CGImage, to socket: Int32) -> Bool {
        guard let context = strip(), let pixels = context.data else { return false }
        let rows = context.height
        // Every strip replaces the previous one, transparent pixels included.
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        for start in stride(from: 0, to: height, by: rows) {
            let count = min(rows, height - start)
            let sent = autoreleasepool {
                guard let slice = image.cropping(to: CGRect(x: 0, y: start, width: width, height: count)) else { return false }
                context.draw(slice, in: CGRect(x: 0, y: rows - count, width: width, height: count))
                return OCRWorkerChannel.write(UnsafeRawBufferPointer(start: pixels, count: count * bytesPerRow), to: socket)
            }
            guard sent else { return false }
        }
        return true
    }

    /// Returns `nil` once the app is gone.
    func receive(from socket: Int32) -> CGImage? {
        guard let space = Self.decode(colorSpace) else { return nil }
        let pixels = UnsafeMutableRawBufferPointer.allocate(byteCount: bytesPerRow * height, alignment: 64)
        guard OCRWorkerChannel.read(into: pixels, from: socket), let base = pixels.baseAddress,
              let provider = CGDataProvider(dataInfo: nil, data: base, size: pixels.count, releaseData: { _, data, _ in
                  UnsafeMutableRawPointer(mutating: data).deallocate()
              }) else {
            pixels.deallocate()
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: bitsPerComponent, bitsPerPixel: bitsPerPixel,
                       bytesPerRow: bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func strip() -> CGContext? {
        guard let space = Self.decode(colorSpace) else { return nil }
        return CGContext(data: nil, width: width, height: stripRows, bitsPerComponent: bitsPerComponent,
                         bytesPerRow: bytesPerRow, space: space, bitmapInfo: bitmapInfo)
    }

    private struct Format {
        let space: CGColorSpace
        let depth: Int
        let channels: Int
        let info: UInt32
    }

    /// The closest layout first, then plain sRGB for color spaces a bitmap context cannot draw into.
    private static func formats(for image: CGImage) -> [Format] {
        var alpha = CGImageAlphaInfo.premultipliedLast.rawValue
        if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { alpha = CGImageAlphaInfo.noneSkipLast.rawValue }
        var formats: [Format] = []
        if let space = image.colorSpace {
            let isDeep = image.bitsPerComponent > 8 || CGColorSpaceUsesExtendedRange(space)
            if space.model == .rgb, isDeep {
                let half = CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
                formats.append(Format(space: space, depth: 16, channels: 4, info: alpha | half))
            } else if space.model == .rgb {
                formats.append(Format(space: space, depth: 8, channels: 4, info: alpha))
            } else if space.model == .monochrome, alpha == CGImageAlphaInfo.noneSkipLast.rawValue {
                let order = isDeep ? CGBitmapInfo.byteOrder16Little.rawValue : 0
                formats.append(Format(space: space, depth: isDeep ? 16 : 8, channels: 1, info: CGImageAlphaInfo.none.rawValue | order))
            }
        }
        if let space = CGColorSpace(name: CGColorSpace.sRGB) { formats.append(Format(space: space, depth: 8, channels: 4, info: alpha)) }
        return formats
    }

    private static func encode(_ space: CGColorSpace) -> Data? {
        // A property list needs a container, and a named space is described by a bare string.
        space.copyPropertyList().flatMap { try? PropertyListSerialization.data(fromPropertyList: [$0], format: .binary, options: 0) }
    }

    private static func decode(_ data: Data) -> CGColorSpace? {
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any], let value = list.first else { return nil }
        return CGColorSpace(propertyListPlist: value as CFPropertyList)
    }
}
