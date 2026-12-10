import AppKit

/// Centered long-image editing and in-place pin editing share the overlay/annotation canvas, separating UI placement, zoom, and export pixels.
struct ScreenshotCenteredEditorContext {
    let screenFrame: CGRect
    let background: CGImage?
    var placement: CGRect? = nil
    func displayedSize(for image: NSImage) -> CGSize {
        if let placement { return placement.size }
        let inset = Design.ScreenshotScroll.editorInset
        let available = CGSize(width: max(1, screenFrame.width-inset*2), height: max(1, screenFrame.height-inset*2))
        let factor = min(1, available.width/max(1,image.size.width), available.height/max(1,image.size.height))
        return CGSize(width: image.size.width*factor, height: image.size.height*factor)
    }
}

@MainActor final class ScreenshotCenteredEditorOverlay: NSView {
    private(set) var selection: CGRect
    private let viewport: NSScrollView?
    private let available: CGSize
    init(context: ScreenshotCenteredEditorContext, canvas: ScreenshotEditorCanvas) {
        let inset = Design.ScreenshotScroll.editorInset
        available = CGSize(width: max(1, context.screenFrame.width - inset * 2),
                           height: max(1, context.screenFrame.height - inset * 2))
        let scroll = canvas.image.screenshotBands != nil && context.placement == nil ? NSScrollView() : nil
        viewport = scroll
        selection = context.placement.map { $0.offsetBy(dx: -context.screenFrame.minX, dy: -context.screenFrame.minY) } ?? .zero
        background = context.background.map { NSImage(cgImage: $0, size: context.screenFrame.size) }
        super.init(frame: CGRect(origin: .zero, size: context.screenFrame.size))
        if let scroll {
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            OverlayScrollerPolicy.configure(scroll)
            scroll.documentView = canvas
            addSubview(scroll)
            resizeTiledViewport(for: canvas)
        } else {
            let logicalSize = canvas.bounds.size
            if context.placement == nil { selection = centered(logicalSize) }
            canvas.frame = selection
            if context.placement != nil { canvas.setBoundsSize(logicalSize) }
            addSubview(canvas)
        }
    }

    private func resizeTiledViewport(for canvas: ScreenshotEditorCanvas) {
        guard let viewport else { return }
        let logical = canvas.image.size
        let scale = min(1, available.width / max(1, logical.width))
        let visible = CGSize(width: logical.width * scale, height: min(available.height, logical.height * scale))
        selection = centered(visible)
        viewport.frame = selection
        canvas.frame = CGRect(origin: .zero, size: CGSize(width: visible.width, height: logical.height * scale))
        canvas.setBoundsSize(logical)
        let clip = viewport.contentView
        let top = canvas.isFlipped ? 0 : max(0, canvas.frame.height - clip.bounds.height)
        clip.scroll(to: CGPoint(x: 0, y: top))
        viewport.reflectScrolledClipView(clip)
    }

    private func centered(_ size: CGSize) -> CGRect {
        CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
               width: size.width, height: size.height)
    }

    private var background: NSImage?
    required init?(coder: NSCoder) { nil }
    func releaseFrame() {
        background = nil
        layer?.contents = nil
    }
    override func draw(_ dirtyRect: NSRect) {
        background?.draw(in: bounds)
        Design.ScreenshotCapture.maskFill.setFill()
        bounds.fill()
    }
}
