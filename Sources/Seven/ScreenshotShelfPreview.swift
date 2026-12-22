import AppKit
import AVFoundation
import ImageIO
import Quartz

/// A large view of one shelf entry, shown beside the shelf. It never takes the keyboard, so the shelf keeps handling keys.
@MainActor
final class ScreenshotShelfPreview: NSPanel {
    typealias Token = Design.ScreenshotShelf.Preview

    private(set) var entryID: UUID?
    var onClick: () -> Void = {}
    private let surface = ScreenshotToolbarSurface(cornerRadius: Token.radius)
    private let picture = NSImageView()
    private let player = ScreenshotShelfPreviewPlayer()
    private let page = ScreenshotShelfPreviewPage()
    /// The system's own view of a copied file, with a full player for a video.
    private let quickLook = QLPreviewView(frame: .zero, style: .normal)
    private var loading: Task<Void, Never>?
    /// Where the current entry is shown, kept so a copied file can take its own size once read.
    private var shownArea = CGRect.zero
    private var shownScale: CGFloat = 1

    init(level: NSWindow.Level, behavior: NSWindow.CollectionBehavior) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        self.level = level
        collectionBehavior = behavior
        contentView = surface
        ThemeManager.shared.register(surface)
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.animates = true
        for view in [picture, player, page] as [NSView] {
            view.wantsLayer = true
            view.layer?.cornerRadius = Token.radius - Token.inset
            view.layer?.masksToBounds = true
            surface.addSubview(view)
        }
        page.text.onClick = { [weak self] in self?.onClick() }
        if let quickLook {
            quickLook.shouldCloseWithWindow = false
            quickLook.isHidden = true
            quickLook.wantsLayer = true
            quickLook.layer?.cornerRadius = Token.radius - Token.inset
            quickLook.layer?.masksToBounds = true
            surface.addSubview(quickLook)
        }
    }

    override var canBecomeKey: Bool { false }

    /// The window for a picture of `size` points: whole and centered in `area`, reduced to fit but never enlarged.
    static func frame(for size: CGSize, in area: CGRect) -> CGRect {
        let room = CGSize(width: max(1, area.width - 2 * Token.inset), height: max(1, area.height - 2 * Token.inset))
        let scale = min(room.width / max(1, size.width), room.height / max(1, size.height), 1)
        let width = max(Token.minimumSide, (size.width * scale).rounded()) + 2 * Token.inset
        let height = max(Token.minimumSide, (size.height * scale).rounded()) + 2 * Token.inset
        return CGRect(x: (area.midX - width / 2).rounded(), y: (area.midY - height / 2).rounded(), width: width, height: height)
    }

    /// Shows the cached thumbnail at once and the full picture as soon as it is decoded; recordings play silently.
    func show(_ entry: ScreenshotShelfStore.Entry, text: String? = nil, thumbnail: NSImage?, label: String, in area: CGRect, scale: CGFloat) {
        loading?.cancel()
        entryID = entry.id
        player.stop()
        shownArea = area
        shownScale = scale
        // One copied file still where it was shows in the system's view; several, or a moved one, show the card's picture.
        let file = entry.fileLook == .several ? nil : entry.files.first.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        // A recording's size is in pixels; a copied video or picture takes its own size once read.
        let size = entry.isText ? ScreenshotShelfPreviewPage.size(for: text ?? "", in: area)
            : file != nil && entry.fileLook?.isMedia == false ? Token.documentSize
            : entry.fileLook != nil ? Token.fileSize
            : entry.isRecording ? CGSize(width: entry.size.width / scale, height: entry.size.height / scale) : entry.size
        let appears = !isVisible
        let inner = place(size)
        picture.image = thumbnail
        picture.setAccessibilityLabel(label)
        player.isHidden = true
        page.isHidden = !entry.isText
        picture.isHidden = entry.isText || file != nil
        quickLook?.isHidden = file == nil
        quickLook?.previewItem = file as NSURL?
        if entry.isText {
            page.show(text ?? "")
            page.text.setAccessibilityLabel(label)
        }
        if let file, case .video = entry.fileLook { fit(entry.id, to: file, video: true) }
        if let file, entry.fileLook == .image { fit(entry.id, to: file, video: false) }
        load(entry, pixels: max(inner.width, inner.height) * scale)
        if appears {
            alphaValue = 0
            orderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Design.Motion.reduced ? 0 : Design.Motion.fast
                animator().alphaValue = 1
            }
        }
        invalidateShadow()
    }

    private func load(_ entry: ScreenshotShelfStore.Entry, pixels: CGFloat) {
        switch entry.kind {
        case .recording(.mp4, _):
            player.play(entry.file)
            player.isHidden = false
        case .recording(.gif, _):
            if let animation = NSImage(contentsOf: entry.file) { picture.image = animation }
        case .text, .link, .file: break
        case .screenshot, .picture:
            let file = entry.file
            loading = Task { [weak self] in
                guard let image = await Self.decode(file, longestSide: Int(pixels.rounded(.up))),
                      let self, !Task.isCancelled, self.entryID == entry.id else { return }
                self.picture.image = NSImage(cgImage: image, size: self.picture.bounds.size)
            }
        }
    }

    /// A copied video or picture's size is only known once it is read, so the window opens at a fixed size and then
    /// takes the file's own, in points.
    private func fit(_ id: UUID, to file: URL, video: Bool) {
        loading = Task { [weak self] in
            guard let pixels = await Self.pixelSize(of: file, video: video),
                  let self, !Task.isCancelled, self.entryID == id else { return }
            self.place(CGSize(width: pixels.width / self.shownScale, height: pixels.height / self.shownScale))
            self.invalidateShadow()
        }
    }

    /// Sizes the window for content of `size` points in the current area and lays the content out; returns its frame.
    @discardableResult
    private func place(_ size: CGSize) -> CGRect {
        setFrame(Self.frame(for: size, in: shownArea), display: true)
        let inner = CGRect(origin: .zero, size: frame.size).insetBy(dx: Token.inset, dy: Token.inset)
        for view in [picture, player, page, quickLook].compactMap({ $0 }) as [NSView] { view.frame = inner }
        return inner
    }

    nonisolated private static func pixelSize(of file: URL, video: Bool) async -> CGSize? {
        if video {
            guard let track = try? await AVURLAsset(url: file).loadTracks(withMediaType: .video).first,
                  let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
            let turned = natural.applying(transform)
            return CGSize(width: abs(turned.width), height: abs(turned.height))
        }
        return await Task.detached {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
                  let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
            let turned = (properties[kCGImagePropertyOrientation] as? Int).map { $0 >= 5 } ?? false
            return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        }.value
    }

    /// Decodes no more pixels than are shown, off the main actor, so a long screenshot does not fill memory.
    nonisolated private static func decode(_ file: URL, longestSide: Int) async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: longestSide,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }.value
    }

    func hide() {
        loading?.cancel()
        loading = nil
        entryID = nil
        player.stop()
        // Letting go of the file stops a video that is playing.
        quickLook?.previewItem = nil
        quickLook?.isHidden = true
        picture.image = nil
        page.show("")
        orderOut(nil)
    }

    /// A click on the system's view is for its player; anywhere else closes the preview.
    override func mouseDown(with event: NSEvent) {
        if let quickLook, !quickLook.isHidden, quickLook.frame.contains(surface.convert(event.locationInWindow, from: nil)) { return }
        onClick()
    }
}

/// The whole of a copied text on white paper, scrolling when it is long.
@MainActor
private final class ScreenshotShelfPreviewPage: NSScrollView {
    typealias Token = Design.ScreenshotShelf.Paper
    /// Measuring stops here; a text this long fills the screen anyway.
    private static let measuredLength = 6_000
    let text = ScreenshotShelfPreviewText()

    init() {
        super.init(frame: .zero)
        drawsBackground = true
        backgroundColor = Token.color
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        text.isEditable = false
        text.isSelectable = false
        text.drawsBackground = false
        text.textContainerInset = Token.previewInset
        text.isVerticallyResizable = true
        text.autoresizingMask = .width
        text.font = Token.previewFont
        text.textColor = Token.ink
        documentView = text
    }

    required init?(coder: NSCoder) { nil }

    static func size(for text: String, in area: CGRect) -> CGSize {
        let width = min(Token.previewWidth, area.width)
        // The text container keeps its own padding at both ends of a line.
        let line = width - 2 * Token.previewInset.width - 2 * NSTextContainer().lineFragmentPadding
        let bounds = NSAttributedString(string: String(text.prefix(measuredLength)), attributes: [.font: Token.previewFont])
            .boundingRect(with: CGSize(width: line, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let height = max(Token.previewMinimumHeight, ceil(bounds.height) + 2 * Token.previewInset.height + 1)
        // Too long to fit, it scrolls rather than shrinks.
        return CGSize(width: width, height: min(height, area.height - 2 * Design.ScreenshotShelf.Preview.inset))
    }

    func show(_ content: String) {
        text.string = content
        text.scrollToBeginningOfDocument(nil)
    }
}

@MainActor
private final class ScreenshotShelfPreviewText: NSTextView {
    var onClick: () -> Void = {}
    override func mouseDown(with event: NSEvent) { onClick() }
}

/// Plays a recording over and over without sound.
@MainActor
private final class ScreenshotShelfPreviewPlayer: NSView {
    private let output = AVPlayerLayer()
    private var looper: AVPlayerLooper?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(output)
        output.videoGravity = .resizeAspect
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        output.frame = bounds
        CATransaction.commit()
    }

    func play(_ file: URL) {
        let player = AVQueuePlayer()
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
        output.player = player
        player.play()
    }

    func stop() {
        output.player?.pause()
        output.player = nil
        looper?.disableLooping()
        looper = nil
    }
}
