import AppKit

enum ScreenshotShelfExportAction {
    case copy, save, pin
}

@MainActor final class ScreenshotEditorWindowController: NSWindowController, NSWindowDelegate {
    var onPin: ((NSImage, CGRect?)->Void)?
    var allowsOneClickRedaction = false { didSet { updateControls() } }
    var recognizeSensitiveRegions: @MainActor (NSImage) async throws -> [CGRect] = ScreenshotRedactionScanner.scan
    private let redactButton = NSButton()
    private var redactionFeedback: ScreenshotFeedback?
    private var redactionTask: Task<Void, Never>?
    private var redactionActivationObserver: NSObjectProtocol?
    private var redactionGeneration = UUID()
    var onOCR: ((NSImage)->Void)?
    var makeImageTranslationPlan: (() throws -> ImageTranslationPlan)? { didSet { updateControls() } }
    var makeAlternateImageTranslationPlan: ((TranslationProviderID) throws -> ImageTranslationPlan)?
    var imageTranslationServices: () -> [ServiceInstance] = { [] }
    var imageTranslationLocalRecognizer: any TextRecognizing = OCRPreferredTextRecognizer(
        prioritizesQRCode: false, separatesImageMetadata: true
    )
    var onOpenImageTranslationSettings: (() -> NSWindow?)?
    var onEditTranslatedImage: ((NSImage, ScreenshotCenteredEditorContext, CGRect?) -> NSWindow?)?
    var onScroll: (() -> Void)? { didSet { updateControls() } }
    var onRecord: (() -> Void)? { didSet { updateControls() } }
    var onExportSuccess: (()->Void)?
    var onDeliveryCopy: (() -> Void)?
    /// The URL is the file a save wrote, so the shelf can reveal it later.
    var onScreenshotShelfExport: ((ScreenshotShelfExportAction, NSImage, URL?) -> Void)?
    var onScreenshotShelfBackingExport: ((ScreenshotShelfExportAction, ScreenshotClipboardBacking, URL?) -> Void)?
    var canOfferScreenshotShelfExport: () -> Bool = { true }
    /// Set while a save writes in the background, so a repeated save shortcut does not start a second write.
    private var saveInProgress = false
    var presentSaveFailure: (NSWindow?) -> Void = ScreenshotSaving.presentFailure
    var saveOutput: (NSImage, NSWindow?, ScreenshotSavePreferences, URL?, @escaping () -> Void,
                     @escaping (Result<ScreenshotSaveOutcome, Error>) -> Void) -> Void = ScreenshotSaving.save
    var onPinUpdate: ((NSImage,ScreenshotEditorDocument)->Void)?
    var onEditingEnded: (()->Void)?
    weak var sharingCompanionWindow:NSWindow?
    var sharing:ScreenshotSharingSession?
    private var previewShadow:ScreenshotPinShadowView?
    private let shadowStyle:ScreenshotShadowStyle
    private let isPinEditing:Bool
    private let toolbarPreferences:ScreenshotToolbarPreferences
    private let capturePreferences:ScreenshotCapturePreferences
    private var editorContext: Context?
    private let soundPlayer:()->Void
    private var playedCompletionSound=false
    private let pasteboard: NSPasteboard
    private let clipboardWriter: (NSImage) -> (copied: Bool, backing: ScreenshotClipboardBacking?)
    var translatedTextWriter: (String) -> Void = { text in
        NSPasteboard.general.clearForOwnWrite()
        NSPasteboard.general.setString(text, forType: .string)
    }
    private let savePreferences:ScreenshotSavePreferences
    private(set) var editingFinished=false
    private var keyboardMonitor:Any?
    private var actionButtons:[ScreenshotToolbarAction:NSButton]=[:]

    private var centeredOverlay: ScreenshotCenteredEditorOverlay?
    private var selectionOverlay: ScreenshotEditorSelectionOverlay?
    private var toolbarPanel: NSPanel?
    private var sizePanel: NSPanel?
    private let dragButton = ScreenshotToolbarDragButton()
    private let sizeToolbar = ScreenshotSelectionSizeToolbar()
    private var toolbarDragStart: CGPoint?
    private var manualToolbarTopLeft: CGPoint?
    private var colorPanelObservers: [NSObjectProtocol] = []
    var captureRect: CGRect? { selectionOverlay?.globalSelection }
    var isAwaitingImageTranslationSettings: Bool { imageTranslationSettingsObserver != nil }
    private let canvas: ScreenshotEditorCanvas
    private var toolButtons: [NSButton] = []
    private let widthControl = ScreenshotValueSlider(value: 3, min: 1, max: 40)
    private let markerStyle = SlidingSegmentedControl(frame: .zero)
    private let textStyleMenu = SlidingSegmentedControl(frame: .zero)
    private let focusShape = SlidingSegmentedControl(frame: .zero)
    private let toolbarUI = ScreenshotEditorToolbar()
    private let annotationOptions = NSStackView()
    private let imageTranslation = ScreenshotImageTranslation()
    private let translationToolbarUI = ScreenshotEditorToolbar(compactStatus: true)
    private var isImageTranslationActive = false
    private let imageTranslationMode = SlidingSegmentedControl(frame: .zero)
    private let imageTranslationStatus = NSTextField(labelWithString: "")
    private let imageTranslationErrorIcon = NSImageView()
    private let imageTranslationProgress = ScreenshotToolbarProgressIndicator()
    private let imageTranslationRun = ScreenshotToolbarButton(symbol: "arrow.clockwise", title: "", target: nil, action: nil)
    private var imageTranslationRunImage: NSImage?
    private let imageTranslationMore = ScreenshotToolbarButton(symbol: "ellipsis", title: "", target: nil, action: nil)
    private var imageTranslationActions: [(button: ScreenshotToolbarButton, titleKey: String)] = []
    private var imageTranslationCopyButton: ScreenshotToolbarButton?
    private var imageTranslationSaveButton: ScreenshotToolbarButton?
    private struct ImageTranslationSource: Equatable {
        let image: NSImage
        let strokes: [ScreenshotEditorStroke]
        let cornerRadius: CGFloat

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.image === rhs.image && lhs.strokes == rhs.strokes && lhs.cornerRadius == rhs.cornerRadius
        }
    }
    private var imageTranslationSource: ImageTranslationSource?
    private var imageTranslationTarget: String?
    private var imageTranslationSelectionTask: Task<Void, Never>?
    private var imageTranslationSelectionChanged = false
    private var imageTranslationDefaultTarget = LanguageCatalog.automatic
    private var imageTranslationPopover: NSPopover?
    private var imageTranslationSettingsObserver: NSObjectProtocol?
    private var appleImageTranslationHost: AnyObject?
    private let colorWell = ColorSelectionWell(frame: .zero)
    private let scrollButton = ScreenshotToolbarButton(symbol: "rectangle.arrowtriangle.2.outward", title: L10n.text("scrollingScreenshot"), target: nil, action: nil)
    private let recordButton = ScreenshotToolbarButton(symbol: "record.circle", title: L10n.text("screenRecording.title"), target: nil, action: nil)
    private let shapeMode = SlidingSegmentedControl(frame: .zero)
    private let arrowStyle = SlidingSegmentedControl(frame: .zero)
    private let pencilMode = SlidingSegmentedControl(frame: .zero)
    private let lineStyle = SlidingSegmentedControl(frame: .zero)
    private let cornerControl = ScreenshotValueSlider(value: Double(Design.ScreenshotEditor.defaultCornerRadius), min: 0, max: Double(Design.ScreenshotEditor.maximumCornerRadius))
    private var cornerOption: NSView?
    private let mosaicMode = SlidingSegmentedControl(frame: .zero)
    private let arrowPath = SlidingSegmentedControl(frame: .zero)
    private var widthOption: NSStackView?
    private var textStyleOption: NSView?
    private var opacityOption: NSView?
    private let preferences: ScreenshotToolPreferences
    private var synchronizingToolControls = false
    private let opacityControl = ScreenshotValueSlider(value: 1, min: 0, max: 1)
    private let undoButton = ScreenshotToolbarButton(symbol: "arrow.uturn.backward", title: L10n.text("undo"), target: nil, action: nil)
    private let redoButton = ScreenshotToolbarButton(symbol: "arrow.uturn.forward", title: L10n.text("redo"), target: nil, action: nil)
    enum Context {
        case selection(FrozenSelectionContext)
        case centered(ScreenshotCenteredEditorContext)

        var screenFrame: CGRect {
            switch self {
            case .selection(let context): return context.screenFrame
            case .centered(let context): return context.screenFrame
            }
        }
    }

    init(image:NSImage, context: Context, preferences: ScreenshotToolPreferences = ScreenshotToolPreferences(defaults: .standard), pinDocument:ScreenshotEditorDocument? = nil, toolbarPreferences:ScreenshotToolbarPreferences? = nil, savePreferences:ScreenshotSavePreferences? = nil,clipboardWriter:((NSImage)->Bool)? = nil,soundPlayer:(()->Void)? = nil, outputCornerRadius: CGFloat? = nil, overlayPanel: ScreenshotEditorOverlayPanel? = nil, pasteboard: NSPasteboard? = nil) {
        let pasteboard = pasteboard ?? .general
        self.pasteboard = pasteboard
        self.soundPlayer=soundPlayer ?? (preferences.usesPersistentStorage ? {ScreenshotCompletionSound.play()} : {})
        self.clipboardWriter = clipboardWriter.map { writer in { (writer($0), nil) } }
            ?? { ScreenshotPasteboard.copyWithBacking($0, to: pasteboard) }
        self.preferences = preferences
        self.editorContext = context
        isPinEditing=pinDocument != nil
        shadowStyle=preferences.shadowStyle
        self.toolbarPreferences=toolbarPreferences ?? (preferences.usesPersistentStorage ? .shared:ScreenshotToolbarPreferences())
        self.capturePreferences=preferences.capturePreferences
        self.savePreferences=savePreferences ?? ScreenshotSavePreferences(defaults:preferences.usesPersistentStorage ? .standard:nil)
        let displayImage: NSImage
        if image.screenshotBands == nil, case .centered(let centeredContext) = context, centeredContext.placement == nil, let copy = image.copy() as? NSImage {
            copy.size = centeredContext.displayedSize(for: image); displayImage = copy
        } else { displayImage = image }
        canvas=ScreenshotEditorCanvas(image:displayImage)
        canvas.outputCornerRadius = pinDocument == nil ? (outputCornerRadius ?? preferences.outputCornerRadius) : 0
        if let pinDocument { canvas.document=pinDocument }

        let view = NSView()
        let toolbar = toolbarUI.primary
        let options = annotationOptions
        options.orientation = .horizontal
        options.alignment = .centerY
        options.spacing = toolbarUI.options.spacing
        toolbarUI.options.addArrangedSubview(options)
        let root = NSStackView(views: [toolbarUI, translationToolbarUI])
        root.orientation = .vertical; root.alignment = .leading; root.spacing = Design.Space.s
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            root.topAnchor.constraint(equalTo: view.topAnchor),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        let window = overlayPanel ?? ScreenshotEditorOverlayPanel(contentRect: context.screenFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = ScreenshotPresentation.overlayLevel; window.hasShadow = false
        if overlayPanel == nil { window.backgroundColor = ThemePalette.clear }
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        switch context {
        case .selection(let selectionContext):
            let overlay = ScreenshotEditorSelectionOverlay(context: selectionContext, canvas: canvas)
            let backdrop = window.frozenBackdrop ?? FrozenScreenshotBackdrop(
                frame: CGRect(origin: .zero, size: selectionContext.screenFrame.size),
                image: selectionContext.backgroundImage ?? selectionContext.image)
            window.isOpaque = !selectionContext.isWindowComposition || selectionContext.backgroundImage != nil
            if window.frozenBackdrop == nil { window.contentView = backdrop }
            backdrop.install(overlay)
            selectionOverlay = overlay
        case .centered(let centeredContext):
            let overlay = ScreenshotCenteredEditorOverlay(context: centeredContext, canvas: canvas)
            window.isOpaque = false
            centeredOverlay = overlay; window.contentView = overlay
        }

        let tools = ScreenshotEditorToolsPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        tools.isReleasedWhenClosed = false
        tools.becomesKeyOnlyIfNeeded = true
        tools.title = L10n.text("screenshotToolbar")
        tools.animationBehavior = .none
        tools.isOpaque = false
        tools.backgroundColor = ThemePalette.clear
        tools.hasShadow = false
        tools.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        tools.contentView = view
        tools.installToolbarShadow()
        toolbarPanel = tools
        window.addChildWindow(tools, ordered: .above)
        if case .selection = context {
            let dimensions = ScreenshotEditorToolsPanel(contentRect: CGRect(origin: .zero, size: sizeToolbar.fittingSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            dimensions.isReleasedWhenClosed = false; dimensions.becomesKeyOnlyIfNeeded = true
            dimensions.title = L10n.text("screenshotDimensions"); dimensions.animationBehavior = .none
            dimensions.isOpaque = false; dimensions.backgroundColor = ThemePalette.clear
            dimensions.hasShadow = false; dimensions.level = tools.level
            dimensions.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            dimensions.contentView = sizeToolbar; sizePanel = dimensions
            window.addChildWindow(dimensions, ordered: .above)
        }
        window.title=L10n.text("screenshotEditor");window.isReleasedWhenClosed=false;window.acceptsMouseMovedEvents=true
        super.init(window:window)
        window.delegate = self
        if !isPinEditing,canvas.image.screenshotBands == nil,shadowStyle.effective,let parent=canvas.superview {
            let shadow=ScreenshotPinShadowView();shadow.wantsLayer=true;shadow.autoresizingMask=[.width,.height]
            parent.addSubview(shadow,positioned:.below,relativeTo:canvas);previewShadow=shadow
        }
        for tool in ScreenshotEditorTool.toolbarCases {
            let button = ScreenshotToolbarButton(symbol: tool.symbol, title: tool.title, target: self, action: #selector(selectTool(_:)))
            button.setButtonType(.pushOnPushOff)
            button.tag = tool.rawValue
            toolbar.addArrangedSubview(button)
            toolButtons.append(button)
        }
        for button in toolButtons {
            if let tool=ScreenshotEditorTool(rawValue:button.tag),let action=ScreenshotToolbarAction(rawValue:String(describing:tool)) {actionButtons[action]=button}
        }
        colorWell.colorWellStyle = .minimal
        colorWell.color = Design.ScreenshotEditor.defaultStrokeColor
        colorWell.onEditingBegan = { [weak self] in
            self?.canvas.endParameterChange(); self?.canvas.beginParameterChange()
        }
        colorWell.onEditingEnded = { [weak self] in self?.canvas.endParameterChange() }
        for slider in [widthControl, opacityControl, cornerControl] {
            slider.onEditingBegan = { [weak self] in self?.dismissColorPanel(); self?.canvas.beginParameterChange() }
            slider.onEditingEnded = { [weak self] in self?.canvas.endParameterChange() }
        }
        colorWell.onColorChange = { [weak self] color in
            guard let self, !self.synchronizingToolControls, color != self.canvas.color else { return }
            self.canvas.beginParameterChange()
            self.canvas.color = color
            self.canvas.updateSelected { $0.color = color }
            self.saveToolOptions()
        }
        colorWell.setAccessibilityLabel(L10n.text("annotationColor")); colorWell.toolTip = L10n.text("annotationColor")
        colorWell.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarControlHeight).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarControlHeight).isActive = true
        markerStyle.segmentCount = 3; markerStyle.trackingMode = .selectOne
        markerStyle.target = self; markerStyle.action = #selector(changeMarker(_:)); markerStyle.setAccessibilityLabel(L10n.text("marker"))
        for marker in ScreenshotAnnotationMarker.allCases {
            markerStyle.setImage(Design.Icon.symbol(marker.symbol, description: marker.title), forSegment: marker.rawValue)
            markerStyle.setToolTip(marker.title, forSegment: marker.rawValue)
            markerStyle.setWidth(Design.ScreenshotEditor.toolbarOptionSegmentWidth, forSegment: marker.rawValue)
        }
        textStyleMenu.imageSize = Design.Segmented.textStyleIconSize
        textStyleMenu.segmentCount = 3; textStyleMenu.trackingMode = .selectOne
        textStyleMenu.target = self; textStyleMenu.action = #selector(changeTextStyle(_:)); textStyleMenu.setAccessibilityLabel(L10n.text("textStyle"))
        for (index, style) in ScreenshotEditorTextStyle.toolbarCases.enumerated() {
            textStyleMenu.setImage(ScreenshotToolbarSymbols.text(style), forSegment: index)
            textStyleMenu.setImageDecoration(style == .background ? .filled : style == .outline ? .outlined : .none, forSegment: index)
            textStyleMenu.setToolTip(style == .plain ? L10n.text("plainText") : style.title, forSegment: index)
            textStyleMenu.setWidth(Design.Segmented.textStyleSegmentWidth, forSegment: index)
        }
        focusShape.segmentCount = 2; focusShape.trackingMode = .selectOne
        focusShape.target = self; focusShape.action = #selector(changeFocusShape(_:)); focusShape.setAccessibilityLabel(L10n.text("spotlightShape"))
        for index in 0..<2 {
            focusShape.setImage(ScreenshotToolbarSymbols.shape(.outline, ellipse: index == 1), forSegment: index)
            focusShape.setToolTip(index == 0 ? L10n.text("rectangularSpotlight") : L10n.text("ellipticalSpotlight"), forSegment: index)
            focusShape.setWidth(Design.ScreenshotEditor.toolbarOptionSegmentWidth, forSegment: index)
        }
        arrowStyle.segmentCount = ScreenshotArrowStyle.allCases.count; arrowStyle.trackingMode = .selectOne
        arrowStyle.target = self; arrowStyle.action = #selector(changeArrowStyle(_:)); arrowStyle.setAccessibilityLabel(L10n.text("arrowStyle"))
        for (index, style) in ScreenshotArrowStyle.allCases.enumerated() {
            arrowStyle.setImage(ScreenshotToolbarSymbols.arrow(style), forSegment: index)
            arrowStyle.setToolTip(style.title, forSegment: index)
        }
        arrowPath.segmentCount = 2; arrowPath.trackingMode = .selectOne
        arrowPath.target = self; arrowPath.action = #selector(changeArrowPath(_:)); arrowPath.setAccessibilityLabel(L10n.text("arrowPath"))
        for (index, symbol) in ["line.diagonal", "alternatingcurrent"].enumerated() {
            arrowPath.setImage(Design.Icon.symbol(symbol, description: index == 0 ? L10n.text("straightLine") : L10n.text("curvedLine")), forSegment: index)
            arrowPath.setToolTip(index == 0 ? L10n.text("straightLine") : L10n.text("curvedLine"), forSegment: index)
        }
        pencilMode.segmentCount = 2; pencilMode.trackingMode = .selectOne
        pencilMode.target = self; pencilMode.action = #selector(changePencilMode(_:)); pencilMode.setAccessibilityLabel(L10n.text("penMode"))
        for (index, mode) in ScreenshotPencilMode.toolbarCases.enumerated() {
            pencilMode.setImage(Design.Icon.symbol(mode.symbol, description: mode.title), forSegment: index)
            pencilMode.setToolTip(mode.title, forSegment: index)
        }
        let widths = widthControl
        widths.target=self;widths.action=#selector(changeWidth(_:));widths.setAccessibilityLabel(L10n.text("annotationThickness"))
        let opacity = opacityControl
        opacity.target = self; opacity.action = #selector(changeOpacity(_:)); opacity.setAccessibilityLabel(L10n.text("annotationOpacity"))
        mosaicMode.segmentCount = 2; mosaicMode.trackingMode = .selectOne
        mosaicMode.target = self; mosaicMode.action = #selector(changeMosaicMode(_:)); mosaicMode.setAccessibilityLabel(L10n.text("redactionMode"))
        for (index, symbol) in [Design.Icon.screenshotMosaic, "aqi.medium"].enumerated() {
            mosaicMode.setImage(Design.Icon.symbol(symbol, description: index == 0 ? L10n.text("pixelate") : L10n.text("gaussianBlur")), forSegment: index)
            mosaicMode.setToolTip(index == 0 ? L10n.text("pixelate") : L10n.text("gaussianBlur"), forSegment: index)
        }
        widths.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarSliderWidth).isActive = true
        opacity.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarSliderWidth).isActive = true
        widthOption = NSStackView(views: [widths])
        textStyleOption = textStyleMenu
        opacityOption = opacity
        opacity.toolTip = L10n.text("opacity")
        opacity.formatValue = { L10n.format("opacity2", String(describing: Int($0 * 100))) }
        cornerControl.formatValue = { L10n.format("cornerRadiusPt", String(describing: Int($0))) }
        options.addArrangedSubview(colorWell)
        for group in [markerStyle, textStyleMenu, arrowStyle, arrowPath, pencilMode, mosaicMode, widthOption, opacityOption].compactMap({ $0 }) { options.addArrangedSubview(group) }
        shapeMode.segmentCount = 3; shapeMode.trackingMode = .selectOne
        lineStyle.segmentCount = 2; lineStyle.trackingMode = .selectOne
        lineStyle.setImage(ScreenshotToolbarSymbols.line(dashed: false), forSegment: 0)
        lineStyle.setImage(ScreenshotToolbarSymbols.line(dashed: true), forSegment: 1)
        shapeMode.target = self; shapeMode.action = #selector(changeShapeMode(_:))
        shapeMode.setAccessibilityLabel(L10n.text("shapeMode"))
        for mode in ScreenshotShapeMode.allCases {
            shapeMode.setImage(ScreenshotToolbarSymbols.shape(mode), forSegment: mode.rawValue)
            shapeMode.setToolTip(mode.title, forSegment: mode.rawValue)
            shapeMode.setWidth(Design.ScreenshotEditor.toolbarOptionSegmentWidth, forSegment: mode.rawValue)
        }
        for index in 0..<2 {
            lineStyle.setToolTip(index == 0 ? L10n.text("solid") : L10n.text("dashed"), forSegment: index)
            lineStyle.setWidth(Design.ScreenshotEditor.toolbarOptionSegmentWidth, forSegment: index)
        }
        lineStyle.target = self; lineStyle.action = #selector(changeLineStyle(_:))
        lineStyle.setAccessibilityLabel(L10n.text("lineStyle"))
        cornerControl.target = self; cornerControl.action = #selector(changeCorner(_:))
        cornerControl.setAccessibilityLabel(L10n.text("cornerRadius"))
        cornerControl.widthAnchor.constraint(equalToConstant: Design.ScreenshotEditor.toolbarSliderWidth).isActive = true
        cornerOption = cornerControl
        options.insertArrangedSubview(shapeMode, at: 1)
        options.insertArrangedSubview(lineStyle, at: 2)
        options.insertArrangedSubview(focusShape, at: 1)
        if let cornerOption { options.addArrangedSubview(cornerOption) }
        redactButton.target = self
        redactButton.action = #selector(redactSensitiveRegions)
        redactButton.bezelStyle = .rounded
        redactButton.controlSize = .small
        redactButton.refusesFirstResponder = true
        options.addArrangedSubview(redactButton)
        toolbarUI.addDivider()
        for (button, action) in [(undoButton, #selector(undo)), (redoButton, #selector(redo))] {
            button.target = self; button.action = action; toolbar.addArrangedSubview(button)
        }
        actionButtons[.undo]=undoButton; actionButtons[.redo]=redoButton
        toolbarUI.addDivider()
        let operations: [(ScreenshotToolbarAction, Selector)] = [
            (.ocr, #selector(ocrImage)), (.imageTranslation, #selector(beginImageTranslation)),
            (.scroll, #selector(scrollImage)), (.record, #selector(recordScreen)),
            (.save, #selector(saveImage)), (.share, #selector(shareImage(_:))),
            (.pin, #selector(pinImage)), (.cancel, #selector(cancelEditing)), (.copy, #selector(copyImage))
        ]
        for (kind, action) in operations {
            let button: ScreenshotToolbarButton
            switch kind {
            case .scroll: button = scrollButton
            case .record: button = recordButton
            default: button = ScreenshotToolbarButton(symbol: kind.symbol, title: kind.title, target: self, action: action)
            }
            button.target = self; button.action = action
            toolbar.addArrangedSubview(button)
            if kind == .copy && isPinEditing { button.action = #selector(updatePin) }
            actionButtons[kind]=button
        }
        configureImageTranslationControls()
        dragButton.onDragBegan = { [weak self] in
            guard let self, let panel = self.toolbarPanel else { return }
            self.dismissColorPanel()
            self.toolbarDragStart = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
        }
        dragButton.onDrag = { [weak self] delta in self?.dragToolbar(by: delta) }
        dragButton.onDragEnded = { [weak self] in self?.toolbarDragStart = nil }
        toolbarUI.addDeliverySlot()
        toolbar.addArrangedSubview(dragButton); actionButtons[.drag]=dragButton
        colorPanelObservers.append(NotificationCenter.default.addObserver(forName:ScreenshotToolbarPreferences.changed,object:self.toolbarPreferences,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {self?.applyToolbarPreferences()}
        })
        keyboardMonitor=NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                guard let owner = event.window else { return false }
                guard owner === self.window || owner === self.toolbarPanel,
                      !(owner.firstResponder is NSTextView),!(owner.firstResponder is NSTextField) else{return false}
                return self.performShortcut(event)
            }
            return consumed ? nil:event
        }
        canvas.onChange={ [weak self] in
            guard let self else { return }
            if self.canvas.tool != .mosaic { self.cancelRedaction(refresh: false) }
            self.invalidateImageTranslationIfEdited()
            self.updateControls()
        }
        canvas.onInteraction = { [weak self] in self?.dismissColorPanel() }
        selectionOverlay?.onInteraction = { [weak self] in self?.dismissColorPanel() }
        canvas.onCancel = { [weak self] in self?.close() }
        canvas.onEmptyDoubleClick={ [weak self] in
            guard let self, !self.isPinEditing,
                  !self.isImageTranslationActive || self.imageTranslation.result != nil else { return false }
            switch self.capturePreferences.doubleClick {
            case .copy:self.copyImage()
            case .save:self.saveImage()
            case .pin:self.pinImage()
            case .none:return false
            }
            return true
        }
        selectionOverlay?.onSelectionChanged = { [weak self] in
            self?.cancelRedaction()
            self?.imageTranslationSelectionDidChange()
            self?.refreshSelectionSize()
            self?.positionToolbar()
        }
        selectionOverlay?.onSelectionDragEnded = { [weak self] in self?.translateUpdatedSelection() }
        sizeToolbar.onWidthChange = { [weak self] value in self?.selectionOverlay?.setPixelSize(width: value); self?.refreshSelectionSize(); self?.positionToolbar() }
        sizeToolbar.onHeightChange = { [weak self] value in self?.selectionOverlay?.setPixelSize(height: value); self?.refreshSelectionSize(); self?.positionToolbar() }
        sizeToolbar.onRatioChange = { [weak self] ratio in self?.selectionOverlay?.setAspectRatio(ratio); self?.refreshSelectionSize(); self?.positionToolbar() }
        sizeToolbar.onCornerChange = { [weak self] radius in
            guard let self else { return }
            self.preferences.outputCornerRadius = radius
            self.canvas.outputCornerRadius = radius
            self.invalidateImageTranslationIfEdited()
            self.selectionOverlay?.refreshCornerAppearance()
            self.refreshSelectionSize()
        }
        refreshSelectionSize()
        updateControls()
        view.layoutSubtreeIfNeeded()
        tools.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        activeToolbarUI.updateShadow()
        positionToolbar()
        window.makeFirstResponder(canvas)
    }
    required init?(coder:NSCoder){nil}
    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        toolbarPanel?.orderFrontRegardless()
        if isImageTranslationActive { sizePanel?.orderOut(nil) }
        else { sizePanel?.orderFrontRegardless() }
        sizePanel?.makeFirstResponder(nil)
        window?.makeKey()
        window?.makeFirstResponder(canvas)
    }
    override func close() {
        finishEditingWindows()
        super.close()
    }
    func windowWillClose(_ notification: Notification) { finishEditingWindows() }
    private func finishEditingWindows() {
        guard !editingFinished else{return};editingFinished=true
        // Hide the overlay and its child windows before dismissing popovers or changing the visible layers.
        window?.orderOut(nil)
        cancelRedaction(refresh: false)
        imageTranslationSelectionTask?.cancel()
        imageTranslation.onChange = nil
        canvas.setImageTranslationScanning(false)
        imageTranslation.reset()
        if #available(macOS 15, *) { (appleImageTranslationHost as? ImageAppleTranslationHost)?.cancel() }
        appleImageTranslationHost = nil
        imageTranslationPopover?.close()
        if let imageTranslationSettingsObserver {
            NotificationCenter.default.removeObserver(imageTranslationSettingsObserver)
        }
        imageTranslationSettingsObserver = nil
        canvas.endParameterChange(); canvas.commitText()
        canvas.cancelHighlighterRecognition()
        if let keyboardMonitor {NSEvent.removeMonitor(keyboardMonitor);self.keyboardMonitor=nil}
        let ended=onEditingEnded; onEditingEnded=nil
        ended?()
        colorPanelObservers.forEach(NotificationCenter.default.removeObserver)
        colorPanelObservers.removeAll()
        colorWell.dismissSelection()
        if let toolbarPanel {
            window?.removeChildWindow(toolbarPanel)
            toolbarPanel.close()
            self.toolbarPanel = nil
        }
        if let sizePanel {
            window?.removeChildWindow(sizePanel); sizePanel.close(); self.sizePanel = nil
        }
        selectionOverlay?.releaseBackingResources()
        selectionOverlay = nil
        centeredOverlay?.releaseFrame()
        centeredOverlay = nil
        previewShadow?.image = nil
        previewShadow?.layer?.contents = nil
        previewShadow = nil
        imageTranslationSource = nil
        editorContext = nil
        canvas.releaseBackingResources()
        if let overlayPanel = window as? ScreenshotEditorOverlayPanel {
            overlayPanel.frozenBackdrop?.releaseFrame()
        }
        window?.makeFirstResponder(nil)
        window?.contentView?.layer?.contents = nil
        window?.contentView = nil
        CATransaction.flush()
    }
    private var activeToolbarUI: ScreenshotEditorToolbar {
        isImageTranslationActive ? translationToolbarUI : toolbarUI
    }

    private func fitToolbar() {
        guard let editorContext, let toolbarPanel, let content = toolbarPanel.contentView,
              let stack = content.subviews.first as? NSStackView else { return }
        let translationWidth = isImageTranslationActive
            ? translationToolbarUI.primary.fittingSize.width + Design.ScreenshotEditor.toolbarBarInset * 2 : nil
        let contentWidth = window?.contentView?.bounds.width ?? editorContext.screenFrame.width
        let screenWidth = window?.screen?.visibleFrame.width ?? editorContext.screenFrame.width
        let available = min(contentWidth, screenWidth) - Design.Space.s * 2
        activeToolbarUI.fitVisibleContent(maximumOptionsWidth: translationWidth, maximumPrimaryWidth: available)
        content.layoutSubtreeIfNeeded()
        toolbarPanel.setContentSize(stack.fittingSize)
        content.layoutSubtreeIfNeeded()
        activeToolbarUI.updateShadow()
        positionToolbar()
    }
    private func dragToolbar(by delta: CGSize) {
        guard let start = toolbarDragStart else { return }
        manualToolbarTopLeft = CGPoint(x: start.x + delta.width, y: start.y + delta.height)
        positionToolbar()
    }
    private func refreshSelectionSize() {
        guard let selectionOverlay else { return }
        sizeToolbar.update(size: selectionOverlay.pixelSize, ratio: selectionOverlay.aspectRatio, cornerRadius: canvas.outputCornerRadius)
    }
    private func positionToolbar() {
        if let shadow=previewShadow,let parent=canvas.superview {
            shadow.frame=parent.bounds;shadow.image=canvas.image;shadow.imageRect=canvas.frame;shadow.radius=canvas.outputCornerRadii.width;shadow.style=shadowStyle;shadow.needsDisplay=true
        }
        guard let toolbarPanel, let window else { return }
        let selected = selectionOverlay?.selection ?? centeredOverlay?.selection ?? .zero
        let screen = window.frame
        let bounds = window.contentView?.bounds ?? .zero
        let size = toolbarPanel.frame.size
        let margin = Design.Space.s
        let automaticX = min(max(selected.maxX - size.width, margin), max(margin, bounds.width - size.width - margin))
        let primaryHeight = isImageTranslationActive
            ? (translationToolbarUI.arrangedSubviews.first?.frame.height ?? size.height) : size.height
        let below = selected.minY - primaryHeight - margin
        let stacksAtTop = below < margin
        let primaryY = stacksAtTop ? min(selected.maxY + margin, bounds.height - primaryHeight - margin) : below
        let automaticY = primaryY - max(0, size.height - primaryHeight)
        let automatic = CGRect(origin: CGPoint(x: screen.minX + automaticX, y: screen.minY + max(margin, automaticY)), size: size)

        var manual: CGRect?
        if !isImageTranslationActive, let point = manualToolbarTopLeft {
            let x = min(max(point.x, screen.minX + margin), max(screen.minX + margin, screen.maxX - size.width - margin))
            let y = min(max(point.y - size.height, screen.minY + margin), max(screen.minY + margin, screen.maxY - size.height - margin))
            manual = CGRect(origin: CGPoint(x: x, y: y), size: size)
            manualToolbarTopLeft = CGPoint(x: x, y: y + size.height)
        }

        guard let sizePanel, !isImageTranslationActive else {
            toolbarPanel.setFrameOrigin(manual?.origin ?? automatic.origin)
            return
        }
        let dimensionsSize = sizeToolbar.fittingSize
        if sizePanel.frame.size != dimensionsSize { sizePanel.setContentSize(dimensionsSize) }
        sizeToolbar.layoutSubtreeIfNeeded()
        let placement = ScreenshotToolbarPlacement.resolve(main: automatic, dimensionsSize: dimensionsSize,
            selection: selected.offsetBy(dx: screen.minX, dy: screen.minY), screen: screen,
            gap: margin, stacksAtTop: stacksAtTop)
        let main = manual.map {
            ScreenshotToolbarPlacement.avoidingDimensions($0, dimensions: placement.dimensions, screen: screen, gap: margin)
        } ?? placement.main
        if toolbarPanel.frame.origin != main.origin { toolbarPanel.setFrameOrigin(main.origin) }
        if sizePanel.frame.origin != placement.dimensions.origin { sizePanel.setFrameOrigin(placement.dimensions.origin) }
    }
    private func didExport(_ image:NSImage? = nil, playsCompletionSound: Bool = true) {
        guard !editingFinished else{return}
        if isPinEditing { onPinUpdate?(image ?? output(),canvas.document) }
        if playsCompletionSound, !isPinEditing, !playedCompletionSound, capturePreferences.completionSound {
            playedCompletionSound = true
            soundPlayer()
        }
        onExportSuccess?(); close()
    }
    @objc private func updatePin() { didExport() }
    private func applyToolbarPreferences() { updateControls() }
    @discardableResult func performShortcut(_ event:NSEvent)->Bool {
        guard !editingFinished, window?.attachedSheet == nil else { return false }
        if sharing?.cancelPicker(with: event) == true { return true }
        if isImageTranslationActive { return performImageTranslationShortcut(event) }
        if canvas.placingAnnotation, event.keyCode == 53 { canvas.commitText(); return true }
        if [UInt16(51),117].contains(event.keyCode),event.modifierFlags.intersection([.command,.option,.control]).isEmpty {
            return canvas.deleteSelected()
        }
        if event.modifierFlags.contains(.command),event.modifierFlags.intersection([.option,.control]).isEmpty {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z":if event.modifierFlags.contains(.shift) {redo()}else{undo()};return true
            case "c":if !event.isARepeat {copyImage()};return true
            case "s":if !event.isARepeat {saveImage()};return true
            default:break
            }
        }
        if canvas.placingAnnotation { return false }
        guard let action=toolbarPreferences.action(for:event,context:isPinEditing ? .pinEdit:.screenshotEdit) else{return false}
        if (action == .scroll && onScroll == nil) || (action == .record && onRecord == nil) || (action == .pin && isPinEditing) {return false}
        guard actionButtons[action] != nil || (isPinEditing && action == .copy) else{return false}
        if event.isARepeat {return true}
        if let tool=action.tool,let button=toolButtons.first(where:{$0.tag==tool.rawValue}) {selectTool(button);return true}
        switch action {
        case .undo:if canvas.document.canUndo {undo()}
        case .redo:if canvas.document.canRedo {redo()}
        case .ocr:ocrImage()
        case .imageTranslation:beginImageTranslation()
        case .scroll:scrollImage()
        case .record:recordScreen()
        case .save:saveImage()
        case .pin:pinImage()
        case .copy:if isPinEditing {updatePin()}else{copyImage()}
        case .share:if let button=actionButtons[.share] {shareImage(button)}
        case .cancel:cancelEditing()
        default:return false
        }
        return true
    }
    @objc private func cancelEditing() { close() }
    func refreshInterfaceLanguage() {
        window?.title = L10n.text("screenshotEditor")
        toolbarPanel?.title = L10n.text("screenshotToolbar")
        sizePanel?.title = L10n.text("screenshotDimensions")
        selectionOverlay?.setAccessibilityLabel(L10n.text("screenshotSelectionDragTheBorderOrAny"))
        sizeToolbar.refreshInterfaceLanguage()
        dragButton.updateLocalizedLabel(L10n.text("dragToolbar"))
        toolbarUI.deliveryButtons.refresh()
        colorWell.setAccessibilityLabel(L10n.text("annotationColor"))
        colorWell.toolTip = L10n.text("annotationColor")
        let labeledControls: [(NSControl, String)] = [
            (markerStyle, "marker"), (textStyleMenu, "textStyle"), (focusShape, "spotlightShape"),
            (arrowStyle, "arrowStyle"), (arrowPath, "arrowPath"), (pencilMode, "penMode"),
            (opacityControl, "annotationOpacity"), (mosaicMode, "redactionMode"),
            (shapeMode, "shapeMode"), (lineStyle, "lineStyle"), (cornerControl, "cornerRadius")
        ]
        for (control, key) in labeledControls {
            control.setAccessibilityLabel(L10n.text(key))
        }
        opacityControl.toolTip = opacityControl.formatValue(opacityControl.doubleValue)
        let segmentTitles: [(NSSegmentedControl, [String])] = [
            (markerStyle, ScreenshotAnnotationMarker.allCases.map(\.title)),
            (textStyleMenu, ScreenshotEditorTextStyle.toolbarCases.map(\.title)),
            (focusShape, [L10n.text("rectangularSpotlight"), L10n.text("ellipticalSpotlight")]),
            (arrowStyle, ScreenshotArrowStyle.allCases.map(\.title)),
            (arrowPath, [L10n.text("straightLine"), L10n.text("curvedLine")]),
            (pencilMode, ScreenshotPencilMode.toolbarCases.map(\.title)),
            (mosaicMode, [L10n.text("pixelate"), L10n.text("gaussianBlur")]),
            (shapeMode, ScreenshotShapeMode.allCases.map(\.title)),
            (lineStyle, [L10n.text("solid"), L10n.text("dashed")])
        ]
        for (control, titles) in segmentTitles {
            for (index, title) in titles.enumerated() {
                control.setToolTip(title, forSegment: index)
                control.image(forSegment: index)?.accessibilityDescription = title
            }
        }
        for button in toolButtons {
            if let tool = ScreenshotEditorTool(rawValue: button.tag) {
                button.updateLocalizedLabel(tool.title)
            }
        }
        updateControls()
    }

    private func updateControls() {
        synchronizingToolControls = true
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit(); NSAnimationContext.endGrouping()
            synchronizingToolControls = false
        }
        updateRedactionControl()
        for (action,button) in actionButtons {
            button.isHidden = !toolbarPreferences.item(action).visible || (isPinEditing && (action == .pin || action == .scroll || action == .record))
            let title: String
            if action == .copy && isPinEditing { title = L10n.text("capture.applyChanges") }
            else if action == .cancel { title = L10n.text("cancelScreenshot") }
            else { title = action.title }
            let hint = toolbarPreferences.hint(action)
            if button.title != title {
                let imagePosition = button.imagePosition
                button.title = title
                button.imagePosition = imagePosition
            }
            button.updateLocalizedLabel(title, toolTip: hint.isEmpty ? title : L10n.format("shortcutHint", title, hint))
        }
        undoButton.isEnabled = canvas.document.canUndo; redoButton.isEnabled = canvas.document.canRedo
        toolButtons.forEach {
            let selected = $0.tag == canvas.tool?.rawValue
            $0.state = selected ? .on : .off
            $0.needsDisplay = true
        }
        scrollButton.isEnabled = onScroll != nil
        recordButton.isEnabled = onRecord != nil
        annotationOptions.isHidden = canvas.tool == nil
        updateImageTranslationControls()
        toolbarUI.hasOptions = !annotationOptions.isHidden
        guard let tool = canvas.tool else { fitToolbar(); return }
        widthControl.minValue = Double(tool.sizeRange.lowerBound)
        widthControl.maxValue = Double(tool.sizeRange.upperBound)
        widthControl.doubleValue = Double(canvas.width)
        widthControl.setAccessibilityLabel(canvas.tool == .mosaic ? L10n.text("intensity") : canvas.tool == .text ? L10n.text("fontSize") : L10n.text("annotationThickness"))
        widthControl.isEnabled = canvas.tool != .highlight
        opacityControl.isEnabled = canvas.tool != .mosaic
        let text = canvas.tool == .text
        let mosaic = canvas.tool == .mosaic
        let focus = canvas.tool == .highlight
        if mosaic { widthControl.formatValue = { L10n.format("intensity2", String(describing: Int($0.rounded()))) } }
        else if text { widthControl.formatValue = { L10n.format("fontSizePt", String(describing: Int($0.rounded()))) } }
        else { widthControl.formatValue = { L10n.format("widthPx", String(describing: Int($0.rounded()))) } }
        widthControl.toolTip = widthControl.formatValue(Double(canvas.width))
        colorWell.isHidden = mosaic || focus
        focusShape.isHidden = !focus
        focusShape.setSelectedSegment(canvas.focusIsEllipse ? 1 : 0, animated: false)
        markerStyle.isHidden = !text
        markerStyle.setSelectedSegment(canvas.marker.rawValue, animated: false)
        textStyleOption?.isHidden = !text
        let shape = canvas.tool == .rectangle || canvas.tool == .ellipse
        let mode: ScreenshotShapeMode = canvas.filled ? (canvas.fillHasBorder ? .fill : .solid) : .outline
        shapeMode.isHidden = !shape
        shapeMode.setSelectedSegment(mode.rawValue, animated: false)
        for shapeModeValue in ScreenshotShapeMode.allCases {
            shapeMode.setImage(ScreenshotToolbarSymbols.shape(shapeModeValue, ellipse: canvas.tool == .ellipse), forSegment: shapeModeValue.rawValue)
        }
        lineStyle.isHidden = !(shape && mode != .solid || canvas.tool == .line)
        lineStyle.setSelectedSegment(canvas.dashed ? 1 : 0, animated: false)
        widthOption?.isHidden = canvas.tool == .highlight || (shape && mode == .solid)
        opacityOption?.isHidden = text || mosaic || canvas.tool == .line || canvas.tool == .arrow || (shape && mode != .fill)
        arrowStyle.isHidden = canvas.tool != .arrow; arrowStyle.setSelectedSegment(ScreenshotArrowStyle.allCases.firstIndex(of: canvas.arrowStyle) ?? 1, animated: false)
        pencilMode.isHidden = canvas.tool != .pencil
        pencilMode.setSelectedSegment(ScreenshotPencilMode.toolbarCases.firstIndex(of: canvas.pencilMode) ?? 1, animated: false)
        cornerOption?.isHidden = canvas.tool != .rectangle && !(focus && !canvas.focusIsEllipse)
        cornerControl.doubleValue = focus || canvas.rounded ? Double(canvas.cornerRadius) : 0
        cornerControl.toolTip = L10n.format("cornerRadiusPt", String(describing: Int(cornerControl.doubleValue)))
        mosaicMode.isHidden = !mosaic
        arrowPath.isHidden = canvas.tool != .arrow
        mosaicMode.setSelectedSegment(canvas.blurred ? 1 : 0, animated: false)
        arrowPath.setSelectedSegment(canvas.curved ? 1 : 0, animated: false)
        colorWell.color = canvas.color
        textStyleMenu.setSelectedSegment(ScreenshotEditorTextStyle.toolbarCases.firstIndex(of: canvas.textStyle) ?? 0, animated: false)
        opacityControl.doubleValue = Double(canvas.tool == .highlight ? canvas.visibleSpotlightOpacity : canvas.opacity)
        opacityControl.toolTip = opacityControl.formatValue(opacityControl.doubleValue)
        fitToolbar()
    }
    @objc private func selectTool(_ sender: NSButton) {
        imageTranslation.setShowsTranslation(false)
        dismissColorPanel()
        guard let chosen = ScreenshotEditorTool(rawValue: sender.tag) else { return }
        canvas.commitText()
        canvas.tool = canvas.tool == chosen ? nil : chosen
        if canvas.tool != .mosaic { cancelRedaction(refresh: false) }
        if let current = canvas.tool { preferences.options(for: current).apply(to: canvas, tool: current) }
        canvas.selected = nil; canvas.needsDisplay = true; updateControls()
    }
    private func updateRedactionControl() {
        redactButton.isHidden = !allowsOneClickRedaction || canvas.tool != .mosaic || isImageTranslationActive
        redactButton.isEnabled = redactionTask == nil
        let title = L10n.text(redactionTask == nil ? "capture.redact" : "capture.redact.scanning")
        redactButton.title = title
        redactButton.updateLocalizedLabel(title)
    }

    @objc func redactSensitiveRegions() {
        guard allowsOneClickRedaction, canvas.tool == .mosaic, !editingFinished, redactionTask == nil else { return }
        redactionFeedback?.close()
        let image = canvas.image
        let generation = redactionGeneration
        let recognize = recognizeSensitiveRegions
        redactionActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelRedaction() }
        }
        redactionTask = Task { [weak self] in
            do {
                let boxes = try await recognize(image)
                while let self, !self.canvas.canApplyDetectedRedactions {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(40))
                }
                try Task.checkCancellation()
                guard let self, self.redactionGeneration == generation else { return }
                self.cancelRedaction()
                if boxes.isEmpty {
                    self.showRedactionFeedback("capture.redact.noMatches")
                } else {
                    self.canvas.addDetectedRedactions(boxes)
                }
            } catch {
                guard !Task.isCancelled, let self, self.redactionGeneration == generation else { return }
                self.cancelRedaction()
                self.showRedactionFeedback(error is ScreenshotRedactionError ? "capture.redact.unavailable" : "capture.redact.failed")
            }
        }
        updateControls()
    }

    private func cancelRedaction(refresh: Bool = true) {
        redactionFeedback?.close()
        guard let redactionTask else { return }
        redactionGeneration = UUID()
        redactionTask.cancel()
        self.redactionTask = nil
        if let redactionActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(redactionActivationObserver)
            self.redactionActivationObserver = nil
        }
        if refresh { updateControls() }
    }

    private func showRedactionFeedback(_ key: String) {
        guard let owner = redactButton.window, !redactButton.isHidden else { return }
        let anchor = owner.convertToScreen(redactButton.convert(redactButton.bounds, to: nil))
        let feedback = redactionFeedback ?? ScreenshotFeedback()
        redactionFeedback = feedback
        feedback.show(L10n.text(key), near: anchor, above: owner)
    }

    private func saveToolOptions() {
        guard let tool = canvas.tool else { return }
        preferences.save(ScreenshotToolOptions(canvas: canvas, tool: tool), for: tool)
    }
    private func dismissColorPanel() {
        canvas.endParameterChange();colorWell.dismissSelection()
    }
    private func finishPaletteBeforeChanging(_ sender: NSSegmentedControl) -> Int {
        // Preserve the current click first; syncing controls when finalizing the prior swatch action must not overwrite the newly chosen value.
        let choice = sender.selectedSegment
        dismissColorPanel()
        if let control = sender as? SlidingSegmentedControl { control.setSelectedSegment(choice, animated: false) }
        else { sender.selectedSegment = choice }
        return choice
    }
    @objc private func changeWidth(_ sender: NSSlider) {
        canvas.highlighterManualHeight = true
        canvas.width = CGFloat(sender.doubleValue.rounded())
        sender.toolTip = widthControl.formatValue(Double(canvas.width))
        (sender as? ScreenshotValueSlider)?.updateValueCaption()
        canvas.updateSelected { $0.width = canvas.width }
        saveToolOptions()
    }
    @objc private func changeMarker(_ sender: NSSegmentedControl) {
        let choice = finishPaletteBeforeChanging(sender)
        canvas.commitText()
        canvas.marker = ScreenshotAnnotationMarker(rawValue: choice) ?? .none
        canvas.updateSelected {
            $0.marker = canvas.marker
            if $0.marker != .none, $0.markerAnchor == nil {
                let radius = $0.markerSize * ($0.marker == .dot ? Design.ScreenshotEditor.annotationDotRatio : Design.ScreenshotEditor.annotationNumberRatio)
                $0.markerAnchor = ScreenshotEditorGeometry.markerAnchor(frame: $0.textEditorFrame, bounds: canvas.bounds, radius: radius)
            }
            if $0.marker == .number, $0.serial == 0 { $0.serial = canvas.nextAnnotationNumber }
        }
        updateControls()
        saveToolOptions()
    }
    @objc private func changeArrowStyle(_ sender: NSSegmentedControl) {
        let choice = finishPaletteBeforeChanging(sender)
        canvas.arrowStyle = ScreenshotArrowStyle.allCases[choice]
        canvas.updateSelected { $0.arrowStyle = canvas.arrowStyle; $0.opacity = 1 }
        saveToolOptions()
    }
    @objc private func changePencilMode(_ sender: NSSegmentedControl) {
        let choice = finishPaletteBeforeChanging(sender)
        canvas.rememberPencilOpacity()
        canvas.pencilMode = ScreenshotPencilMode.toolbarCases[choice]
        canvas.opacity = canvas.pencilMode == .highlighter ? canvas.pencilHighlighterOpacity : canvas.pencilFreehandOpacity
        canvas.highlighterManualHeight = false
        canvas.updateSelected {
            $0.pencilMode = canvas.pencilMode; $0.opacity = canvas.opacity
            if $0.pencilMode == .highlighter { $0.end.y = $0.start.y }
            else if $0.points.isEmpty { $0.points = [$0.end] }
        }
        saveToolOptions(); updateControls()
    }
    @objc private func changeFocusShape(_ sender: NSSegmentedControl) {
        let choice = finishPaletteBeforeChanging(sender)
        canvas.focusIsEllipse = choice == 1
        canvas.updateSelected { $0.focusIsEllipse = canvas.focusIsEllipse }
        updateControls()
        saveToolOptions()
    }
    @objc private func changeTextStyle(_ sender: NSSegmentedControl) {
        let choice = finishPaletteBeforeChanging(sender)
        canvas.textStyle = ScreenshotEditorTextStyle.toolbarCases[choice]
        canvas.updateSelected { $0.textStyle = canvas.textStyle }
        updateControls()
        saveToolOptions()
    }
    @objc private func changeOpacity(_ sender:NSSlider) {
        let opacity = CGFloat(sender.doubleValue)
        if canvas.tool == .highlight {
            canvas.setSpotlightOpacity(opacity)
        } else {
            canvas.opacity = opacity
            if canvas.tool == .pencil { canvas.rememberPencilOpacity() }
            if canvas.tool == .rectangle || canvas.tool == .ellipse { canvas.fillOpacity = opacity }
            canvas.updateSelected { $0.opacity = opacity }
        }
        sender.toolTip = L10n.format("opacity2", String(describing: Int(sender.doubleValue * 100)))
        (sender as? ScreenshotValueSlider)?.updateValueCaption()
        saveToolOptions()
    }
    @objc private func changeShapeMode(_ sender: NSSegmentedControl) {
        let choice = finishPaletteBeforeChanging(sender)
        let mode = ScreenshotShapeMode(rawValue: choice) ?? .outline
        canvas.filled = mode != .outline; canvas.fillHasBorder = mode == .fill
        canvas.opacity = mode == .fill ? canvas.fillOpacity : 1
        canvas.updateSelected { $0.shapeMode = mode; $0.opacity = canvas.opacity }
        updateControls()
        saveToolOptions()
    }
    @objc private func changeLineStyle(_ sender: NSSegmentedControl) {
        let choice = finishPaletteBeforeChanging(sender)
        canvas.dashed = choice == 1
        canvas.updateSelected { $0.dashed = canvas.dashed }
        saveToolOptions()
    }
    @objc private func changeCorner(_ sender: NSSlider) {
        canvas.cornerRadius = CGFloat(sender.doubleValue); canvas.rounded = sender.doubleValue > 0
        sender.toolTip = L10n.format("cornerRadiusPt", String(describing: Int(sender.doubleValue)))
        (sender as? ScreenshotValueSlider)?.updateValueCaption()
        canvas.updateSelected { $0.rounded = canvas.rounded; $0.cornerRadius = canvas.cornerRadius }
        saveToolOptions()
    }
    @objc private func changeMosaicMode(_ sender: NSSegmentedControl) {
        let choice = finishPaletteBeforeChanging(sender)
        canvas.blurred = choice == 1
        canvas.updateSelected { $0.blurred = canvas.blurred }
        saveToolOptions()
    }
    @objc private func changeArrowPath(_ sender: NSSegmentedControl) {
        let choice = finishPaletteBeforeChanging(sender)
        canvas.curved = choice == 1
        canvas.updateSelected { $0.setCurved(canvas.curved) }
        canvas.needsDisplay = true
        saveToolOptions()
    }
    @objc private func undo(){dismissColorPanel();canvas.undoEdit();saveToolOptions();updateControls()}
    @objc private func redo(){dismissColorPanel();canvas.redoEdit();saveToolOptions();updateControls()}
    private func flatOutput(archiveValidation: ((Bool) -> Void)? = nil) -> NSImage {
        dismissColorPanel()
        canvas.commitText()
        return canvas.untranslatedImage(archiveValidation: archiveValidation)
    }

    private func output(archiveValidation: ((Bool) -> Void)? = nil) -> NSImage {
        let image = flatOutput(archiveValidation: archiveValidation)
        guard !isPinEditing, !imageTranslation.showsTranslation else { return image }
        return ScreenshotShadowRendering.image(image, style: shadowStyle)
    }
    /// Shares export semantics with the capture bar: finalize stitching first, then invoke the standard screenshot export path.
    /// `failed` runs when an action that outputs without showing the editor fails, so the caller can show the editor and
    /// keep the image; a save reports that once its background write has finished.
    func performScrollAction(_ action: ScreenshotScrollAction, failed: @escaping () -> Void = {}) {
        switch action {
        case .edit: break
        case .copy: copyImage()
        case .save: save(chosen: nil, failed: failed)
        case .saveTo(let url): save(chosen: url, failed: failed)
        case .ocr: ocrImage()
        case .pin: pinImage()
        case .deliver(let request): deliverScreenshot(request)
        }
        switch action {
        case .copy, .deliver: if !editingFinished { failed() }
        case .edit, .save, .saveTo, .ocr, .pin: break
        }
    }
    private func exportOutput(archiveValidation: ((Bool) -> Void)? = nil) -> NSImage? {
        if imageTranslation.showsTranslation { return imageTranslation.result?.streamingExportImage() }
        if isImageTranslationActive, imageTranslation.result != nil {
            dismissColorPanel()
            canvas.commitText()
            return ScreenshotShadowRendering.image(canvas.untranslatedImage(forceBands: true), style: shadowStyle)
        }
        return output(archiveValidation: archiveValidation)
    }

    private func outputForShelfAction(_ action: ScreenshotShelfExportAction) -> (image: NSImage, archive: Bool)? {
        var archive = false
        let validate: ((Bool) -> Void)? = (onScreenshotShelfExport != nil || onScreenshotShelfBackingExport != nil)
            && !isImageTranslationActive && !isPinEditing && canOfferScreenshotShelfExport() ? { archive = $0 } : nil
        let image = action == .pin && !imageTranslation.showsTranslation
            ? flatOutput(archiveValidation: validate) : exportOutput(archiveValidation: validate)
        return image.map { ($0, archive) }
    }

    private func completeShelfAction(_ action: ScreenshotShelfExportAction, output: (image: NSImage, archive: Bool),
                                     backing: ScreenshotClipboardBacking? = nil,
                                     savedFile: URL? = nil, playsCompletionSound: Bool = true) {
        guard !editingFinished else { return }
        if output.archive {
            if let backing, let onScreenshotShelfBackingExport {
                onScreenshotShelfBackingExport(action, backing, savedFile)
            } else {
                onScreenshotShelfExport?(action, output.image, savedFile)
            }
        }
        didExport(output.image, playsCompletionSound: playsCompletionSound)
    }

    func configureDelivery(_ targets: [ScreenshotDeliveryTarget], coordinator: ScreenshotDeliveryCoordinator) {
        toolbarUI.deliveryButtons.setTargets(targets) { [weak self, weak coordinator] target, button in
            guard let self, let coordinator, !self.editingFinished, !self.isImageTranslationActive else { return }
            self.deliverScreenshot(coordinator.begin(target, from: button))
        }
        fitToolbar()
    }

    private func copyOutput() -> (output: (image: NSImage, archive: Bool), backing: ScreenshotClipboardBacking?)? {
        guard !editingFinished else { return nil }
        let concealed = concealForExport()
        guard let output = outputForShelfAction(.copy) else { revealAfterFailedExport(concealed); return nil }
        let result = clipboardWriter(output.image)
        guard result.copied else { revealAfterFailedExport(concealed); return nil }
        return (output, result.backing)
    }

    /// Hides the editor and its visible panels before rendering the output, so confirming dismisses the interface at once.
    /// Rendering reads the document, not the windows, and the windows close right after a successful export.
    private func concealForExport() -> [NSWindow] {
        guard !isPinEditing, let window, window.isVisible else { return [] }
        let visible = [window, toolbarPanel, sizePanel].compactMap { $0 }.filter(\.isVisible)
        visible.reversed().forEach { $0.orderOut(nil) }
        CATransaction.flush()
        return visible
    }

    private func revealAfterFailedExport(_ concealed: [NSWindow]) {
        guard !editingFinished, let window, concealed.contains(window) else { return }
        window.makeKeyAndOrderFront(nil)
        concealed.filter { $0 !== window }.forEach { $0.orderFront(nil) }
    }

    @objc private func copyImage() {
        guard let copy = copyOutput() else { return }
        completeShelfAction(.copy, output: copy.output, backing: copy.backing)
    }

    private func deliverScreenshot(_ request: ScreenshotDeliveryRequest) {
        guard !editingFinished else { return }
        guard let copy = copyOutput() else { request.cancel(); return }
        let lease = pasteboard.changeCount
        let owner = window
        onDeliveryCopy?()
        completeShelfAction(.copy, output: copy.output, backing: copy.backing)
        request.copied(clipboardLease: lease, editorWindow: owner)
    }
    @objc private func shareImage(_ sender:NSButton) {
        guard let image = exportOutput() else { return }
        ScreenshotSharingSession.present(image,from:sender,current:&sharing,additionalWindows:sharingCompanionWindow.map{[$0]} ?? [],serviceChosen:{ [weak self] in
            self?.didExport(image);self?.close()
        })
    }
    @objc private func saveImage() { save(chosen: nil, failed: nil) }

    /// Hides the editor once the destination is known and writes in the background; the editor closes when the file
    /// exists, or comes back with the failure alert so the image can be saved again or copied.
    private func save(chosen: URL?, failed: (() -> Void)?) {
        guard !editingFinished, !saveInProgress, window?.attachedSheet == nil else { return }
        guard let output = outputForShelfAction(.save) else { failed?(); return }
        var concealed: [NSWindow] = []
        saveOutput(output.image, window?.isVisible == true ? window : nil, savePreferences, chosen, { [weak self] in
            guard let self else { return }
            self.saveInProgress = true
            concealed = self.concealForExport()
        }) { result in
            // Held strongly until the write lands: a direct long-capture save has no window keeping the editor alive,
            // and its shelf entry, sound and failure fallback all run from here.
            self.saveInProgress = false
            switch result {
            case .success(let outcome):
                self.completeShelfAction(.save, output: output, backing: outcome.backing, savedFile: outcome.url)
            case .failure:
                guard !self.editingFinished else { return }
                self.revealAfterFailedExport(concealed)
                failed?()
                self.presentSaveFailure(self.window)
            }
        }
    }
    @objc private func pinImage() {
        guard let onPin, let output = outputForShelfAction(.pin) else { return }
        let placement = canvas.enclosingScrollView == nil
            ? window.map { $0.convertToScreen(canvas.convert(canvas.bounds, to: nil)) }
            : nil
        onPin(output.image, placement)
        completeShelfAction(.pin, output: output, playsCompletionSound: false)
    }
    @objc private func ocrImage(){if let onOCR {let image=flatOutput();onOCR(image);didExport(image)}}
    /// Long capture reads the screen again, so the editor only settles its pending input instead of rendering an export.
    @objc private func scrollImage(){dismissColorPanel();canvas.commitText();onScroll?()}
    @objc private func recordScreen(){dismissColorPanel();canvas.commitText();onRecord?()}

    private func configureImageTranslationControls() {
        translationToolbarUI.hasOptions = false
        let bar = translationToolbarUI.primary
        func addAction(_ symbol: String, _ key: String, _ action: Selector) -> ScreenshotToolbarButton {
            let button = ScreenshotToolbarButton(symbol: symbol, title: L10n.text(key), target: self, action: action)
            bar.addArrangedSubview(button)
            imageTranslationActions.append((button, key))
            return button
        }
        imageTranslationMode.segmentCount = 2
        imageTranslationMode.trackingMode = .selectOne
        imageTranslationMode.target = self
        imageTranslationMode.action = #selector(changeImageTranslationMode)
        imageTranslationMode.controlSize = .small
        imageTranslationStatus.lineBreakMode = .byTruncatingTail
        imageTranslationStatus.maximumNumberOfLines = 1
        imageTranslationStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageTranslationStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let errorSymbol = Design.Icon.symbol("exclamationmark.circle", description: "")
        imageTranslationErrorIcon.image = errorSymbol?.withSymbolConfiguration(
            .init(pointSize: NSFont.smallSystemFontSize, weight: .regular))
        imageTranslationErrorIcon.setAccessibilityElement(false)
        translationToolbarUI.options.spacing = Design.Space.xs
        translationToolbarUI.options.addArrangedSubview(imageTranslationErrorIcon)
        translationToolbarUI.options.addArrangedSubview(imageTranslationStatus)
        imageTranslationProgress.style = .spinning
        imageTranslationProgress.controlSize = .small
        imageTranslationProgress.isDisplayedWhenStopped = false
        imageTranslationProgress.isHidden = true
        imageTranslationProgress.setAccessibilityElement(false)
        imageTranslationProgress.translatesAutoresizingMaskIntoConstraints = false
        imageTranslationRun.addSubview(imageTranslationProgress)
        NSLayoutConstraint.activate([
            imageTranslationProgress.centerXAnchor.constraint(equalTo: imageTranslationRun.centerXAnchor),
            imageTranslationProgress.centerYAnchor.constraint(equalTo: imageTranslationRun.centerYAnchor),
            imageTranslationProgress.widthAnchor.constraint(equalToConstant: 16),
            imageTranslationProgress.heightAnchor.constraint(equalToConstant: 16)
        ])
        imageTranslationRunImage = imageTranslationRun.image
        imageTranslationMore.target = self
        imageTranslationMore.action = #selector(showImageTranslationMenu(_:))
        imageTranslationRun.target = self
        imageTranslationRun.action = #selector(rerunOrCancelImageTranslation)
        bar.addArrangedSubview(imageTranslationMode)
        bar.setCustomSpacing(Design.Space.s, after: imageTranslationMode)
        bar.addArrangedSubview(imageTranslationRun)
        bar.setCustomSpacing(Design.Space.s, after: imageTranslationRun)
        imageTranslationCopyButton = addAction("doc.on.doc", "imageTranslation.copyTranslated", #selector(copyImage))
        imageTranslationSaveButton = addAction("square.and.arrow.down", "saveScreenshot", #selector(saveImage))
        let edit = addAction("square.and.pencil", "editImage", #selector(leaveImageTranslation))
        bar.setCustomSpacing(Design.Space.s, after: edit)
        bar.addArrangedSubview(imageTranslationMore)
        _ = addAction("xmark", "cancelScreenshot", #selector(cancelEditing))
        imageTranslation.onChange = { [weak self] in
            guard let self else { return }
            // Keep scanning until the translated image is final, failed, or cancelled.
            switch self.imageTranslation.state {
            case .recognizing, .translating, .compositing: self.canvas.setImageTranslationScanning(true)
            case .idle, .ready, .failed: self.canvas.setImageTranslationScanning(false)
            }
            self.canvas.translationLayout = self.imageTranslation.displayedLayout
            self.canvas.allowsTranslationComparison = self.imageTranslation.showsTranslation
            self.updateControls()
        }
        canvas.hasUnplacedTranslation = { [weak self] point in
            self?.imageTranslationBlock(at: point, unplacedOnly: true) != nil
        }
        canvas.onTranslationBlockClick = { [weak self] point, unplacedOnly in
            self?.showImageTranslationComparison(at: point, unplacedOnly: unplacedOnly) ?? false
        }
    }

    private func updateImageTranslationControls() {
        let available = makeImageTranslationPlan != nil && !isPinEditing
        actionButtons[.imageTranslation]?.isHidden = !available || !toolbarPreferences.item(.imageTranslation).visible
        if toolbarUI.isHidden != isImageTranslationActive {
            if isImageTranslationActive { sizePanel?.orderOut(nil) }
            else if window?.isVisible == true { sizePanel?.orderFrontRegardless() }
        }
        toolbarUI.isHidden = isImageTranslationActive
        translationToolbarUI.isHidden = !isImageTranslationActive
        let busy = isImageTranslationActive && imageTranslation.isRunning
        if imageTranslationProgress.isHidden == busy {
            imageTranslationProgress.isHidden = !busy
            if busy { imageTranslationProgress.startAnimation(nil) }
            else { imageTranslationProgress.stopAnimation(nil) }
        }
        guard isImageTranslationActive else { return }
        let hasResult = imageTranslation.result != nil
        imageTranslationRun.image = busy ? nil : imageTranslationRunImage
        imageTranslationRun.updateLocalizedLabel(L10n.text(busy ? "cancel" : "imageTranslation.rerun"))
        imageTranslationRun.isEnabled = selectionOverlay?.isDraggingSelection != true
        for item in imageTranslationActions {
            let key = item.titleKey == "imageTranslation.copyTranslated" && !imageTranslation.showsTranslation
                ? "imageTranslation.copyOriginal" : item.titleKey
            item.button.updateLocalizedLabel(L10n.text(key))
        }
        imageTranslationCopyButton?.isEnabled = hasResult
        imageTranslationSaveButton?.isEnabled = hasResult
        imageTranslationMode.setLabel(L10n.text("imageTranslation.original"), forSegment: 0)
        imageTranslationMode.setLabel(L10n.text("imageTranslation.translated"), forSegment: 1)
        imageTranslationMode.setSelectedSegment(imageTranslation.showsTranslation ? 1 : 0, animated: false)
        imageTranslationMode.setEnabled(hasResult, forSegment: 0)
        imageTranslationMode.setEnabled(imageTranslation.result?.hasTranslation == true, forSegment: 1)
        imageTranslationMode.setAccessibilityLabel(L10n.text("imageTranslation.action"))
        imageTranslationMore.updateLocalizedLabel(L10n.text("imageTranslation.more"))
        if case .failed(let issue) = imageTranslation.state { updateImageTranslationStatus(issue) }
        else { updateImageTranslationStatus(nil) }
    }

    private func updateImageTranslationStatus(_ issue: LocalizedMessage?) {
        let wasVisible = translationToolbarUI.hasOptions
        let palette = ThemeManager.shared.palette
        let message = issue?.text ?? ""
        imageTranslationErrorIcon.contentTintColor = palette.error
        imageTranslationStatus.textColor = palette.inkSecondary
        imageTranslationStatus.stringValue = message
        imageTranslationStatus.toolTip = message.isEmpty ? nil : message
        translationToolbarUI.hasOptions = issue != nil
        guard let surface = translationToolbarUI.optionsSurface else { return }
        if issue == nil { surface.layer?.removeAnimation(forKey: "imageTranslationStatus") }
        if issue != nil, !wasVisible, !Design.Motion.reduced {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = Design.Motion.fast
            surface.layer?.add(fade, forKey: "imageTranslationStatus")
        }
    }

    private func selectedImageTranslationPlan() throws -> ImageTranslationPlan {
        if let id = preferences.imageTranslationService {
            guard let makeAlternateImageTranslationPlan else {
                throw TranslationError.configuration(.key("thisServiceIsNoLongerAvailableSelect"))
            }
            return try makeAlternateImageTranslationPlan(id)
        }
        guard let makeImageTranslationPlan else {
            throw TranslationError.configuration(.key("imageTranslation.noService"))
        }
        return try makeImageTranslationPlan()
    }

    @objc func beginImageTranslation() {
        guard makeImageTranslationPlan != nil, !isPinEditing, !editingFinished, !imageTranslation.isRunning,
              selectionOverlay?.isDraggingSelection != true else { return }
        cancelRedaction(refresh: false)
        imageTranslationSelectionChanged = false
        imageTranslationSelectionTask?.cancel()
        imageTranslationSelectionTask = nil
        isImageTranslationActive = true
        dismissColorPanel()
        canvas.endParameterChange()
        canvas.commitText()
        canvas.selected = nil
        canvas.tool = nil
        imageTranslationPopover?.close()
        do {
            let plan = try selectedImageTranslationPlan()
            imageTranslationDefaultTarget = plan.target
            invalidateImageTranslationIfEdited()
            imageTranslationSource = currentImageTranslationSource
            let size = canvas.bounds.size
            let redactions = canvas.document.visible.filter { $0.tool == .mosaic }.map { stroke in
                let rect = stroke.rect
                return CGRect(x: rect.minX / size.width, y: rect.minY / size.height,
                              width: rect.width / size.width, height: rect.height / size.height)
            }
            let recognizer = ImageTranslationLocalRecognizer(primary: imageTranslationLocalRecognizer, redactions: redactions)
            let sourceImage = canvas.document.visible.isEmpty && canvas.outputCornerRadius == 0 ? canvas.image : canvas.untranslatedImage()
            imageTranslation.start(
                sourceImage,
                plan: plan, source: nil, target: imageTranslationTarget,
                redactions: redactions,
                recognize: recognizer
            ) { [weak self] texts, source, target in
                guard let self, let view = self.window?.contentView, #available(macOS 15, *) else {
                    throw CancellationError()
                }
                let host = self.appleImageTranslationHost as? ImageAppleTranslationHost ?? ImageAppleTranslationHost()
                self.appleImageTranslationHost = host
                return try await host.translate(texts: texts, source: source, target: target, in: view)
            }
        } catch { imageTranslation.fail(error) }
    }

    private var currentImageTranslationSource: ImageTranslationSource {
        ImageTranslationSource(image: canvas.image, strokes: canvas.document.visible, cornerRadius: canvas.outputCornerRadius)
    }

    private func invalidateImageTranslationIfEdited() {
        guard let source = imageTranslationSource, source != currentImageTranslationSource else { return }
        imageTranslationSource = nil
        imageTranslationPopover?.close()
        imageTranslation.reset()
    }

    private func imageTranslationSelectionDidChange() {
        invalidateImageTranslationIfEdited()
        guard isImageTranslationActive else { return }
        imageTranslationSelectionChanged = true
        imageTranslationSelectionTask?.cancel()
        updateControls()
        guard selectionOverlay?.isDraggingSelection != true else { return }
        imageTranslationSelectionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.translateUpdatedSelection()
        }
    }

    private func translateUpdatedSelection() {
        guard imageTranslationSelectionChanged, isImageTranslationActive else {
            if isImageTranslationActive { updateControls() }
            return
        }
        beginImageTranslation()
    }

    @objc private func rerunOrCancelImageTranslation() {
        if imageTranslation.isRunning {
            imageTranslation.cancel()
        } else {
            restartImageRecognition()
        }
    }

    @objc private func startOrCancelImageTranslation() {
        if imageTranslation.isRunning { imageTranslation.cancel() }
        else if imageTranslation.result != nil { imageTranslation.setShowsTranslation(!imageTranslation.showsTranslation) }
        else { beginImageTranslation() }
    }

    @objc private func leaveImageTranslation() {
        if imageTranslation.showsTranslation, let window, let onEditTranslatedImage {
            guard let image = exportOutput(), let editorContext else { return }
            let placement = window.convertToScreen(canvas.convert(canvas.bounds, to: nil))
            let context = switch editorContext {
            case .selection(let capture):
                ScreenshotCenteredEditorContext(screenFrame: capture.screenFrame,
                                                background: capture.backgroundImage ?? capture.image, placement: placement)
            case .centered(let editor):
                ScreenshotCenteredEditorContext(screenFrame: editor.screenFrame, background: editor.background, placement: placement)
            }
            guard let replacement = onEditTranslatedImage(image, context, captureRect),
                  replacement.isVisible else { return }
            // Draw the replacement before removing the preview so the original screen cannot show through.
            replacement.displayIfNeeded()
            CATransaction.flush()
            close()
            return
        }
        isImageTranslationActive = false
        imageTranslationSelectionTask?.cancel()
        imageTranslationSelectionTask = nil
        imageTranslationSelectionChanged = false
        imageTranslationPopover?.close()
        imageTranslationSource = nil
        imageTranslation.reset()
        window?.makeFirstResponder(canvas)
    }

    private func performImageTranslationShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if flags.isEmpty, event.keyCode == 53 { cancelEditing(); return true }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c",
           let text = canvas.selectedTranslationText, !text.isEmpty {
            if !event.isARepeat { translatedTextWriter(text) }
            return true
        }
        guard let action = toolbarPreferences.action(for: event, context: .screenshotEdit) else {
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c", imageTranslation.result != nil {
                if !event.isARepeat { copyImage() }
                return true
            }
            return false
        }
        if action == .imageTranslation {
            if !event.isARepeat { startOrCancelImageTranslation() }
            return true
        }
        guard imageTranslation.result != nil else { return false }
        switch action {
        case .save: if !event.isARepeat { saveImage() }
        case .copy: if !event.isARepeat { copyImage() }
        default: return false
        }
        return true
    }

    @objc private func changeImageTranslationMode() {
        imageTranslationPopover?.close()
        if imageTranslationMode.selectedSegment == 1 {
            canvas.commitText()
            canvas.selected = nil
            canvas.tool = nil
        }
        imageTranslation.setShowsTranslation(imageTranslationMode.selectedSegment == 1)
    }

    @objc private func showImageTranslationMenu(_ sender: NSButton) {
        let menu = imageTranslationMenu()
        sender.state = .on
        defer { sender.state = .off }
        menu.popUp(positioning: nil, at: CGPoint(x: sender.bounds.minX, y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY), in: sender)
    }

    func imageTranslationMenu() -> NSMenu {
        let menu = NSMenu()
        let languages = NSMenu()
        for code in [LanguageCatalog.automatic] + LanguageCatalog.codes {
            languages.addItem(translationMenuItem(LanguageCatalog.name(code), action: #selector(setImageTranslationTarget(_:)),
                                                   value: code, checked: code == (imageTranslationTarget ?? imageTranslationDefaultTarget)))
        }
        let target = imageTranslation.effectiveTargetLanguage ?? imageTranslationTarget ?? imageTranslationDefaultTarget
        menu.addItem(translationSubmenu("targetLanguage", value: LanguageCatalog.name(target), menu: languages))

        let translation = NSMenu()
        let services = imageTranslationServices()
        let translationChoice = preferences.imageTranslationService
        translation.addItem(translationMenuItem(L10n.text("imageTranslation.firstService"), action: #selector(setImageTranslationService(_:)),
                                                checked: translationChoice == nil))
        for service in services where service.enabled && service.provider != .dictionary {
            translation.addItem(translationMenuItem(service.displayName, action: #selector(setImageTranslationService(_:)),
                                                    value: service.id, checked: translationChoice == service.id))
        }
        if onOpenImageTranslationSettings != nil {
            translation.addItem(.separator())
            translation.addItem(translationMenuItem(L10n.text("imageTranslation.serviceSettings"), action: #selector(openImageTranslationSettings)))
        }
        let activeService = if let translationChoice { services.first { $0.id == translationChoice } } else { services.first }
        menu.addItem(translationSubmenu("imageTranslation.translationService",
                                        value: activeService?.displayName ?? L10n.text("notConfigured"), menu: translation))

        return menu
    }

    private func translationMenuItem(_ title: String, action: Selector, value: Any? = nil, checked: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        item.state = checked ? .on : .off
        return item
    }

    private func translationSubmenu(_ titleKey: String, value: String, menu: NSMenu) -> NSMenuItem {
        let title = L10n.text(titleKey)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let font = NSFont.menuFont(ofSize: 0)
        var shortValue = String(value.prefix(80))
        while (shortValue as NSString).size(withAttributes: [.font: font]).width > 100, !shortValue.isEmpty {
            shortValue.removeLast()
        }
        if shortValue != value {
            shortValue += "…"
            item.toolTip = value
        }
        let label = NSMutableAttributedString(string: title + "\u{2002}")
        label.append(NSAttributedString(string: shortValue, attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
        item.attributedTitle = label
        item.submenu = menu
        return item
    }

    @objc private func setImageTranslationService(_ item: NSMenuItem) {
        let choice = item.representedObject as? TranslationProviderID
        guard choice != preferences.imageTranslationService else { return }
        preferences.imageTranslationService = choice
        if case .recognizing = imageTranslation.state {
            do {
                let plan = try selectedImageTranslationPlan()
                if imageTranslation.setPendingPlan(plan) {
                    imageTranslationDefaultTarget = plan.target
                    updateControls()
                    return
                }
            } catch {
                imageTranslation.fail(error)
                return
            }
        }
        imageTranslation.cancel()
        beginImageTranslation()
    }

    private func restartImageRecognition() {
        imageTranslationPopover?.close()
        imageTranslation.reset()
        beginImageTranslation()
    }

    @objc private func setImageTranslationTarget(_ item: NSMenuItem) {
        guard let code = item.representedObject as? String,
              code != (imageTranslationTarget ?? imageTranslationDefaultTarget) else { return }
        imageTranslationTarget = code
        if imageTranslation.setPendingTarget(code) { updateControls(); return }
        imageTranslation.cancel()
        beginImageTranslation()
    }

    @objc private func openImageTranslationSettings() { showImageTranslationSettings(onOpenImageTranslationSettings) }

    private func showImageTranslationSettings(_ open: (() -> NSWindow?)?) {
        guard imageTranslationSettingsObserver == nil, let settings = open?() else { return }
        toolbarPanel?.orderOut(nil)
        sizePanel?.orderOut(nil)
        window?.orderOut(nil)
        imageTranslationSettingsObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: settings, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let observer = self.imageTranslationSettingsObserver { NotificationCenter.default.removeObserver(observer) }
                self.imageTranslationSettingsObserver = nil
                self.showWindow(nil)
            }
        }
    }

    private func imageTranslationBlock(at point: CGPoint, unplacedOnly: Bool) -> ImageTranslationBlock? {
        guard let result = imageTranslation.result else { return nil }
        return result.blocks.enumerated().first { index, block in
            block.translation != nil && block.translation != block.original
                && (!unplacedOnly || !result.layout.rendersBlock(index))
                && ImageTranslationRenderer.pixelRect(block.rect, size: canvas.bounds.size).contains(point)
        }?.element
    }

    private func showImageTranslationComparison(at point: CGPoint, unplacedOnly: Bool) -> Bool {
        guard let block = imageTranslationBlock(at: point, unplacedOnly: unplacedOnly),
              let translation = block.translation else { return false }
        imageTranslationPopover?.close()
        let pairs = [
            (L10n.text("imageTranslation.originalText"), block.original),
            (L10n.text("imageTranslation.translatedText"), translation)
        ]
        let text = NSMutableAttributedString()
        for (index, pair) in pairs.enumerated() {
            text.append(NSAttributedString(string: (index == 0 ? "" : "\n\n") + pair.0 + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor
            ]))
            text.append(NSAttributedString(string: pair.1, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.labelColor
            ]))
        }
        let scrollingView = NSTextView.scrollableTextView()
        guard let textView = scrollingView.documentView as? NSTextView else { return false }
        scrollingView.drawsBackground = false
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.textStorage?.setAttributedString(text)
        let viewController = NSViewController()
        viewController.view = scrollingView
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = viewController
        let textSize = text.boundingRect(with: NSSize(width: 258, height: CGFloat.greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        popover.contentSize = NSSize(width: 290, height: min(280, max(92, ceil(textSize.height) + 32)))
        imageTranslationPopover = popover
        popover.show(relativeTo: ImageTranslationRenderer.pixelRect(block.rect, size: canvas.bounds.size), of: canvas, preferredEdge: .maxY)
        return true
    }
}

@MainActor final class ScreenshotEditorCanvas:ThemedDrawingView,NSTextViewDelegate {
    var translationLayout: ImageTranslationRenderer.Layout? {
        didSet {
            if translationLayout == nil { translationSelection = nil; translationMouseAnchor = nil }
            needsDisplay = true
        }
    }
    private var translationSelection: ImageTranslationSelection?
    private var translationMouseAnchor: CGPoint?
    private var translationDragged = false
    var selectedTranslationText: String? {
        guard let translationSelection else { return nil }
        return translationLayout?.selectedText(translationSelection)
    }

    private func translationPixelPoint(_ point: CGPoint, layout: ImageTranslationRenderer.Layout) -> CGPoint {
        CGPoint(x: point.x * layout.pixelSize.width / max(1, bounds.width),
                y: point.y * layout.pixelSize.height / max(1, bounds.height))
    }
    var hasUnplacedTranslation: ((CGPoint) -> Bool)?
    var onTranslationBlockClick: ((CGPoint, Bool) -> Bool)?
    var allowsTranslationComparison = false
    override func applyTheme(_ palette: ThemePalette) {
        super.applyTheme(palette)
        textView?.insertionPointColor = palette.accent
        if layersOverlay.superview === self { layersOverlay.needsDisplay = true }
        let hasActiveBrush = highlighterCursor.map { NSCursor.current === $0 } ?? false
        highlighterCursor = nil
        if hasActiveBrush && highlighterActive { setHighlighterCursor(height: highlighterCursorHeight) }
    }

    private(set) var image:NSImage
    var showsBackdropDirectly = false { didSet { updateBaseLayer() } }
    var outputCornerRadius: CGFloat = 0 { didSet { updateOutputClip(); needsDisplay = true } }
    private var translationScanLayer: CALayer?
    private var fadingTranslationScanLayer: CALayer?

    func setImageTranslationScanning(_ active: Bool) {
        guard active, let layer, !bounds.isEmpty else {
            dismissImageTranslationScan()
            return
        }
        guard translationScanLayer == nil else { return }
        // A restart replaces the previous scan outright instead of stacking two veils.
        fadingTranslationScanLayer?.removeFromSuperlayer()
        fadingTranslationScanLayer = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var accent = CGColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            accent = (theme.accent.usingColorSpace(.sRGB) ?? theme.accent).cgColor
        }
        func tint(_ alpha: CGFloat) -> CGColor { accent.copy(alpha: alpha) ?? accent }

        let container = CALayer()
        container.frame = bounds
        container.masksToBounds = true
        container.zPosition = 10
        // A faint veil marks the image as busy without hiding the text being read.
        let veil = CALayer()
        veil.frame = container.bounds
        veil.backgroundColor = CGColor(gray: 0, alpha: 0.10)
        container.addSublayer(veil)
        layer.addSublayer(container)
        translationScanLayer = container
        // Reduce Motion shows and removes a static veil.
        guard !Design.Motion.reduced else { return }
        let fadeIn = CABasicAnimation(keyPath: "opacity")
        fadeIn.fromValue = 0
        fadeIn.duration = Design.Motion.standard
        container.add(fadeIn, forKey: "fadeIn")

        let width = bounds.width
        let flipped = layer.isGeometryFlipped
        // Sign of the visual "up" direction in layer coordinates.
        let up: CGFloat = flipped ? -1 : 1
        let haloHeight: CGFloat = 18
        // Each pass enters above the top edge and leaves below the bottom edge, so the restart is never visible.
        let top = (flipped ? 0 : bounds.height) + up * haloHeight / 2
        let bottom = (flipped ? bounds.height : 0) - up * haloHeight / 2

        // The beam is a zero-height anchor; its sublayers are laid out around local y = 0.
        let beam = CALayer()
        beam.bounds = CGRect(x: 0, y: 0, width: width, height: 0)
        beam.position = CGPoint(x: width / 2, y: top)

        // Trailing light above the line: opaque at the line, fading upward. Its length follows the beam speed.
        let tail = CAGradientLayer()
        tail.anchorPoint = CGPoint(x: 0.5, y: 0)
        tail.bounds = CGRect(x: 0, y: 0, width: width, height: min(160, max(40, bounds.height * 0.32)))
        tail.position = CGPoint(x: width / 2, y: 0)
        tail.colors = [tint(0.26), tint(0.08), tint(0)]
        tail.locations = [0, 0.45, 1]
        tail.startPoint = CGPoint(x: 0.5, y: 0)
        tail.endPoint = CGPoint(x: 0.5, y: 1)
        tail.transform = CATransform3DMakeScale(1, 0, 1)

        // Symmetric halo keeps the line readable over light content.
        let halo = CAGradientLayer()
        halo.bounds = CGRect(x: 0, y: 0, width: width, height: haloHeight)
        halo.position = CGPoint(x: width / 2, y: 0)
        halo.colors = [tint(0), tint(0.42), tint(0)]

        // Bright core line with tapered ends.
        let core = CAGradientLayer()
        core.bounds = CGRect(x: 0, y: 0, width: width, height: 1.5)
        core.position = CGPoint(x: width / 2, y: 0)
        let coreColor = NSColor(cgColor: accent)?.blended(withFraction: 0.6, of: .white)?.cgColor
            ?? CGColor(gray: 1, alpha: 1)
        core.colors = [coreColor.copy(alpha: 0) ?? coreColor, coreColor, coreColor, coreColor.copy(alpha: 0) ?? coreColor]
        core.locations = [0, 0.1, 0.9, 1]
        core.startPoint = CGPoint(x: 0, y: 0.5)
        core.endPoint = CGPoint(x: 1, y: 0.5)

        beam.addSublayer(tail)
        beam.addSublayer(halo)
        beam.addSublayer(core)
        container.addSublayer(beam)

        // Top to bottom only, easing in and out of each pass, with a short rest off screen between passes.
        let pass = Design.Motion.screenshotRecognitionSweep
        let cycle = pass + Design.Motion.screenshotRecognitionRest
        let begin = beam.convertTime(CACurrentMediaTime(), from: nil)
        func repeating(_ animation: CAAnimation, on target: CALayer, key: String) {
            let group = CAAnimationGroup()
            group.animations = [animation]
            group.duration = cycle
            group.beginTime = begin
            group.repeatCount = .infinity
            target.add(group, forKey: key)
        }
        let travel = CABasicAnimation(keyPath: "position.y")
        travel.fromValue = top
        travel.toValue = bottom
        travel.timingFunction = CAMediaTimingFunction(controlPoints: 0.37, 0, 0.63, 1)
        travel.duration = pass
        repeating(travel, on: beam, key: "screenshotRecognitionSweep")

        // The tail stretches at full speed and shrinks to nothing at both ends of the pass.
        let stretch = CAKeyframeAnimation(keyPath: "transform.scale.y")
        stretch.values = [0, up, 0]
        stretch.keyTimes = [0, 0.5, 1]
        stretch.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
        stretch.duration = pass
        repeating(stretch, on: tail, key: "screenshotRecognitionTail")
    }

    private func dismissImageTranslationScan() {
        guard let scan = translationScanLayer else { return }
        translationScanLayer = nil
        guard !Design.Motion.reduced else { scan.removeFromSuperlayer(); return }
        // Fade out rather than cut, so a fast recognition still reads as finished.
        fadingTranslationScanLayer?.removeFromSuperlayer()
        fadingTranslationScanLayer = scan
        CATransaction.begin()
        CATransaction.setAnimationDuration(Design.Motion.standard)
        CATransaction.setCompletionBlock { [weak self] in
            scan.removeFromSuperlayer()
            if self?.fadingTranslationScanLayer === scan { self?.fadingTranslationScanLayer = nil }
        }
        scan.opacity = 0
        CATransaction.commit()
    }

    /// Drops any scan sized for the previous image without fading it over the new one.
    private func removeImageTranslationScanImmediately() {
        translationScanLayer?.removeFromSuperlayer()
        translationScanLayer = nil
        fadingTranslationScanLayer?.removeFromSuperlayer()
        fadingTranslationScanLayer = nil
    }

    private let outputClip = CAShapeLayer()
    var outputCornerRadii: CGSize {
        guard outputCornerRadius > 0 else { return .zero }
        let pixelSize: CGSize
        if let source = image.screenshotBands { pixelSize = source.pixelBounds.size }
        else if let raster = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            pixelSize = CGSize(width: raster.width, height: raster.height)
        } else { return .zero }
        return ScreenshotSelectionSizing.cornerRadii(outputCornerRadius, logicalSize: image.size, pixelSize: pixelSize)
    }
    private func updateOutputClip() {
        let radii = outputCornerRadii
        CATransaction.begin(); CATransaction.setDisableActions(true)
        outputClip.frame = bounds
        outputClip.contentsScale = window?.backingScaleFactor ?? 1
        outputClip.path = RoundedRectPath.make(bounds, cornerRadii: radii)
        outputClip.fillColor = Design.ScreenshotEditor.highlightFill.cgColor
        layer?.mask = outputCornerRadius > 0 ? outputClip : nil
        CATransaction.commit()
    }
    override var wantsUpdateLayer: Bool { image.screenshotBands == nil }
    // Must inspect newValue in the setter rather than didSet: on wantsUpdateLayer views, super.needsDisplay can still read false right after setting it to true.
    override var needsDisplay: Bool {
        get { super.needsDisplay }
        set {
            super.needsDisplay = newValue
            if newValue { syncContentView() }
        }
    }
    override func updateLayer() { updateBaseLayer() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateBaseLayer(); updateOutputClip(); syncContentView() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); updateOutputClip() }
    var document=ScreenshotEditorDocument() {
        didSet {
            if layersOverlay.superview === self { layersOverlay.needsDisplay = true }
            syncContentView()
        }
    }
    private lazy var contentView = ScreenshotEditorLayersOverlay { [weak self] in self?.drawCanvasContent() }
    private lazy var layersOverlay = ScreenshotEditorLayersOverlay { [weak self] in self?.drawLayersAboveTextEditor() }
    private var needsContentDrawing: Bool {
        image.screenshotBands == nil && (translationLayout != nil || !document.visible.isEmpty
            || document.preview != nil || placingAnnotation || textStroke != nil || selected != nil)
    }
    private func updateBaseLayer() {
        guard image.screenshotBands == nil, let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = showsBackdropDirectly ? nil : ScreenshotSaving.cgImage(image)
        layer.contentsGravity = .resize
        CATransaction.commit()
    }
    private func syncContentView() {
        if needsContentDrawing {
            if contentView.superview !== self {
                contentView.frame = bounds
                contentView.autoresizingMask = [.width, .height]
                if let first = subviews.first {
                    addSubview(contentView, positioned: .below, relativeTo: first)
                } else {
                    addSubview(contentView)
                }
            } else if contentView.frame != bounds {
                contentView.frame = bounds
            }
            contentView.needsDisplay = true
        } else if contentView.superview != nil {
            contentView.layer?.contents = nil
            contentView.removeFromSuperview()
        }
    }
    func releaseBackingResources() {
        cancelHighlighterRecognition()
        textLines = nil
        translationLayout = nil
        removeImageTranslationScanImmediately()
        contentView.layer?.contents = nil
        contentView.removeFromSuperview()
        layersOverlay.layer?.contents = nil
        layersOverlay.removeFromSuperview()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = nil
        layer?.mask = nil
        CATransaction.commit()
        image = NSImage(size: .zero)
        effects = ScreenshotEditorEffects(base: image)
    }
    private var effects: ScreenshotEditorEffects
    private var effectOrigin = CGPoint.zero
    private var sharedEffects = false
    var tool: ScreenshotEditorTool? = nil { didSet { prepareHighlighter() } }
    var arrowStyle: ScreenshotArrowStyle = .solid
    var pencilMode: ScreenshotPencilMode = .freehand { didSet { prepareHighlighter() } }
    var highlighterManualHeight = false
    private let lineRecognizer: ScreenshotTextLineRecognizing
    private var lineTask: Task<Void, Never>?
    private var textLines: [CGRect]?
    private var highlighterCursor: NSCursor?
    private var highlighterCursorHeight: CGFloat = 0
    var pencilFreehandOpacity: CGFloat = 1
    var pencilHighlighterOpacity: CGFloat = Design.ScreenshotEditor.highlighterOpacity
    func rememberPencilOpacity() {
        if pencilMode == .highlighter { pencilHighlighterOpacity = opacity }
        else { pencilFreehandOpacity = opacity }
    }
    private var highlighterActive: Bool { tool == .pencil && pencilMode == .highlighter }
    private func prepareHighlighter() {
        guard highlighterActive else { highlighterManualHeight = false; return }
        guard textLines == nil, lineTask == nil else { return }
        let recognizer = lineRecognizer
        let source = image
        lineTask = Task { [weak self] in
            let result: [CGRect]
            if let bands = source.screenshotBands {
                result = (try? await Self.recognizeHighlighterBands(bands, with: recognizer)) ?? []
            } else if let raster = source.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                result = (try? await recognizer.lines(in: raster)) ?? []
            } else { result = [] }
            guard !Task.isCancelled, let self else { return }
            self.textLines = result; self.lineTask = nil
        }
    }

    private static func recognizeHighlighterBands(_ bands: ScreenshotBandImage,
                                                  with recognizer: ScreenshotTextLineRecognizing) async throws -> [CGRect] {
        let slices = OCRVerticalTiling.slices(for: .long, height: bands.height)
        var result: [CGRect] = []
        for slice in slices {
            try Task.checkCancellation()
            guard let raster = bands.bitmap(rows: slice)?.makeImage() else { throw OCRFailure.imageUnavailable }
            for line in try await recognizer.lines(in: raster) {
                result.append(OCRVerticalTiling.originalBox(line, slice: slice, height: bands.height))
            }
        }
        return result
    }
    func cancelHighlighterRecognition() { lineTask?.cancel(); lineTask = nil }
    private func highlighterLine(at point: CGPoint) -> CGRect? {
        highlighterManualHeight ? nil : ScreenshotHighlighter.line(at: point, in: textLines ?? [], size: bounds.size)
    }
    func setPointer(at point: CGPoint) {
        if let cursor = overlayCursor?(point) {
            cursor.set()
            return
        }
        if let translationLayout {
            let hit = translationLayout.hit(translationPixelPoint(point, layout: translationLayout))
            (hit == nil ? NSCursor.arrow : NSCursor.iBeam).set()
            return
        }
        guard highlighterActive, editCursor(at: point) == .drawing else { editCursor(at: point).cursor.set(); return }
        let height = highlighterLine(at: point).map { $0.height + Design.ScreenshotEditor.highlighterTextPadding * 2 } ?? width
        setHighlighterCursor(height: height)
    }
    private func setHighlighterCursor(height: CGFloat) {
        if highlighterCursor == nil || highlighterCursorHeight != height {
            highlighterCursor = ScreenshotHighlighter.cursor(height: height, palette: theme)
            highlighterCursorHeight = height
        }
        highlighterCursor?.set()
    }
    var color=Design.ScreenshotEditor.defaultStrokeColor
    var textStyle: ScreenshotEditorTextStyle = .background
    var width:CGFloat=ScreenshotEditorTool.rectangle.defaultSize
    var opacity:CGFloat=1
    var fillOpacity = Design.ScreenshotEditor.defaultFillOpacity
    var highlightOpacity = Design.ScreenshotEditor.defaultFocusOpacity
    var visibleSpotlightOpacity: CGFloat {
        document.visible.last { $0.tool == .highlight && !$0.rect.isEmpty }?.opacity ?? highlightOpacity
    }

    func setSpotlightOpacity(_ opacity: CGFloat) {
        highlightOpacity = opacity
        guard var spotlight = document.visible.last(where: { $0.tool == .highlight && !$0.rect.isEmpty }) else { return }
        spotlight.opacity = opacity
        document.commit(spotlight)
        needsDisplay = true
        onChange?()
    }
    var filled=false,rounded=false,blurred=false,curved=false
    var fillHasBorder = false
    var dashed = false
    var cornerRadius = Design.ScreenshotEditor.defaultCornerRadius
    var marker: ScreenshotAnnotationMarker = .none
    var focusIsEllipse = false
    var nextAnnotationNumber: Int { (document.visible.filter { $0.tool == .text && $0.marker == .number }.map(\.serial).max() ?? 0) + 1 }
    var selected:UUID? { didSet { synchronizeTextChrome() } }
    var onChange:(()->Void)?
    var onCancel:(()->Void)?
    var onEmptyDoubleClick:(()->Bool)?
    var onInteraction: (() -> Void)?
    private var anchor=CGPoint.zero
    private var baseline:ScreenshotEditorStroke?
    private var resizeHandle: Int?
    private var dragged=false
    private var emptyClickDown: (point: CGPoint, timestamp: TimeInterval)?
    private var lastEmptyClick: (point: CGPoint, timestamp: TimeInterval)?
    private var samples=0
    private var textView:NSTextView?
    private var textStroke:ScreenshotEditorStroke?
    private(set) var placingAnnotation = false
    private let textChrome = ScreenshotTextEditorChrome()
    private var pointerTracking: NSTrackingArea?
    private var textResizeBaseline: ScreenshotEditorStroke?
    private var resizingTextLeft = false
    private var resizingWhileEditing = false
    var isPlacingAnnotation: Bool { placingAnnotation }
    var onRegionDragBegan: ((NSEvent) -> Void)?
    var onRegionDragged: ((NSEvent) -> Void)?
    var onRegionDragEnded: ((NSEvent) -> Void)?
    var overlayCursor: ((CGPoint) -> NSCursor?)?
    private var draggingRegion = false
    init(image:NSImage, lineRecognizer: ScreenshotTextLineRecognizing = ScreenshotTextLineRecognizer()) {
        self.lineRecognizer = lineRecognizer
        self.image=image; self.effects=ScreenshotEditorEffects(base:image)
        super.init(frame:NSRect(origin:.zero,size:image.size))
        clipsToBounds = true
        wantsLayer = image.screenshotBands == nil
        updateBaseLayer()
        syncContentView()
        textChrome.onResizeBegan = { [weak self] left in
            guard let self, !self.placingAnnotation else { return }
            self.onInteraction?()
            self.resizingWhileEditing = self.textView != nil
            if let editor = self.textView {
                self.beginParameterChange()
                editor.unmarkText()
                self.textDidChange(Notification(name: NSText.didChangeNotification))
                self.textResizeBaseline = self.textStroke
            } else {
                self.commitText()
                self.textResizeBaseline = self.document.visible.first { $0.id == self.selected && $0.tool == .text }
            }
            self.resizingTextLeft = left
        }
        textChrome.onResize = { [weak self] delta in self?.resizeText(by: delta) }
        textChrome.onMoveBegan = { [weak self] in
            guard let self, !self.placingAnnotation else { return }
            self.onInteraction?(); self.commitText(); self.resizingWhileEditing = false
            self.textResizeBaseline = self.document.visible.first { $0.id == self.selected && $0.tool == .text }
        }
        textChrome.onMove = { [weak self] delta in
            guard let self, var stroke = self.textResizeBaseline else { return }
            stroke.translateText(to: CGPoint(x: stroke.start.x+delta.x, y: stroke.start.y+delta.y))
            self.document.preview = stroke; self.synchronizeTextChrome(); self.needsDisplay = true
        }
        textChrome.onResizeEnded = { [weak self] in
            guard let self, self.textResizeBaseline != nil else { return }
            if self.resizingWhileEditing { self.endParameterChange(); self.window?.makeFirstResponder(self.textView) }
            else if let stroke = self.document.preview { self.document.commit(stroke) }
            self.resizingWhileEditing = false
            self.textResizeBaseline = nil; self.synchronizeTextChrome(); self.onChange?()
        }
        textChrome.onMoveEnded = textChrome.onResizeEnded
    }
    required init?(coder:NSCoder){nil}
    func useFrozenEffects(_ image: NSImage, origin: CGPoint) {
        effects = ScreenshotEditorEffects(base: image)
        effectOrigin = origin
        sharedEffects = true
    }
    func renderedImage() -> NSImage {
        untranslatedImage()
    }
    func untranslatedImage(forceBands: Bool = false, archiveValidation: ((Bool) -> Void)? = nil) -> NSImage {
        let strokes = document.visible
        if let bandImage = ScreenshotEditorRenderer.bandImage(base: image, strokes: strokes, effects: effects,
                                                               effectOrigin: effectOrigin, cornerRadiusPixels: outputCornerRadius,
                                                               forceBands: forceBands) {
            archiveValidation?(effects.canRenderMosaics(strokes))
            return bandImage
        }
        return ScreenshotEditorRenderer.image(base: image, strokes: strokes, effects: effects,
                                               effectOrigin: effectOrigin, cornerRadiusPixels: outputCornerRadius,
                                               archiveValidation: archiveValidation)
    }
    func replaceImage(_ image: NSImage, rebasing delta: CGPoint) {
        commitText()
        cancelHighlighterRecognition(); textLines = nil
        self.image = image
        removeImageTranslationScanImmediately()
        prepareHighlighter()
        if sharedEffects {
            effectOrigin.x -= delta.x; effectOrigin.y -= delta.y
        } else { effects = ScreenshotEditorEffects(base: image) }
        document.rebase(by: delta)
        frame.size = image.size
        updateBaseLayer()
        updateOutputClip()
        needsDisplay = true
    }
    var canApplyDetectedRedactions: Bool {
        baseline == nil && document.preview == nil && !document.isGrouping && !draggingRegion
    }

    func addDetectedRedactions(_ boxes: [CGRect]) {
        let existing = document.visible.filter { $0.tool == .mosaic }.map(\.rect)
        let strokes = ScreenshotRedactionScanner.unique(boxes, excluding: existing).map { box in
            var stroke = ScreenshotEditorStroke(id: UUID(), tool: .mosaic, start: box.origin,
                                               end: CGPoint(x: box.maxX, y: box.maxY), color: color, width: width, opacity: 1)
            stroke.blurred = blurred
            return stroke
        }
        guard !strokes.isEmpty else { return }
        document.commitBatch(strokes)
        needsDisplay = true
        onChange?()
    }

    @discardableResult func deleteSelected()->Bool {
        guard textView == nil,!placingAnnotation,let selected else{return false}
        endParameterChange();document.delete(selected)
        self.selected=nil;baseline=nil;resizeHandle=nil
        needsDisplay=true;onChange?();return true
    }
    override func keyDown(with event: NSEvent) {
        if [UInt16(51),117].contains(event.keyCode),event.modifierFlags.intersection([.command,.option,.control]).isEmpty,deleteSelected() {return}
        if event.keyCode == 53, placingAnnotation { commitText() }
        else if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if outputCornerRadius > 0, outputClip.path?.contains(local) == false { return nil }
        return super.hitTest(point)
    }
    override var acceptsFirstResponder:Bool{true}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        // Non-banded canvases use wantsUpdateLayer + lazy contentView to avoid allocating a full-size backing store.
        guard image.screenshotBands != nil else { return }
        drawCanvasContent()
    }
    private func drawCanvasContent(){
        let radii = outputCornerRadii
        if radii.width > 0 { NSBezierPath(roundedRect: bounds, xRadius: radii.width, yRadius: radii.height).addClip() }
        if let translationLayout, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.scaleBy(x: bounds.width / translationLayout.pixelSize.width, y: bounds.height / translationLayout.pixelSize.height)
            translationLayout.draw(in: context, selection: translationSelection,
                                   highlight: theme.accent.withAlphaComponent(0.22).cgColor)
            context.restoreGState()
        } else {
            if let bands = image.screenshotBands, let context = NSGraphicsContext.current?.cgContext {
                bands.draw(in: context, rect: bounds)
            }
            let strokes = document.visible
            let editingIndex = textStroke.flatMap { text in strokes.firstIndex { $0.id == text.id } }
            let range = editingIndex.map { 0..<($0 + 1) }
            ScreenshotEditorRenderer.draw(strokes, range: range, base: image, effects: effects, effectOrigin: effectOrigin)
            if let textStroke { ScreenshotEditorTextRendering.drawBackdrop(textStroke) }
            else if placingAnnotation, let preview = document.preview { ScreenshotEditorTextRendering.drawBackdrop(preview) }
        }
        if let selected,let stroke=document.visible.first(where:{$0.id==selected}), stroke.tool != .text {
            if stroke.tool != .line && stroke.tool != .arrow && stroke.tool != .pencil {
                theme.accent.setStroke();let outline=NSBezierPath(rect:stroke.rect);outline.lineWidth=1;outline.stroke()
            }
            for p in handles(stroke){theme.accent.setFill();NSRect(x:p.x-Design.ScreenshotEditor.handleSize/2,y:p.y-Design.ScreenshotEditor.handleSize/2,width:Design.ScreenshotEditor.handleSize,height:Design.ScreenshotEditor.handleSize).fill()}
        }
    }
    private func drawLayersAboveTextEditor() {
        guard let textStroke else { return }
        let strokes = document.visible
        guard let index = strokes.firstIndex(where: { $0.id == textStroke.id }) else { return }
        ScreenshotEditorRenderer.draw(strokes, range: (index + 1)..<strokes.count, base: image,
                                      effects: effects, effectOrigin: effectOrigin)
    }
    private func handleEmptyClick(_ event: NSEvent, at point: CGPoint, isEmpty: Bool) -> Bool {
        let previousClick = lastEmptyClick
        lastEmptyClick = nil
        emptyClickDown = nil
        guard isEmpty else { return false }
        // System clickCount can carry over from the selection overlay. Require a completed canvas click.
        if event.clickCount == 2, let previousClick,
           (0...NSEvent.doubleClickInterval).contains(event.timestamp - previousClick.timestamp),
           hypot(point.x - previousClick.point.x, point.y - previousClick.point.y) <= 4,
           onEmptyDoubleClick?() == true { return true }
        emptyClickDown = (point, event.timestamp)
        return false
    }

    private func beginRegionDrag(_ event: NSEvent) {
        guard let onRegionDragBegan else { return }
        draggingRegion = true
        NSCursor.closedHand.set()
        onRegionDragBegan(event)
    }

    override func mouseDown(with event:NSEvent){
        onInteraction?()
        let point = convert(event.locationInWindow, from: nil)
        if let translationLayout {
            let hit = translationLayout.hit(translationPixelPoint(point, layout: translationLayout))
            translationSelection = hit.map { ImageTranslationSelection(anchor: $0, focus: $0) }
            window?.makeFirstResponder(self)
            needsDisplay = true
            if hit != nil || (allowsTranslationComparison && hasUnplacedTranslation?(point) == true) {
                lastEmptyClick = nil
                emptyClickDown = nil
                translationMouseAnchor = point
                translationDragged = false
            } else if bounds.contains(point), !handleEmptyClick(event, at: point, isEmpty: true) {
                beginRegionDrag(event)
            }
            return
        }
        if allowsTranslationComparison, tool == nil, onTranslationBlockClick?(point, true) == true { return }
        let isEmpty = bounds.contains(point) && textView == nil && !placingAnnotation && tool != .text
            && !document.visible.contains { ScreenshotEditorGeometry.hit(point, stroke: $0)
                || (($0.tool == .rectangle || $0.tool == .ellipse) && ScreenshotEditorGeometry.path($0).contains(point)) }
        if handleEmptyClick(event, at: point, isEmpty: isEmpty) { return }
        if placingAnnotation, var stroke = document.preview {
            placingAnnotation = false
            stroke.translateText(to: point)
            beginTextEditing(stroke)
            return
        }
        if textView != nil {
            baseline = nil; resizeHandle = nil; dragged = false
            commitText(); selected = nil; window?.makeFirstResponder(self)
            return
        }
        commitText();window?.makeFirstResponder(self);anchor=point;dragged=false;samples=0
        if event.clickCount == 2, let stroke = document.visible.reversed().first(where: { $0.tool == .text && ($0.textEditorFrame.contains(anchor) || $0.hitsMarker(anchor)) }) {
            selected = stroke.id; beginTextEditing(stroke); return
        }
        if let selected,let stroke=document.visible.first(where:{$0.id==selected}),stroke.tool != .text,let handle=handles(stroke).firstIndex(where:{hypot(anchor.x-$0.x,anchor.y-$0.y)<=Design.ScreenshotEditor.handleSize}) {baseline=stroke;resizeHandle=handle;return}
        if let stroke = document.visible.reversed().first(where: { $0.tool == .text && $0.rect.contains(anchor) && !$0.hitsMarker(anchor) }) {
            selected = stroke.id; baseline = nil; resizeHandle = nil
            tool = .text; width = stroke.width; color = stroke.color
            marker = stroke.marker; textStyle = stroke.textStyle; opacity = stroke.opacity
            needsDisplay = true; onChange?(); return
        }
        if let stroke = document.visible.reversed().first(where: { ScreenshotEditorGeometry.hit(anchor, stroke: $0) || (($0.tool == .rectangle || $0.tool == .ellipse) && ScreenshotEditorGeometry.path($0).contains(anchor)) }) {
            selected = stroke.id; baseline = stroke; resizeHandle = stroke.tool == .text && stroke.hitsMarker(anchor) ? 0 : nil
            adoptOptions(from: stroke)
            if stroke.tool == .text, event.clickCount == 2 { beginTextEditing(stroke) }
            needsDisplay = true; onChange?(); return
        }
        let deselectingText=selected.flatMap{id in document.visible.first{$0.id==id}}?.tool == .text
        selected=nil;baseline=nil;resizeHandle=nil
        if deselectingText {needsDisplay=true;onChange?();return}
        guard let tool else {
            beginRegionDrag(event)
            needsDisplay = true; onChange?(); return
        }
        var stroke=ScreenshotEditorStroke(id:UUID(),tool:tool,start:anchor,end:anchor,color:color,width:width,opacity:tool == .highlight ? visibleSpotlightOpacity : opacity,filled:filled,rounded:rounded,blurred:blurred,curved:curved)
        stroke.arrowStyle = arrowStyle; stroke.pencilMode = pencilMode
        if tool == .line || tool == .arrow { stroke.opacity = 1 }
        if highlighterActive, let line = highlighterLine(at: anchor) {
            stroke.start.y = line.midY; stroke.end.y = line.midY
            stroke.width = line.height + Design.ScreenshotEditor.highlighterTextPadding * 2
        }
        stroke.fillHasBorder = fillHasBorder; stroke.dashed = dashed; stroke.cornerRadius = cornerRadius
        stroke.focusIsEllipse = focusIsEllipse
        if tool == .text {
            stroke.textStyle = textStyle; stroke.marker = marker; stroke.textLayoutBounds = bounds
            stroke.textMaximumWidth = min(Design.AnnotationEditor.maximumAutoWidth, bounds.width - stroke.start.x - Design.AnnotationEditor.inset)
            stroke.layoutText("")
            if marker != .none {
                stroke.markerAnchor = anchor
                stroke.serial = marker == .number ? nextAnnotationNumber : 0
                placingAnnotation = true; stroke.isPlacementPreview = true
                stroke.start = CGPoint(x: anchor.x + Design.ScreenshotEditor.annotationTextGap, y: anchor.y)
                stroke.textTopY = nil; stroke.layoutText("")
                document.preview = stroke
                updateTextChrome(for: stroke)
                needsDisplay = true
            } else { beginTextEditing(stroke) }
            return
        }
        document.preview=stroke;needsDisplay=true
    }
    override func mouseDragged(with event:NSEvent){
        if let translationLayout, let start = translationMouseAnchor {
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - start.x, point.y - start.y) >= 3 {
                translationDragged = true
            }
            if translationDragged, let selection = translationSelection,
               let hit = translationLayout.hit(translationPixelPoint(point, layout: translationLayout), nearest: true) {
                translationSelection = ImageTranslationSelection(anchor: selection.anchor, focus: hit)
                needsDisplay = true
            }
            return
        }
        emptyClickDown = nil; lastEmptyClick = nil
        if draggingRegion { NSCursor.closedHand.set(); onRegionDragged?(event); return }
        onInteraction?()
        if placingAnnotation { updateAnnotationPreview(at: convert(event.locationInWindow, from: nil)); return }
        let p=convert(event.locationInWindow,from:nil);dragged=true;samples+=1
        if !bounds.contains(p) { NSCursor.arrow.set() }
        else if let baseline { (resizeHandle == nil || baseline.tool == .text ? ScreenshotEditCursor.dragging : editCursor(at: anchor)).cursor.set() }
        else if highlighterActive { setHighlighterCursor(height: document.preview?.width ?? width) }
        if var stroke=baseline {
            if let handle=resizeHandle {
                if stroke.tool == .text, stroke.markerAnchor != nil {
                    if handle == 0 { stroke.markerAnchor = p }
                    else { stroke.translateText(to: p) }
                } else if stroke.tool == .line || stroke.tool == .arrow {
                    switch handle {case 0:stroke.start=p;case 1:stroke.end=p;case 2:stroke.control1=p;default:stroke.control2=p}
                } else if stroke.tool == .pencil {
                    if handle == 0 { stroke.start = p; if stroke.pencilMode == .highlighter { stroke.end.y = p.y } }
                    else {
                        stroke.end = p
                        if stroke.pencilMode == .highlighter { stroke.end.y = stroke.start.y }
                        else if !stroke.points.isEmpty { stroke.points[stroke.points.count - 1] = p }
                    }
                } else {
                    let rect=stroke.rect
                    var x1=rect.minX,y1=rect.minY,x2=rect.maxX,y2=rect.maxY
                    if [0,6,7].contains(handle){x1=p.x};if [2,3,4].contains(handle){x2=p.x}
                    if [0,1,2].contains(handle){y1=p.y};if [4,5,6].contains(handle){y2=p.y}
                    stroke.start=CGPoint(x:x1,y:y1);stroke.end=CGPoint(x:x2,y:y2)
                }
            } else if stroke.tool == .text {
                stroke.translateText(to: CGPoint(x: stroke.start.x + p.x - anchor.x, y: stroke.start.y + p.y - anchor.y))
            } else {stroke.translate(CGPoint(x:p.x-anchor.x,y:p.y-anchor.y))}
            document.preview=stroke
        } else if var stroke=document.preview {
            stroke.end = p
            if stroke.tool == .pencil {
                if stroke.pencilMode == .highlighter { stroke.end.y = stroke.start.y }
                else { stroke.points.append(p) }
            }
            if stroke.tool == .arrow, stroke.curved { stroke.resetCurveControls() }
            document.preview=stroke
        }
        synchronizeTextChrome(); needsDisplay=true
    }
    override func mouseUp(with event:NSEvent){
        if let start = translationMouseAnchor {
            translationMouseAnchor = nil
            if !translationDragged {
                let unplacedOnly = translationSelection == nil
                translationSelection = nil
                needsDisplay = true
                _ = onTranslationBlockClick?(start, unplacedOnly)
            }
            translationDragged = false
            return
        }
        if let click = emptyClickDown, bounds.contains(convert(event.locationInWindow, from: nil)) {
            lastEmptyClick = click
        }
        emptyClickDown = nil
        if draggingRegion { draggingRegion = false; onRegionDragEnded?(event); setPointer(at: convert(event.locationInWindow, from: nil)); return }
        if textView != nil || placingAnnotation { return }
        if let stroke = document.preview, stroke.tool == .text, baseline == nil {
            if dragged { beginTextEditing(stroke) }
            else { document.commit(stroke); selected = stroke.id; onChange?() }
            needsDisplay = true; return
        }
        if let stroke = document.preview, dragged, (baseline != nil || stroke.tool != .pencil || stroke.pencilMode == .highlighter || samples >= 6) {
            document.commit(stroke)
            selected = stroke.tool == .pencil && baseline == nil ? nil : stroke.id
        } else { document.preview = nil }
        baseline=nil;resizeHandle=nil;synchronizeTextChrome();setPointer(at: convert(event.locationInWindow, from: nil));needsDisplay=true;onChange?()
    }
    private func handles(_ stroke: ScreenshotEditorStroke)->[CGPoint] {
        if stroke.tool == .line || stroke.tool == .arrow {
            return [stroke.start,stroke.end]+(stroke.curved ? [stroke.control1 ?? stroke.start,stroke.control2 ?? stroke.end] : [])
        }
        if stroke.tool == .text { return stroke.markerAnchor.map { [$0] } ?? [] }
        if stroke.tool == .pencil { return stroke.pencilMode == .highlighter ? [stroke.start, stroke.end] : [] }
        let r=stroke.rect
        return [.init(x:r.minX,y:r.minY),.init(x:r.midX,y:r.minY),.init(x:r.maxX,y:r.minY),.init(x:r.maxX,y:r.midY),.init(x:r.maxX,y:r.maxY),.init(x:r.midX,y:r.maxY),.init(x:r.minX,y:r.maxY),.init(x:r.minX,y:r.midY)]
    }
    /// Edits annotations in a refocusable NSTextView, hiding the committed text while editing.
    private func beginTextEditing(_ original: ScreenshotEditorStroke) {
        var stroke = original
        stroke.isPlacementPreview = false; stroke.isEditingPreview = true; stroke.textLayoutBounds = bounds
        stroke.textMaximumWidth = min(Design.AnnotationEditor.maximumAutoWidth, bounds.width - stroke.start.x - Design.AnnotationEditor.inset)
        stroke.textBoxWidth = stroke.textBoxWidth ?? max(Design.AnnotationEditor.defaultWidth, stroke.rect.width)
        if stroke.textTopY == nil { stroke.textTopY = stroke.start.y + max(Design.AnnotationEditor.minimumHeight, stroke.rect.height) }
        stroke.layoutText(stroke.text)
        // Share TextKit 1 with measurement and export so switching layout engines mid-typing does not break IME composition.
        let editor = ScreenshotAnnotationTextView(usingTextLayoutManager:false)
        editor.frame=stroke.textGlyphFrame
        editor.isRichText = false; editor.drawsBackground = false
        editor.isHorizontallyResizable = false; editor.isVerticallyResizable = false
        editor.textContainerInset = .zero; editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = false; editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.containerSize = CGSize(width: stroke.textBoxWidth ?? stroke.rect.width, height: .greatestFiniteMagnitude)
        applyTextAppearance(stroke, to: editor)
        editor.string = stroke.text; editor.delegate = self
        textStroke = stroke; textView = editor
        editor.inputLayoutChanged={ [weak self] in self?.textDidChange(Notification(name:NSText.didChangeNotification)) }
        var hidden = stroke; hidden.text = ""; hidden.isEditingPreview = true; document.preview = hidden
        addSubview(editor)
        layersOverlay.frame = bounds
        layersOverlay.autoresizingMask = [.width, .height]
        addSubview(layersOverlay, positioned: .above, relativeTo: editor)
        layersOverlay.needsDisplay = true
        updateTextChrome(for: stroke)
        window?.makeFirstResponder(editor)
        if !stroke.text.isEmpty { editor.selectAll(nil) }
        textDidChange(Notification(name: NSText.didChangeNotification))
    }
    private func applyTextAppearance(_ stroke: ScreenshotEditorStroke, to editor: NSTextView) {
        let attributes = ScreenshotEditorTextRendering.attributes(for: stroke)
        let foreground = stroke.textStyle == .background ? ScreenshotAnnotationRendering.contrast(for: stroke.color) : stroke.color
        editor.font = Design.ScreenshotEditor.font(size: stroke.width)
        editor.textColor = foreground; editor.insertionPointColor = theme.accent
        editor.drawsBackground = false; editor.alignment = .left
        editor.typingAttributes = attributes
        if !editor.hasMarkedText(), let storage = editor.textStorage, storage.length > 0 { storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length)) }
    }
    private func adoptOptions(from stroke: ScreenshotEditorStroke) {
        tool = stroke.tool; width = stroke.width; color = stroke.color
        filled = stroke.filled; rounded = stroke.rounded; blurred = stroke.blurred; curved = stroke.curved
        if stroke.tool == .highlight { highlightOpacity = visibleSpotlightOpacity }
        opacity = stroke.opacity; fillHasBorder = stroke.fillHasBorder; dashed = stroke.dashed; cornerRadius = stroke.cornerRadius
        if stroke.shapeMode == .fill { fillOpacity = stroke.opacity }
        arrowStyle = stroke.arrowStyle; pencilMode = stroke.pencilMode
        marker = stroke.marker; focusIsEllipse = stroke.focusIsEllipse
        textStyle = stroke.textStyle
    }
    private func restoreSelectedOptions() {
        if let stroke = document.visible.first(where: { $0.id == selected }) { adoptOptions(from: stroke) }
        else { selected = nil }
        synchronizeTextChrome(); needsDisplay = true; onChange?()
    }
    private func endAnnotationDrag() {
        baseline = nil
        resizeHandle = nil
        dragged = false
        samples = 0
        emptyClickDown = nil
    }

    func undoEdit() {
        endParameterChange()
        commitText()
        endAnnotationDrag()
        document.undo()
        restoreSelectedOptions()
    }

    func redoEdit() {
        endParameterChange()
        commitText()
        endAnnotationDrag()
        document.redo()
        restoreSelectedOptions()
    }
    private func currentTextVersion() -> ScreenshotEditorStroke? {
        guard let editor = textView else {return nil}
        editor.unmarkText()
        guard var stroke=textStroke else{return nil}
        stroke.layoutText(editor.string); stroke.isEditingPreview = false
        return stroke
    }
    func beginParameterChange() {
        guard !document.isGrouping else { return }
        if let stroke = currentTextVersion() { document.commit(stroke) }
        document.beginOperation()
        if textView != nil { textDidChange(Notification(name: NSText.didChangeNotification)) }
    }
    func endParameterChange() {
        guard document.isGrouping else { return }
        if let stroke = currentTextVersion() { document.commit(stroke) }
        document.endOperation()
        if textView != nil { textDidChange(Notification(name: NSText.didChangeNotification)) }
        synchronizeTextChrome(); needsDisplay = true; onChange?()
    }
    /// refreshAllSizeAndDrawRect: syncs the current annotation with the native text view and records a new history revision.
    func updateSelected(_ change: (inout ScreenshotEditorStroke) -> Void) {
        if placingAnnotation, var preview = document.preview {
            change(&preview); preview.layoutText(preview.text)
            document.preview = preview; updateTextChrome(for: preview); needsDisplay = true
            return
        }
        if var stroke = textStroke, let editor = textView {
            let discrete = !document.isGrouping
            if discrete { beginParameterChange() }
            change(&stroke); textStroke = stroke
            applyTextAppearance(stroke, to: editor)
            textDidChange(Notification(name: NSText.didChangeNotification))
            if discrete { endParameterChange() }
            return
        }
        guard let selected, var stroke = document.visible.first(where: { $0.id == selected }) else { return }
        change(&stroke)
        if stroke.tool == .text { stroke.layoutText(stroke.text) }
        document.commit(stroke); synchronizeTextChrome(); needsDisplay = true; onChange?()
    }
    func textDidChange(_ notification: Notification) {
        guard let editor = textView, var stroke = textStroke else { return }
        // Include marked text in size calculation without replacing textStorage, clearing marked range, or committing history.
        stroke.layoutText(editor.string)
        textStroke = stroke
        let containerSize=CGSize(width:stroke.textBoxWidth ?? stroke.rect.width,height:CGFloat.greatestFiniteMagnitude)
        // TextKit 1 can resize width while preserving IME composition; auto-width grows horizontally first while manual width stays fixed.
        if editor.textContainer?.containerSize != containerSize {editor.textContainer?.containerSize=containerSize}
        if editor.frame != stroke.textGlyphFrame {editor.frame=stroke.textGlyphFrame}
        var preview = stroke; preview.text = ""; preview.isEditingPreview = true
        document.preview = preview
        updateTextChrome(for: stroke); needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(tracking); pointerTracking = tracking
    }
    override func mouseEntered(with event: NSEvent) { setPointer(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        (overlayCursor?(point) ?? .arrow).set()
    }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if placingAnnotation { updateAnnotationPreview(at: point) }
        else { setPointer(at: point) }
    }
    func editCursor(at point: CGPoint) -> ScreenshotEditCursor {
        guard bounds.contains(point) else { return .idle }
        if outputCornerRadius > 0, outputClip.path?.contains(point) == false { return .idle }
        if let editor = textView, editor.frame.contains(point) { return .text }
        if document.visible.contains(where: { $0.tool == .text && $0.rect.contains(point) && !$0.hitsMarker(point) }) { return .text }
        if let selected, let stroke = document.visible.first(where: { $0.id == selected }) {
            if stroke.tool == .text {
                let f = stroke.textDecorationFrame
                if abs(point.y-f.midY) <= Design.AnnotationEditor.handleHeight, min(abs(point.x-f.minX), abs(point.x-f.maxX)) <= Design.ScreenshotEditor.handleSize { return .horizontal }
            } else if let index = handles(stroke).firstIndex(where: { hypot(point.x-$0.x, point.y-$0.y) <= Design.ScreenshotEditor.handleSize }) {
                if stroke.tool == .line || stroke.tool == .arrow || stroke.tool == .pencil { return .move }
                switch index { case 1, 5: return .vertical; case 3, 7: return .horizontal; case 0, 4: return .diagonalUp; default: return .diagonalDown }
            }
        }
        if document.visible.reversed().contains(where: { ScreenshotEditorGeometry.hit(point, stroke: $0) || (($0.tool == .rectangle || $0.tool == .ellipse) && ScreenshotEditorGeometry.path($0).contains(point)) }) { return .move }
        return tool == nil ? (onRegionDragBegan == nil ? .idle : .move) : .drawing
    }
    private func updateAnnotationPreview(at point: CGPoint) {
        guard var stroke = document.preview else { return }
        stroke.translateText(to: point)
        stroke.textMaximumWidth = min(Design.AnnotationEditor.maximumAutoWidth, bounds.width - stroke.start.x - Design.AnnotationEditor.inset)
        stroke.layoutText(stroke.text)
        document.preview = stroke
        updateTextChrome(for: stroke)
        needsDisplay = true
    }
    private func updateTextChrome(for stroke: ScreenshotEditorStroke) {
        textChrome.frame = stroke.textEditorFrame
        if layersOverlay.superview === self {
            addSubview(textChrome, positioned: .above, relativeTo: layersOverlay)
        } else {
            addSubview(textChrome)
        }
        textChrome.needsDisplay = true
        window?.invalidateCursorRects(for: textChrome)
    }
    private func synchronizeTextChrome() {
        if placingAnnotation, let stroke = document.preview { updateTextChrome(for: stroke) }
        else if let stroke = textStroke { updateTextChrome(for: stroke) }
        else if let selected, let stroke = document.visible.first(where: { $0.id == selected && $0.tool == .text }) { updateTextChrome(for: stroke) }
        else { textChrome.removeFromSuperview() }
    }
    private func resizeText(by delta: CGFloat) {
        guard var stroke = textResizeBaseline else { return }
        let old = stroke.textBoxWidth ?? max(Design.AnnotationEditor.minimumWidth, stroke.rect.width)
        let changed = max(Design.AnnotationEditor.minimumWidth, old + (resizingTextLeft ? -delta : delta))
        if resizingTextLeft { stroke.start.x += old - changed }
        stroke.textBoxWidth = changed; stroke.textWidthIsManual = true; stroke.layoutText(stroke.text)
        if resizingWhileEditing, let editor = textView {
            textStroke = stroke
            editor.textContainer?.containerSize = CGSize(width: stroke.textBoxWidth ?? changed, height: .greatestFiniteMagnitude)
            editor.frame = stroke.textGlyphFrame
            var preview = stroke; preview.text = ""; preview.isEditingPreview = true
            document.preview = preview
        } else { document.preview = stroke }
        synchronizeTextChrome(); needsDisplay = true
    }
    func commitText() {
        if placingAnnotation {
            placingAnnotation = false; document.preview = nil; textChrome.removeFromSuperview(); needsDisplay = true
        }
        guard let editor = textView else {return}
        editor.unmarkText()
        guard var stroke=textStroke else{return}
        stroke.layoutText(editor.string)
        stroke.isEditingPreview = false
        document.commit(stroke); selected = stroke.id
        editor.removeFromSuperview(); textView = nil; textStroke = nil
        layersOverlay.layer?.contents = nil
        layersOverlay.removeFromSuperview()
        synchronizeTextChrome()
        needsDisplay = true; onChange?()
    }
}
