import AppKit
import Carbon.HIToolbox
import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import os

enum ScreenRecordingAnnotationTool: String, CaseIterable, Identifiable, Sendable {
    case laser
    case pen
    case arrow
    case rectangle

    var id: Self { self }

    var symbol: String {
        switch self {
        case .laser: "wand.and.stars"
        case .pen: "scribble.variable"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        }
    }

    var title: String {
        switch self {
        case .laser: L10n.text("screenRecording.tool.laser")
        case .pen: L10n.text("screenRecording.tool.pen")
        case .arrow: L10n.text("screenRecording.tool.arrow")
        case .rectangle: L10n.text("screenRecording.tool.rectangle")
        }
    }
}

enum ScreenRecordingAnnotationColor: String, CaseIterable, Identifiable, Sendable {
    case red
    case yellow
    case blue
    case green

    var id: Self { self }

    var nsColor: NSColor {
        switch self {
        case .red: Design.ScreenRecording.annotationRed
        case .yellow: Design.ScreenRecording.annotationYellow
        case .blue: Design.ScreenRecording.annotationBlue
        case .green: Design.ScreenRecording.annotationGreen
        }
    }

    var cgColor: CGColor { nsColor.cgColor }
}

/// Formats keyboard events for the on-screen shortcut HUD while strictly rejecting plain text input (password-safe).
enum ScreenRecordingKeystrokeFormatter {
    static func format(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, charactersIgnoringModifiers: String?) -> String? {
        let relevant = modifiers.intersection([.command, .control, .option, .shift])
        let hasCommandLike = !relevant.intersection([.command, .control, .option]).isEmpty
        let special = specialKeyLabel(for: keyCode)

        // Never display plain typing or Shift-only text so passwords and typed content cannot leak into recordings.
        guard hasCommandLike || special != nil else { return nil }

        let keyPart: String
        if let special {
            keyPart = special
        } else if keyCode == UInt16(kVK_Space) {
            keyPart = "Space"
        } else if let chars = charactersIgnoringModifiers, !chars.isEmpty {
            let trimmed = chars.trimmingCharacters(in: .controlCharacters)
            guard !trimmed.isEmpty else { return nil }
            keyPart = trimmed.uppercased()
        } else {
            return nil
        }

        var prefix = ""
        if relevant.contains(.control) { prefix += "⌃" }
        if relevant.contains(.option) { prefix += "⌥" }
        if relevant.contains(.shift) { prefix += "⇧" }
        if relevant.contains(.command) { prefix += "⌘" }
        return prefix + keyPart
    }

    private static func specialKeyLabel(for keyCode: UInt16) -> String? {
        switch Int(keyCode) {
        case kVK_Escape: "Esc"
        case kVK_Return, kVK_ANSI_KeypadEnter: "↩"
        case kVK_Tab: "⇥"
        case kVK_Delete: "⌫"
        case kVK_ForwardDelete: "⌦"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_UpArrow: "↑"
        case kVK_DownArrow: "↓"
        case kVK_Home: "↖"
        case kVK_End: "↘"
        case kVK_PageUp: "⇞"
        case kVK_PageDown: "⇟"
        case kVK_F1: "F1"
        case kVK_F2: "F2"
        case kVK_F3: "F3"
        case kVK_F4: "F4"
        case kVK_F5: "F5"
        case kVK_F6: "F6"
        case kVK_F7: "F7"
        case kVK_F8: "F8"
        case kVK_F9: "F9"
        case kVK_F10: "F10"
        case kVK_F11: "F11"
        case kVK_F12: "F12"
        default: nil
        }
    }
}

/// Thread-safe state and CoreGraphics renderer for live annotations, auto-fading laser, click ripples, and keystroke pills.
/// All positions are normalized in [0, 1] with bottom-left origin (matching AppKit and CoreGraphics).
final class ScreenRecordingOverlayCompositor: @unchecked Sendable {
    struct Stroke: Sendable {
        let tool: ScreenRecordingAnnotationTool
        let color: ScreenRecordingAnnotationColor
        var points: [CGPoint]
        var committedAt: TimeInterval?

        func opacity(at now: TimeInterval) -> CGFloat {
            guard tool == .laser, let committedAt else { return 1 }
            let elapsed = now - committedAt
            let hold = Design.ScreenRecording.laserHoldSeconds
            let fade = Design.ScreenRecording.laserFadeSeconds
            if elapsed <= hold { return 1 }
            if elapsed >= hold + fade { return 0 }
            let t = (elapsed - hold) / fade
            // Smoothstep fade out.
            let eased = t * t * (3 - 2 * t)
            return CGFloat(max(0, 1 - eased))
        }
    }

    struct Ripple: Sendable {
        let normalizedPoint: CGPoint
        let isRightClick: Bool
        let createdAt: TimeInterval

        func progress(at now: TimeInterval) -> CGFloat? {
            let elapsed = now - createdAt
            let life = Design.ScreenRecording.clickRippleLifetime
            guard elapsed >= 0, elapsed <= life else { return nil }
            return CGFloat(elapsed / life)
        }
    }

    struct KeystrokePill: Sendable {
        let label: String
        let createdAt: TimeInterval

        func opacity(at now: TimeInterval) -> CGFloat? {
            let elapsed = now - createdAt
            let life = Design.ScreenRecording.keystrokeLifetime
            guard elapsed >= 0, elapsed <= life else { return nil }
            let fadeStart = life - 0.3
            if elapsed <= fadeStart { return 1 }
            return CGFloat(max(0, 1 - (elapsed - fadeStart) / 0.3))
        }
    }

    private struct State {
        var committed: [Stroke] = []
        var active: Stroke?
        var ripples: [Ripple] = []
        var keystroke: KeystrokePill?
        var generation: UInt64 = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var currentGeneration: UInt64 {
        lock.withLock { $0.generation }
    }

    func beginStroke(tool: ScreenRecordingAnnotationTool, color: ScreenRecordingAnnotationColor, at normalizedPoint: CGPoint) {
        lock.withLock { state in
            state.active = Stroke(tool: tool, color: color, points: [normalizedPoint], committedAt: nil)
            state.generation &+= 1
        }
    }

    func appendPoint(_ normalizedPoint: CGPoint) {
        lock.withLock { state in
            guard var active = state.active else { return }
            switch active.tool {
            case .laser, .pen:
                if let last = active.points.last, hypot(last.x - normalizedPoint.x, last.y - normalizedPoint.y) < 0.002 {
                    return
                }
                active.points.append(normalizedPoint)
            case .arrow, .rectangle:
                if active.points.count >= 2 {
                    active.points[1] = normalizedPoint
                } else {
                    active.points.append(normalizedPoint)
                }
            }
            state.active = active
            state.generation &+= 1
        }
    }

    func endStroke(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.withLock { state in
            guard var active = state.active else { return }
            active.committedAt = now
            state.committed.append(active)
            state.active = nil
            state.generation &+= 1
        }
    }

    func clearPersistentAnnotations() {
        lock.withLock { state in
            state.committed.removeAll { $0.tool != .laser }
            if state.active?.tool != .laser {
                state.active = nil
            }
            state.generation &+= 1
        }
    }

    func clearAll() {
        lock.withLock { state in
            state.committed.removeAll()
            state.active = nil
            state.ripples.removeAll()
            state.keystroke = nil
            state.generation &+= 1
        }
    }

    func addClickRipple(at normalizedPoint: CGPoint, isRightClick: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.withLock { state in
            state.ripples.append(Ripple(normalizedPoint: normalizedPoint, isRightClick: isRightClick, createdAt: now))
            if state.ripples.count > 12 {
                state.ripples.removeFirst(state.ripples.count - 12)
            }
            state.generation &+= 1
        }
    }

    func showKeystroke(_ label: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.withLock { state in
            state.keystroke = KeystrokePill(label: label, createdAt: now)
            state.generation &+= 1
        }
    }

    func hasVisibleContent(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.withLock { state in
            pruneExpired(&state, at: now)
            return state.active != nil || !state.committed.isEmpty || !state.ripples.isEmpty || state.keystroke != nil
        }
    }

    /// True when time-driven animations (fading laser, active ripple, or keystroke pill) require periodic repaint/replay.
    func hasAnimatedContent(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.withLock { state in
            pruneExpired(&state, at: now)
            if state.active != nil { return true }
            if state.committed.contains(where: { $0.tool == .laser }) { return true }
            if !state.ripples.isEmpty || state.keystroke != nil { return true }
            return false
        }
    }

    /// Draws all live annotations, ripples, and keystroke HUD into `context` for the given `canvasRect` and `scale`.
    /// When `flippedToTopOrigin` is true, coordinates are flipped for top-left-origin CVPixelBuffer contexts.
    func draw(
        in context: CGContext,
        canvasRect: CGRect,
        scale: CGFloat,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        flippedToTopOrigin: Bool = false
    ) {
        let snapshot: (committed: [Stroke], active: Stroke?, ripples: [Ripple], keystroke: KeystrokePill?) = lock.withLock { state in
            pruneExpired(&state, at: now)
            return (state.committed, state.active, state.ripples, state.keystroke)
        }
        guard snapshot.active != nil || !snapshot.committed.isEmpty || !snapshot.ripples.isEmpty || snapshot.keystroke != nil else {
            return
        }

        context.saveGState()
        if flippedToTopOrigin {
            // CoreVideo BGRA buffers have top-left origin in CGContext after flipping; map bottom-left [0,1] into canvasRect.
            context.translateBy(x: 0, y: canvasRect.height)
            context.scaleBy(x: 1, y: -1)
        }

        for ripple in snapshot.ripples {
            guard let progress = ripple.progress(at: now) else { continue }
            drawRipple(ripple, progress: progress, in: context, canvasRect: canvasRect, scale: scale)
        }

        for stroke in snapshot.committed {
            let alpha = stroke.opacity(at: now)
            if alpha > 0.01 {
                drawStroke(stroke, alpha: alpha, in: context, canvasRect: canvasRect, scale: scale)
            }
        }
        if let active = snapshot.active {
            drawStroke(active, alpha: 1, in: context, canvasRect: canvasRect, scale: scale)
        }

        if let pill = snapshot.keystroke, let alpha = pill.opacity(at: now), alpha > 0.01 {
            drawKeystrokePill(pill.label, alpha: alpha, in: context, canvasRect: canvasRect, scale: scale)
        }

        context.restoreGState()
    }

    private func pruneExpired(_ state: inout State, at now: TimeInterval) {
        state.committed.removeAll { $0.opacity(at: now) <= 0.001 }
        state.ripples.removeAll { $0.progress(at: now) == nil }
        if let pill = state.keystroke, pill.opacity(at: now) == nil {
            state.keystroke = nil
        }
    }

    private func point(_ normalized: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + normalized.x * rect.width, y: rect.minY + normalized.y * rect.height)
    }

    private func drawStroke(_ stroke: Stroke, alpha: CGFloat, in context: CGContext, canvasRect: CGRect, scale: CGFloat) {
        guard !stroke.points.isEmpty else { return }
        context.saveGState()
        context.setAlpha(alpha)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        let mapped = stroke.points.map { point($0, in: canvasRect) }
        switch stroke.tool {
        case .laser:
            let baseWidth = Design.ScreenRecording.laserLineWidth * scale
            // Soft outer glow + crisp core for laser pointer feel.
            context.setStrokeColor(stroke.color.nsColor.withAlphaComponent(0.32).cgColor)
            context.setLineWidth(baseWidth * 2.2)
            strokePolyline(mapped, in: context)

            context.setStrokeColor(stroke.color.cgColor)
            context.setLineWidth(baseWidth)
            strokePolyline(mapped, in: context)
        case .pen:
            context.setStrokeColor(stroke.color.cgColor)
            context.setLineWidth(Design.ScreenRecording.annotationLineWidth * scale)
            strokePolyline(mapped, in: context)
        case .arrow:
            guard mapped.count >= 2 else { break }
            let start = mapped[0]
            let end = mapped[1]
            let lineWidth = Design.ScreenRecording.annotationLineWidth * scale
            context.setStrokeColor(stroke.color.cgColor)
            context.setLineWidth(lineWidth)
            context.beginPath()
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()

            let angle = atan2(end.y - start.y, end.x - start.x)
            let headLength = max(12 * scale, lineWidth * 4)
            let spread: CGFloat = .pi / 6
            let leftWing = CGPoint(x: end.x - headLength * cos(angle - spread), y: end.y - headLength * sin(angle - spread))
            let rightWing = CGPoint(x: end.x - headLength * cos(angle + spread), y: end.y - headLength * sin(angle + spread))
            context.beginPath()
            context.move(to: leftWing)
            context.addLine(to: end)
            context.addLine(to: rightWing)
            context.strokePath()
        case .rectangle:
            guard mapped.count >= 2 else { break }
            let start = mapped[0]
            let end = mapped[1]
            let box = CGRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )
            context.setStrokeColor(stroke.color.cgColor)
            context.setLineWidth(Design.ScreenRecording.annotationLineWidth * scale)
            let path = CGPath(roundedRect: box, cornerWidth: 4 * scale, cornerHeight: 4 * scale, transform: nil)
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()
    }

    private func strokePolyline(_ points: [CGPoint], in context: CGContext) {
        guard let first = points.first else { return }
        context.beginPath()
        context.move(to: first)
        if points.count == 1 {
            context.addLine(to: CGPoint(x: first.x + 0.5, y: first.y + 0.5))
        } else {
            for pt in points.dropFirst() {
                context.addLine(to: pt)
            }
        }
        context.strokePath()
    }

    private func drawRipple(_ ripple: Ripple, progress: CGFloat, in context: CGContext, canvasRect: CGRect, scale: CGFloat) {
        let center = point(ripple.normalizedPoint, in: canvasRect)
        let eased = 1 - pow(1 - progress, 3)
        let radius = (5 + (Design.ScreenRecording.clickRippleMaxRadius - 5) * eased) * scale
        let alpha = max(0, 1 - progress)
        let baseColor = ripple.isRightClick ? Design.ScreenRecording.clickRippleRight : Design.ScreenRecording.clickRippleLeft

        context.saveGState()
        context.setAlpha(alpha)
        let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.setFillColor(baseColor.withAlphaComponent(0.18).cgColor)
        context.fillEllipse(in: circle)
        context.setStrokeColor(baseColor.cgColor)
        context.setLineWidth(2.5 * scale)
        context.strokeEllipse(in: circle)
        context.restoreGState()
    }

    private func drawKeystrokePill(_ label: String, alpha: CGFloat, in context: CGContext, canvasRect: CGRect, scale: CGFloat) {
        let fontSize = Design.ScreenRecording.keystrokeFont.pointSize * scale
        let ctFont = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("HelveticaNeue-Medium" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): Design.ScreenRecording.keystrokeText.cgColor
        ]
        let attributed = NSAttributedString(string: label, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let textHeight = ascent + descent

        let padH = Design.ScreenRecording.keystrokeHorizontalPadding * scale
        let padV = Design.ScreenRecording.keystrokeVerticalPadding * scale
        let width = textWidth + padH * 2
        let height = textHeight + padV * 2
        let margin = Design.ScreenRecording.keystrokeBottomMargin * scale
        let pillRect = CGRect(
            x: canvasRect.midX - width / 2,
            y: canvasRect.minY + margin,
            width: width,
            height: height
        )

        context.saveGState()
        context.setAlpha(alpha)
        let radius = Design.ScreenRecording.keystrokeCornerRadius * scale
        let path = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(path)
        context.setFillColor(Design.ScreenRecording.keystrokeFill.cgColor)
        context.fillPath()

        context.addPath(path)
        context.setStrokeColor(Design.ScreenRecording.keystrokeBorder.cgColor)
        context.setLineWidth(1 * scale)
        context.strokePath()

        // Draw with CoreText directly into CGContext so rendering is 100% thread-safe off the main actor.
        context.textMatrix = .identity
        context.textPosition = CGPoint(
            x: pillRect.midX - textWidth / 2,
            y: pillRect.minY + (pillRect.height - textHeight) / 2 + descent
        )
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
