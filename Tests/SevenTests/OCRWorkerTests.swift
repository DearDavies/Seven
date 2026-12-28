import AppKit
import XCTest
@testable import Seven

extension OCRWorkerClient {
    private final class BundleToken {}

    /// The Seven binary built beside the test bundle. The test runner itself cannot act as the worker.
    static func builtForTesting(idleLifetime: TimeInterval = OCRWorkerClient.idleLifetime,
                                responseLimit: TimeInterval = OCRWorkerClient.responseLimit,
                                writeLimit: TimeInterval = OCRWorkerClient.writeLimit) -> OCRWorkerClient {
        let products = Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        return OCRWorkerClient(executable: products.appending(path: "Seven"), idleLifetime: idleLifetime,
                               responseLimit: responseLimit, writeLimit: writeLimit)
    }

    static let testing = builtForTesting()
}

final class OCRWorkerTests: XCTestCase {
    private let options = OCRTextRequest(minimumTextHeight: 0.001)

    private func image(width: Int = 900, height: Int = 260, space: CFString = CGColorSpace.sRGB, depth: Int = 8, channels: Int = 4,
                       info: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue, opaque: Bool = true,
                       fontSize: CGFloat = 34,
                       lines: [String] = ["Seven 内存测试 hello world", "@seven 3h", "Contact demo@example.org"]) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: depth, bytesPerRow: 0,
                                              space: try XCTUnwrap(CGColorSpace(name: space)), bitmapInfo: info))
        if opaque {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 30, y: height - Int(fontSize * 2) * (index + 1)),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.systemRed])
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func localLines(_ image: CGImage) throws -> [OCRTextLine] {
        guard case .lines(let lines) = try OCRVision.perform(.lines(options, separatesImageMetadata: true), on: image) else { return [] }
        return lines
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(condition())
    }

    /// The worker has to read exactly what recognition inside the app used to read.
    func testWorkerMatchesDirectRecognitionForEveryPixelLayout() async throws {
        let half = CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        let bgra = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let wide = try image(width: 1_400, height: 600)
        let images: [(String, CGImage)] = [
            ("sRGB", try image()),
            ("BGRA", try image(info: bgra)),
            ("Display P3", try image(space: CGColorSpace.displayP3)),
            ("transparent", try image(opaque: false)),
            ("gray", try image(space: CGColorSpace.genericGrayGamma2_2, channels: 1, info: CGImageAlphaInfo.none.rawValue)),
            ("extended", try image(space: CGColorSpace.extendedLinearDisplayP3, depth: 16, info: CGImageAlphaInfo.premultipliedLast.rawValue | half)),
            ("cropped", try XCTUnwrap(wide.cropping(to: CGRect(x: 20, y: 10, width: 700, height: 240)))),
            // Larger than one strip, so rows from several writes have to line up.
            ("large", try image(width: 3_840, height: 2_160, fontSize: 72, lines: (1...14).map { "Line \($0) 春天来了，花开了 value \($0 * 37)" }))
        ]
        for (name, image) in images {
            let expected = try localLines(image)
            XCTAssertFalse(expected.isEmpty, name)
            let actual = try await OCRWorkerClient.testing.lines(in: image, options, separatesImageMetadata: true)
            XCTAssertEqual(actual, expected, name)
        }
    }

    func testPixelsAndColorSpaceSurviveTheTransfer() throws {
        func deepGray(_ order: CGBitmapInfo) throws -> CGImage {
            try image(width: 1_111, height: 2_500, space: CGColorSpace.genericGrayGamma2_2, depth: 16, channels: 1,
                      info: CGImageAlphaInfo.none.rawValue | order.rawValue)
        }
        for source in try [image(width: 1_111, height: 1_500), image(width: 1_111, height: 1_500, space: CGColorSpace.displayP3),
                           deepGray(.byteOrder16Little), deepGray(.byteOrder16Big)] {
            let description = try XCTUnwrap(OCRWorkerImage(source))
            var ends: [Int32] = [-1, -1]
            XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
            defer { ends.forEach { close($0) } }
            let writer = ends[0]
            DispatchQueue.global().async { _ = description.send(source, to: writer) }
            let copy = try XCTUnwrap(description.receive(from: ends[1]))
            XCTAssertEqual(copy.colorSpace, source.colorSpace)
            XCTAssertEqual(copy.bitsPerComponent, source.bitsPerComponent)
            let original = NSBitmapImageRep(cgImage: source), received = NSBitmapImageRep(cgImage: copy)
            for (x, y) in [(0, 0), (40, 45), (1_110, source.height - 1), (555, 1_024)] + (30..<400).map({ ($0, 50) }) {
                XCTAssertEqual(original.colorAt(x: x, y: y), received.colorAt(x: x, y: y))
            }
        }
    }

    func testWorkerReadsQRCodes() async throws {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data("seven worker".utf8), forKey: "inputMessage")
        let code = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let image = try XCTUnwrap(CIContext().createCGImage(code, from: code.extent.insetBy(dx: -40, dy: -40)))
        let codes = try await OCRWorkerClient.testing.qrCodes(in: image)
        XCTAssertEqual(codes, ["seven worker"])
    }

    /// A paused worker cannot reply, so the request is certain to be unfinished when it is cancelled.
    func testCancellationReturnsWithoutWaitingAndTheWorkerStaysUsable() async throws {
        let client = OCRWorkerClient.builtForTesting()
        let expected = try await client.lines(in: image(), options)
        let worker = try XCTUnwrap(client.workerProcessID)
        kill(worker, SIGSTOP)
        let task = Task { [options] in try await client.lines(in: image(width: 3_840, height: 2_160), options) }
        try await Task.sleep(for: .milliseconds(40))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("A cancelled recognition must not return text")
        } catch { XCTAssertTrue(error is CancellationError) }
        kill(worker, SIGCONT)
        let lines = try await client.lines(in: image(), options)
        XCTAssertEqual(lines, expected)
        XCTAssertEqual(client.workerProcessID, worker)
    }

    /// Nothing resumes the paused worker, so the next request can only finish in another one.
    func testStuckWorkerIsReplacedAfterACancellation() async throws {
        let client = OCRWorkerClient.builtForTesting(responseLimit: 0.3)
        let small = try image(width: 600, height: 160)
        let expected = try await client.lines(in: small, options)
        let stuck = try XCTUnwrap(client.workerProcessID)
        kill(stuck, SIGSTOP)
        let cancelled = Task { [options] in try await client.lines(in: small, options) }
        try await Task.sleep(for: .milliseconds(200))
        cancelled.cancel()
        try await Task.sleep(for: .milliseconds(500))
        let lines = try await client.lines(in: small, options)
        XCTAssertEqual(lines, expected)
        XCTAssertNotEqual(client.workerProcessID, stuck)
        try await waitUntil { kill(stuck, 0) != 0 }
    }

    /// The worker is only slow. The small images wait in the socket's buffer, the large one is still being written.
    func testLateConfirmationDoesNotDisturbOtherRequests() async throws {
        let small = try image(width: 600, height: 160), large = try image(width: 3_840, height: 2_160)
        for kept in [small, large] {
            let client = OCRWorkerClient.builtForTesting(responseLimit: 0.3)
            let expected = try await client.lines(in: kept, options)
            let slow = try XCTUnwrap(client.workerProcessID)
            kill(slow, SIGSTOP)
            let unrelated = Task { [options] in try await client.lines(in: kept, options) }
            try await Task.sleep(for: .milliseconds(200))
            let cancelled = Task { [options] in try await client.lines(in: small, options) }
            try await Task.sleep(for: .milliseconds(200))
            cancelled.cancel()
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(client.workerProcessID, slow)
            // Moves on to another worker while the slow one keeps its request.
            _ = try await client.lines(in: small, options)
            let replacement = try XCTUnwrap(client.workerProcessID)
            XCTAssertNotEqual(replacement, slow)
            XCTAssertEqual(kill(slow, 0), 0)
            kill(slow, SIGCONT)
            // With the replacement paused, the result can only come from the slow worker.
            kill(replacement, SIGSTOP)
            let lines = try await unrelated.value
            XCTAssertEqual(lines, expected)
            try await waitUntil { kill(slow, 0) != 0 }
            kill(replacement, SIGKILL)
        }
    }

    /// Nothing is cancelled here. The limit covers the whole wait, not each of the writes that make up an image.
    func testWorkerThatStopsReadingIsReplaced() async throws {
        let limit: TimeInterval = 3
        let client = OCRWorkerClient.builtForTesting(writeLimit: limit)
        let large = try image(width: 1_400, height: 900)
        _ = try await client.qrCodes(in: large)
        let stuck = try XCTUnwrap(client.workerProcessID)
        kill(stuck, SIGSTOP)
        let start = ContinuousClock.now
        _ = try await client.qrCodes(in: large)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2 * limit))
        XCTAssertNotEqual(client.workerProcessID, stuck)
        try await waitUntil { kill(stuck, 0) != 0 }
    }

    /// Each pause is longer than a single wait, yet the reader never stops for the whole limit.
    func testSlowReaderIsNotTreatedAsStuck() throws {
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        defer { ends.forEach { close($0) } }
        var writeWait = timeval(tv_sec: 0, tv_usec: 50_000)
        setsockopt(ends[0], SOL_SOCKET, SO_SNDTIMEO, &writeWait, socklen_t(MemoryLayout<timeval>.size))
        let pixels = Data(repeating: 7, count: 256 * 1_024), reader = ends[1]
        let received = expectation(description: "The slow reader gets everything")
        Thread.detachNewThread {
            var part = [UInt8](repeating: 0, count: 64 * 1_024)
            for _ in 0..<4 {
                Thread.sleep(forTimeInterval: 0.2)
                guard part.withUnsafeMutableBytes({ OCRWorkerChannel.read(into: $0, from: reader) }) else { return }
            }
            received.fulfill()
        }
        XCTAssertTrue(pixels.withUnsafeBytes { OCRWorkerChannel.write($0, to: ends[0]) })
        wait(for: [received], timeout: 5)
    }

    /// Selecting an area may take longer than the rest of the idle period.
    func testLoadingModelsRestartsTheIdlePeriod() async throws {
        let client = OCRWorkerClient.builtForTesting(idleLifetime: 1.5)
        _ = try await client.lines(in: image(), options)
        let worker = try XCTUnwrap(client.workerProcessID)
        try await Task.sleep(for: .seconds(0.9))
        client.loadModels()
        try await Task.sleep(for: .seconds(0.9))
        XCTAssertEqual(client.workerProcessID, worker)
        try await waitUntil { kill(worker, 0) != 0 }
    }

    func testLoadingModelsDoesNotKeepAStuckWorkerAlive() async throws {
        let client = OCRWorkerClient.builtForTesting(idleLifetime: 0.3)
        client.loadModels()
        try await waitUntil { client.workerProcessID != nil }
        let worker = try XCTUnwrap(client.workerProcessID)
        kill(worker, SIGSTOP)
        try await waitUntil { kill(worker, 0) != 0 }
        XCTAssertNil(client.workerProcessID)
    }

    func testReplyThatCannotBeSentClosesTheSocket() {
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        defer { ends.forEach { close($0) } }
        OCRWorkerHost.deliver(OCRWorkerResponse(id: 1, reply: .qrCodes(["seven"])), to: ends[0], maximumBytes: 8)
        XCTAssertNil(OCRWorkerChannel.receive(OCRWorkerResponse.self, from: ends[1]))
    }

    /// Twelve screenshots of 12 MB each. Kept images would add about 144 MB.
    func testFinishedImagesDoNotStayInTheWorker() async throws {
        let client = OCRWorkerClient.builtForTesting()
        let screenshot = try image(width: 2_048, height: 1_536)
        func footprint() throws -> Int {
            var usage = rusage_info_v4()
            let worker = try XCTUnwrap(client.workerProcessID)
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(worker, RUSAGE_INFO_V4, $0) }
            }
            XCTAssertEqual(result, 0)
            return Int(usage.ri_phys_footprint) / 1_048_576
        }
        for _ in 0..<2 { _ = try await client.lines(in: screenshot, options) }
        let before = try footprint()
        for _ in 0..<12 { _ = try await client.lines(in: screenshot, options) }
        XCTAssertLessThan(try footprint() - before, 60)
    }

    /// More requests than the system has worker threads, which once left every recognition waiting for the others.
    func testBurstOfRequestsFinishesAndKeepsItsOwnResults() async throws {
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for index in 1...70 {
                let image = try image(lines: ["Request number \(index + 100)"])
                group.addTask { [options] in
                    (index, try await OCRWorkerClient.testing.lines(in: image, options).map(\.text).joined())
                }
            }
            for try await (index, text) in group { XCTAssertTrue(text.contains("\(index + 100)"), text) }
        }
    }

    func testLostWorkerIsReplacedDuringARequest() async throws {
        let client = OCRWorkerClient.builtForTesting()
        let expected = try await client.lines(in: image(), options)
        let first = try XCTUnwrap(client.workerProcessID)
        kill(first, SIGSTOP)
        let task = Task { [options] in try await client.lines(in: image(), options) }
        try await Task.sleep(for: .milliseconds(40))
        kill(first, SIGKILL)
        let lines = try await task.value
        XCTAssertEqual(lines, expected)
        XCTAssertNotEqual(client.workerProcessID, first)
    }

    func testWorkerThatNeverStartsFailsInsteadOfRecognizingInTheApp() async throws {
        for path in ["/usr/bin/false", "/nonexistent/Seven"] {
            let client = OCRWorkerClient(executable: URL(filePath: path))
            do {
                _ = try await client.lines(in: image(), options)
                XCTFail("Recognition needs a worker")
            } catch { XCTAssertEqual(error as? OCRFailure, .recognitionFailed) }
        }
    }

    func testMemoryPressureEndsOnlyAnIdleWorker() async throws {
        let client = OCRWorkerClient.builtForTesting()
        _ = try await client.lines(in: image(), options)
        let worker = try XCTUnwrap(client.workerProcessID)
        kill(worker, SIGSTOP)
        let task = Task { [options] in try await client.lines(in: image(), options) }
        try await Task.sleep(for: .milliseconds(40))
        client.endIdleWorker()
        kill(worker, SIGCONT)
        _ = try await task.value
        XCTAssertEqual(client.workerProcessID, worker)
        client.endIdleWorker()
        try await waitUntil { kill(worker, 0) != 0 }
    }

    func testIdleWorkerExitsAndTheNextRequestStartsAnother() async throws {
        let client = OCRWorkerClient.builtForTesting(idleLifetime: 0.3)
        _ = try await client.lines(in: image(), options)
        let first = try XCTUnwrap(client.workerProcessID)
        try await waitUntil { kill(first, 0) != 0 }
        XCTAssertNil(client.workerProcessID)
        let lines = try await client.lines(in: image(), options)
        XCTAssertFalse(lines.isEmpty)
        XCTAssertNotEqual(client.workerProcessID, first)
    }
}
