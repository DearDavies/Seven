import AppKit
import Combine
import XCTest
@testable import Seven

/// Clipboard contents and groups on the shelf. Every test uses a clipboard of its own, never the user's.
@MainActor
final class ScreenshotShelfClipboardTests: XCTestCase {
    private typealias Clip = ScreenshotShelfClip

    // MARK: Reading

    func testReadsPlainTextLinksAndImagesAndLeavesTheRest() throws {
        let board = pasteboard()
        func reading(_ fill: (NSPasteboard) -> Void) -> ScreenshotShelfClipboard.Reading? {
            board.clearContents()
            fill(board)
            return ScreenshotShelfClipboard.read(board, source: .init(name: "Notes"))
        }
        guard case .text(let styled) = reading({
            $0.setString("plain", forType: .string)
            $0.setData(Data("{\\rtf1 bold}".utf8), forType: .rtf)
        }), case .text("plain") = styled.content else { return XCTFail("Text loses its formatting.") }
        XCTAssertEqual(styled.source, "Notes")

        guard case .text(let link) = reading({
            $0.setString(" https://example.com/a?b=c\n", forType: .string)
            $0.setString("Example", forType: .init("public.url-name"))
        }), case .link("https://example.com/a?b=c", title: "Example") = link.content else { return XCTFail("A lone address is a link.") }
        guard case .text(let sentence) = reading({ $0.setString("see https://example.com", forType: .string) }),
              case .text = sentence.content else { return XCTFail("Text with an address in it stays text.") }

        guard case .image = reading({ $0.setData(png, forType: .png) }) else { return XCTFail("Images are taken.") }
        guard case .image = reading({
            $0.setData(png, forType: .png)
            $0.setString("https://example.com/cat.png", forType: .string)
        }) else { return XCTFail("A picture copied in a browser is the picture, not its address.") }
        guard case .text = reading({
            $0.setString("1\t2", forType: .string)
            $0.setData(png, forType: .png)
        }) else { return XCTFail("Cells copied in a spreadsheet are text.") }

        let copied = [URL(filePath: "/tmp/a.txt"), URL(filePath: "/tmp/b.mov")]
        guard case .files(let files, _) = reading({ $0.writeObjects(copied.map { $0 as NSURL }) }) else { return XCTFail("Files are taken.") }
        XCTAssertEqual(files, copied, "Files copied together stay together.")
        XCTAssertNil(reading {
            $0.writeObjects((0...ScreenshotShelfClipboard.fileLimit).map { URL(filePath: "/tmp/\($0)") as NSURL })
        }, "A copy of a whole disk stays out.")
        XCTAssertNil(reading { $0.setString(" \n", forType: .string) })
        XCTAssertNil(reading { $0.setString(String(repeating: "a", count: ScreenshotShelfClipboard.textByteLimit + 1), forType: .string) })
        for type in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"] {
            XCTAssertNil(reading {
                $0.setString("secret", forType: .string)
                $0.setString("", forType: .init(type))
            }, type)
        }
    }

    // MARK: Collecting

    func testCollectsOnlyWhatOthersCopyWhileTurnedOn() async throws {
        let store = try store(), board = pasteboard()
        let preferences = ScreenshotShelfPreferences(store: store, defaults: try defaults())
        XCTAssertFalse(preferences.collectsClipboard, "Off until the user turns it on.")
        let monitor = ScreenshotShelfClipboardMonitor(pasteboard: board)
        monitor.frontmostApplication = { .init(name: "Notes", bundle: "com.apple.Notes") }
        monitor.isTypingPassword = { false }
        monitor.accessIsBlocked = { false }
        monitor.start(preferences: preferences)
        defer { monitor.stop() }
        copy("before", to: board)
        XCTAssertFalse(monitor.isRunning)

        preferences.collectsClipboard = true
        copy("first", to: board)
        await until { store.entries.count == 1 }
        XCTAssertEqual(texts(store), ["first"], "What was copied before stays out.")
        XCTAssertEqual(store.entries.first?.source, "Notes")

        // Seven's own writes and what it borrows the clipboard for.
        board.clearForOwnWrite()
        board.setString("own", forType: .string)
        await pause()
        do {
            let loan = ClipboardOwnership.Loan(board)
            copy("borrowed", to: board)
            await pause()
            board.clearForOwnWrite()
            board.setString("restored", forType: .string)
            withExtendedLifetime(loan) {}
        }
        await pause()
        monitor.isTypingPassword = { true }
        copy("password", to: board)
        await pause()
        monitor.isTypingPassword = { false }
        copy("phone", to: board, marking: "com.apple.is-remote-clipboard")
        await pause()
        monitor.accessIsBlocked = { true }
        copy("blocked", to: board)
        await pause()
        monitor.accessIsBlocked = { false }
        copy("second", to: board)
        await until { store.entries.count == 2 }
        XCTAssertEqual(texts(store), ["second", "first"])

        preferences.exclude(["com.apple.Notes"])
        copy("excluded", to: board)
        await pause()
        XCTAssertEqual(texts(store), ["second", "first"], "Excluded apps stay out.")
        let panel = try panel(store)
        defer { panel.dismiss() }
        panel.clipboard = board
        try press(9, on: panel, characters: "v", modifiers: .command)
        await until { store.entries.count == 3 }
        XCTAssertEqual(texts(store).first, "excluded", "Pasting on the shelf takes it anyway.")

        preferences.isEnabled = false
        XCTAssertFalse(monitor.isRunning, "Turning the shelf off stops collecting.")
        preferences.isEnabled = true
        XCTAssertTrue(monitor.isRunning)
    }

    func testExcludedAppsAndPasswordsStayOutBeforeAnythingIsRead() async throws {
        let store = try store(), board = pasteboard()
        let preferences = ScreenshotShelfPreferences(store: store, defaults: try defaults())
        preferences.collectsClipboard = true
        preferences.exclude(["com.apple.Notes", "com.example.unlisted-helper"])
        let monitor = ScreenshotShelfClipboardMonitor(pasteboard: board)
        monitor.frontmostApplication = { .init(name: "Notes", bundle: "com.apple.Notes") }
        monitor.isTypingPassword = { false }
        monitor.accessIsBlocked = { false }
        monitor.start(preferences: preferences)
        defer { monitor.stop() }

        let provider = Provider()
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        board.clearContents()
        board.writeObjects([item])
        await pause()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(provider.wasAsked, "What an excluded app copies is not read at all.")

        monitor.frontmostApplication = { .init(name: "Terminal", bundle: "com.apple.Terminal") }
        copy("declared", to: board)
        board.setString("com.example.unlisted-helper", forType: .init("org.nspasteboard.source"))
        await pause()
        XCTAssertTrue(store.entries.isEmpty, "An excluded app the system cannot find still stays out.")

        var asked = 0
        monitor.isTypingPassword = { asked += 1; return asked > 1 }
        copy("password", to: board)
        await pause()
        XCTAssertTrue(store.entries.isEmpty, "A password field taking the keyboard while the copy settles keeps it out.")
    }

    func testCopyRightBeforeAppDeactivatesAttributesToDepartingApp() async throws {
        let store = try store(), board = pasteboard()
        let preferences = ScreenshotShelfPreferences(store: store, defaults: try defaults())
        preferences.collectsClipboard = true
        let sketch = ScreenshotShelfClipboard.Source(name: "Sketch", bundle: "com.bohemiancoding.sketch3")
        let pixpin = ScreenshotShelfClipboard.Source(name: "PixPin", bundle: "com.depthpicture.PixPin")
        let secretApp = ScreenshotShelfClipboard.Source(name: "Vault", bundle: "com.example.vault")
        preferences.exclude(["com.example.vault"])

        var current = sketch
        let monitor = ScreenshotShelfClipboardMonitor(pasteboard: board, workspaceNotificationCenter: NotificationCenter())
        monitor.frontmostApplication = { current }
        monitor.isTypingPassword = { false }
        monitor.accessIsBlocked = { false }
        monitor.start(preferences: preferences)
        defer { monitor.stop() }

        // Matches PixPin's real sequence: activate -> copy -> immediately return focus to Sketch before the 0.3s poll.
        current = pixpin
        monitor.applicationDidActivate(pixpin)
        monitor.applicationDidDeactivate(sketch)
        copy("from-pixpin-1", to: board)
        current = sketch
        monitor.applicationDidActivate(sketch)
        monitor.applicationDidDeactivate(pixpin)
        await until { store.entries.count == 1 }
        XCTAssertEqual(store.entries.first?.source, "PixPin")
        XCTAssertEqual(store.entries.first?.sourceBundle, "com.depthpicture.PixPin")

        // Reverse notification order: didDeactivate arrives before didActivate.
        current = pixpin
        monitor.applicationDidActivate(pixpin)
        copy("from-pixpin-2", to: board)
        current = sketch
        monitor.applicationDidDeactivate(pixpin)
        monitor.applicationDidActivate(sketch)
        await until { store.entries.count == 2 }
        XCTAssertEqual(store.entries.first?.source, "PixPin")
        XCTAssertEqual(store.entries.first?.sourceBundle, "com.depthpicture.PixPin")

        // An excluded app that copies and hides immediately still stays out before the next app takes focus.
        current = secretApp
        monitor.applicationDidActivate(secretApp)
        copy("secret-token", to: board)
        current = sketch
        monitor.applicationDidActivate(sketch)
        monitor.applicationDidDeactivate(secretApp)
        await pause()
        XCTAssertEqual(store.entries.count, 2, "Excluded app returning focus immediately must still be skipped.")

        // Delayed fill (>80ms after clearContents + app switch) keeps the departing app's source on retry.
        current = pixpin
        monitor.applicationDidActivate(pixpin)
        board.clearContents()
        current = sketch
        monitor.applicationDidActivate(sketch)
        monitor.applicationDidDeactivate(pixpin)
        try? await Task.sleep(for: .milliseconds(160))
        board.setString("delayed-from-pixpin", forType: .string)
        await until { store.entries.count == 3 }
        XCTAssertEqual(store.entries.first?.source, "PixPin")
        XCTAssertEqual(store.entries.first?.sourceBundle, "com.depthpicture.PixPin")

        // Delayed fill from an excluded departing app is still excluded on retry.
        current = secretApp
        monitor.applicationDidActivate(secretApp)
        board.clearContents()
        current = sketch
        monitor.applicationDidActivate(sketch)
        monitor.applicationDidDeactivate(secretApp)
        try? await Task.sleep(for: .milliseconds(160))
        board.setString("delayed-secret", forType: .string)
        await pause()
        XCTAssertEqual(store.entries.count, 3, "Delayed fill from an excluded departing app must stay out.")

        // If a delayed activation notification arrives after switching into an excluded app that already copied, skip it.
        current = secretApp
        copy("copied-in-excluded-after-switch", to: board)
        monitor.applicationDidActivate(secretApp)
        monitor.applicationDidDeactivate(sketch)
        await pause()
        XCTAssertEqual(store.entries.count, 3, "A copy made after switching into an excluded app must not bypass exclusion.")
    }

    private final class Provider: NSObject, NSPasteboardItemDataProvider {
        var wasAsked = false
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            wasAsked = true
            item.setString("secret", forType: type)
        }
    }

    func testIsolatedDefaultsLeaveNoFileBehind() throws {
        let name = "SevenTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(true, forKey: "written")
        defaults.synchronize()
        Self.discardDefaults(defaults, suiteName: name)
        XCTAssertFalse(FileManager.default.fileExists(atPath: Self.preferencesFile(name).path(percentEncoded: false)))
    }

    func testAnEmptiedClipboardIsLeftAloneOnceItStaysEmpty() async throws {
        let store = try store(), board = pasteboard()
        let preferences = ScreenshotShelfPreferences(store: store, defaults: try defaults())
        let monitor = ScreenshotShelfClipboardMonitor(pasteboard: board)
        var looks = 0
        monitor.frontmostApplication = { looks += 1; return .init(name: "Notes", bundle: "com.apple.Notes") }
        monitor.isTypingPassword = { false }
        monitor.accessIsBlocked = { false }
        preferences.collectsClipboard = true
        monitor.start(preferences: preferences)
        defer { monitor.stop() }
        board.clearContents()
        try? await Task.sleep(for: .seconds(4))
        looks = 0
        try? await Task.sleep(for: .seconds(1))
        XCTAssertEqual(looks, 0, "A clipboard left empty is not read again and again.")
        copy("later", to: board)
        await until { store.entries.count == 1 }
        board.clearContents()
        try? await Task.sleep(for: .seconds(1))
        board.setString("filled late", forType: .string)
        await until { store.entries.count == 2 }
        XCTAssertEqual(texts(store).first, "filled late", "An app that fills what it emptied a little later is still read.")
    }

    func testEveryClipboardWriteInTheAppIsRegistered() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appending(path: "Sources/Seven")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "ClipboardOwnership.swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for call in [".clearContents()", ".prepareForNewContents(", ".declareTypes("] {
                XCTAssertFalse(source.contains(call), "\(file.lastPathComponent): use clearForOwnWrite(), or the shelf collects it")
            }
        }
    }

    // MARK: Storing

    func testContentsSurviveARelaunchAndTheSameContentsMoveToTheFront() async throws {
        let root = try directory(), store = try store(root)
        XCTAssertTrue(store.add(Clip(text: "first\nline", source: "Notes")))
        XCTAssertTrue(store.add(Clip(link: "https://example.com", title: "Example", source: "Safari")))
        let clip = await Clip.image(png, source: "Preview")
        XCTAssertTrue(store.add(try XCTUnwrap(clip)))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.map(\.kind), [.picture, .link, .text])

        let relaunched = try self.store(root)
        XCTAssertEqual(relaunched.entries, store.entries)
        let text = try XCTUnwrap(relaunched.entries.last)
        XCTAssertEqual(relaunched.text(for: text.id), "first\nline")
        XCTAssertEqual(try permissions(text.file), 0o600, "Only the user can read it.")
        XCTAssertNotNil(relaunched.image(for: relaunched.entries[0].id), "A copied image can be edited and pinned.")

        let group = try XCTUnwrap(relaunched.addGroup(named: "Replies"))
        XCTAssertTrue(relaunched.move([text.id], to: group.id))
        XCTAssertTrue(relaunched.add(Clip(text: "first\nline", source: "Mail")))
        XCTAssertEqual(relaunched.entries.map(\.kind), [.text, .picture, .link])
        XCTAssertEqual(relaunched.entries.first?.source, "Mail")
        XCTAssertEqual(relaunched.entries.first?.group, group.id, "Copied again, it stays in its group.")
        XCTAssertEqual(try self.store(root).entries.count, 3)
    }

    func testPasswordManagersAreLeftOutUntilTheUserRemovesThem() throws {
        let defaults = try defaults(), root = try directory()
        let preferences = ScreenshotShelfPreferences(store: try store(root), defaults: defaults)
        XCTAssertTrue(preferences.excludes("com.1password.1password"))
        XCTAssertFalse(preferences.excludes("com.apple.TextEdit"))
        preferences.include("com.1password.1password")
        XCTAssertFalse(ScreenshotShelfPreferences(store: try store(root), defaults: defaults).excludes("com.1password.1password"))
        XCTAssertTrue(preferences.excludes("com.apple.Passwords"))
        preferences.exclude(["com.1password.1password"])
        XCTAssertTrue(ScreenshotShelfPreferences(store: try store(root), defaults: defaults).excludes("com.1password.1password"))
    }

    func testOneCountCoversEveryKindAndLeavesGroupsOut() async throws {
        let root = try directory()
        let store = ScreenshotShelfStore(directory: root, limits: .init(count: 3))
        store.enqueue(NSImage(cgImage: try raster(), size: CGSize(width: 8, height: 8)))
        await store.waitForWrites()
        let group = try XCTUnwrap(store.addGroup(named: "Kept"))
        store.add(Clip(text: "kept"))
        XCTAssertTrue(store.move([store.entries[0].id], to: group.id))
        for index in 0..<4 { store.add(Clip(text: "\(index)")) }
        XCTAssertEqual(texts(store), ["3", "2", "1", "kept"])
        XCTAssertFalse(store.entries.contains { $0.kind == .screenshot }, "Text pushes out an older screenshot.")
        XCTAssertEqual(store.keptCount, 3)
        XCTAssertEqual(store.entriesBeyond(countLimit: 1), 2)

        // Out of the group it counts again, from the next new entry on.
        let kept = try XCTUnwrap(store.entries.first { $0.group != nil })
        XCTAssertTrue(store.move([kept.id], to: nil))
        XCTAssertEqual(texts(store), ["3", "2", "1", "kept"])
        store.add(Clip(text: "4"))
        XCTAssertEqual(texts(store), ["4", "3", "2"])
    }

    func testCountIsRememberedAndCarriesOverTheTwoCountsBeforeIt() throws {
        let defaults = try defaults(), root = try directory()
        let preferences = ScreenshotShelfPreferences(store: try store(root), defaults: defaults)
        XCTAssertEqual(ScreenshotShelfStore.Limits.countOptions, [50, 100, 200, 500])
        XCTAssertEqual(preferences.retainedCount, 100)
        preferences.retainedCount = 200
        preferences.collectsClipboard = true
        XCTAssertEqual(ScreenshotShelfPreferences.storedLimits(defaults).count, 200)
        let again = ScreenshotShelfPreferences(store: try store(root), defaults: defaults)
        XCTAssertEqual(again.retainedCount, 200)
        XCTAssertTrue(again.collectsClipboard)
        XCTAssertEqual(again.store.limits.count, 200)

        // Version 0.21's limits give way to the default, which keeps more than any of them did.
        let earlier = try self.defaults()
        earlier.set(50, forKey: "screenshotShelf.retainedCount.v1")
        earlier.set(5 * 1_024 * 1_024 * 1_024, forKey: "screenshotShelf.recordingBytes.v1")
        XCTAssertEqual(ScreenshotShelfPreferences(store: try store(), defaults: earlier).retainedCount, ScreenshotShelfStore.Limits.defaultCount)
        XCTAssertGreaterThan(ScreenshotShelfStore.Limits.defaultCount, 50)
        for key in ["screenshotShelf.retainedCount.v1", "screenshotShelf.recordingBytes.v1"] { XCTAssertNil(earlier.object(forKey: key)) }
    }

    // MARK: Groups

    func testGroupsKeepTheirContentsThroughExpiryAndClearing() throws {
        let root = try directory(), store = try store(root)
        let group = try XCTUnwrap(store.addGroup(named: "  Replies \n"))
        XCTAssertEqual(group.name, "Replies")
        XCTAssertNil(store.addGroup(named: "Replies"))
        XCTAssertNil(store.addGroup(named: " "))
        store.add(Clip(text: "loose"))
        store.add(Clip(text: "kept"))
        XCTAssertTrue(store.move([store.entries[0].id], to: group.id))
        store.setLifetime(60)
        store.removeExpired(at: Date(timeIntervalSinceNow: 120))
        XCTAssertEqual(texts(store), ["kept"])
        store.add(Clip(text: "loose"))
        XCTAssertTrue(store.clear())
        XCTAssertEqual(texts(store), ["kept"])

        let relaunched = try self.store(root)
        XCTAssertEqual(relaunched.groups, [group])
        XCTAssertEqual(relaunched.entries.first?.group, group.id)
        XCTAssertTrue(relaunched.renameGroup(group.id, to: "Answers"))
        XCTAssertEqual(try self.store(root).groups.map(\.name), ["Answers"])
        XCTAssertTrue(relaunched.clear(.group(group.id)), "Clearing the group itself empties it.")
        XCTAssertTrue(relaunched.entries.isEmpty)
        XCTAssertEqual(relaunched.groups.count, 1)
    }

    func testDeletingAGroupKeepsOrDeletesItsContentsAndUndoStillWorks() throws {
        let root = try directory(), store = try store(root)
        let first = try XCTUnwrap(store.addGroup(named: "A")), second = try XCTUnwrap(store.addGroup(named: "B"))
        for text in ["a", "b", "c"] { store.add(Clip(text: text)) }
        XCTAssertTrue(store.move([store.entries[2].id], to: first.id))
        XCTAssertTrue(store.move([store.entries[1].id], to: second.id))
        XCTAssertTrue(store.deleteGroup(first.id, includingEntries: false))
        XCTAssertEqual(texts(store), ["c", "b", "a"])
        XCTAssertNil(store.entries[2].group)
        XCTAssertTrue(store.deleteGroup(second.id, includingEntries: true))
        XCTAssertEqual(texts(store), ["c", "a"])
        XCTAssertEqual(store.undoRemoval().count, 1)
        XCTAssertEqual(texts(store), ["c", "b", "a"])
        XCTAssertNil(store.entries[1].group, "Its group is gone, so it comes back without one.")
        XCTAssertTrue(try self.store(root).groups.isEmpty, "No deleted group returns on the next launch.")
    }

    func testALostListOfGroupsCostsOnlyTheirNames() throws {
        let root = try directory(), store = try store(root)
        let group = try XCTUnwrap(store.addGroup(named: "Replies"))
        store.add(Clip(text: "kept"))
        XCTAssertTrue(store.move([store.entries[0].id], to: group.id))
        try FileManager.default.removeItem(at: root.appending(path: "Groups.json"))
        let relaunched = try self.store(root)
        XCTAssertEqual(relaunched.groups.map(\.id), [group.id])
        XCTAssertEqual(texts(relaunched), ["kept"])
    }

    // MARK: Smart lists

    func testASmartListShowsWhatMeetsItsRuleAndHoldsNothing() async throws {
        let root = try directory(), store = try store(root)
        store.add(Clip(text: "build log", source: "Xcode", sourceBundle: "com.apple.dt.Xcode"))
        store.add(Clip(link: "https://example.com", title: "Docs", source: "Safari", sourceBundle: "com.apple.Safari"))
        store.add(Clip(text: "old note", source: "Notes"))
        store.enqueue(NSImage(cgImage: try raster(), size: CGSize(width: 8, height: 8)))
        await store.waitForWrites()
        let entries = store.entries
        let screenshot = try XCTUnwrap(entries.first { $0.kind == .screenshot })
        let note = try XCTUnwrap(entries.first { $0.source == "Notes" })
        let log = try XCTUnwrap(entries.first { $0.source == "Xcode" })
        let link = try XCTUnwrap(entries.first { $0.kind == .link })

        let all = ScreenshotShelfRule(match: .all, conditions: [.kind(.text), .app(bundle: "com.apple.dt.Xcode", name: "Xcode")])
        XCTAssertEqual(entries.filter { all.matches($0) }.map(\.id), [log.id], "Every condition must hold.")
        let any = ScreenshotShelfRule(match: .any, conditions: [.kind(.image), .text("DOCS")])
        XCTAssertEqual(Set(entries.filter { any.matches($0) }.map(\.id)), [screenshot.id, link.id],
                       "One condition is enough; a screenshot is an image; text is found the way a search finds it, page titles included.")
        let seven = ScreenshotShelfRule(match: .all, conditions: [.app(bundle: ScreenshotShelfRule.seven.bundle, name: "Seven")])
        XCTAssertEqual(entries.filter { seven.matches($0) }.map(\.id), [screenshot.id], "Seven made the screenshot.")
        XCTAssertEqual(ScreenshotShelfSmartListEditor.apps(in: entries).map(\.name), ["Safari", "Seven", "Xcode"],
                       "Apps are offered by identifier, Seven among them.")
        XCTAssertFalse(ScreenshotShelfRule(match: .all, conditions: [.text("  ")]).isComplete, "A text to find needs a word.")
        XCTAssertFalse(ScreenshotShelfRule(match: .all, conditions: []).matches(log), "A rule without conditions shows nothing.")

        let smart = try XCTUnwrap(store.addGroup(named: "Xcode", rule: all))
        XCTAssertNil(store.addGroup(named: "Empty", rule: ScreenshotShelfRule(match: .all, conditions: [])))
        XCTAssertFalse(store.move([note.id], to: smart.id), "Nothing is put in a smart list.")
        XCTAssertEqual(entries.filter { ScreenshotShelfFilter.group(smart.id).includes($0, in: store.groups) }.map(\.id), [log.id])

        // Edited and kept across a relaunch, next to a regular list.
        let regular = try XCTUnwrap(store.addGroup(named: "Kept"))
        XCTAssertTrue(store.move([log.id], to: regular.id))
        XCTAssertFalse(store.updateSmartGroup(smart.id, name: "Kept", rule: any), "Names stay unique across both kinds.")
        XCTAssertFalse(store.updateSmartGroup(regular.id, name: "Other", rule: any), "A regular list has no rule.")
        XCTAssertTrue(store.updateSmartGroup(smart.id, name: "Mixed", rule: any))
        let relaunched = try self.store(root)
        XCTAssertEqual(relaunched.groups, [ScreenshotShelfGroup(id: smart.id, name: "Mixed", rule: any), regular])

        // Clearing a smart list leaves what a regular list keeps; deleting it leaves every entry.
        let shown = ScreenshotShelfFilter.group(smart.id)
        XCTAssertTrue(relaunched.addGroup(named: "Logs", rule: all) != nil)
        let logs = try XCTUnwrap(relaunched.groups.last)
        XCTAssertTrue(relaunched.clear(.group(logs.id)))
        XCTAssertEqual(relaunched.entries.count, 4, "The only match is in a regular list, so it stays.")
        XCTAssertTrue(relaunched.clear(shown))
        XCTAssertEqual(Set(relaunched.entries.map(\.id)), [log.id, note.id])
        XCTAssertTrue(relaunched.deleteGroup(smart.id, includingEntries: false))
        XCTAssertEqual(Set(relaunched.entries.map(\.id)), [log.id, note.id])
    }

    func testASmartListsEntriesLeaveWithTheShelfsLimits() async throws {
        let store = ScreenshotShelfStore(directory: try directory(), limits: .init(count: 2))
        let rule = ScreenshotShelfRule(match: .all, conditions: [.kind(.text)])
        let smart = try XCTUnwrap(store.addGroup(named: "Texts", rule: rule))
        for text in ["a", "b", "c"] { store.add(Clip(text: text)) }
        await store.waitForWrites()
        XCTAssertEqual(texts(store), ["c", "b"], "Matching a smart list keeps nothing past the limit.")
        store.setLifetime(60)
        store.removeExpired(at: Date(timeIntervalSinceNow: 120))
        XCTAssertTrue(store.entries.isEmpty, "Nor past the automatic deletion.")
        XCTAssertEqual(store.groups.map(\.id), [smart.id])
    }

    func testPeriodsFollowTheCalendar() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        calendar.firstWeekday = 2
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 9)))
        func day(_ offset: Int, hour: Int = 12) throws -> Date {
            try XCTUnwrap(calendar.date(byAdding: DateComponents(day: offset, hour: hour - 9), to: now))
        }
        typealias Period = ScreenshotShelfRule.Period
        XCTAssertTrue(Period.today.contains(try day(0, hour: 23), now: now, calendar: calendar))
        XCTAssertFalse(Period.today.contains(try day(-1, hour: 23), now: now, calendar: calendar))
        XCTAssertTrue(Period.yesterday.contains(try day(-1, hour: 0), now: now, calendar: calendar))
        XCTAssertFalse(Period.yesterday.contains(try day(-2, hour: 23), now: now, calendar: calendar))
        // 2026-12-23 is a Wednesday; the week began on Monday the 21st.
        XCTAssertTrue(Period.thisWeek.contains(try day(-2, hour: 0), now: now, calendar: calendar))
        XCTAssertFalse(Period.thisWeek.contains(try day(-3, hour: 23), now: now, calendar: calendar))
        XCTAssertTrue(Period.thisMonth.contains(try day(-22), now: now, calendar: calendar))
        XCTAssertFalse(Period.thisMonth.contains(try day(-23), now: now, calendar: calendar))
        XCTAssertTrue(Period.thisYear.contains(try day(-356), now: now, calendar: calendar))
        XCTAssertFalse(Period.thisYear.contains(try day(-357), now: now, calendar: calendar))
    }

    func testListsFromBeforeSmartListsAndUnreadableRulesKeepTheirNames() throws {
        let root = try directory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let regular = UUID(), later = UUID()
        let json = """
        [{"id":"\(regular.uuidString)","name":"Replies"},
         {"id":"\(later.uuidString)","name":"Future","rule":{"match":"some","conditions":[]}}]
        """
        try Data(json.utf8).write(to: root.appending(path: "Groups.json"))
        let store = try store(root)
        XCTAssertEqual(store.groups.map(\.name), ["Replies", "Future"])
        XCTAssertFalse(store.groups[0].isSmart)
        XCTAssertTrue(store.groups[1].isSmart, "A rule this version cannot read still makes a smart list, which shows nothing.")
        store.add(Clip(text: "a"))
        XCTAssertFalse(ScreenshotShelfFilter.group(later).includes(store.entries[0], in: store.groups))
    }

    func testThePlusAndTheSmartListsMenuOfferWhatTheyShould() throws {
        let store = try store()
        store.add(Clip(text: "a", source: "Xcode", sourceBundle: "com.apple.dt.Xcode"))
        let regular = try XCTUnwrap(store.addGroup(named: "Kept"))
        let smart = try XCTUnwrap(store.addGroup(named: "Xcode", rule: ScreenshotShelfRule(match: .all, conditions: [.kind(.text)])))
        let panel = try panel(store, position: .left)
        defer { panel.dismiss() }
        let picker = panel.groupPicker().items.map(\.title)
        XCTAssertTrue(picker.contains(L10n.text("screenshotShelf.group.new")))
        XCTAssertTrue(picker.contains(L10n.text("screenshotShelf.smart.new")))
        XCTAssertTrue(panel.groupMenu(for: smart.id).items.map(\.title).contains(L10n.text("screenshotShelf.smart.edit")))
        XCTAssertFalse(panel.groupMenu(for: regular.id).items.map(\.title).contains(L10n.text("screenshotShelf.smart.edit")))
        let move = try XCTUnwrap(panel.contextMenu(for: store.entries[0].id).items.compactMap(\.submenu).first)
        XCTAssertEqual(move.items.filter { $0.action != nil && !$0.isSeparatorItem }.map(\.title).first, "Kept")
        XCTAssertFalse(move.items.map(\.title).contains("Xcode"), "Smart lists are not offered to move into.")

        panel.show(.group(smart.id))
        XCTAssertEqual(ids(panel), store.entries.map(\.id))
        XCTAssertTrue(store.updateSmartGroup(smart.id, name: "Xcode", rule: ScreenshotShelfRule(match: .all, conditions: [.kind(.link)])))
        XCTAssertEqual(ids(panel), [], "A new rule shows at once.")
    }

    func testAShelfStartsWithPresetListsThatStayDeletedUntilBroughtBack() throws {
        let root = try directory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let mine = UUID()
        try Data(#"[{"id":"\#(mine.uuidString)","name":"\#(L10n.text("screenshotShelf.filter.images"))"}]"#.utf8)
            .write(to: root.appending(path: "Groups.json"))
        let store = ScreenshotShelfStore(directory: root, addsPresets: true)
        let presets = ScreenshotShelfPreset.all
        XCTAssertEqual(store.groups.map(\.id), presets.map(\.id) + [mine], "Presets come ahead of the lists a shelf had.")
        XCTAssertTrue(store.groups.prefix(presets.count).allSatisfy(\.isSmart))
        XCTAssertEqual(store.groups[2].name, L10n.text("screenshotShelf.filter.images") + " 2", "A user's list keeps its name.")
        XCTAssertTrue(store.missingPresets.isEmpty)

        XCTAssertTrue(store.deleteGroup(presets[1].id, includingEntries: false))
        XCTAssertTrue(store.deleteGroup(presets[3].id, includingEntries: false))
        XCTAssertEqual(ScreenshotShelfStore(directory: root, addsPresets: true).missingPresets.map(\.id), [presets[1].id, presets[3].id],
                       "Deleted presets stay deleted across a relaunch.")
        XCTAssertTrue(store.restorePresets())
        XCTAssertEqual(store.groups.map(\.id), presets.map(\.id) + [mine], "Each comes back in its place.")
        XCTAssertTrue(ScreenshotShelfStore(directory: try directory(), addsPresets: true).groups.count == presets.count,
                      "A shelf that never had a folder starts with them too.")
    }

    func testADamagedListOfListsIsLeftAloneRatherThanReplacedByThePresets() throws {
        let root = try directory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "Groups.json")
        let damaged = Data(#"[{"id":"not a uuid","name":"Replies"}"#.utf8)
        try damaged.write(to: file)
        let store = ScreenshotShelfStore(directory: root, addsPresets: true)
        XCTAssertEqual(try Data(contentsOf: file), damaged, "The user's names may still be read from it later.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Presets").fileSystemPath))
        XCTAssertTrue(store.groups.isEmpty)
    }

    func testSevenCanBeChosenAsASourceBeforeAnyOfItsCapturesAreOnTheShelf() {
        XCTAssertTrue(ScreenshotShelfSmartListEditor.running().contains { $0.bundle == ScreenshotShelfRule.seven.bundle })
    }

    func testAListThatCannotBeSavedKeepsTheEditorOpen() throws {
        _ = NSApplication.shared
        let root = try directory()
        let store = try self.store(root)
        let smart = try XCTUnwrap(store.addGroup(named: "Texts", rule: ScreenshotShelfRule(match: .all, conditions: [.kind(.text)])))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.fileSystemPath)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.fileSystemPath) }
        var finished = 0
        ScreenshotShelfSmartListEditor.present(smart.id, store: store, on: nil) { _ in finished += 1 }
        let editor = try XCTUnwrap(ScreenshotShelfSmartListEditor.current)
        defer { editor.cancelOperation(nil) }
        editor.save()
        XCTAssertTrue(ScreenshotShelfSmartListEditor.isOpen, "What the user set is still there to try again.")
        XCTAssertTrue(editor.isVisible)
        XCTAssertEqual(finished, 0)
    }

    func testTheEditorSavesOnlyACompleteRuleUnderAFreeName() throws {
        let apps = [ScreenshotShelfSmartListEditor.App(bundle: "com.apple.dt.Xcode", name: "Xcode")]
        let editor = ScreenshotShelfSmartListEditor(name: "Kept", rule: nil, isNew: true, apps: apps, taken: ["Kept", "全部"])
        XCTAssertNil(editor.result, "The name is taken.")
        let edited = ScreenshotShelfSmartListEditor(
            name: "Mine", rule: ScreenshotShelfRule(match: .any, conditions: [.app(bundle: "org.gone", name: "Gone"), .text("todo")]),
            isNew: false, apps: apps, taken: ["Kept"])
        let result = try XCTUnwrap(edited.result)
        XCTAssertEqual(result.name, "Mine")
        XCTAssertEqual(result.rule, ScreenshotShelfRule(match: .any, conditions: [.app(bundle: "org.gone", name: "Gone"), .text("todo")]),
                       "Opening a rule and saving it changes nothing, even for an app no longer on the shelf.")
        XCTAssertEqual(ScreenshotShelfSmartListEditor.apps(in: try store().entries), [])
    }

    // MARK: Files

    func testCopiedFilesAreKeptWhereTheyAreAndGoBackAsThemselves() async throws {
        let folder = try directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = folder.appending(path: "Report.txt"), photo = folder.appending(path: "Photo.png")
        try Data("report".utf8).write(to: note)
        try png.write(to: photo)
        let root = try directory(), store = try store(root), board = pasteboard()
        XCTAssertTrue(store.add(Clip(file: note, source: "Finder")))
        XCTAssertTrue(store.add(Clip(file: photo, source: "Finder")))
        await store.waitForWrites()
        XCTAssertEqual(store.entries.map(\.fileLook), [.image, .document])
        XCTAssertEqual(store.entries.map(\.files), [[photo], [note]])
        XCTAssertEqual(store.entries.map { ScreenshotShelfRule.Kind($0.kind) }, [.image, .file], "A picture file is an image.")
        let pdfOrText = ScreenshotShelfRule(match: .all, conditions: [.fileExtension(" .PDF, txt ")])
        XCTAssertEqual(store.entries.map { pdfOrText.matches($0) }, [false, true], "Extensions go without dot or case.")
        XCTAssertFalse(ScreenshotShelfRule(match: .all, conditions: [.fileExtension(" . ")]).isComplete)
        XCTAssertEqual(try self.store(root).entries, store.entries)

        XCTAssertTrue(ScreenshotShelfPanel.copyToPasteboard([store.entries[1]], from: store, pasteboard: board))
        XCTAssertEqual(board.readObjects(forClasses: [NSURL.self]) as? [URL], [note], "Pasting gives the file itself.")
        XCTAssertTrue(ClipboardOwnership.wroteCurrentContents(of: board))
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.fileSystemPath), "Nothing is copied or removed.")

        try FileManager.default.removeItem(at: note)
        XCTAssertTrue(store.filesAreGone(store.entries[1]))
        XCTAssertFalse(ScreenshotShelfPanel.copyToPasteboard([store.entries[1]], from: store, pasteboard: board))
        XCTAssertTrue(store.remove([store.entries[1].id]) > 0, "A card for gone files can be deleted.")
    }

    func testFilesCopiedTogetherGetACardEachInTheirOrder() async throws {
        let store = try store()
        let urls = ["a.txt", "b/", "c.png"].map { URL(filePath: "/tmp/\($0)") }
        for clip in await ScreenshotShelfClipboard.Reading.files(urls, .init(name: "Finder")).clips() { store.add(clip) }
        XCTAssertEqual(store.entries.map(\.files), urls.map { [$0] })
        XCTAssertEqual(store.entries.map(\.fileLook), [.document, .folder, .image])
        XCTAssertEqual(store.entries.map(\.source), ["Finder", "Finder", "Finder"])
    }

    func testFilesCountTowardTheLimit() async throws {
        let store = ScreenshotShelfStore(directory: try directory(), limits: .init(count: 2))
        store.add(Clip(text: "a"))
        store.add(Clip(file: URL(filePath: "/tmp/x.txt")))
        store.add(Clip(text: "b"))
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertNotNil(store.entries.last?.fileLook)
    }

    func testAFileAndItsPathAsTextAreNotTheSameCopy() async throws {
        let store = try store()
        let path = "/tmp/report-\(UUID().uuidString).pdf"
        store.add(Clip(file: URL(filePath: path)))
        store.add(Clip(text: path))
        await until { store.entries.count == 2 }
        XCTAssertEqual(store.entries.filter(\.isText).count, 1)
        XCTAssertEqual(store.entries.filter { $0.fileLook != nil }.count, 1, "Copying the path keeps the file.")
        store.add(Clip(text: path))
        await pause()
        XCTAssertEqual(store.entries.count, 2, "The same text again still moves its earlier copy.")
    }

    // MARK: Searching

    func testFilesAreToldApartByTheirPathsAlone() {
        func look(_ path: String) -> ScreenshotShelfStore.FileLook { ScreenshotShelfStore.look(of: URL(filePath: path)) }
        let missing = "/nonexistent-\(UUID().uuidString)"
        XCTAssertEqual(look("\(missing)/Designs/"), .folder)
        XCTAssertEqual(look("\(missing)/clip.MOV"), .video)
        XCTAssertEqual(look("\(missing)/a.png"), .image)
        XCTAssertEqual(look("\(missing)/Tool.app/"), .document, "An app is one file to the user.")
        XCTAssertEqual(look("\(missing)/notes.md"), .document)
    }

    func testSearchLooksOnlyInTheCurrentGroupAndEndsWhenItChanges() throws {
        let store = try store()
        store.add(Clip(text: "Apple pie", source: "Notes"))
        store.add(Clip(link: "https://example.com", title: "Bakery", source: "Safari"))
        store.add(Clip(text: "pear"))
        let panel = try panel(store)
        defer { panel.dismiss() }
        func field() -> ScreenshotShelfSearchField? { views(panel).compactMap { $0 as? ScreenshotShelfSearchField }.first }
        let search = try XCTUnwrap(field(), "The cards keep the field on the bar.")
        XCTAssertNil(search.currentEditor())
        try press(0, on: panel, characters: "a")
        XCTAssertNotNil(search.currentEditor(), "Typing goes to the field.")
        panel.search("APP")
        XCTAssertEqual(ids(panel), [store.entries[2].id])
        panel.search("safari bak")
        XCTAssertEqual(ids(panel), [store.entries[1].id], "Every word must match, in its source or title.")
        let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(panel.query, "safari bak", "Return does nothing.")
        panel.show(.group(try XCTUnwrap(store.addGroup(named: "Texts", rule: ScreenshotShelfRule(match: .all, conditions: [.kind(.text)]))).id))
        XCTAssertEqual(panel.query, "", "Another group starts without a search.")
        XCTAssertEqual(search.stringValue, "")
        XCTAssertEqual(ids(panel).count, 2, "Links have a group of their own.")

        panel.beginSearch()
        panel.search("pear")
        let cancel = try XCTUnwrap(field()?.cancelButton)
        _ = NSApp.sendAction(try XCTUnwrap(cancel.action), to: cancel.target, from: cancel)
        XCTAssertEqual(panel.query, "", "The clear button ends it.")
        XCTAssertNil(search.currentEditor())

        panel.beginSearch()
        try XCTUnwrap(field()?.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(search.currentEditor(), "Esc ends it.")
        XCTAssertTrue(search === field(), "The field stays on the bar.")
        panel.beginSearch()
        panel.search("pear")
        let surface = try surface(panel)
        let count = surface.countLabel
        let point = count.convert(CGPoint(x: count.bounds.midX, y: count.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        XCTAssertNil(search.currentEditor(), "A click elsewhere on the shelf lets go of the field.")
        XCTAssertEqual(panel.query, "pear", "The results stay.")
        panel.beginSearch()
        panel.search("pear")
        panel.dismiss()
        XCTAssertEqual(panel.query, "", "Closing the shelf clears it.")
    }

    func testClotheslineSearchFiltersHangingCardsAndReturnsFocus() throws {
        let store = try store()
        store.add(Clip(text: "apple"))
        store.add(Clip(text: "pear"))
        let panel = try panel(store, style: .clothesline, bar: .full)
        defer { panel.dismiss() }
        let line = try XCTUnwrap(views(panel).compactMap { $0 as? ScreenshotClotheslineView }.first)
        let field = try XCTUnwrap(views(panel).compactMap { $0 as? ScreenshotShelfSearchField }.first)
        try press(0, on: panel, characters: "a")
        XCTAssertNotNil(field.currentEditor())
        panel.search("apple")
        XCTAssertEqual(ids(panel), [store.entries[1].id])
        XCTAssertFalse(try surface(panel).clearButton.isEnabled)
        panel.search("missing")
        XCTAssertTrue(ids(panel).isEmpty)
        XCTAssertTrue(line.subviews.compactMap { $0 as? NSTextField }.isEmpty, "An empty clothesline shows the bare rope without a text notice.")
        try XCTUnwrap(field.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(panel.firstResponder === line)
        XCTAssertEqual(ids(panel), store.entries.map(\.id))
        try press(3, on: panel, characters: "f", modifiers: .command)
        XCTAssertNotNil(field.currentEditor())
        panel.search("pear")
        let group = try XCTUnwrap(store.addGroup(named: "Saved"))
        XCTAssertTrue(store.move([store.entries[1].id], to: group.id))
        let tab = try XCTUnwrap(surface(panel).tray.tabs.first { $0.filter == .group(group.id) })
        tab.performClick(nil)
        XCTAssertEqual(panel.query, "")
        XCTAssertEqual(ids(panel), [store.entries[1].id])
        XCTAssertTrue(panel.firstResponder === line)
    }

    func testTheCompactBarShowsEverythingWithoutSearchOrGroups() throws {
        for style in ScreenshotShelfStyle.allCases {
            let store = try store()
            store.add(Clip(text: "a"))
            store.add(Clip(text: "b"))
            let group = try XCTUnwrap(store.addGroup(named: "Kept"))
            XCTAssertTrue(store.move([store.entries[0].id], to: group.id))
            let panel = try panel(store, style: style, bar: .compact)
            defer { panel.dismiss() }
            XCTAssertEqual(Set(ids(panel)), Set(store.entries.map(\.id)), "Everything shows, what is in a group too.")
            panel.show(.group(group.id))
            XCTAssertEqual(panel.filter, .all)
            try press(0, on: panel, characters: "a")
            try press(3, on: panel, characters: "f", modifiers: .command)
            panel.beginSearch()
            XCTAssertNil(views(panel).compactMap { $0 as? ScreenshotShelfSearchField }.first)
            XCTAssertEqual(panel.query, "")
            if style == .cards {
                XCTAssertTrue(try surface(panel).tray.isHidden)
            } else {
                let line = try XCTUnwrap(views(panel).compactMap { $0 as? ScreenshotClotheslineView }.first)
                XCTAssertTrue(line.showsTag)
            }
            for id in [store.entries[0].id, store.entries[1].id] {
                XCTAssertFalse(panel.contextMenu(for: id).items.contains { $0.submenu != nil }, "Nothing to move into.")
            }
            XCTAssertEqual(store.entries.first { $0.id == store.entries[0].id }?.group, group.id, "Groups stay as they were.")
        }
    }

    func testCardsOutOfViewAreNotFoundUnderTheControls() throws {
        let store = try store()
        for index in 0..<10 { store.add(Clip(text: "\(index)")) }
        for (bar, position) in [(ScreenshotShelfBar.compact, ScreenshotShelfPosition.top), (.full, .left)] {
            let panel = try panel(store, bar: bar, position: position)
            defer { panel.dismiss() }
            let surface = try surface(panel)
            // Scrolled part of a card, so the next one runs on past the visible cards toward the controls.
            let clip = surface.scroll.contentView
            clip.scroll(to: position.isVertical ? CGPoint(x: 0, y: 40) : CGPoint(x: 40, y: 0))
            surface.scroll.reflectScrolledClipView(clip)
            surface.layoutSubtreeIfNeeded()
            let button = surface.settingsButton
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            XCTAssertNil(panel.entryID(atWindowPoint: point), "\(bar) at \(position): a click on the controls finds no card.")
        }
    }

    func testTheCompactBarDropsAColumnsTopLine() throws {
        let store = try store()
        store.add(Clip(text: "a"))
        let full = try panel(store, position: .left), compact = try panel(store, bar: .compact, position: .left)
        defer { full.dismiss(); compact.dismiss() }
        XCTAssertLessThan(compact.frame.height, full.frame.height)
        XCTAssertEqual(full.frame.width, compact.frame.width)
    }

    func testRemovingManyEntriesTellsTheShelfOnce() throws {
        let store = try store()
        for index in 0..<12 { store.add(Clip(text: "\(index)")) }
        var changes = 0
        let watch = store.$entries.dropFirst().sink { _ in changes += 1 }
        defer { watch.cancel() }
        func once(_ what: String, _ body: () -> Void) {
            changes = 0
            body()
            XCTAssertEqual(changes, 1, what)
        }
        once("Deleting a selection") { XCTAssertEqual(store.remove(Array(store.entries.prefix(3).map(\.id))), 3) }
        once("Lowering the count") { store.setCountLimit(5) }
        XCTAssertEqual(store.entries.count, 5)
        once("Adding past the count") { store.add(Clip(text: "new")) }
        XCTAssertEqual(store.entries.count, 5)
        once("Expiring") { store.setLifetime(0) }
        XCTAssertTrue(store.entries.isEmpty)
        for index in 0..<4 { store.add(Clip(text: "again \(index)")) }
        once("Clearing") { XCTAssertTrue(store.clear()) }
    }

    func testAPasteFromAnEarlierOpeningIsDropped() async throws {
        let store = try store(), board = pasteboard()
        store.add(Clip(text: "apple"))
        let panel = try panel(store)
        defer { panel.dismiss() }
        panel.clipboard = board
        copy("plum", to: board)
        panel.paste()
        panel.dismiss()
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        panel.search("apple")
        await pause()
        XCTAssertEqual(texts(store), ["apple"], "What was pasted into a shelf since closed is not put on the one opened after.")
        XCTAssertEqual(panel.query, "apple")
    }

    func testTheBarChoiceIsKept() throws {
        let defaults = try defaults()
        let store = try store()
        let preferences = ScreenshotShelfPreferences(store: store, defaults: defaults)
        XCTAssertEqual(preferences.bar, .full)
        preferences.bar = .compact
        XCTAssertEqual(ScreenshotShelfPreferences(store: store, defaults: defaults).bar, .compact)
    }

    // MARK: Panel

    func testSwitchingGroupsShowsTheirCardsAndKeepsTheBarInPlace() async throws {
        for style in ScreenshotShelfStyle.allCases {
            let store = ScreenshotShelfStore(directory: try directory(), addsPresets: true)
            func preset(_ kind: ScreenshotShelfRule.Kind) throws -> ScreenshotShelfFilter {
                .group(try XCTUnwrap(ScreenshotShelfPreset.all.first { $0.kind == kind }).id)
            }
            store.enqueue(NSImage(cgImage: try raster(), size: CGSize(width: 8, height: 8)))
            await store.waitForWrites()
            store.add(Clip(text: "a"))
            store.add(Clip(link: "https://example.com"))
            let group = try XCTUnwrap(store.addGroup(named: "Replies"))
            XCTAssertTrue(store.move([store.entries[1].id], to: group.id))
            let panel = try panel(store, style: style)
            let frame = panel.frame
            let barFrame = try surface(panel).frame
            XCTAssertEqual(ids(panel), store.entries.map(\.id))
            panel.show(try preset(.text))
            XCTAssertEqual(ids(panel), [store.entries[1].id])
            panel.show(try preset(.link))
            XCTAssertEqual(ids(panel), [store.entries[0].id])
            panel.show(try preset(.image))
            XCTAssertEqual(ids(panel), [store.entries[2].id])
            panel.show(.group(group.id))
            XCTAssertEqual(ids(panel), [store.entries[1].id])
            XCTAssertEqual(panel.frame, frame)
            XCTAssertEqual(try surface(panel).frame, barFrame)
            panel.dismiss()
            panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
            XCTAssertEqual(panel.filter, .all, "It always opens on everything.")
            panel.show(.group(group.id))
            panel.deleteGroup(group.id, includingEntries: false)
            XCTAssertEqual(panel.filter, .all)
            panel.dismiss()
        }
    }

    func testReorderingInsideAGroupLeavesTheOthersInPlace() throws {
        let store = try store()
        for text in ["a", "b", "c", "d"] { store.add(Clip(text: text)) }
        let group = try XCTUnwrap(store.addGroup(named: "G"))
        let ids = store.entries.map(\.id)
        XCTAssertTrue(store.move([ids[0], ids[2]], to: group.id))
        let panel = try panel(store)
        defer { panel.dismiss() }
        panel.show(.group(group.id))
        panel.moveCard(ids[0], to: 1)
        panel.commitOrder()
        XCTAssertEqual(panel.order, [ids[2], ids[1], ids[0], ids[3]])
    }

    func testGroupsSitOnTheBarWithTheShelf() throws {
        let store = try store()
        store.add(Clip(text: "a"))
        for position in [ScreenshotShelfPosition.top, .left, .right] {
            let panel = try panel(store, position: position)
            defer { panel.dismiss() }
            let surface = try surface(panel)
            surface.layoutSubtreeIfNeeded()
            let tray = surface.trayRect
            XCTAssertFalse(tray.isEmpty)
            XCTAssertTrue(surface.barRect.contains(tray), "The groups are part of the bar.")
            XCTAssertFalse(tray.intersects(surface.scroll.frame), "They keep clear of the cards.")
            let shown = position.isVertical ? [surface.tray.picker] : surface.tray.tabs
            XCTAssertEqual(shown.isEmpty, false)
            if position.isVertical { XCTAssertEqual(surface.tray.picker.filter, .all, "A column names the current group.") }
            for tab in shown {
                let frame = tab.convert(tab.bounds, to: nil)
                XCTAssertEqual(frame, frame.integral, "Names sit on whole points, so rebuilding the tabs does not shift them.")
            }
            let point = surface.convert(CGPoint(x: tray.midX, y: tray.midY), to: nil)
            panel.pointerLocation = { panel.convertPoint(toScreen: point) }
            panel.updatePassThrough()
            XCTAssertFalse(panel.ignoresMouseEvents, "The groups take clicks.")
        }
    }

    func testNamingAGroupTakesTheCardsAndKeepsKeysToItself() throws {
        for style in ScreenshotShelfStyle.allCases {
            let store = try store()
            store.add(Clip(text: "a"))
            let id = store.entries[0].id
            let panel = try panel(store, style: style)
            defer { panel.dismiss() }
            let move = try XCTUnwrap(panel.contextMenu(for: id).items.compactMap(\.submenu).first)
            perform(L10n.text("screenshotShelf.group.new"), in: move)
            func field() -> ScreenshotShelfNameField? { views(panel).compactMap { $0 as? ScreenshotShelfNameField }.first }
            let editor = try XCTUnwrap(field()?.currentEditor() as? NSTextView)
            editor.insertText(L10n.text("screenshotShelf.filter.all"), replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            XCTAssertNotNil(field(), "The name is taken, so it can be changed.")
            editor.selectAll(nil)
            editor.insertText("Replies", replacementRange: NSRange(location: NSNotFound, length: 0))
            try press(51, on: panel)
            XCTAssertEqual(store.entries.count, 1, "Delete edits the name, not the shelf.")
            editor.selectAll(nil)
            editor.insertText("Replies", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            XCTAssertNil(field())
            let group = try XCTUnwrap(store.groups.first)
            XCTAssertEqual(group.name, "Replies")
            XCTAssertEqual(store.entries.first?.group, group.id)
            XCTAssertEqual(panel.filter, .group(group.id))

            perform(L10n.text("screenshotShelf.group.rename"), in: panel.groupMenu(for: group.id))
            let rename = try XCTUnwrap(field()?.currentEditor() as? NSTextView)
            rename.insertText("Other", replacementRange: NSRange(location: 0, length: rename.string.utf16.count))
            rename.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            XCTAssertEqual(store.groups.map(\.name), ["Replies"], "Esc calls it off.")
            XCTAssertTrue(panel.isPresented)
        }
    }

    func testPastePutsTheClipboardOnTheShelfAndShowsIt() async throws {
        let store = try store(), board = pasteboard()
        let panel = try panel(store)
        defer { panel.dismiss() }
        panel.clipboard = board
        copy("secret", to: board, marking: "org.nspasteboard.ConcealedType")
        try press(9, on: panel, characters: "v", modifiers: .command)
        await pause()
        XCTAssertTrue(store.entries.isEmpty)
        let images = try XCTUnwrap(store.addGroup(named: "Images", rule: ScreenshotShelfRule(match: .all, conditions: [.kind(.image)])))
        panel.show(.group(images.id))
        copy("hello", to: board)
        try press(9, on: panel, characters: "v", modifiers: .command)
        await until { !store.entries.isEmpty }
        XCTAssertEqual(texts(store), ["hello"])
        XCTAssertEqual(panel.filter, .all)
    }

    func testUndoAndPasteShowWhatTheyBringBackPastASearch() async throws {
        let store = try store(), board = pasteboard()
        store.add(Clip(text: "apple"))
        store.add(Clip(text: "pear"))
        let panel = try panel(store)
        defer { panel.dismiss() }
        panel.clipboard = board
        let pear = try XCTUnwrap(store.entries.first?.id)
        panel.search("apple")
        XCTAssertEqual(store.remove([pear]), 1)
        try press(6, on: panel, characters: "z", modifiers: .command)
        XCTAssertEqual(panel.query, "", "Undoing ends a search that would hide what came back.")
        XCTAssertTrue(ids(panel).contains(pear))

        panel.search("apple")
        copy("plum", to: board)
        try press(9, on: panel, characters: "v", modifiers: .command)
        await until { store.entries.count == 3 }
        await until { panel.query.isEmpty }
        XCTAssertEqual(ids(panel).first, store.entries.first?.id, "What was pasted shows.")
    }

    func testCopyingNothingLeavesTheClipboardAlone() throws {
        let store = try store(), board = pasteboard()
        copy("keep", to: board)
        XCTAssertFalse(ScreenshotShelfPanel.copyToPasteboard([], from: store, pasteboard: board))
        XCTAssertEqual(board.string(forType: .string), "keep")
    }

    func testCopyingTextPutsTheWholeTextOnTheClipboard() throws {
        let store = try store(), board = pasteboard()
        let long = String(repeating: "word ", count: 2_000)
        store.add(Clip(text: long))
        store.add(Clip(link: "https://example.com"))
        XCTAssertTrue(ScreenshotShelfPanel.copyToPasteboard([store.entries[1]], from: store, pasteboard: board))
        XCTAssertEqual(board.string(forType: .string), long)
        XCTAssertTrue(ClipboardOwnership.wroteCurrentContents(of: board), "Copying from the shelf is not a new copy.")
        XCTAssertTrue(ScreenshotShelfPanel.copyToPasteboard([store.entries[0]], from: store, pasteboard: board))
        XCTAssertEqual(board.string(forType: .URL), "https://example.com")
        XCTAssertTrue(ScreenshotShelfPanel.copyToPasteboard(store.entries, from: store, pasteboard: board))
        XCTAssertEqual(board.string(forType: .string), "https://example.com\n" + long)
    }

    func testTextCardsOfferTextActionsAndLinksOpen() throws {
        let store = try store()
        store.add(Clip(text: "a"))
        store.add(Clip(link: "https://example.com"))
        var opened: [URL] = []
        let panel = ScreenshotShelfPanel(store: store, pinImage: { _ in }, openLink: { opened.append($0) }, didDismiss: {})
        panel.animationsEnabled = false
        panel.show(on: try XCTUnwrap(NSScreen.main), position: .top)
        defer { panel.dismiss() }
        let titles = panel.contextMenu(for: store.entries[1].id).items.filter { !$0.isSeparatorItem && $0.isEnabled }.map(\.title)
        XCTAssertEqual(titles, ["copy", "translate", "screenshotShelf.pin", "screenshotShelf.group.move", "screenshotShelf.preview",
                                "screenshotShelf.share", "delete"].map { L10n.text($0) }, "A text can be translated and pinned, but not opened or revealed.")
        XCTAssertEqual(panel.contextMenu(for: store.entries[0].id).items.filter { !$0.isSeparatorItem && $0.isEnabled }.map(\.title),
                       ["copy", "screenshotShelf.openLink", "screenshotShelf.group.move", "screenshotShelf.preview", "screenshotShelf.share",
                        "delete"].map { L10n.text($0) })
        perform(L10n.text("screenshotShelf.openLink"), in: panel.contextMenu(for: store.entries[0].id))
        XCTAssertEqual(opened.map(\.absoluteString), ["https://example.com"])
    }

    // MARK: Helpers

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Seven-ShelfClipboardTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func store(_ root: URL? = nil) throws -> ScreenshotShelfStore { ScreenshotShelfStore(directory: try root ?? directory()) }

    private func defaults() throws -> UserDefaults { try XCTUnwrap(isolatedDefaults()) }

    private func pasteboard() -> NSPasteboard {
        let board = NSPasteboard.withUniqueName()
        addTeardownBlock { @MainActor in board.releaseGlobally() }
        return board
    }

    private func copy(_ text: String, to board: NSPasteboard, marking type: String? = nil) {
        board.clearContents()
        board.setString(text, forType: .string)
        if let type { board.setString("", forType: .init(type)) }
    }

    private func raster() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private var png: Data { (try? raster()).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) } ?? Data() }

    private func texts(_ store: ScreenshotShelfStore) -> [String] { store.entries.filter(\.isText).compactMap { store.text(for: $0.id) } }

    private func permissions(_ file: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.posixPermissions] as? Int
    }

    private func pause() async { try? await Task.sleep(for: .milliseconds(600)) }

    private func until(_ condition: () -> Bool, line: UInt = #line) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), line: line)
    }

    private func panel(_ store: ScreenshotShelfStore, style: ScreenshotShelfStyle = .cards, bar: ScreenshotShelfBar = .full,
                       position: ScreenshotShelfPosition = .top) throws -> ScreenshotShelfPanel {
        _ = NSApplication.shared
        // Copies land on a clipboard of the test's own.
        let board = pasteboard()
        let panel = ScreenshotShelfPanel(store: store, style: style, bar: bar,
                                         copyFiles: { ScreenshotShelfPanel.copyToPasteboard($0, from: store, pasteboard: board) },
                                         pinImage: { _ in }, didDismiss: {})
        panel.animationsEnabled = false
        panel.pointerLocation = { .zero }
        panel.show(on: try XCTUnwrap(NSScreen.main), position: position)
        panel.contentView?.layoutSubtreeIfNeeded()
        return panel
    }

    private func views(_ panel: ScreenshotShelfPanel) -> [NSView] {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return panel.contentView.map(all) ?? []
    }

    private func surface(_ panel: ScreenshotShelfPanel) throws -> ScreenshotShelfSurface {
        try XCTUnwrap(views(panel).compactMap { $0 as? ScreenshotShelfSurface }.first)
    }

    private func tiles(_ panel: ScreenshotShelfPanel) -> [ScreenshotShelfTile] {
        panel.contentView?.layoutSubtreeIfNeeded()
        return views(panel).compactMap { $0 as? ScreenshotShelfTile }
    }

    /// The entries shown, in order.
    private func ids(_ panel: ScreenshotShelfPanel) -> [UUID] {
        for view in views(panel) { if let line = view as? ScreenshotClotheslineView { return line.motion.pegs.map(\.id) } }
        return panel.visibleIDs
    }

    private func perform(_ title: String, in menu: NSMenu) {
        guard let item = menu.items.first(where: { $0.title == title }), let action = item.action else { return XCTFail("No \(title)") }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    private func press(_ keyCode: UInt16, on panel: ScreenshotShelfPanel, characters: String = "", modifiers: NSEvent.ModifierFlags = []) throws {
        panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode)))
    }
}
