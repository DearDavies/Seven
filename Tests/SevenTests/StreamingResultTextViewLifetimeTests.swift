import AppKit
import XCTest
@testable import Seven

@MainActor
final class StreamingResultTextViewLifetimeTests: XCTestCase {
    func testDefaultAndFrameInitializersAllocateOneStreamingBuffer() {
        var allocations = 0
        StreamingResultTextView.didAllocatePendingBuffer = { allocations += 1 }
        defer { StreamingResultTextView.didAllocatePendingBuffer = nil }

        autoreleasepool { _ = StreamingResultTextView() }
        XCTAssertEqual(allocations, 1, "init()")

        allocations = 0
        autoreleasepool {
            _ = StreamingResultTextView(frame: NSRect(x: 10, y: 20, width: 240, height: 80))
        }
        XCTAssertEqual(allocations, 1, "init(frame:)")
    }

    func testDefaultAndFrameInitializersStartWithTextKit1() {
        let frame = NSRect(x: 10, y: 20, width: 240, height: 80)
        for (view, expectedFrame) in [(StreamingResultTextView(), NSRect.zero), (StreamingResultTextView(frame: frame), frame)] {
            XCTAssertEqual(view.frame, expectedFrame)
            XCTAssertEqual(view.minSize, expectedFrame.size)
            // Reading layoutManager could switch an existing TextKit 2 view to TextKit 1.
            XCTAssertNil(view.textLayoutManager)
            XCTAssertNotNil(view.layoutManager)
            XCTAssertNotNil(view.textStorage)
        }
    }
}
