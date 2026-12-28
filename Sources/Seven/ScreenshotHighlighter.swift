import AppKit

/// Returns normalized text line bounds within the image; used only by the screenshot highlighter without affecting translation OCR.
protocol ScreenshotTextLineRecognizing {
    func lines(in image: CGImage) async throws -> [CGRect]
}

struct ScreenshotTextLineRecognizer: ScreenshotTextLineRecognizing {
    var worker: any OCRPerforming = OCRWorkerClient.shared

    func lines(in image: CGImage) async throws -> [CGRect] {
        try await worker.lineBounds(in: image, OCRTextRequest())
    }
}

enum ScreenshotHighlighter {
    static func line(at point: CGPoint, in lines: [CGRect], size: CGSize) -> CGRect? {
        lines.map { CGRect(x: $0.minX * size.width, y: $0.minY * size.height,
                           width: $0.width * size.width, height: $0.height * size.height) }
            .filter { $0.insetBy(dx: -Design.ScreenshotEditor.highlighterTextPadding, dy: -Design.ScreenshotEditor.highlighterTextPadding).contains(point) }
            .min { $0.height < $1.height }
    }
    @MainActor static func cursor(height: CGFloat, palette: ThemePalette = .system) -> NSCursor {
        let width = Design.ScreenshotEditor.highlighterCursorWidth
        let height = max(height, Design.ScreenshotEditor.highlighterCursorMinimumHeight)
        let white = Design.ScreenshotEditor.highlighterCursorWhiteWidth
        let black = Design.ScreenshotEditor.highlighterCursorBlackWidth
        let radius = Design.ScreenshotEditor.highlighterRadius
        let image = NSImage(size: CGSize(width: width, height: height), flipped: false) { rect in
            let outer = NSBezierPath(roundedRect: rect.insetBy(dx: white / 2, dy: white / 2), xRadius: radius, yRadius: radius)
            palette.highlighterCursorOuter.setStroke()
            outer.lineWidth = white; outer.stroke()
            let inset = white + black / 2
            let inner = NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), xRadius: max(0, radius - inset + white / 2), yRadius: max(0, radius - inset + white / 2))
            palette.highlighterCursorInner.setStroke()
            inner.lineWidth = black; inner.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: width / 2, y: height / 2))
    }
}
