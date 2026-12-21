import AppKit
import AVFoundation
import ImageIO

/// A large view of one shelf entry, shown beside the shelf. It never takes the keyboard, so the shelf keeps handling keys.
@MainActor
final class ScreenshotShelfPreview: NSPanel {
    typealias Token = Design.ScreenshotShelf.Preview

    private(set) var entryID: UUID?
    var onClick: () -> Void = {}
    private let surface = ScreenshotToolbarSurface(cornerRadius: Token.radius)
    private let picture = NSImageView()
    private let player = ScreenshotShelfPreviewPlayer()
    private var loading: Task<Void, Never>?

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
        for view in [picture, player] as [NSView] {
            view.wantsLayer = true
            view.layer?.cornerRadius = Token.radius - Token.inset
            view.layer?.masksToBounds = true
            surface.addSubview(view)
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
    func show(_ entry: ScreenshotShelfStore.Entry, thumbnail: NSImage?, label: String, in area: CGRect, scale: CGFloat) {
        loading?.cancel()
        entryID = entry.id
        player.stop()
        // A recording's size is in pixels.
        let size = entry.isRecording ? CGSize(width: entry.size.width / scale, height: entry.size.height / scale) : entry.size
        let frame = Self.frame(for: size, in: area)
        let appears = !isVisible
        setFrame(frame, display: true)
        let inner = CGRect(origin: .zero, size: frame.size).insetBy(dx: Token.inset, dy: Token.inset)
        picture.frame = inner
        player.frame = inner
        picture.image = thumbnail
        picture.setAccessibilityLabel(label)
        player.isHidden = true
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
        case .screenshot:
            let file = entry.file
            loading = Task { [weak self] in
                guard let image = await Self.decode(file, longestSide: Int(pixels.rounded(.up))),
                      let self, !Task.isCancelled, self.entryID == entry.id else { return }
                self.picture.image = NSImage(cgImage: image, size: self.picture.bounds.size)
            }
        }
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
        picture.image = nil
        orderOut(nil)
    }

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
