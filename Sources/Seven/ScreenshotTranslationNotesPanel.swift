import AppKit

@MainActor final class ScreenshotTranslationNotesPanel: NSPanel {
    private let heading = NSTextField(labelWithString: "")
    private let scroll = NSTextView.scrollableTextView()
    private var textView: NSTextView? { scroll.documentView as? NSTextView }

    init(parent: NSWindow) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = NSWindow.Level(rawValue: parent.level.rawValue + 1)
        animationBehavior = .none

        let surface = ScreenshotToolbarSurface(cornerRadius: Design.ScreenshotEditor.toolbarRadius)
        let stack = NSStackView(views: [heading, scroll])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Space.s
        heading.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        scroll.drawsBackground = false
        textView?.drawsBackground = false
        textView?.isEditable = false
        textView?.isSelectable = true
        textView?.textContainerInset = .zero
        surface.addSubview(stack)
        let margin = Design.Space.l
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: margin),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -margin),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: margin),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -margin),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        contentView = surface
        parent.addChildWindow(self, ordered: .above)
    }

    override var canBecomeKey: Bool { true }

    func update(_ notes: String) {
        let name = L10n.text("imageTranslation.additionalTranslations")
        heading.stringValue = name
        title = name
        let palette = ThemeManager.shared.palette
        heading.textColor = palette.inkSecondary
        textView?.textColor = palette.ink
        textView?.font = .systemFont(ofSize: NSFont.systemFontSize)
        if textView?.string != notes { textView?.string = notes }
    }

    func position(nextTo selection: CGRect, toolbar: CGRect, in screen: CGRect) {
        let gap = Design.Space.s
        let area = screen.insetBy(dx: gap, dy: gap)
        let width = min(320, max(1, area.width))
        let text = textView?.string ?? ""
        let noteHeight = (text as NSString).boundingRect(
            with: CGSize(width: max(1, width - Design.Space.l * 2 - 16), height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
        ).height
        let height = min(ceil(noteHeight) + 54, min(260, area.height * 0.46))
        let x = min(max(selection.maxX - width, area.minX), area.maxX - width)
        let y = min(max(selection.maxY - height, area.minY), area.maxY - height)
        let candidates = [
            CGPoint(x: selection.maxX + gap, y: y),
            CGPoint(x: selection.minX - gap - width, y: y),
            CGPoint(x: x, y: min(selection.minY, toolbar.minY) - gap - height),
            CGPoint(x: x, y: max(selection.maxY, toolbar.maxY) + gap)
        ]
        let size = CGSize(width: width, height: max(1, height))
        let frame = candidates.lazy.map { CGRect(origin: $0, size: size) }
            .first { area.contains($0) && !$0.intersects(toolbar) }
            ?? CGRect(x: area.minX, y: toolbar.minY >= area.midY ? area.minY : area.maxY - size.height,
                      width: width, height: size.height)
        if self.frame != frame { setFrame(frame, display: true) }
    }
}
