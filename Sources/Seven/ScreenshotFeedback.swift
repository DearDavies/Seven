import AppKit

@MainActor final class ScreenshotFeedback: NSObject {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    private var dismissTask: Task<Void, Never>?
    private var showHelp: (() -> Void)?

    override init() {
        super.init()
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    func show(_ message: String, near anchor: CGRect, above owner: NSWindow? = nil,
              help: (() -> Void)? = nil) {
        close()
        showHelp = help
        let surface = ScreenshotToolbarSurface(cornerRadius: Design.ScreenshotEditor.toolbarRadius)
        let label = NSTextField(wrappingLabelWithString: message)
        label.font = Design.Text.note.nsFont
        label.preferredMaxLayoutWidth = 290
        label.maximumNumberOfLines = 3
        let stack = NSStackView(views: [label])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        if help != nil {
            let button = NSButton(title: L10n.text("openAccessibilitySettings"), target: self, action: #selector(openHelp))
            button.bezelStyle = .rounded
            button.controlSize = .small
            stack.addArrangedSubview(button)
        }
        surface.addSubview(stack)
        panel.contentView = surface
        let size = stack.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let margin = Design.Space.s
        let x = min(max(visible.minX + margin, anchor.midX - size.width / 2), visible.maxX - size.width - margin)
        let above = anchor.maxY + margin
        let y = above + size.height <= visible.maxY ? above : max(visible.minY + margin, anchor.minY - size.height - margin)
        stack.frame = CGRect(origin: .zero, size: size)
        panel.ignoresMouseEvents = help == nil
        panel.level = owner.map { .init(rawValue: $0.level.rawValue + 1) } ?? .statusBar
        panel.setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: true)
        if let owner { owner.addChildWindow(panel, ordered: .above) }
        panel.orderFrontRegardless()
        NSAccessibility.post(element: label, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(help == nil ? 3 : 7))
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    func close() {
        dismissTask?.cancel()
        dismissTask = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        showHelp = nil
    }

    @objc private func openHelp() {
        let action = showHelp
        close()
        action?()
    }
}
