import AppKit
import os

/// macOS compiles the text models the first time an app uses them, which can take a minute or two and blocks that recognition.
/// Every on-device recognition the user waits for runs through `track`, so one notice explains the wait wherever it starts.
final class OCRPreparation: Sendable {
    static let shared = OCRPreparation()
    static let preparedKey = "ocr.preparedBuild.v1"
    static let noticeDelay: Duration = .seconds(2)

    private struct State {
        /// Off until the app activates it, so tests and tools never open the notice.
        var isPending = false
        var isActivated = false
        var active = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    @MainActor private var delay = noticeDelay
    @MainActor private var defaults: UserDefaults?
    @MainActor private var identity = ""
    @MainActor private var present: () -> Void = {}
    @MainActor private var dismiss: (_ succeeded: Bool) -> Void = { _ in }
    @MainActor private var pendingNotice: Task<Void, Never>?

    /// A Seven or macOS update can discard the compiled models, so the record covers one build of both.
    static var currentIdentity: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development"
        return build + "/" + DiagnosticEnvironment.systemVersion()
    }

    /// A machine that already has the models finishes within `delay` and never shows the notice.
    @MainActor func activate(defaults: UserDefaults, identity: String = OCRPreparation.currentIdentity, delay: Duration = noticeDelay,
                             present: @escaping () -> Void, dismiss: @escaping (_ succeeded: Bool) -> Void) {
        self.defaults = defaults
        self.identity = identity
        self.delay = delay
        self.present = present
        self.dismiss = dismiss
        let isPending = defaults.string(forKey: Self.preparedKey) != identity
        state.withLock { $0.isPending = isPending; $0.isActivated = true }
    }

    /// True once this build has recognized text, so loading the models again is quick.
    var isPrepared: Bool { state.withLock { $0.isActivated && !$0.isPending } }

    func track<T>(_ recognize: () async throws -> T) async rethrows -> T {
        let tracked = state.withLock { state in
            if state.isPending { state.active += 1 }
            return state.isPending
        }
        guard tracked else { return try await recognize() }
        update()
        do {
            let result = try await recognize()
            end(succeeded: !Task.isCancelled)
            return result
        } catch {
            end(succeeded: false)
            throw error
        }
    }

    private func end(succeeded: Bool) {
        state.withLock { state in
            state.active -= 1
            if succeeded { state.isPending = false }
        }
        update()
    }

    private func update() { Task { @MainActor in refresh() } }

    /// Reads the current state instead of the event that caused it, so late or reordered updates cannot leave the notice open.
    @MainActor private func refresh() {
        let current = state.withLock { $0 }
        if !current.isPending { defaults?.set(identity, forKey: Self.preparedKey) }
        guard current.isPending, current.active > 0 else {
            guard let pendingNotice else { return }
            pendingNotice.cancel()
            self.pendingNotice = nil
            dismiss(!current.isPending)
            return
        }
        guard pendingNotice == nil else { return }
        pendingNotice = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.present()
        }
    }
}

/// Sibling of the replacement status pill: same surface, orb and sweep, with room for one explanatory line.
/// Floats above the screenshot editor without taking focus. Hiding it leaves the recognition running.
@MainActor
final class OCRPreparationNotice: ThemeApplying {
    private(set) var panel: NSPanel?
    private var palette = ThemePalette.system
    private var isHiddenByUser = false
    private var clock: Task<Void, Never>?
    private let root = InputReplacementSurface()
    private let orb = SolvingOrbView(frame: .zero)
    private let checkmark = CheckmarkView()
    private let title = ShimmerStatusLabel(frame: .zero)
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let elapsed = NSTextField(labelWithString: "")
    private let hideButton = NSButton()

    init() {
        title.font = Design.Text.title.nsFont
        detail.font = Design.Text.body.nsFont
        elapsed.font = Design.Text.noteDigits.nsFont
        elapsed.alignment = .right
        orb.onFrame = { [weak self] in self?.title.needsDisplay = true }
        orb.onMotionChange = { [weak self] in self?.title.refreshShimmer() }
        hideButton.isBordered = false
        hideButton.imagePosition = .imageOnly
        hideButton.target = self
        hideButton.action = #selector(hideByUser)
        [orb, checkmark, title, detail, elapsed, hideButton].forEach(root.addSubview)
        ThemeManager.shared.register(self)
    }

    func show() {
        guard !isHiddenByUser else { return }
        close()
        title.stringValue = L10n.text("ocr.preparing.title")
        detail.stringValue = L10n.text("ocr.preparing.detail")
        let hide = L10n.text("ocr.preparing.hide")
        hideButton.image = Design.Icon.symbol("xmark", description: hide)
        hideButton.toolTip = hide
        hideButton.setAccessibilityLabel(hide)
        checkmark.hide(fade: 0)
        setLoading(true)

        let panel = makePanel()
        panel.contentView = root
        let size = layout()
        let mouse = NSEvent.mouseLocation
        let visible = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? .main)?.visibleFrame ?? .zero
        let margin = Design.Space.s
        panel.setFrame(NSRect(
            x: min(max(visible.minX + margin, mouse.x - size.width / 2), visible.maxX - size.width - margin),
            y: min(max(visible.minY + margin, mouse.y - size.height - Design.Space.xl), visible.maxY - size.height - margin),
            width: size.width, height: size.height
        ), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        NSAccessibility.post(element: title, notification: .announcementRequested, userInfo: [
            .announcement: title.stringValue + " " + detail.stringValue,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
        let started = ProcessInfo.processInfo.systemUptime - Double(OCRPreparation.noticeDelay.components.seconds)
        clock = Task { [weak self] in
            while !Task.isCancelled {
                let seconds = Int(ProcessInfo.processInfo.systemUptime - started)
                self?.elapsed.stringValue = String(format: "%d:%02d", seconds / 60, seconds % 60)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// A finished preparation is confirmed in place for a moment; a failed one closes, because its own entry shows the reason.
    func finish(succeeded: Bool) {
        guard succeeded, let panel else { close(); return }
        clock?.cancel()
        setLoading(false)
        title.stringValue = L10n.text("ocr.preparing.ready")
        shrinkToTitle(panel)
        checkmark.draw(color: palette.accent, lineWidth: Design.ScreenshotShelf.checkLineWidth,
                       duration: Design.Motion.reduced ? 0 : AnimatedSymbolButton.checkmarkDrawDuration, delay: 0)
        clock = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Design.ReplacementHUD.resultHold)) } catch { return }
            self?.close()
        }
    }

    func close() {
        clock?.cancel()
        clock = nil
        setLoading(false)
        panel?.orderOut(nil)
        panel = nil
    }

    func applyTheme(_ palette: ThemePalette) {
        self.palette = palette
        root.applyTheme(palette)
        orb.applyTheme(palette)
        title.applyTheme(palette)
        detail.textColor = palette.hudSecondary
        elapsed.textColor = palette.hudSecondary
        hideButton.contentTintColor = palette.hudSecondary
    }

    private func setLoading(_ loading: Bool) {
        title.setLoading(loading)
        orb.isHidden = !loading
        if loading { orb.startAnimation(nil) } else { orb.stopAnimation(nil) }
        [detail, elapsed, hideButton].forEach { $0.isHidden = !loading }
    }

    private func layout() -> NSSize {
        let width = Design.ReplacementHUD.maximumWidth
        let glyph = Design.ReplacementHUD.orbSize
        let inset = Design.Space.m
        let gap = Design.Space.s
        let textX = inset + glyph + gap
        let detailHeight = detail.sizeThatFits(NSSize(width: width - textX - inset, height: .greatestFiniteMagnitude)).height
        let height = inset + detailHeight + Design.Space.xs + glyph + inset
        let row = height - inset - glyph
        root.frame = NSRect(x: 0, y: 0, width: width, height: height)
        orb.frame = NSRect(x: inset, y: row, width: glyph, height: glyph)
        checkmark.frame = orb.frame
        hideButton.frame = NSRect(x: width - inset - glyph, y: row, width: glyph, height: glyph)
        elapsed.stringValue = "0:00"
        let clockSize = NSSize(width: elapsed.intrinsicContentSize.width + gap, height: elapsed.intrinsicContentSize.height)
        elapsed.frame = NSRect(x: hideButton.frame.minX - Design.Space.xs - clockSize.width, y: row + (glyph - clockSize.height) / 2,
                               width: clockSize.width, height: clockSize.height)
        let titleHeight = title.intrinsicContentSize.height
        title.frame = NSRect(x: textX, y: row + (glyph - titleHeight) / 2, width: elapsed.frame.minX - gap - textX, height: titleHeight)
        detail.frame = NSRect(x: textX, y: inset, width: width - textX - inset, height: detailHeight)
        return root.frame.size
    }

    /// Keeps the top-left corner in place so the confirmation appears where the title was.
    private func shrinkToTitle(_ panel: NSPanel) {
        let glyph = Design.ReplacementHUD.orbSize
        let inset = Design.Space.m
        let textX = inset + glyph + Design.Space.s
        // The cell needs a little more than the measured glyphs, or it drops the last character.
        var text = title.intrinsicContentSize
        text.width = text.width.rounded(.up) + Design.Space.xs
        let size = NSSize(width: textX + text.width + inset, height: Design.ReplacementHUD.height)
        let row = (size.height - glyph) / 2
        checkmark.frame = NSRect(x: inset, y: row, width: glyph, height: glyph)
        title.frame = NSRect(x: textX, y: (size.height - text.height) / 2, width: text.width, height: text.height)
        panel.setFrame(NSRect(x: panel.frame.minX, y: panel.frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: ScreenshotPresentation.overlayLevel.rawValue + 5)
        panel.backgroundColor = ThemePalette.clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    @objc private func hideByUser() {
        isHiddenByUser = true
        close()
    }
}
