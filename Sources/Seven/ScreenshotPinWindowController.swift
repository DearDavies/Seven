import AppKit
import VisionKit

/// Snaps pinned image frames to physical pixel boundaries and scales resize steps with scroll-wheel magnitude.
enum ScreenshotPinGeometry {
    static func aligned(_ frame:CGRect,scale:CGFloat)->CGRect {
        let scale=max(1,scale)
        return CGRect(x:(frame.minX*scale).rounded()/scale,y:(frame.minY*scale).rounded()/scale,width:max(1,(frame.width*scale).rounded()/scale),height:max(1,(frame.height*scale).rounded()/scale))
    }
    static func nudge(keyCode:UInt16,scale:CGFloat)->CGVector? {
        let step=1/max(1,scale)
        switch keyCode {case 123:return CGVector(dx:-step,dy:0);case 124:return CGVector(dx:step,dy:0);case 125:return CGVector(dx:0,dy:-step);case 126:return CGVector(dx:0,dy:step);default:return nil}
    }
    static func scaleStep(magnitude: Int) -> Int {
        magnitude <= 5 ? 1 : magnitude <= 9 ? 5 : magnitude <= 19 ? 10 : magnitude <= 49 ? 20 : 30
    }
    static func opacityStep(magnitude: Int) -> Int {
        magnitude <= 5 ? 1 : magnitude <= 9 ? 2 : magnitude <= 29 ? 5 : magnitude <= 79 ? 10 : 30
    }
    static let resizeInset = max(Design.ScreenshotPin.drawingInset, Design.ScreenshotEditor.handleSize / 2)

    static func handle(at point: CGPoint, in rect: CGRect) -> FrozenSelectionHandle? {
        // Leave the middle of even a narrow pin available for moving and selecting text.
        let x = min(resizeInset, rect.width / 4), y = min(resizeInset, rect.height / 4)
        let left = point.x <= rect.minX + x, right = point.x >= rect.maxX - x
        if point.y >= rect.maxY - y { return left ? .topLeft : right ? .topRight : .top }
        if point.y <= rect.minY + y { return left ? .bottomLeft : right ? .bottomRight : .bottom }
        return left ? .left : right ? .right : nil
    }

    static func resized(base: CGSize, old: CGRect, mouse: CGPoint, requestedScale: CGFloat,
                        minimumScale: CGFloat) -> CGRect {
        let scale = min(400, max(minimumScale, requestedScale)) / 100
        let size = CGSize(width: base.width * scale, height: base.height * scale)
        return CGRect(x: mouse.x - (mouse.x - old.minX) * size.width / old.width,
                      y: mouse.y - (mouse.y - old.minY) * size.height / old.height,
                      width: size.width, height: size.height)
    }

    struct ResizeDrag {
        let handle: FrozenSelectionHandle
        let frame: CGRect
        let start: CGPoint

        func resized(to point: CGPoint, base: CGSize, minimumScale: CGFloat) -> CGRect {
            // Project the screen-space drag onto the resize axis through the opposite handle.
            let grip = handle.point(in: frame)
            let anchor = CGPoint(x: 2 * frame.midX - grip.x, y: 2 * frame.midY - grip.y)
            let dx = grip.x - anchor.x, dy = grip.y - anchor.y
            let change = ((point.x - start.x) * dx + (point.y - start.y) * dy) / (dx * dx + dy * dy)
            let initial = ScreenshotPinGeometry.scalePercent(frame.size, base: base)
            return ScreenshotPinGeometry.resized(base: base, old: frame, mouse: anchor,
                requestedScale: initial * (1 + change), minimumScale: minimumScale)
        }
    }

    static func minimumScale(initial: CGSize, base: CGSize) -> CGFloat {
        // Tiny images and screen-fitted long captures may start below the normal 60 × 30 pt floor.
        min(scalePercent(initial, base: base), max(60 / base.width, 30 / base.height) * 100)
    }

    static func scalePercent(_ size: CGSize, base: CGSize) -> CGFloat {
        max(size.width, size.height) * 100 / max(base.width, base.height)
    }
}

private extension FrozenSelectionHandle {
    var pinCursor: NSCursor {
        switch self {
        case .left, .right: return ScreenshotEditCursor.horizontal.cursor
        case .top, .bottom: return ScreenshotEditCursor.vertical.cursor
        case .topRight, .bottomLeft: return ScreenshotEditCursor.diagonalUp.cursor
        case .topLeft, .bottomRight: return ScreenshotEditCursor.diagonalDown.cursor
        }
    }
}

/// Preserves the original pinned image; corner radius, opacity, and shadow apply only to the floating display.
@MainActor final class ScreenshotPinWindowController: NSWindowController, NSWindowDelegate {
    let originalImage: NSImage
    private(set) var annotationDocument=ScreenshotEditorDocument()
    private var renderedImage:NSImage
    var currentImage:NSImage {renderedImage}
    private var sharing:ScreenshotSharingSession?
    private var shadowPanel:NSPanel?
    private weak var activeEditor:ScreenshotEditorWindowController?
    private let closeShortcut:HotKeyManager
    private let closeAllShortcut:HotKeyManager
    private let toolbarPreferences:ScreenshotToolbarPreferences
    private let savePreferences:ScreenshotSavePreferences
    private let preferences: ScreenshotPinPreferences
    private var defaultsObserver: NSObjectProtocol?
    private(set) var isClosed = false
    var onAnnotate: ((NSImage) -> Void)?
    var onOCR: ((NSImage) -> Void)?
    var onCloseAll: (() -> Void)?
    init(image: NSImage, placement: CGRect? = nil, preferences: ScreenshotPinPreferences = ScreenshotPinPreferences(defaults: .standard), onAnnotate: ((NSImage) -> Void)? = nil, toolbarPreferences:ScreenshotToolbarPreferences? = nil, savePreferences:ScreenshotSavePreferences? = nil,closeShortcut:HotKeyManager? = nil,closeAllShortcut:HotKeyManager? = nil, imageAnalyzer: (any OCRImageAnalyzing)? = nil, textClipboardWriter: ((String) -> Bool)? = nil) {
        self.preferences = preferences
        self.closeShortcut=closeShortcut ?? ScreenshotPinShortcuts.closeCurrent(defaults:preferences.shortcutDefaults)
        self.closeAllShortcut=closeAllShortcut ?? ScreenshotPinShortcuts.closeAll(defaults:preferences.shortcutDefaults)
        originalImage = image; renderedImage=image; self.onAnnotate = onAnnotate
        self.toolbarPreferences=toolbarPreferences ?? (preferences.usesPersistentStorage ? .shared:ScreenshotToolbarPreferences())
        self.savePreferences=savePreferences ?? ScreenshotSavePreferences(defaults:preferences.usesPersistentStorage ? .standard:nil)
        let window = ScreenshotPinPanel(contentRect: CGRect(origin: .zero, size: image.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = L10n.text("pinnedScreenshot"); window.isReleasedWhenClosed = false
        window.isOpaque = false; window.backgroundColor = ThemePalette.clear
        window.hidesOnDeactivate = false; window.animationBehavior = .none
        window.hasShadow = false; window.level = NSWindow.Level(rawValue: 25)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = false
        // Explicitly include fully transparent pixels in window-server hit testing for the resize margin.
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true
        let view = ScreenshotPinnedImageView(image: image, preferences: preferences, toolbarPreferences:self.toolbarPreferences,closeShortcut:self.closeShortcut,closeAllShortcut:self.closeAllShortcut, analyzer: imageAnalyzer, textClipboardWriter: textClipboardWriter)
        view.autoresizingMask = [.width, .height]; window.contentView = view
        super.init(window: window); window.delegate = self
        if let defaults = preferences.shortcutDefaults {
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: defaults,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshTextSelectionPreference() }
            }
        }
        view.onAnnotate = { [weak self] in guard let self,!self.isClosed else{return};self.onAnnotate?(self.currentImage) }; window.onAnnotate = view.onAnnotate
        window.onKey = { [weak self] in self?.handleKey($0) ?? false }
        view.onShare = { [weak self,weak view] in
            guard let self,let view else{return}
            ScreenshotSharingSession.present(self.currentImage,from:view,current:&self.sharing)
        }
        view.onCopy = { [weak self] in self?.copyImage() }
        view.onSave = { [weak self] in self?.saveImage() }
        view.onFrameChange = { [weak self] frame in self?.setZoomedFrame(frame) }
        view.onShadowChanged = { [weak self] in self?.updateShadow() }
        view.onOCR = { [weak self] in guard let self else{return};self.onOCR?(self.currentImage) }
        view.onClose = { [weak self] in self?.close() }
        view.onCloseAll = { [weak self] in self?.onCloseAll?() }
        let screen = placement.flatMap { rect in NSScreen.screens.first { $0.frame.intersects(rect) } }
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        if let placement, placement.width > 0, placement.height > 0 {
            let aligned = ScreenshotPinGeometry.aligned(placement, scale: screen?.backingScaleFactor ?? 1)
            setContentFrame(aligned)
        } else if let area = screen?.visibleFrame {
            let factor = min(1, (area.width-Design.Space.l*2)/max(1,image.size.width), (area.height-Design.Space.l*2)/max(1,image.size.height))
            let size = CGSize(width: max(1,image.size.width*factor),height: max(1,image.size.height*factor))
            setContentFrame(ScreenshotPinGeometry.aligned(CGRect(x:area.midX-size.width/2,y:area.midY-size.height/2,width:size.width,height:size.height),scale:screen?.backingScaleFactor ?? 1))
        } else { window.center() }
    }
    required init?(coder: NSCoder) { nil }
    deinit { if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) } }
    private func refreshTextSelectionPreference() {
        guard !isClosed else { return }
        (window?.contentView as? ScreenshotPinnedImageView)?.setTextSelectionEnabled(preferences.allowsTextSelection)
    }
    private func tearDownTextSelection() {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
            self.defaultsObserver = nil
        }
        (window?.contentView as? ScreenshotPinnedImageView)?.cancelTextAnalysis(clearingResult: true)
    }
    override func showWindow(_ sender:Any?) {super.showWindow(sender);updateShadow()}
    override func close() { isClosed = true; tearDownTextSelection(); activeEditor?.close();closeShadow();super.close() }
    func windowWillClose(_ notification: Notification) { isClosed = true; tearDownTextSelection(); activeEditor?.close();closeShadow() }
    func windowDidMove(_ notification:Notification){updateShadow()}
    func windowDidResize(_ notification:Notification){updateShadow()}
    private func closeShadow(){if let shadowPanel {window?.removeChildWindow(shadowPanel);shadowPanel.close();self.shadowPanel=nil}}
    func refreshInterfaceLanguage() {
        window?.title = L10n.text("pinnedScreenshot")
        shadowPanel?.title = L10n.text("pinShadow")
        (window?.contentView as? ScreenshotPinnedImageView)?.refreshInterfaceLanguage()
        activeEditor?.refreshInterfaceLanguage()
    }

    private func updateShadow(){
        guard !isClosed,let window,window.isVisible,let view=window.contentView as? ScreenshotPinnedImageView,!view.isEditing,view.shadowStyle.effective,let image=view.image else{shadowPanel?.orderOut(nil);return}
        let panel:NSPanel
        if let existing=shadowPanel {panel=existing}
        else {
            panel=NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.title=L10n.text("pinShadow");panel.isReleasedWhenClosed=false;panel.ignoresMouseEvents=true;panel.hasShadow=false
            panel.isOpaque=false;panel.backgroundColor=ThemePalette.clear;panel.hidesOnDeactivate=false
            panel.animationBehavior = .none;panel.collectionBehavior=window.collectionBehavior;panel.level=window.level
            panel.contentView=ScreenshotPinShadowView();shadowPanel=panel
        }
        let body=contentFrame,frame=body.insetBy(dx:-view.shadowStyle.inset,dy:-view.shadowStyle.inset).integral
        panel.setFrame(frame,display:false)
        if let shadow=panel.contentView as? ScreenshotPinShadowView {
            shadow.image=image;shadow.imageRect=body.offsetBy(dx:-frame.minX,dy:-frame.minY)
            shadow.fillsBody = true
            shadow.style=view.shadowStyle;shadow.needsDisplay=true
        }
        if panel.parent !== window {window.addChildWindow(panel,ordered:.below)}
        panel.order(.below,relativeTo:window.windowNumber)
    }
    var editingContext: ScreenshotCenteredEditorContext? {
        guard let frame = window?.screen?.frame ?? NSScreen.main?.frame else { return nil }
        // Editing an existing image does not need to recapture the screen or request Screen Recording permission.
        return ScreenshotCenteredEditorContext(screenFrame:frame,background:nil,placement:contentFrame)
    }
    var contentFrame:CGRect {
        guard let window,let view=window.contentView as? ScreenshotPinnedImageView else{return .zero}
        return window.convertToScreen(view.convert(view.imageRect,to:nil))
    }
    private func setZoomedFrame(_ frame: CGRect) {
        // Only snap at actual size. Fractional zoom steps must retain their size and anchor.
        let base = originalImage.size
        guard abs(ScreenshotPinGeometry.scalePercent(frame.size, base: base) - 100) < 1e-8 else {
            setContentFrame(frame)
            return
        }
        let aligned = ScreenshotPinGeometry.aligned(frame, scale: window?.backingScaleFactor ?? 1)
        setContentFrame(CGRect(origin: aligned.origin, size: base))
    }
    private func setContentFrame(_ frame:CGRect) {
        guard let window,let view=window.contentView as? ScreenshotPinnedImageView else{return}
        let inset=ScreenshotPinGeometry.resizeInset
        let outer=CGRect(x:floor(frame.minX)-inset,y:floor(frame.minY)-inset,width:ceil(frame.maxX)-floor(frame.minX)+inset*2,height:ceil(frame.maxY)-floor(frame.minY)+inset*2)
        window.setFrame(outer,display:false)
        view.imageRect=frame.offsetBy(dx:-outer.minX,dy:-outer.minY)
        window.displayIfNeeded();updateShadow()
    }
    var imagePasteboard: NSPasteboard = .general
    func copyImage(to pasteboard: NSPasteboard? = nil) {
        _ = ScreenshotPasteboard.copy(currentImage, to: pasteboard ?? imagePasteboard)
    }
    func pngData() -> Data? {ScreenshotSaving.data(currentImage,format:.png)}
    private func saveImage() { ScreenshotSaving.save(currentImage,parent:window,preferences:savePreferences,completed:{ _ in }) }
    func makeEditor(preferences:ScreenshotToolPreferences = ScreenshotToolPreferences(defaults:.standard),clipboardWriter:((NSImage)->Bool)? = nil)->ScreenshotEditorWindowController? {
        guard !isClosed,activeEditor==nil,let context=editingContext,let view=window?.contentView as? ScreenshotPinnedImageView else{return nil}
        let editor=ScreenshotEditorWindowController(image:originalImage,context: .centered(context),preferences:preferences,pinDocument:annotationDocument,toolbarPreferences:toolbarPreferences,savePreferences:savePreferences,clipboardWriter:clipboardWriter)
        editor.sharingCompanionWindow=window
        activeEditor=editor;view.isEditing=true
        editor.onPinUpdate={ [weak self] image,document in
            guard let self,!self.isClosed else{return}
            self.annotationDocument=document;self.renderedImage=image
        }
        editor.onEditingEnded={ [weak self,weak view] in
            guard let self else{return}
            view?.image=self.currentImage;view?.isEditing=false;self.activeEditor=nil
            if !self.isClosed,self.window?.isVisible == true {self.window?.makeKey()}
        }
        return editor
    }
    func setVisible(_ visible:Bool) {
        guard !isClosed else{return}
        if visible {window?.orderFrontRegardless();updateShadow()}else{activeEditor?.close();shadowPanel?.orderOut(nil);window?.orderOut(nil)}
    }
    @discardableResult func handleKey(_ event:NSEvent)->Bool {
        guard !isClosed,let window else{return false}
        if let movement=ScreenshotPinGeometry.nudge(keyCode:event.keyCode,scale:window.screen?.backingScaleFactor ?? 1),event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty {
            setContentFrame(contentFrame.offsetBy(dx:movement.dx,dy:movement.dy));return true
        }
        let view=window.contentView as? ScreenshotPinnedImageView
        let modifiers = event.modifierFlags.intersection([.command,.option,.control,.shift])
        if event.keyCode == 53, modifiers.isEmpty, view?.clearTextSelectionIfActive() == true { return true }
        if closeShortcut.matches(event) {if !event.isARepeat {close()};return true}
        if closeAllShortcut.matches(event) {if !event.isARepeat {onCloseAll?()};return true}
        if event.isARepeat {return true}
        if event.modifierFlags.contains(.command), event.keyCode == 8 {
            // A failed text write must not fall back to the whole image: it can expose content outside the selection.
            if modifiers == .command, let view, view.hasActiveTextSelection { view.copySelectedText() } else { copyImage() }
            return true
        }
        if event.modifierFlags.contains(.command), event.keyCode == 1 {saveImage();return true}
        guard let action=toolbarPreferences.action(for:event,context:.pinIdle) else{return false}
        switch action {
        case .edit:onAnnotate?(currentImage)
        case .copy:copyImage()
        case .share:view?.onShare?()
        case .save:saveImage()
        case .ocr:onOCR?(currentImage)
        default:return false
        }
        return true
    }
}

final class ScreenshotPinPanel: NSPanel {
    var onAnnotate: (() -> Void)?
    var onKey: ((NSEvent)->Bool)?
    /// Set while the shelf hands the keyboard to the app in front, which AppKit would otherwise give to a visible pin.
    var yieldsKeyboard = false
    override var canBecomeKey: Bool { !yieldsKeyboard }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func keyDown(with event: NSEvent) {
        if onKey?(event)==true {return}
        if event.keyCode == 53 || (event.keyCode == 13 && event.modifierFlags.contains(.command)) { close() }
        else if event.keyCode == 49 { onAnnotate?() }
        else { super.keyDown(with: event) }
    }
}

final class ScreenshotPinnedImageView: ThemedDrawingView, NSMenuDelegate, ImageAnalysisOverlayViewDelegate {
    var image:NSImage? {
        didSet {
            textTrackingImageView.image = image
            if oldValue !== image {
                cancelTextAnalysis(clearingResult: true)
                if !isEditing, !closeButton.isHidden { beginTextAnalysisIfNeeded() }
            }
            needsDisplay=true;onShadowChanged?()
        }
    }
    var isEditing=false {
        didSet {
            closeButton.isHidden=true
            window?.ignoresMouseEvents = isEditing
            if isEditing {
                drag = nil
                cancelTextAnalysis(clearingResult: false)
                textOverlay.resetSelection()
                textTrackingImageView.isHidden = true
            } else {
                textTrackingImageView.isHidden = !allowsTextSelection
                if hasHoveredForAnalysis { beginTextAnalysisIfNeeded() }
            }
            needsDisplay=true;onShadowChanged?()
        }
    }
    var imageRect:CGRect = .zero {didSet{updateClosePosition();updateTextOverlayGeometry();needsDisplay=true}}
    var shadowStyle:ScreenshotShadowStyle
    var onShadowChanged:(()->Void)?
    var onFrameChange:((CGRect)->Void)?
    private var closeLeading:NSLayoutConstraint?
    private var closeTop:NSLayoutConstraint?
    var onAnnotate: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onShare:(()->Void)?
    var onOCR: (() -> Void)?
    var onClose: (() -> Void)?
    var onCloseAll: (() -> Void)?
    private var scalePercent: CGFloat { ScreenshotPinGeometry.scalePercent(imageRect.size, base: baseSize) }
    private lazy var minimumScale = ScreenshotPinGeometry.minimumScale(initial: imageRect.size, base: baseSize)
    private let baseSize: NSSize
    private let preferences: ScreenshotPinPreferences
    private let closeShortcut:HotKeyManager
    private let closeAllShortcut:HotKeyManager
    private let toolbarPreferences: ScreenshotToolbarPreferences
    private(set) var displayOpacity: CGFloat
    private let closeButton = NSButton()
    private let textTrackingImageView = PinTextTrackingImageView()
    let textOverlay = ImageAnalysisOverlayView()
    private let analyzer: any OCRImageAnalyzing
    private let textClipboardWriter: (String) -> Bool
    private var analysisTask: Task<Void, Never>?
    private var analysisGeneration = UUID()
    private var hasAnalyzedCurrentImage = false
    private var hasHoveredForAnalysis = false
    private var allowsTextSelection: Bool
    private(set) var isAnalyzingText = false
    var hasActiveTextSelection: Bool { allowsTextSelection && !isEditing && textOverlay.hasActiveTextSelection }
    func refreshInterfaceLanguage() {
        setAccessibilityLabel(L10n.text("pinnedImageDragToMoveItOr"))
        closeButton.updateLocalizedLabel(L10n.text("closePin"))
    }

    private var tracking: NSTrackingArea?
    init(image: NSImage, preferences: ScreenshotPinPreferences,toolbarPreferences:ScreenshotToolbarPreferences,closeShortcut:HotKeyManager,closeAllShortcut:HotKeyManager, analyzer: (any OCRImageAnalyzing)? = nil, textClipboardWriter: ((String) -> Bool)? = nil) {
        self.closeShortcut=closeShortcut;self.closeAllShortcut=closeAllShortcut
        baseSize = image.size; self.preferences = preferences;self.toolbarPreferences=toolbarPreferences
        shadowStyle=preferences.shadowStyle
        displayOpacity = 1
        self.analyzer = analyzer ?? SystemOCRImageAnalyzer()
        self.textClipboardWriter = textClipboardWriter ?? { text in
            NSPasteboard.general.clearForOwnWrite(); return NSPasteboard.general.setString(text, forType: .string)
        }
        self.allowsTextSelection = preferences.allowsTextSelection
        super.init(frame: CGRect(origin:.zero,size:image.size)); self.image = image;imageRect=bounds
        focusRingType = .none
        setAccessibilityRole(.group); setAccessibilityLabel(L10n.text("pinnedImageDragToMoveItOr"))
        textTrackingImageView.image = image
        textTrackingImageView.imageScaling = .scaleProportionallyUpOrDown
        textTrackingImageView.isHidden = !allowsTextSelection
        addSubview(textTrackingImageView)
        textOverlay.delegate = self
        textOverlay.trackingImageView = textTrackingImageView
        textOverlay.preferredInteractionTypes = .textSelection
        textOverlay.isSupplementaryInterfaceHidden = true
        textTrackingImageView.addSubview(textOverlay)
        closeButton.imagePosition = .imageOnly; closeButton.isBordered = false; closeButton.focusRingType = .none
        closeButton.target = self; closeButton.action = #selector(closePin); closeButton.isHidden = true
        closeButton.toolTip = L10n.text("closePin"); closeButton.setAccessibilityLabel(L10n.text("closePin"))
        let closeSize = Design.ScreenshotPin.closeSize
        closeButton.imageScaling = .scaleNone
        closeButton.image = NSImage(size: NSSize(width: closeSize, height: closeSize), flipped: false) { rect in
            let border = Design.ScreenshotPin.closeBorderWidth
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: border / 2, dy: border / 2))
            Design.ScreenshotPin.closeFill.setFill()
            circle.fill()
            NSColor.white.setStroke()
            circle.lineWidth = border
            circle.stroke()

            let offset = Design.ScreenshotPin.closeSymbolSize / 2
            let cross = NSBezierPath()
            cross.move(to: CGPoint(x: rect.midX - offset, y: rect.midY - offset))
            cross.line(to: CGPoint(x: rect.midX + offset, y: rect.midY + offset))
            cross.move(to: CGPoint(x: rect.midX - offset, y: rect.midY + offset))
            cross.line(to: CGPoint(x: rect.midX + offset, y: rect.midY - offset))
            cross.lineWidth = Design.ScreenshotPin.closeSymbolStrokeWidth
            cross.lineCapStyle = .round
            cross.stroke()
            return true
        }
        closeButton.translatesAutoresizingMaskIntoConstraints = false; addSubview(closeButton)
        let leading=closeButton.leadingAnchor.constraint(equalTo:leadingAnchor,constant:Design.ScreenshotPin.closeInset)
        let top=closeButton.topAnchor.constraint(equalTo:topAnchor,constant:Design.ScreenshotPin.closeInset)
        closeLeading=leading;closeTop=top
        NSLayoutConstraint.activate([
            leading,top,
            closeButton.widthAnchor.constraint(equalToConstant:Design.ScreenshotPin.closeSize),
            closeButton.heightAnchor.constraint(equalToConstant:Design.ScreenshotPin.closeSize)
        ])
    }

    required init?(coder:NSCoder){nil}
    private func updateClosePosition() {
        closeLeading?.constant=imageRect.minX+Design.ScreenshotPin.closeInset
        closeTop?.constant=bounds.maxY-imageRect.maxY+Design.ScreenshotPin.closeInset
    }
    private func updateTextOverlayGeometry() {
        textTrackingImageView.frame = imageRect
        textOverlay.frame = textTrackingImageView.bounds
        textOverlay.setContentsRectNeedsUpdate()
        textTrackingImageView.layoutSubtreeIfNeeded()
        window?.invalidateCursorRects(for: self)
    }
    override func layout() {
        super.layout()
        updateTextOverlayGeometry()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelTextAnalysis(clearingResult: false) }
    }
    func setTextSelectionEnabled(_ enabled: Bool) {
        guard allowsTextSelection != enabled else { return }
        allowsTextSelection = enabled
        textTrackingImageView.isHidden = !enabled || isEditing
        if enabled {
            if hasHoveredForAnalysis { beginTextAnalysisIfNeeded() }
        } else {
            cancelTextAnalysis(clearingResult: true)
            window?.invalidateCursorRects(for: self)
        }
    }
    func beginTextAnalysisIfNeeded() {
        guard allowsTextSelection, !isEditing, window != nil, image != nil,
              !hasAnalyzedCurrentImage, analysisTask == nil else { return }
        let token = UUID()
        analysisGeneration = token
        isAnalyzingText = true
        analysisTask = Task { [weak self, analyzer] in
            defer {
                if let self, self.analysisGeneration == token {
                    self.analysisTask = nil
                    self.isAnalyzingText = false
                }
            }
            do {
                let input = try await self?.prepareTextAnalysisInput()
                try Task.checkCancellation()
                let analysis: ImageAnalysis?
                if let input { analysis = try await analyzer.analyze(input, language: LanguageCatalog.automatic) }
                else { analysis = nil }
                guard let self, !Task.isCancelled, self.analysisGeneration == token,
                      self.allowsTextSelection, !self.isEditing else { return }
                self.textOverlay.analysis = analysis
                self.hasAnalyzedCurrentImage = true
                self.updateTextOverlayGeometry()
            } catch {
                // System error descriptions may contain recognized text.
            }
        }
    }
    private func prepareTextAnalysisInput() async throws -> OCRImageAnalysisInput? {
        guard let image else { return nil }
        return try await OCRImageAnalysisInput.prepare(image)
    }
    func cancelTextAnalysis(clearingResult: Bool) {
        analysisGeneration = UUID()
        analysisTask?.cancel()
        analysisTask = nil
        isAnalyzingText = false
        if clearingResult {
            hasAnalyzedCurrentImage = false
            textOverlay.resetSelection()
            textOverlay.analysis = nil
        }
    }
    func waitForTextAnalysisToFinish() async {
        await analysisTask?.value
    }
    @discardableResult
    func copySelectedText() -> Bool {
        guard allowsTextSelection, !isEditing, !textOverlay.selectedText.isEmpty else { return false }
        return textClipboardWriter(textOverlay.selectedText)
    }
    @discardableResult
    func clearTextSelectionIfActive() -> Bool {
        guard hasActiveTextSelection else { return false }
        textOverlay.resetSelection()
        return true
    }
    func analysisPoint(from point: CGPoint) -> CGPoint {
        let local = textOverlay.convert(point, from: self)
        return textOverlay.isFlipped ? local : CGPoint(x: local.x, y: textOverlay.bounds.height - local.y)
    }
    func resizeHandle(at point: CGPoint, modifiers: NSEvent.ModifierFlags) -> FrozenSelectionHandle? {
        guard !isEditing, !modifiers.contains(.command), bounds.contains(point),
              closeButton.isHidden || !closeButton.frame.contains(point) else { return nil }
        return ScreenshotPinGeometry.handle(at: point, in: imageRect)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local), !isHidden else { return nil }
        if !closeButton.isHidden, closeButton.frame.contains(local) { return closeButton }
        guard allowsTextSelection, !isEditing, textOverlay.analysis != nil,
              ScreenshotPinGeometry.handle(at: local, in: imageRect) == nil else { return self }
        if let event = NSApp.currentEvent {
            switch event.type {
            case .scrollWheel, .magnify, .rightMouseDown, .rightMouseUp, .mouseMoved:
                return self
            case .leftMouseDown where event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control),
                 .leftMouseDragged where event.modifierFlags.contains(.command):
                return self
            default: break
            }
        }
        guard imageRect.contains(local) else { return self }
        if textOverlay.hasText(at: analysisPoint(from: local)) {
            if NSApp.currentEvent?.type == .leftMouseDown, window?.isKeyWindow == false {
                window?.makeKey()
            }
            return textOverlay.hitTest(textTrackingImageView.convert(local, from: self)) ?? self
        }
        return self
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c",
           hasActiveTextSelection {
            copySelectedText()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    func textSelectionDidChange(_ overlayView: ImageAnalysisOverlayView) {
        if overlayView.hasActiveTextSelection { window?.makeKey() }
    }
    func overlayView(_ overlayView: ImageAnalysisOverlayView, shouldHandleKeyDownEvent event: NSEvent) -> Bool {
        false
    }
    func overlayView(_ overlayView: ImageAnalysisOverlayView, shouldBeginAt point: CGPoint,
                     forAnalysisType analysisType: ImageAnalysisOverlayView.InteractionTypes) -> Bool {
        allowsTextSelection && !isEditing && (overlayView.hasText(at: point) || overlayView.hasActiveTextSelection)
    }
    func overlayView(_ overlayView: ImageAnalysisOverlayView, shouldShowMenuForEvent event: NSEvent, atPoint point: CGPoint) -> Bool {
        false
    }
    override func setFrameSize(_ newSize:NSSize) {
        super.setFrameSize(newSize)
        imageRect=CGRect(origin:.zero,size:newSize).insetBy(dx:ScreenshotPinGeometry.resizeInset,dy:ScreenshotPinGeometry.resizeInset)
    }
    private enum Drag {
        case move(NSEvent)
        case resize(ScreenshotPinGeometry.ResizeDrag)
    }
    private var drag: Drag?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    private static func drawCheckerboard(in rect: CGRect, dirtyRect: CGRect, context: CGContext) {
        let visible = rect.intersection(dirtyRect)
        guard !visible.isEmpty else { return }
        let tile = Design.ScreenshotPin.checkerboardTileSize
        context.saveGState()
        context.clip(to: visible)
        context.setFillColor(Design.ScreenshotPin.checkerboardLight.cgColor)
        context.fill(visible)
        context.setFillColor(Design.ScreenshotPin.checkerboardDark.cgColor)
        let firstCol = max(0, Int(floor((visible.minX - rect.minX) / tile)))
        let lastCol = Int(ceil((visible.maxX - rect.minX) / tile)) - 1
        let firstRow = max(0, Int(floor((rect.maxY - visible.maxY) / tile)))
        let lastRow = Int(ceil((rect.maxY - visible.minY) / tile)) - 1
        if firstCol <= lastCol, firstRow <= lastRow {
            for row in firstRow...lastRow {
                let y = rect.maxY - CGFloat(row + 1) * tile
                for col in firstCol...lastCol where (row + col) % 2 == 1 {
                    let x = rect.minX + CGFloat(col) * tile
                    context.fill(CGRect(x: x, y: y, width: tile, height: tile))
                }
            }
        }
        context.restoreGState()
    }
    override func draw(_ dirtyRect: NSRect) {
        ThemePalette.clear.setFill();dirtyRect.fill(using:.copy)
        guard !isEditing, let image else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            let needsLayer = displayOpacity < 1
            if needsLayer {
                context.setAlpha(displayOpacity)
                context.beginTransparencyLayer(in: imageRect, auxiliaryInfo: nil)
            }
            let alignedChecker = backingAlignedRect(imageRect, options: [.alignMinXInward, .alignMinYInward, .alignMaxXInward, .alignMaxYInward])
            Self.drawCheckerboard(in: alignedChecker.isEmpty ? imageRect : alignedChecker, dirtyRect: dirtyRect, context: context)
            if let source = image.screenshotBands {
                context.interpolationQuality = .high
                source.draw(in: context, rect: imageRect)
            } else {
                image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            }
            if needsLayer {
                context.endTransparencyLayer()
            }
            context.restoreGState()
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.cursorUpdate,.activeAlways,.inVisibleRect],owner:self)
        addTrackingArea(area); tracking = area
    }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
    override func mouseEntered(with event:NSEvent) {
        mouseMoved(with: event)
    }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let overButton = !closeButton.isHidden && closeButton.frame.contains(point)
        let inside = !isEditing && (imageRect.contains(point) || overButton)
        if inside && closeButton.isHidden {
            closeButton.isHidden = false
            hasHoveredForAnalysis = true
            beginTextAnalysisIfNeeded()
        } else if !inside {
            closeButton.isHidden = true
        }
        updatePointerCursor(at: event.locationInWindow, modifiers: event.modifierFlags)
    }
    override func mouseExited(with event:NSEvent) {
        closeButton.isHidden = true
        if case .resize = drag { return }
        NSCursor.arrow.set()
    }
    override func cursorUpdate(with event: NSEvent) {
        updatePointerCursor(at: event.locationInWindow, modifiers: event.modifierFlags)
    }
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        if let window {
            let point = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            if bounds.contains(convert(point, from: nil)) {
                updatePointerCursor(at: point, modifiers: event.modifierFlags)
            }
        }
    }
    private func updatePointerCursor(at windowPoint: CGPoint, modifiers: NSEvent.ModifierFlags) {
        if case .resize(let resize) = drag {
            resize.handle.pinCursor.set()
            return
        }
        let local = convert(windowPoint, from: nil)
        if let handle = resizeHandle(at: local, modifiers: modifiers) {
            handle.pinCursor.set()
        } else if allowsTextSelection, !isEditing, !modifiers.contains(.command), imageRect.contains(local),
                  closeButton.isHidden || !closeButton.frame.contains(local),
                  textOverlay.analysis != nil, textOverlay.hasText(at: analysisPoint(from: local)) {
            NSCursor.iBeam.set()
        } else {
            NSCursor.arrow.set()
        }
    }
    override func scrollWheel(with event: NSEvent) {
        let delta = Float(event.deltaY)
        guard delta != 0, let window else { return }
        let magnitude = abs(Int(event.cgEvent?.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) ?? event.deltaY))
        let sign = delta > 0 ? 1 : -1
        if preferences.opacityWheel.matches(event.modifierFlags) {
            let step = ScreenshotPinGeometry.opacityStep(magnitude:magnitude)
            displayOpacity = min(1,max(Design.ScreenshotEditor.minimumPinOpacity,displayOpacity+CGFloat(sign*step)/100))
            needsDisplay = true; window.invalidateShadow(); return
        }
        guard !isEditing, drag == nil, preferences.zoomWheel.matches(event.modifierFlags) else { return }
        let step = ScreenshotPinGeometry.scaleStep(magnitude:magnitude)
        let old=window.convertToScreen(convert(imageRect,to:nil))
        let resized = ScreenshotPinGeometry.resized(base: baseSize, old: old, mouse: NSEvent.mouseLocation,
            requestedScale: scalePercent + CGFloat(sign * step), minimumScale: minimumScale)
        onFrameChange?(resized)
    }
    override func accessibilityChildren() -> [Any]? { closeButton.isHidden ? [] : [closeButton] }
    override func mouseDown(with event:NSEvent) {
        guard !isEditing, let window else { return }
        window.makeKey()
        drag = nil
        let local = convert(event.locationInWindow, from: nil)
        if let handle = resizeHandle(at: local, modifiers: event.modifierFlags) {
            drag = .resize(.init(handle: handle, frame: window.convertToScreen(convert(imageRect, to: nil)),
                                 start: window.convertPoint(toScreen: event.locationInWindow)))
            return
        }
        let hadSelection = clearTextSelectionIfActive()
        if !hadSelection, event.clickCount == 2, !event.modifierFlags.contains(.command) {
            onClose?()
        } else {
            drag = .move(event)
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let window, let drag else { return }
        switch drag {
        case .move(let start):
            self.drag = nil
            window.performDrag(with: start)
        case .resize(let resize):
            let point = window.convertPoint(toScreen: event.locationInWindow)
            onFrameChange?(resize.resized(to: point, base: baseSize, minimumScale: minimumScale))
            resize.handle.pinCursor.set()
        }
    }
    override func mouseUp(with event: NSEvent) {
        drag = nil
        mouseMoved(with: event)
    }
    override func menu(for event:NSEvent)->NSMenu? {
        let menu=NSMenu();menu.autoenablesItems=false;menu.delegate=self
        func add(_ title:String,_ hint:String,_ action:Selector) {
            let item=menu.addItem(withTitle:title,action:action,keyEquivalent:"");item.target=self
            let paragraph=NSMutableParagraphStyle();paragraph.tabStops=[NSTextTab(textAlignment:.right,location:Design.ScreenshotPin.menuHintPosition)]
            let value=NSMutableAttributedString(string:title+"\t"+hint,attributes:[.font:Design.ScreenshotPin.menuFont,.paragraphStyle:paragraph])
            value.addAttributes([.font:Design.Text.note.nsFont,.foregroundColor:theme.inkSecondary],range:NSRange(location:(title as NSString).length+1,length:(hint as NSString).length))
            item.attributedTitle=value
        }
        let hasSelection = hasActiveTextSelection
        if hasSelection {
            add(L10n.text("copyText"), "⌘C", #selector(copySelectedTextAction))
            menu.addItem(.separator())
        }
        for (title,kind,action,fallback) in [(L10n.text("edit"),ScreenshotToolbarAction.edit,#selector(annotateImage),"Space"),(L10n.text("copy"),.copy,#selector(copyImage),hasSelection ? "" : "⌘C"),(L10n.text("save"),.save,#selector(saveImage),"⌘S"),("OCR",.ocr,#selector(ocrImage),""),(L10n.text("share"),.share,#selector(shareImage),"")] {
            let key=kind == .copy ? fallback:toolbarPreferences.hint(kind);add(title,key.isEmpty ? fallback:key,action)
        }
        menu.addItem(.separator())
        add(L10n.text("zoom"),preferences.zoomWheel.title,#selector(dismissHint))
        add(L10n.text("opacity"),preferences.opacityWheel.title,#selector(dismissHint))
        menu.addItem(.separator())
        let closeKey=closeShortcut.isEnabled ? closeShortcut.shortcut.displayName:"Esc"
        add(L10n.text("closePin"),closeKey,#selector(closePin))
        add(L10n.text("closeAllPins"),closeAllShortcut.isEnabled ? closeAllShortcut.shortcut.displayName:"",#selector(closeAllPins))
        return menu
    }
    func menu(_ menu:NSMenu,willHighlight selected:NSMenuItem?) {
        for item in menu.items {
            guard let original=item.attributedTitle else{continue}
            let value=NSMutableAttributedString(attributedString:original),string=original.string as NSString,tab=string.range(of:"\t")
            guard tab.location != NSNotFound else{continue}
            value.removeAttribute(.foregroundColor,range:NSRange(location:0,length:string.length))
            if item === selected {value.addAttribute(.foregroundColor,value:theme.menuSelectedText,range:NSRange(location:0,length:string.length))}
            else {value.addAttribute(.foregroundColor,value:theme.inkSecondary,range:NSRange(location:tab.location+1,length:string.length-tab.location-1))}
            item.attributedTitle=value
        }
    }
    @objc private func dismissHint() {}
    @objc private func copySelectedTextAction(){_ = copySelectedText()}
    @objc private func copyImage(){onCopy?()}
    @objc private func annotateImage(){onAnnotate?()}
    @objc private func saveImage(){onSave?()}
    @objc private func ocrImage(){onOCR?()}
    @objc private func shareImage(){onShare?()}
    @objc private func closePin(){onClose?()}
    @objc private func closeAllPins(){onCloseAll?()}
}

private final class PinTextTrackingImageView: NSImageView {
    // Geometry-only anchor for VisionKit text selection; ScreenshotPinnedImageView owns drawing to preserve opacity and banded rendering.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {}
}
