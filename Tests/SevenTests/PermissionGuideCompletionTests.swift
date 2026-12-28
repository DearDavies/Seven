import AppKit
import XCTest
@testable import Seven

@MainActor
final class PermissionGuideCompletionTests: XCTestCase {
    private final class Tracker: PermissionWindowTracking {
        var onFrameChange: ((CGRect) -> Void)?
        var onSettingsClosed: (() -> Void)?
        var onPoll: (() -> Void)?
        var running = false
        var started = XCTestExpectation(description: "开始跟踪授权页")
        func start() { running = true; started.fulfill() }
        func stop() { running = false }
    }

    func testGuideStopsOnActualGrantEvenWhenSettingsFrameNeverChanges() async {
        for requested in [PermissionGuide.Permission.accessibility, .screenRecording] {
            let tracker = Tracker()
            var granted = false
            let guide = PermissionGuide(tracker: tracker, openPane: { _ in true }, isGranted: {
                $0 == requested ? granted : true
            })
            guide.authorize(requested)
            await fulfillment(of: [tracker.started], timeout: 2)
            tracker.onPoll?()
            XCTAssertTrue(tracker.running)
            granted = true
            tracker.onPoll?()
            XCTAssertFalse(tracker.running)
            guide.close()
        }
    }

    func testClosingSettingsDiscardsRequestAndCurrentGrantCompletesOnce() async {
        let tracker = Tracker()
        var granted = false
        let guide = PermissionGuide(tracker: tracker, openPane: { _ in true }, isGranted: { _ in granted })
        var completions: [String] = []
        guide.authorize(.accessibility, onGranted: { completions.append("previous") })
        await fulfillment(of: [tracker.started], timeout: 2)
        tracker.onSettingsClosed?()
        XCTAssertFalse(tracker.running)
        XCTAssertTrue(completions.isEmpty)

        tracker.started = XCTestExpectation(description: "跟踪下一次授权")
        guide.authorize(.accessibility, onGranted: { completions.append("current") })
        await fulfillment(of: [tracker.started], timeout: 2)
        granted = true
        tracker.onPoll?()
        tracker.onPoll?()
        guide.close()
        XCTAssertEqual(completions, ["current"])
    }

    func testRefreshCompletesManualGrantWhenOpeningSettingsFailed() async {
        let tracker = Tracker()
        let triedOpening = expectation(description: "尝试打开系统设置")
        var granted = false
        let guide = PermissionGuide(tracker: tracker, openPane: { _ in
            triedOpening.fulfill()
            return false
        }, isGranted: { _ in granted })
        var completions = 0
        guide.authorize(.accessibility, onGranted: { completions += 1 })
        await fulfillment(of: [triedOpening], timeout: 2)
        XCTAssertFalse(tracker.running)
        guide.refreshPermission()
        XCTAssertEqual(completions, 0)

        granted = true
        guide.refreshPermission()
        guide.refreshPermission()
        XCTAssertEqual(completions, 1)
    }

    func testPanelPlacementPointsArrowTowardSettingsWindowOnEachEdge() {
        let visible = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let panelSize = CGSize(width: 360, height: 120)

        let below = PermissionGuide.panelPlacement(
            size: panelSize,
            beside: CGRect(x: 300, y: 200, width: 600, height: 500),
            in: visible
        )
        XCTAssertEqual(below.arrowDirection, .up)
        XCTAssertEqual(below.arrowDirection.symbolName, "arrowshape.up.fill")
        XCTAssertEqual(below.arrowDirection.nudgeVector, CGSize(width: 0, height: -1))
        XCTAssertLessThan(below.frame.maxY, 200)

        let right = PermissionGuide.panelPlacement(
            size: panelSize,
            beside: CGRect(x: 100, y: 20, width: 600, height: 650),
            in: visible
        )
        XCTAssertEqual(right.arrowDirection, .left)
        XCTAssertEqual(right.arrowDirection.symbolName, "arrowshape.left.fill")
        XCTAssertEqual(right.arrowDirection.nudgeVector, CGSize(width: -1, height: 0))
        XCTAssertGreaterThan(right.frame.minX, 700)

        let left = PermissionGuide.panelPlacement(
            size: panelSize,
            beside: CGRect(x: 550, y: 20, width: 600, height: 650),
            in: visible
        )
        XCTAssertEqual(left.arrowDirection, .right)
        XCTAssertEqual(left.arrowDirection.symbolName, "arrowshape.right.fill")
        XCTAssertEqual(left.arrowDirection.nudgeVector, CGSize(width: 1, height: 0))
        XCTAssertLessThan(left.frame.maxX, 550)

        let above = PermissionGuide.panelPlacement(
            size: panelSize,
            beside: CGRect(x: 200, y: 20, width: 800, height: 500),
            in: visible
        )
        XCTAssertEqual(above.arrowDirection, .down)
        XCTAssertEqual(above.arrowDirection.symbolName, "arrowshape.down.fill")
        XCTAssertEqual(above.arrowDirection.nudgeVector, CGSize(width: 0, height: 1))
        XCTAssertGreaterThan(above.frame.minY, 520)

        let fallbackBottom = PermissionGuide.panelPlacement(
            size: panelSize,
            beside: CGRect(x: 100, y: 10, width: 1000, height: 760),
            in: visible
        )
        XCTAssertEqual(fallbackBottom.arrowDirection, .up)
        XCTAssertEqual(fallbackBottom.frame.minY, visible.minY)
    }
}
