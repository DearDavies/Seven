import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import Seven

@MainActor
final class ScreenshotClotheslineTests: XCTestCase {
    private typealias Token = Design.ScreenshotShelf.Clothesline
    private var directories: [URL] = []

    override func tearDown() async throws {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
    }

    // MARK: Motion

    func testSwingsDieDownAndEverythingComesToRestInPlace() {
        var motion = line(widths: [158, 60, 158])
        motion.swingOnOpening()
        XCTAssertGreaterThan(motion.pegs.map { abs($0.angle) }.max() ?? 0, 1)
        motion.nudge(motion.pegs[1].id)
        motion.release([motion.pegs[2].id])
        var swept = line(widths: [158])
        swept.brush(swept.pegs[0].id, direction: 3)
        _ = swept.advance(by: 0.05)
        XCTAssertLessThan(swept.pegs[0].angle, 0, "A card swept to the right swings its foot to the right.")
        motion.brush(motion.pegs[0].id, direction: 3)
        XCTAssertLessThan(run(&motion), 4, "A line left alone stops, so it costs nothing while it is open.")
        XCTAssertEqual(motion.pegs.map(\.angle), [0, 0, 0])
        XCTAssertEqual(motion.pegs.map(\.dip), [0, 0, 0])
        XCTAssertEqual(motion.pegs.map(\.x), motion.restingCenters)
    }

    func testReduceMotionPlacesCardsAtRestAtOnce() {
        var motion = line(widths: Array(repeating: 158, count: 20))
        motion.isStill = true
        motion.swingOnOpening()
        motion.nudge(motion.pegs[0].id)
        motion.brush(motion.pegs[1].id, direction: 3)
        motion.scroll(by: 300)
        XCTAssertFalse(motion.advance(by: 0.016))
        XCTAssertEqual(motion.scroll, 300, "Scrolling follows the wheel directly.")
        XCTAssertTrue(motion.pegs.allSatisfy { $0.angle == 0 && $0.dip == 0 && $0.drop == 0 })
        motion.hang([(UUID(), CGSize(width: 100, height: 80))], arriving: true)
        XCTAssertEqual(motion.pegs[0].drop, 0)
        XCTAssertEqual(motion.pegs[0].x, motion.restingCenters[0])
    }

    func testScrollingUsesTheWholeLineAndKeyboardRevealShowsWholeCards() throws {
        var motion = line(widths: Array(repeating: 158, count: 20))
        motion.scroll(by: 100_000)
        _ = run(&motion)
        let last = try XCTUnwrap(motion.pegs.last)
        XCTAssertEqual(motion.screenX(of: last) + last.size.width / 2, motion.width - Token.leadingInset, accuracy: 0.1)
        motion.reveal(motion.pegs[0].id)
        _ = run(&motion)
        XCTAssertEqual(motion.scroll, 0)
        motion.reveal(motion.pegs[9].id)
        _ = run(&motion)
        let shown = motion.pegs[9]
        XCTAssertGreaterThanOrEqual(motion.screenX(of: shown) - shown.size.width / 2, 0)
        XCTAssertLessThanOrEqual(motion.screenX(of: shown) + shown.size.width / 2, motion.width)
    }

    func testRemovingACardClosesTheGapAndShortensTheScroll() {
        var motion = line(widths: Array(repeating: 158, count: 12))
        motion.scroll(by: 100_000)
        _ = run(&motion)
        let kept = Array(motion.pegs.prefix(2))
        motion.hang(kept.map { ($0.id, $0.size) }, arriving: true)
        _ = run(&motion)
        XCTAssertEqual(motion.scroll, 0)
        XCTAssertEqual(motion.pegs[1].x - motion.pegs[0].x, 158 + Token.spacing, accuracy: 0.01)
    }

    func testPicturesKeepTheirShapeAndAreNeverEnlarged() {
        XCTAssertEqual(ScreenshotClotheslineMotion.pictureSize(for: CGSize(width: 1500, height: 1000)), CGSize(width: 150, height: 100))
        XCTAssertEqual(ScreenshotClotheslineMotion.pictureSize(for: CGSize(width: 80, height: 60)), CGSize(width: 80, height: 60))
        XCTAssertEqual(ScreenshotClotheslineMotion.pictureSize(for: CGSize(width: 800, height: 2400)).height, Token.tallPictureHeight)
        let sliver = ScreenshotClotheslineMotion.pictureSize(for: CGSize(width: 900, height: 60_000))
        XCTAssertEqual(sliver, CGSize(width: Token.minimumPicture, height: Token.tallPictureHeight))
        XCTAssertEqual(ScreenshotClotheslineMotion.cardSize(for: CGSize(width: 1500, height: 60), isRecording: false),
                       CGSize(width: 150 + 2 * Token.glassInset, height: 6 + 2 * Token.glassInset), "The glass hugs a thin strip.")
    }

    func testACopiedGIFHangsInFilmShapedLikeItsFirstFrame() async throws {
        let folder = try directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "tall.gif")
        let image = try XCTUnwrap(picture(width: 120).cgImage(forProposedRect: nil, context: nil, hints: nil))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let store = ScreenshotShelfStore(directory: try directory())
        XCTAssertTrue(store.add(ScreenshotShelfClip(file: url)))
        await store.waitForWrites()
        let entry = try XCTUnwrap(store.entries.first)
        XCTAssertTrue(entry.isFilm)
        _ = await store.restoreThumbnail(for: entry)

        let cover = try XCTUnwrap(store.thumbnailSize(for: entry))
        XCTAssertEqual(cover.width / cover.height, 120.0 / 200.0, accuracy: 0.02)
        let hanging = try XCTUnwrap(store.thumbnail(for: entry, paper: .hanging))
        XCTAssertEqual(hanging.size.width / hanging.size.height, 120.0 / 200.0, accuracy: 0.02, "The frame alone, with no name below it.")
        XCTAssertEqual(ScreenshotClotheslineMotion.cardSize(for: entry, cover: cover),
                       ScreenshotClotheslineMotion.cardSize(for: cover, isRecording: true), "It hangs like a recording of that shape.")
        XCTAssertEqual(ScreenshotClotheslineMotion.cardSize(for: entry),
                       ScreenshotClotheslineMotion.cardSize(for: CGSize(width: 384, height: 216), isRecording: true),
                       "Before its frame is drawn, it hangs as large as a wide video, not shrunk to a sliver.")
    }

    func testTheLineShapeMatchesAddingUpEveryCard() {
        var motion = line(widths: (0..<80).map { CGFloat(90 + ($0 * 37) % 160) })
        motion.width = 2_560
        motion.scroll(by: 700)
        for id in motion.pegs.prefix(30).map(\.id) { motion.nudge(id) }
        for _ in 0..<8 { _ = motion.advance(by: 1.0 / 120) }
        XCTAssertTrue(motion.pegs.contains { $0.dip != 0 }, "Some cards are being tugged.")
        // The line as it was worked out before: every card at every point.
        func reference(_ x: CGFloat) -> CGFloat {
            let part = min(1, max(0, x / motion.width))
            var total: CGFloat = 0
            for peg in motion.pegs {
                let place = (peg.x - motion.scroll) / motion.width
                guard place > 0, place < 1 else { continue }
                total += peg.load * min(part, place) * (1 - max(part, place))
            }
            let limit = Token.sag(width: motion.width) - Token.bareSag
            var y = Token.lineTop + Token.bareSag * 4 * part * (1 - part) + limit * (1 - exp(-total * Token.loadSag / limit))
            for peg in motion.pegs where peg.dip != 0 {
                let distance = (x - motion.screenX(of: peg)) / Token.dipReach
                if abs(distance) < 3 { y += peg.dip * exp(-distance * distance) }
            }
            return y
        }
        let shape = motion.lineShape()
        for x in stride(from: CGFloat(-8), through: 2_568, by: 8) {
            XCTAssertEqual(shape.y(at: x), reference(x), accuracy: 1e-9, "At \(x)")
        }
    }

    func testACopiedPictureTakesItsShapeOnceItsCoverIsDrawn() async throws {
        let (store, view) = try await tallCopiedPicture()
        let entry = try XCTUnwrap(store.entries.first)
        view.show(store.entries, opening: true)
        let wide = try XCTUnwrap(view.pegs[entry.id]).frame.size
        XCTAssertGreaterThan(wide.width, wide.height, "A wide frame stands in.")
        for _ in 0..<100 where (view.pegs[entry.id]?.frame.height ?? 0) <= (view.pegs[entry.id]?.frame.width ?? 0) {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let card = try XCTUnwrap(view.pegs[entry.id])
        XCTAssertGreaterThan(card.frame.height, card.frame.width, "Once drawn, the card takes the picture's tall shape.")
        XCTAssertNotNil(card.image)
        XCTAssertEqual(view.motion.pegs.first?.size, card.frame.size)
    }

    func testACardBeingDraggedOutKeepsItsViewWhenItsCoverArrives() async throws {
        let (store, view) = try await tallCopiedPicture()
        let entry = try XCTUnwrap(store.entries.first)
        view.show(store.entries, opening: true)
        let card = try XCTUnwrap(view.pegs[entry.id])
        view.hold([entry.id])
        for _ in 0..<50 where card.image == nil { try? await Task.sleep(for: .milliseconds(20)) }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertNotNil(card.image, "Its cover arrived.")
        XCTAssertTrue(view.pegs[entry.id] === card, "The card under the pointer is not made again mid-drag.")
    }

    /// A copied tall picture file whose cover is not drawn yet, and a line that draws covers as the shelf does.
    private func tallCopiedPicture() async throws -> (ScreenshotShelfStore, ScreenshotClotheslineView) {
        let folder = try directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "tall.png")
        let image = try XCTUnwrap(picture(width: 100).cgImage(forProposedRect: nil, context: nil, hints: nil))
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
        let store = ScreenshotShelfStore(directory: try directory())
        XCTAssertTrue(store.add(ScreenshotShelfClip(file: url)))
        await store.waitForWrites()
        XCTAssertNil(store.thumbnailSize(for: try XCTUnwrap(store.entries.first)), "Its cover is not drawn yet.")
        let view = ScreenshotClotheslineView(frame: CGRect(x: 0, y: 0, width: 1_200, height: 500))
        view.animates = false
        view.thumbnail = { store.thumbnail(for: $0, paper: .hanging) }
        view.coverSize = { store.thumbnailSize(for: $0) }
        view.restoreThumbnail = { entry in
            guard await store.restoreThumbnail(for: entry) != nil else { return nil }
            return store.thumbnail(for: entry, paper: .hanging)
        }
        return (store, view)
    }

    func testACopiedPictureHangsLikeAScreenshotOfItsShape() async throws {
        let folder = try directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "wide.png")
        let image = try XCTUnwrap(picture(width: 400).cgImage(forProposedRect: nil, context: nil, hints: nil))
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
        let store = ScreenshotShelfStore(directory: try directory())
        XCTAssertTrue(store.add(ScreenshotShelfClip(file: url)))
        await store.waitForWrites()
        let entry = try XCTUnwrap(store.entries.first)
        _ = await store.restoreThumbnail(for: entry)

        let cover = try XCTUnwrap(store.thumbnailSize(for: entry))
        let hanging = try XCTUnwrap(store.thumbnail(for: entry, paper: .hanging))
        XCTAssertEqual(hanging.size.width / hanging.size.height, 400.0 / 200.0, accuracy: 0.02, "The picture alone, with no name below it.")
        XCTAssertEqual(ScreenshotClotheslineMotion.cardSize(for: entry, cover: cover),
                       ScreenshotClotheslineMotion.cardSize(for: cover, isRecording: false), "It hangs like a screenshot of that shape.")
    }

    func testAThinStripTakesThePointerALittleOutsideItsCard() async throws {
        let store = ScreenshotShelfStore(directory: try directory())
        store.enqueue(try picture(width: 6_000))
        await store.waitForWrites()
        let panel = makePanel(store: store)
        defer { panel.dismiss() }
        let line = try clothesline(in: panel)
        let card = try peg(0, in: line).frame
        XCTAssertLessThan(card.height, Token.minimumGrab)
        let reach = (Token.minimumGrab - card.height) / 2
        let below = CGPoint(x: card.midX, y: card.maxY + reach - 1)
        XCTAssertTrue(line.isInteractive(at: below))
        XCTAssertTrue(line.hitTest(line.convert(below, to: line.superview)) === (try peg(0, in: line)))
        XCTAssertFalse(line.isInteractive(at: CGPoint(x: card.midX, y: card.maxY + reach + 1)))
    }

    func testCardsKeepClearOfTheTagOnlyWhileItHangsAtTheEnd() {
        var motion = line(widths: Array(repeating: 158, count: 20))
        motion.showsTag = true
        let usual = motion.tagCenter
        XCTAssertTrue(motion.reservesTagZone)
        motion.scroll(by: 100_000)
        _ = run(&motion)
        XCTAssertLessThanOrEqual(motion.screenX(of: motion.pegs[19]) + motion.pegs[19].size.width / 2, motion.trailingLimit)
        motion.holdTag()
        motion.slideTag(to: 400)
        XCTAssertTrue(motion.reservesTagZone, "Cards stay put while the tag is still in the hand.")
        motion.releaseTag()
        XCTAssertLessThan(run(&motion), 4)
        XCTAssertEqual(motion.tagCenter, 400, accuracy: 0.01)
        XCTAssertEqual(motion.trailingLimit, motion.width)
        motion.width = 600
        XCTAssertEqual(motion.tagCenter, 200, accuracy: 0.01, "The tag keeps its place on a narrower display.")
        motion.width = 1_200
        motion.holdTag()
        motion.slideTag(to: 5_000)
        motion.releaseTag()
        XCTAssertNil(motion.tagPosition)
        XCTAssertEqual(motion.tagCenter, usual)
        XCTAssertTrue(motion.reservesTagZone)
    }

    func testCompactClotheslineShowsHangingTagWithoutFloatingToolbar() async throws {
        let store = try await makeStore(count: 2)
        let panel = ScreenshotShelfPanel(store: store, style: .clothesline, bar: .compact, pinImage: { _ in }, didDismiss: {})
        panel.animationsEnabled = false
        panel.pointerLocation = { .zero }
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        panel.contentView?.layoutSubtreeIfNeeded()
        let line = try clothesline(in: panel)
        XCTAssertTrue(line.showsTag)
        XCTAssertNotNil(line.countLabel)
        XCTAssertNil(panel.contentView?.subviews.compactMap { $0 as? ScreenshotShelfSurface }.first,
                     "Compact clothesline uses the hanging tag instead of the floating bar.")
        var pointer = CGPoint.zero
        panel.pointerLocation = { pointer }
        let tagPoint = CGPoint(x: line.bounds.width - Token.tagInset, y: Token.lineTop + Token.tagString + 30)
        pointer = panel.convertPoint(toScreen: line.convert(tagPoint, to: nil))
        panel.updateClotheslinePointer()
        XCTAssertFalse(panel.ignoresMouseEvents, "The hanging tag takes mouse events.")
        panel.handleOutsideClick()
        XCTAssertTrue(panel.isVisible, "A click on the hanging tag is not outside.")

        let keepOpen = try XCTUnwrap(line.keepOpenButton)
        let buttonCenter = keepOpen.convert(CGPoint(x: keepOpen.bounds.midX, y: keepOpen.bounds.midY), to: nil)
        XCTAssertTrue(panel.contentView?.hitTest(buttonCenter) === keepOpen,
                      "The button inside the Liquid Glass tag receives hit-testing.")
        let tag = try XCTUnwrap(line.subviews.last)
        XCTAssertFalse(panel.keepsOpen)
        tag.mouseDown(with: try mouse(.leftMouseDown, at: buttonCenter))
        tag.mouseUp(with: try mouse(.leftMouseUp, at: buttonCenter))
        XCTAssertTrue(panel.keepsOpen, "Clicking a button on the Liquid Glass hanging tag triggers its action.")
    }

    func testASlidCardTakesThePlaceItReachesAndTheOthersMakeRoom() {
        var motion = line(widths: [158, 60, 158, 100])
        let ids = motion.pegs.map(\.id)
        let third = motion.restingCenters[2]
        motion.carry(ids[0], to: motion.screenX(of: motion.pegs[0]))
        motion.carry(ids[0], to: third + 10)
        for _ in 0..<60 { _ = motion.advance(by: 1.0 / 60) }
        XCTAssertEqual(motion.pegs.map(\.id), [ids[1], ids[2], ids[0], ids[3]])
        XCTAssertEqual(motion.screenX(of: motion.pegs[2]), third + 10, accuracy: 0.5, "It stays under the pointer.")
        motion.letGo()
        XCTAssertLessThan(run(&motion), 4)
        XCTAssertEqual(motion.pegs.map(\.x), motion.restingCenters)

        motion.carry(ids[3], to: 0)
        XCTAssertEqual(motion.pegs.first?.id, ids[3])
        motion.letGo(restoring: ids)
        XCTAssertEqual(motion.pegs.map(\.id), ids)
    }

    func testHoldingACardAtTheEndScrollsTheLine() {
        var motion = line(widths: Array(repeating: 158, count: 20))
        let id = motion.pegs[0].id
        motion.carry(id, to: motion.width)
        for _ in 0..<600 { _ = motion.advance(by: 1.0 / 60) }
        XCTAssertEqual(motion.scroll, motion.maxScroll, accuracy: 1)
        XCTAssertEqual(motion.pegs.last?.id, id)
    }

    func testTheLineSagsWithItsCardsWithoutJumpingOrLeavingItsBand() {
        func depth(_ motion: ScreenshotClotheslineMotion) -> CGFloat {
            stride(from: 0, through: motion.width, by: 10).map { motion.lineY(at: $0) }.max() ?? 0
        }
        let bare = depth(line(widths: [])), one = depth(line(widths: [158])), many = depth(line(widths: Array(repeating: 158, count: 6)))
        XCTAssertLessThan(bare, one)
        XCTAssertLessThan(one, many)
        XCTAssertLessThan(depth(line(widths: [40])), one, "A small card weighs less.")
        XCTAssertLessThanOrEqual(depth(line(widths: Array(repeating: 158, count: 50))), Token.lineTop + Token.sag(width: 1_200))

        var motion = line(widths: Array(repeating: 158, count: 6))
        motion.hang([], arriving: true)
        XCTAssertEqual(depth(motion), many, accuracy: 0.5, "The line rises gradually once its cards are gone.")
        XCTAssertLessThan(run(&motion), 4)
        XCTAssertEqual(depth(motion), bare, accuracy: 0.01)
    }

    // MARK: Style preference

    func testEachStyleKeepsItsOwnEdge() throws {
        let defaults = try XCTUnwrap(isolatedDefaults())
        let store = ScreenshotShelfStore(directory: try directory())
        let preferences = ScreenshotShelfPreferences(store: store, defaults: defaults)
        XCTAssertEqual(preferences.style, .cards)
        preferences.setActivePosition(.right)
        preferences.style = .clothesline
        XCTAssertEqual(preferences.activePosition, .top)
        preferences.setActivePosition(.left)
        XCTAssertEqual(ScreenshotShelfPreferences(store: store, defaults: defaults).activePosition, .left)
        preferences.setActivePosition(.manual)
        XCTAssertEqual(preferences.activePosition, .manual)

        let relaunched = ScreenshotShelfPreferences(store: store, defaults: defaults)
        XCTAssertEqual(relaunched.style, .clothesline)
        XCTAssertEqual(relaunched.activePosition, .manual)
        relaunched.style = .cards
        XCTAssertEqual(relaunched.activePosition, .right, "Turning the line's edge off leaves the cards' edge alone.")
        relaunched.setActivePosition(.manual)
        relaunched.style = .clothesline
        relaunched.setActivePosition(.top)
        relaunched.style = .cards
        XCTAssertEqual(relaunched.activePosition, .manual)
    }

    // MARK: Pointer

    func testGapsLetClicksThroughAndCloseWhileCardsAndToolbarTakeThem() async throws {
        let panel = try await makePanel(count: 3)
        defer { panel.dismiss() }
        let line = try clothesline(in: panel)
        var pointer = CGPoint.zero
        panel.pointerLocation = { pointer }
        func moveTo(_ point: CGPoint) {
            pointer = panel.convertPoint(toScreen: line.convert(point, to: nil))
            panel.updateClotheslinePointer()
        }
        let first = try peg(0, in: line).frame, second = try peg(1, in: line).frame

        moveTo(CGPoint(x: first.midX, y: first.midY))
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(line.hoveredEntryID, line.motion.pegs[0].id)
        panel.handleOutsideClick()
        XCTAssertTrue(panel.isVisible, "A click on a card is not outside.")
        let bar = try toolbar(in: panel)
        XCTAssertTrue(bar.barRect.contains(bar.trayRect), "The floating tray stays inside barRect even when hosted in Liquid Glass.")
        let firstTab = try XCTUnwrap(bar.tray.tabs.first)
        let tabPoint = firstTab.convert(CGPoint(x: firstTab.bounds.midX, y: firstTab.bounds.midY), to: nil)
        XCTAssertTrue(bar.trayRect.contains(bar.convert(tabPoint, from: nil)))
        XCTAssertTrue(bar.tray.tab(atWindowPoint: tabPoint) === firstTab, "Tab hit-testing resolves through the Liquid Glass host.")
        for control in [try XCTUnwrap(bar.searchField), bar.keepOpenButton, bar.clearButton, bar.settingsButton] {
            let point = CGPoint(x: control.bounds.midX, y: control.bounds.midY)
            moveTo(control.convert(point, to: line))
            XCTAssertFalse(panel.ignoresMouseEvents)
            let hit = panel.contentView?.hitTest(control.convert(point, to: nil))
            XCTAssertTrue(hit === control || hit?.isDescendant(of: control) == true)
            panel.handleOutsideClick()
            XCTAssertTrue(panel.isPresented)
        }
        let toolbarBottom = bar.convert(bar.barRect, to: line).maxY
        for peg in line.pegs.values {
            let clip = peg.clipFrame
            let point = CGPoint(x: clip.midX, y: clip.minY + 1)
            moveTo(point)
            XCTAssertFalse(panel.ignoresMouseEvents)
            XCTAssertTrue(panel.contentView?.hitTest(line.convert(point, to: nil)) === peg,
                          "The toolbar shadow must not intercept a press on the clip.")
        }
        moveTo(CGPoint(x: line.bounds.midX, y: toolbarBottom + 1))
        XCTAssertTrue(panel.ignoresMouseEvents, "The gap between the controls and rope lets clicks through.")

        moveTo(CGPoint(x: (first.maxX + second.minX) / 2, y: first.midY))
        XCTAssertTrue(panel.ignoresMouseEvents, "The app behind gets the click between two cards.")
        XCTAssertNil(line.hoveredEntryID)
        panel.handleOutsideClick()
        XCTAssertFalse(panel.isVisible)
    }

    func testLeavingTheBandClosesTheLineAlthoughTheWindowReachesFurther() async throws {
        let panel = try await makePanel(count: 2)
        defer { panel.dismiss() }
        var pointer = CGPoint(x: panel.frame.midX, y: panel.frame.maxY - 40)
        panel.pointerLocation = { pointer }
        let now = ContinuousClock.now
        panel.updatePointerDismissal(at: now)
        pointer.y = panel.frame.maxY - ScreenshotClotheslineView.bandHeight(width: panel.frame.width) - 20
        XCTAssertTrue(panel.frame.contains(pointer))
        panel.updatePointerDismissal(at: now)
        panel.updatePointerDismissal(at: now.advanced(by: .seconds(1)))
        XCTAssertFalse(panel.isVisible)
    }

    func testAShortPullSpringsBackAndOnlyALongerOneTearsTheCardOff() async throws {
        let store = try await makeStore(count: 1)
        let entry = try XCTUnwrap(store.entries.first)
        let peg = ScreenshotClotheslinePeg(entry: entry, size: CGSize(width: 158, height: 112))
        var clicks = 0, tears = 0
        var pulls: [CGVector?] = []
        peg.onClick = { _ in clicks += 1 }
        peg.onTear = { _ in tears += 1 }
        peg.onPull = { pulls.append($0) }

        peg.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 50, y: 50)))
        peg.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 50, y: 40)))
        peg.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 50, y: 40)))
        XCTAssertEqual(pulls.first??.dy, 10, "Pulling down stretches the line down.")
        XCTAssertNil(try XCTUnwrap(pulls.last))
        XCTAssertEqual([clicks, tears], [0, 0])

        peg.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 50, y: 50)))
        peg.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 50, y: 50 - Token.tearDistance)))
        XCTAssertEqual(tears, 1)
        XCTAssertFalse(peg.isPressed)

        peg.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 50, y: 50)))
        peg.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 51, y: 50)))
        XCTAssertEqual(clicks, 1)
    }

    func testDraggingSidewaysReordersAndDraggingDownTakesTheCardOff() async throws {
        let store = try await makeStore(count: 3)
        let panel = makePanel(store: store)
        defer { panel.dismiss() }
        let line = try clothesline(in: panel)
        let ids = store.entries.map(\.id)
        var orders: [[UUID]] = [], copies = 0, torn = 0
        panel.didReorder = { orders.append($0) }
        let card = try peg(0, in: line)
        card.onClick = { _ in copies += 1 }
        card.onTear = { _ in torn += 1 }
        let start = CGPoint(x: 500, y: 500)
        let across = line.motion.restingCenters[2] - line.motion.restingCenters[0] + 5

        card.mouseDown(with: try mouse(.leftMouseDown, at: start))
        card.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: start.x + across, y: start.y - 20)))
        XCTAssertTrue(line.isCardSliding)
        card.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: start.x + across, y: start.y - 20)))
        let moved = [ids[1], ids[2], ids[0]]
        XCTAssertEqual(orders, [moved])
        XCTAssertEqual([copies, torn], [0, 0])
        XCTAssertEqual(store.entries.map(\.id), ids, "Limits still go by age.")

        card.mouseDown(with: try mouse(.leftMouseDown, at: start))
        card.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: start.x - across, y: start.y)))
        card.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: start.x - across, y: start.y - Design.ScreenshotShelf.slideTearDistance)))
        XCTAssertEqual(torn, 1)
        XCTAssertEqual(line.motion.pegs.map(\.id), moved, "Taking the card off leaves the order alone.")
        XCTAssertEqual(orders.count, 1)

        panel.dismiss()
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        XCTAssertEqual(line.motion.pegs.map(\.id), moved)
    }

    func testNewCardsHangFirstAndRestoredOnesGoByAgeInAnOrderMadeByHand() async throws {
        let entries = try await makeStore(count: 5).entries
        let ids = entries.map(\.id)
        // Arranged by hand before the newest came and while the third was deleted.
        let order = [ids[4], ids[1], ids[3]]
        XCTAssertEqual(ScreenshotShelfPanel.arrange(entries, by: order).map(\.id), [ids[0], ids[2], ids[4], ids[1], ids[3]])
        XCTAssertEqual(ScreenshotShelfPanel.arrange(entries, by: []), entries)

        let defaults = try XCTUnwrap(isolatedDefaults())
        let store = ScreenshotShelfStore(directory: try directory())
        ScreenshotShelfPreferences(store: store, defaults: defaults).order = order
        XCTAssertEqual(ScreenshotShelfPreferences(store: store, defaults: defaults).order, order)
    }

    func testASideEdgeOpensTheLineAtTheTopAndGivesThePointerTimeToReachIt() async throws {
        let panel = try await makePanel(count: 2)
        panel.dismiss()
        defer { panel.dismiss() }
        let screen = try XCTUnwrap(NSScreen.main)
        var pointer = CGPoint(x: screen.frame.minX, y: screen.frame.midY)
        panel.pointerLocation = { pointer }
        let top = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.maxY - 40)
        let now = ContinuousClock.now

        panel.show(on: screen, position: .left, fromEdge: true)
        XCTAssertEqual(panel.frame.maxY, screen.visibleFrame.maxY, accuracy: 1)
        XCTAssertEqual(panel.frame.width, screen.visibleFrame.width, accuracy: 1)
        panel.updatePointerDismissal(at: now)
        panel.updatePointerDismissal(at: now.advanced(by: .milliseconds(1_900)))
        XCTAssertTrue(panel.isPresented)
        panel.updatePointerDismissal(at: now.advanced(by: .milliseconds(2_100)))
        XCTAssertFalse(panel.isPresented, "A pointer that never comes lets the line go.")

        panel.show(on: screen, position: .left, fromEdge: true)
        pointer = top
        panel.updatePointerDismissal(at: now)
        pointer.y = screen.frame.midY
        panel.updatePointerDismissal(at: now)
        panel.updatePointerDismissal(at: now.advanced(by: .milliseconds(500)))
        XCTAssertFalse(panel.isPresented, "Once there, leaving closes it as usual.")
    }

    func testClickingThePegDropsItsCardAndOnlyAClickThatStaysOnItDoes() async throws {
        let store = try await makeStore(count: 3)
        var copies = 0
        let panel = makePanel(store: store, copy: { _ in copies += 1; return true })
        defer { panel.dismiss() }
        let line = try clothesline(in: panel)
        let ids = store.entries.map(\.id)
        let first = try peg(0, in: line)
        XCTAssertLessThan(first.clipFrame.width, first.frame.width / 4)
        let onPeg = CGPoint(x: first.clipFrame.midX, y: first.frame.minY - 2)
        XCTAssertEqual(line.entryID(at: onPeg), ids[0], "The peg above the card belongs to it.")
        func inWindow(_ point: CGPoint) -> CGPoint { line.convert(point, to: nil) }

        first.mouseDown(with: try mouse(.leftMouseDown, at: inWindow(onPeg)))
        first.mouseUp(with: try mouse(.leftMouseUp, at: inWindow(CGPoint(x: onPeg.x + 40, y: onPeg.y + 40))))
        XCTAssertEqual(store.entries.count, 3)
        XCTAssertEqual(copies, 0, "Moving off the peg calls the click off altogether.")

        first.mouseDown(with: try mouse(.leftMouseDown, at: inWindow(onPeg)))
        first.mouseUp(with: try mouse(.leftMouseUp, at: inWindow(onPeg)))
        XCTAssertEqual(store.entries.map(\.id), Array(ids[1...]))
        try press(6, on: panel, characters: "z", modifiers: .command)
        XCTAssertEqual(store.entries.map(\.id), ids)
        XCTAssertEqual(line.motion.pegs.map(\.id), ids)
        XCTAssertEqual(copies, 0)
    }

    // MARK: Shared actions

    func testCommandCCopiesTheSelectionInPickedOrder() async throws {
        let store = try await makeStore(count: 3)
        var copied: [[UUID]] = []
        let panel = ScreenshotShelfPanel(store: store, style: .clothesline, copyFiles: { copied.append($0.map(\.id)); return true },
                                         pinImage: { _ in }, didDismiss: {})
        panel.animationsEnabled = false
        panel.pointerLocation = { .zero }
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let line = try clothesline(in: panel)
        let ids = store.entries.map(\.id)
        panel.handleClick(on: ids[2], modifiers: .command)
        panel.handleClick(on: ids[0], modifiers: .command)
        try press(8, on: panel, characters: "c", modifiers: .command)
        XCTAssertEqual(copied, [[ids[2], ids[0]]])
        XCTAssertEqual(try (0..<3).map { try peg($0, in: line).isCopied }, [true, false, true])
    }

    func testSpacePreviewsTheFocusedCardAndFollowsArrowsAndDeletion() async throws {
        let store = try await makeStore(count: 3)
        let panel = makePanel(store: store)
        defer { panel.dismiss() }
        let ids = store.entries.map(\.id)
        try press(49, on: panel, characters: " ")
        XCTAssertEqual(panel.previewedID, ids[0])
        try press(124, on: panel, characters: "\u{F703}")
        XCTAssertEqual(panel.previewedID, ids[1])
        let now = ContinuousClock.now
        panel.updatePointerDismissal(at: now)
        try press(51, on: panel, characters: "\u{7F}")
        XCTAssertEqual(panel.previewedID, ids[2], "The next card takes the place of a deleted one.")
        try press(53, on: panel, characters: "\u{1B}")
        XCTAssertNil(panel.previewedID)
        XCTAssertTrue(panel.isPresented, "Esc closes the preview before the shelf.")

        let line = try clothesline(in: panel)
        let last = try peg(1, in: line).frame
        panel.pointerLocation = { panel.convertPoint(toScreen: line.convert(CGPoint(x: last.midX, y: last.midY), to: nil)) }
        try press(123, on: panel, characters: "\u{F702}")
        try press(49, on: panel, characters: " ")
        XCTAssertEqual(panel.previewedID, ids[0], "A resting pointer does not outweigh the arrow keys.")
        panel.dismiss()
        XCTAssertNil(panel.previewedID)
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        panel.contentView?.layoutSubtreeIfNeeded()
        try press(49, on: panel, characters: " ")
        XCTAssertEqual(panel.previewedID, ids[2], "The card under the pointer comes first.")
    }

    func testQuickLookShowsEachEntrysOwnFileAndKeepsTheShelfWhenItTakesTheKeyboard() async throws {
        let store = try await makeStore(count: 1)
        XCTAssertTrue(store.add(ScreenshotShelfClip(text: "a note")))
        let folder = try directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copied = folder.appending(path: "report.pdf"), moved = folder.appending(path: "moved.pdf")
        for url in [copied, moved] { try Data("%PDF".utf8).write(to: url) }
        XCTAssertTrue(store.add(ScreenshotShelfClip(file: moved)))
        XCTAssertTrue(store.add(ScreenshotShelfClip(file: copied)))
        await store.waitForWrites()
        try FileManager.default.removeItem(at: moved)
        let panel = makePanel(store: store)
        defer { panel.dismiss() }
        try press(49, on: panel, characters: " ")
        let entries = store.entries
        let items = panel.quickLook.items
        XCTAssertEqual(items.map(\.id), entries.map(\.id), "Every card is listed, in order, so the panel's arrows go on.")
        XCTAssertEqual(items[0].previewItemURL, copied)
        XCTAssertEqual(items[0].previewItemTitle, "report.pdf")
        XCTAssertEqual(items[1].previewItemURL, store.thumbnailURL(for: entries[1]), "A moved file shows its card's picture.")
        XCTAssertEqual(items[2].previewItemURL, entries[2].file, "A note shows its own stored text, with no copy made.")
        XCTAssertEqual(items[3].previewItemURL, entries[3].file)

        // The system's panel takes the keyboard when it opens, and a click in it reaches the shelf as one from outside.
        panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        XCTAssertTrue(panel.isPresented)
        XCTAssertEqual(panel.previewedID, entries[0].id)
        try press(49, on: panel, characters: " ")
        XCTAssertNil(panel.previewedID)
        XCTAssertTrue(panel.quickLook.items.isEmpty)
    }

    func testACardSweptIntoAGapSwingsAfterThePointer() async throws {
        let store = try await makeStore(count: 2)
        let panel = makePanel(store: store)
        defer { panel.dismiss() }
        let line = try clothesline(in: panel)
        line.animates = true
        let card = try peg(0, in: line).frame
        line.trackPointer(CGPoint(x: card.midX, y: card.midY))
        line.trackPointer(CGPoint(x: card.midX + 4, y: card.midY))
        XCTAssertEqual(line.motion.pegs[0].angleVelocity, 0)
        // Between cards the shelf reports no point at all.
        line.trackPointer(nil)
        XCTAssertLessThan(line.motion.pegs[0].angleVelocity, 0, "Swept to the right, it swings to the right.")
    }

    func testTheMenuOffersEveryActionOnTheLine() async throws {
        let store = try await makeStore(count: 2)
        var edited = 0
        let panel = ScreenshotShelfPanel(store: store, style: .clothesline, pinImage: { _ in }, editImage: { _ in edited += 1 }, didDismiss: {})
        panel.animationsEnabled = false
        defer { panel.dismiss() }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let id = store.entries[0].id
        func item(_ action: ScreenshotShelfPanel.Action) throws -> Int {
            try XCTUnwrap(panel.contextMenu(for: id).items.firstIndex { $0.action != nil && $0.tag == action.rawValue })
        }
        for action in ScreenshotShelfPanel.Action.allCases where action != .move { _ = try item(action) }
        let details = try XCTUnwrap(panel.contextMenu(for: id).items.first)
        XCTAssertFalse(details.isEnabled)
        XCTAssertTrue(details.title.hasSuffix("×200"))
        panel.contextMenu(for: id).performActionForItem(at: try item(.delete))
        XCTAssertFalse(store.entries.contains { $0.id == id })
        let other = store.entries[0].id
        let menu = panel.contextMenu(for: other)
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.action != nil && $0.tag == ScreenshotShelfPanel.Action.edit.rawValue }))
        XCTAssertEqual(edited, 1)
    }

    func testDeletingSoundsOnceHoweverManyCardsGoAndNotWhenNothingDid() async throws {
        let store = try await makeStore(count: 4)
        let panel = makePanel(store: store)
        defer { panel.dismiss() }
        var sounds = 0
        panel.playDeletionSound = { sounds += 1 }
        panel.deleteEntries(store.entries.prefix(3).map(\.id))
        XCTAssertEqual(sounds, 1)
        panel.deleteEntries([])
        XCTAssertEqual(sounds, 1)
        try press(51, on: panel, characters: "\u{7F}")
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(sounds, 2)
    }

    func testCopySelectionDeleteAndKeyboardWorkAsOnTheCards() async throws {
        let store = try await makeStore(count: 4)
        var copies = 0
        let panel = makePanel(store: store, copy: { _ in copies += 1; return true })
        defer { panel.dismiss() }
        let line = try clothesline(in: panel)
        let ids = store.entries.map(\.id)

        try press(124, on: panel, characters: "\u{F703}")
        XCTAssertTrue(try peg(1, in: line).hasKeyboardFocus, "Arrow keys move along the line.")
        try peg(2, in: line).onClick(.command)
        try peg(0, in: line).onClick(.command)
        XCTAssertEqual(panel.selection, [ids[2], ids[0]])
        XCTAssertEqual(try peg(0, in: line).selectionOrder, 2)
        XCTAssertEqual(try toolbar(in: panel).clearButton.toolTip, L10n.format("screenshotShelf.deleteSelected", 2))
        panel.deleteEntries(panel.selection)
        XCTAssertEqual(store.entries.map(\.id), [ids[1], ids[3]])
        XCTAssertEqual(line.motion.pegs.map(\.id), [ids[1], ids[3]])
        XCTAssertEqual(try toolbar(in: panel).countLabel.stringValue, L10n.format("screenshotShelf.entryCount", Int64(2)))

        panel.toggleKeepOpen()
        try peg(0, in: line).onClick([])
        XCTAssertEqual(copies, 1)
        XCTAssertTrue(try peg(0, in: line).isCopied)
    }

    func testOnlyCardsNearTheScreenHaveViews() async throws {
        let panel = try await makePanel(count: 30)
        defer { panel.dismiss() }
        let line = try clothesline(in: panel)
        let narrowest = try XCTUnwrap(line.motion.pegs.map(\.size.width).min())
        let capacity = Int(line.bounds.width / (narrowest + Token.spacing)) + 2
        XCTAssertEqual(line.motion.pegs.count, 30)
        XCTAssertLessThanOrEqual(line.pegs.count, capacity)
        panel.dismiss()
        XCTAssertTrue(line.pegs.isEmpty, "A closed shelf keeps no decoded thumbnails.")
        XCTAssertFalse(line.isMoving)
    }

    func testAnOpenLineStopsDrawingOnceItIsStill() async throws {
        guard !Design.Motion.reduced else { throw XCTSkip("Reduce Motion never starts moving.") }
        let panel = ScreenshotShelfPanel(store: try await makeStore(count: 3), style: .clothesline, pinImage: { _ in }, didDismiss: {})
        defer { panel.dismiss() }
        panel.pointerLocation = { .zero }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        let line = try clothesline(in: panel)
        XCTAssertTrue(line.isMoving)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while line.isMoving, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(line.isMoving)
        XCTAssertTrue(panel.isVisible)
    }

    // MARK: Helpers

    private func toolbar(in panel: ScreenshotShelfPanel) throws -> ScreenshotShelfSurface {
        try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? ScreenshotShelfSurface }.first)
    }

    private func line(widths: [CGFloat]) -> ScreenshotClotheslineMotion {
        var motion = ScreenshotClotheslineMotion()
        motion.width = 1_200
        motion.hang(widths.map { (UUID(), CGSize(width: $0, height: 112)) }, arriving: false)
        return motion
    }

    /// Runs until the line is at rest and returns the seconds it took.
    private func run(_ motion: inout ScreenshotClotheslineMotion) -> TimeInterval {
        var time: TimeInterval = 0
        while motion.advance(by: 1.0 / 60), time < 20 { time += 1.0 / 60 }
        return time
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Seven-ClotheslineTests-\(UUID().uuidString)")
        directories.append(url)
        return url
    }

    private func makeStore(count: Int) async throws -> ScreenshotShelfStore {
        let store = ScreenshotShelfStore(directory: try directory())
        for index in 0..<count {
            store.enqueue(try picture(width: 300 + index * 10))
            await store.waitForWrites()
        }
        return store
    }

    private func picture(width: Int) throws -> NSImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: CGSize(width: width, height: 200))
    }

    private func makePanel(count: Int) async throws -> ScreenshotShelfPanel { makePanel(store: try await makeStore(count: count)) }

    private func makePanel(store: ScreenshotShelfStore, copy: ((NSImage) -> Bool)? = nil) -> ScreenshotShelfPanel {
        _ = NSApplication.shared
        let panel = ScreenshotShelfPanel(store: store, style: .clothesline, copyImage: copy, pinImage: { _ in }, didDismiss: {})
        panel.animationsEnabled = false
        panel.quickLook.presentsPanel = false
        panel.pointerLocation = { .zero }
        if let screen = NSScreen.main { panel.show(on: screen, position: .top) }
        panel.contentView?.layoutSubtreeIfNeeded()
        return panel
    }

    private func clothesline(in panel: ScreenshotShelfPanel) throws -> ScreenshotClotheslineView {
        try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? ScreenshotClotheslineView }.first)
    }

    private func peg(_ index: Int, in line: ScreenshotClotheslineView) throws -> ScreenshotClotheslinePeg {
        try XCTUnwrap(line.pegs[line.motion.pegs[index].id])
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func press(_ keyCode: UInt16, on panel: ScreenshotShelfPanel, characters: String,
                       modifiers: NSEvent.ModifierFlags = []) throws {
        panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode)))
    }
}
