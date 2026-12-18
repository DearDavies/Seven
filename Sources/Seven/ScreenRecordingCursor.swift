import AppKit

/// Only accepted clicks start a press. Polling the button mask also catches releases
/// outside the region or in another app's tracking loop.
struct ScreenRecordingCursorPress {
    private var buttons = 0
    private var pressedAt: TimeInterval?
    private var releasedAt: TimeInterval?
    private var initialScale: CGFloat = 1

    mutating func press(right: Bool, at now: TimeInterval) {
        if buttons == 0 {
            initialScale = scale(at: now)
            pressedAt = now
            releasedAt = nil
        }
        buttons |= right ? 2 : 1
    }

    mutating func sample(pressedButtons: Int, at now: TimeInterval) -> CGFloat {
        buttons &= pressedButtons
        if buttons == 0, releasedAt == nil, let pressedAt {
            releasedAt = max(now, pressedAt + Design.ScreenRecording.cursorMinimumPress)
        }
        return scale(at: now)
    }

    private func scale(at now: TimeInterval) -> CGFloat {
        guard let pressedAt else { return 1 }
        let down = Design.ScreenRecording.cursorPressedScale
        let peak = Design.ScreenRecording.cursorReboundScale
        guard let releasedAt, now >= releasedAt else {
            let t = min(1, max(0, now - pressedAt) / Design.ScreenRecording.cursorPressDuration)
            return down + (initialScale - down) * (1 - t) * (1 - t)
        }
        let t = (now - releasedAt) / Design.ScreenRecording.cursorReleaseDuration
        if t >= 1 { return 1 }
        // Ease out through the peak, then settle back to the system size.
        let progress = 1 - (1 - t) * (1 - t)
        return progress < 0.5 ? down + (peak - down) * progress * 2 : 1 + (peak - 1) * (1 - progress) * 2
    }
}

/// An immutable cursor sample for the encoder. The desktop already has its own cursor.
struct ScreenRecordingCursorFrame: Sendable {
    let image: CGImage
    let normalizedPoint: CGPoint
    let size: CGSize
    let hotSpot: CGPoint
    let zoom: CGFloat

    func rect(in canvas: CGRect, scale: CGFloat) -> CGRect {
        let factor = scale * zoom
        // NSCursor measures its hot spot from the top left. The video canvas starts at the bottom left.
        return CGRect(
            x: canvas.minX + normalizedPoint.x * canvas.width - hotSpot.x * factor,
            y: canvas.minY + normalizedPoint.y * canvas.height - (size.height - hotSpot.y) * factor,
            width: size.width * factor, height: size.height * factor
        )
    }

    func matches(_ other: Self) -> Bool {
        guard normalizedPoint == other.normalizedPoint, size == other.size,
              hotSpot == other.hotSpot, zoom == other.zoom else { return false }
        // currentSystem can vend a fresh image on every read, even on an idle desktop.
        if image === other.image { return true }
        guard image.width == other.image.width, image.height == other.image.height,
              let lhs = image.dataProvider?.data, let rhs = other.image.dataProvider?.data else { return false }
        return CFEqual(lhs, rhs)
    }
}

@MainActor
final class ScreenRecordingCursorSampler {
    private let region: CGRect
    private let compositor: ScreenRecordingOverlayCompositor
    private let interval: TimeInterval
    private var timer: Timer?
    private var press = ScreenRecordingCursorPress()
    private var previous: ScreenRecordingCursorFrame?

    init?(region: CGRect, fps: Int32, compositor: ScreenRecordingOverlayCompositor) {
        guard !region.isEmpty, Self.systemImage() != nil else { return nil }
        self.region = region
        self.compositor = compositor
        interval = 1 / Double(max(30, fps))
    }

    func mouseDown(right: Bool) {
        press.press(right: right, at: ProcessInfo.processInfo.systemUptime)
    }

    func start() {
        guard timer == nil else { return }
        sample()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.sample()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        press = ScreenRecordingCursorPress()
    }

    private static func systemImage() -> (CGImage, CGSize, CGPoint)? {
        guard let cursor = NSCursor.currentSystem else { return nil }
        let image = cursor.image
        guard image.size.width > 0, image.size.height > 0,
              let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: AffineTransform(scale: 2)]) else { return nil }
        return (pixels, image.size, cursor.hotSpot)
    }

    private func sample() {
        let zoom = press.sample(pressedButtons: NSEvent.pressedMouseButtons, at: ProcessInfo.processInfo.systemUptime)
        let point = NSEvent.mouseLocation
        guard region.contains(point), let (image, size, hotSpot) = Self.systemImage() else {
            if previous != nil {
                previous = nil
                compositor.setRecordingCursor(nil)
            }
            return
        }
        let normalized = CGPoint(x: (point.x - region.minX) / region.width, y: (point.y - region.minY) / region.height)
        let frame = ScreenRecordingCursorFrame(image: image, normalizedPoint: normalized, size: size, hotSpot: hotSpot, zoom: zoom)
        if let previous, frame.matches(previous) { return }
        previous = frame
        compositor.setRecordingCursor(frame)
    }
}
