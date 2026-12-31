import AppKit

enum ScreenshotShadowKind {case screenshot,pin}
struct ScreenshotShadowStyle {
    var enabled:Bool
    var opacity:Double
    var rgb:Int
    var effective:Bool {enabled && opacity>0}
    var inset:CGFloat {effective ? Design.ScreenshotShadow.inset:0}
    var color:NSColor {Design.ScreenshotShadow.color(rgb:rgb,alpha:opacity)}
    var native:NSShadow? {
        guard effective else{return nil}
        let value=NSShadow();value.shadowColor=color;value.shadowBlurRadius=Design.ScreenshotShadow.blur;value.shadowOffset=Design.ScreenshotShadow.offset;return value
    }
}
final class ScreenshotShadowPreferences {
    static let captureEnabled="screenshotShadow.enabled.v1",captureOpacity="screenshotShadow.opacity.v1",captureColor="screenshotShadow.color.v1"
    static let pinEnabled="pinShadow.enabled.v1",pinOpacity="pinShadow.opacity.v1",pinColor="pinShadow.color.v1"
    private let defaults:UserDefaults?
    init(defaults:UserDefaults? = nil){self.defaults=defaults}
    func style(_ kind:ScreenshotShadowKind)->ScreenshotShadowStyle {
        let pin=kind == .pin
        return ScreenshotShadowStyle(enabled:defaults?.object(forKey:pin ? Self.pinEnabled:Self.captureEnabled) as? Bool ?? pin,
            opacity:min(1,max(0,defaults?.object(forKey:pin ? Self.pinOpacity:Self.captureOpacity) as? Double ?? Design.ScreenshotShadow.defaultOpacity)),
            rgb:Self.rgb(defaults?.string(forKey:pin ? Self.pinColor:Self.captureColor) ?? "000000"))
    }
    static func rgb(_ hex:String)->Int {Int(hex.trimmingCharacters(in:CharacterSet(charactersIn:"#")),radix:16) ?? 0}
    static func hex(_ color:NSColor)->String {
        guard let color=color.usingColorSpace(.sRGB) else{return "000000"}
        return String(format:"%02X%02X%02X",Int((min(1,max(0,color.redComponent))*255).rounded()),Int((min(1,max(0,color.greenComponent))*255).rounded()),Int((min(1,max(0,color.blueComponent))*255).rounded()))
    }
}

@MainActor enum ScreenshotShadowRendering {
    /// Draws the shadow strictly outside the rounded body without altering the pinned image's opacity.
    static func draw(_ image:NSImage,in rect:CGRect,bounds:CGRect,radius:CGFloat,style:ScreenshotShadowStyle) {
        guard style.effective else{return}
        NSGraphicsContext.saveGraphicsState();defer{NSGraphicsContext.restoreGraphicsState()}
        // Generate the shadow from the image's alpha silhouette and then clear the body; do not clip to the outer rectangle,
        // otherwise shadow inside the transparent rounded corners gets cut off and looks detached from the image.
        let silhouette=NSImage(size:rect.size,flipped:false) { target in
            NSGraphicsContext.saveGraphicsState();defer{NSGraphicsContext.restoreGraphicsState()}
            if radius>0 {NSBezierPath(roundedRect:target,xRadius:radius,yRadius:radius).addClip()}
            image.draw(in:target,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high])
            return true
        }
        guard let context=NSGraphicsContext.current?.cgContext else{return}
        context.beginTransparencyLayer(auxiliaryInfo:nil)
        style.native?.set()
        silhouette.draw(in:rect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        context.setShadow(offset:.zero,blur:0,color:nil)
        silhouette.draw(in:rect,from:.zero,operation:.destinationOut,fraction:1,respectFlipped:true,hints:nil)
        context.endTransparencyLayer()
    }
    /// Draws the shadow around a solid rectangular pin body whose transparent image pixels show a checkerboard backing.
    static func drawRect(_ rect: CGRect, style: ScreenshotShadowStyle) {
        guard style.effective, !rect.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        style.native?.set()
        Design.ScreenshotPin.checkerboardLight.setFill()
        rect.fill()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.setBlendMode(.clear)
        context.fill(rect)
        context.endTransparencyLayer()
    }
    /// Export adds outer shadow padding while keeping opaque pixels unchanged; not used for copy/save of floating pins.
    static func image(_ source:NSImage,style:ScreenshotShadowStyle)->NSImage {
        guard style.effective, source.size.width > 0, source.size.height > 0 else { return source }
        if let bands = source.screenshotBands { return bandImage(bands, style: style).makeImage() }
        guard let original = ScreenshotSaving.cgImage(source) else { return source }
        let sx=CGFloat(original.width)/source.size.width,sy=CGFloat(original.height)/source.size.height
        let px=Int(ceil(style.inset*sx)),py=Int(ceil(style.inset*sy)),width=original.width+px*2,height=original.height+py*2
        guard let context=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:ScreenshotColorSpace.output(for:original),bitmapInfo: .init(alpha: .premultipliedLast)) else{return source}
        let rect=CGRect(x:px,y:py,width:original.width,height:original.height)
        // Normal source-over with CoreGraphics shadow preserves opaque body pixels verbatim while keeping
        // the shadow intact inside transparent rounded corners instead of clipping it to a rectangle.
        context.saveGState();context.setShadow(offset:CGSize(width:Design.ScreenshotShadow.offset.width*sx,height:Design.ScreenshotShadow.offset.height*sy),blur:Design.ScreenshotShadow.blur*max(sx,sy),color:style.color.cgColor)
        context.draw(original,in:rect);context.restoreGState()
        guard let output=context.makeImage() else{return source}
        let rep=NSBitmapImageRep(cgImage:output),size=CGSize(width:CGFloat(width)/sx,height:CGFloat(height)/sy)
        rep.size=size;let image=NSImage(size:size);image.addRepresentation(rep);return image
    }

    private static func bandImage(_ original: ScreenshotBandImage, style: ScreenshotShadowStyle) -> ScreenshotBandImage {
        let sx = CGFloat(original.width) / original.size.width, sy = CGFloat(original.height) / original.size.height
        let px = Int(ceil(style.inset * sx)), py = Int(ceil(style.inset * sy))
        let width = original.width + 2 * px, height = original.height + 2 * py
        let offset = CGSize(width: Design.ScreenshotShadow.offset.width * sx, height: Design.ScreenshotShadow.offset.height * sy)
        let blur = Design.ScreenshotShadow.blur * max(sx, sy)
        let bleed = Int(ceil(blur * 4 + abs(offset.height)))
        let shadowColor = style.color.cgColor
        return ScreenshotBandImage(width: width, height: height, size: CGSize(width: CGFloat(width) / sx, height: CGFloat(height) / sy),
                                   colorSpace: original.colorSpace, drawMargin: original.drawMargin,
                                   rendersOffMainActor: original.rendersOffMainActor) { context in
            let visible = context.boundingBoxOfClipPath
            let top = max(0, original.height + py - Int(ceil(visible.maxY)) - bleed)
            let end = min(original.height, original.height + py - Int(floor(visible.minY)) + bleed)
            guard top < end, let bitmap = original.bitmap(rows: top..<end)?.makeImage() else { return }
            let rect = CGRect(x: px, y: py + original.height - end, width: original.width, height: end - top)
            context.saveGState()
            context.setShadow(offset: offset, blur: blur, color: shadowColor)
            context.draw(bitmap, in: rect)
            context.restoreGState()
        }
    }

}

/// Standalone click-through shadow window that renders only the shadow while the original pin window displays the body.
final class ScreenshotPinShadowView:NSView {
    var image:NSImage?
    var imageRect=CGRect.zero
    var radius:CGFloat=0
    var fillsBody = false
    var style=ScreenshotShadowStyle(enabled:false,opacity:0,rgb:0)
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override func draw(_ dirtyRect:NSRect) {
        ThemePalette.clear.setFill();dirtyRect.fill(using:.copy)
        if fillsBody {
            ScreenshotShadowRendering.drawRect(imageRect, style: style)
        } else if let image {
            ScreenshotShadowRendering.draw(image,in:imageRect,bounds:bounds,radius:radius,style:style)
        }
    }
}
