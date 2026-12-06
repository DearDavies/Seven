import AppKit

@MainActor
final class ScreenshotImageTranslation {
    struct Result {
        let layout: ImageTranslationRenderer.Layout
        let logicalSize: CGSize
        let blocks: [ImageTranslationBlock]

        var hasTranslation: Bool {
            blocks.contains { $0.translation != nil && $0.translation != $0.original }
        }

        @MainActor func streamingExportImage() -> NSImage {
            ScreenshotBandImage(width: Int(layout.pixelSize.width), height: Int(layout.pixelSize.height), size: logicalSize,
                                colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()) { context in
                layout.draw(in: context)
            }.makeImage()
        }

        func makeExportImage() throws -> NSImage {
            let bitmap = try ImageTranslationRenderer.materialize(layout)
            return NSImage(cgImage: bitmap, size: logicalSize)
        }
    }

    enum State {
        case idle
        case recognizing
        case translating
        case compositing
        case ready(Result)
        case failed(LocalizedMessage)
    }

    private(set) var state = State.idle
    private(set) var showsTranslation = false
    private(set) var effectiveTargetLanguage: String?
    private var requestedTarget: String?
    private var updatedPlan: ImageTranslationPlan?
    private var task: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var partialLayout: ImageTranslationRenderer.Layout?
    private var pendingBlocks: [ImageTranslationBlock]?
    private var generation: UUID?
    private var recognition: [OCRTextLine]?
    var onChange: (() -> Void)?

    var result: Result? { if case .ready(let result) = state { return result }; return nil }
    var displayedLayout: ImageTranslationRenderer.Layout? {
        if showsTranslation { return result?.layout }
        guard let partialLayout, partialLayout.replacedCount > 0 else { return nil }
        return partialLayout
    }
    var isRunning: Bool { task != nil }

    func setPendingTarget(_ target: String) -> Bool {
        guard case .recognizing = state, isRunning else { return false }
        requestedTarget = target
        return true
    }

    func setPendingPlan(_ plan: ImageTranslationPlan) -> Bool {
        guard case .recognizing = state, isRunning else { return false }
        updatedPlan = plan
        return true
    }

    func setShowsTranslation(_ visible: Bool) {
        guard let result, !visible || result.hasTranslation, showsTranslation != visible else { return }
        showsTranslation = visible
        onChange?()
    }

    func reset() {
        cancel()
        recognition = nil
        effectiveTargetLanguage = nil
        state = .idle
        showsTranslation = false
        onChange?()
    }

    func cancel() {
        generation = nil
        task?.cancel()
        task = nil
        clearIntermediate()
        updatedPlan = nil
        if case .ready = state { return }
        state = .idle
        effectiveTargetLanguage = nil
        onChange?()
    }

    func fail(_ error: Error) {
        cancel()
        state = .failed(ImageTranslationPlan.issue(for: error))
        showsTranslation = false
        onChange?()
    }

    func start(
        _ sourceImage: @escaping @autoclosure @MainActor () -> NSImage,
        plan: ImageTranslationPlan, source: String?, target: String?,
        redactions: [CGRect] = [],
        recognize: any TextRecognizing,
        translateApple: @escaping ImageTranslationPlan.TranslateAppleBatch
    ) {
        cancel()
        let id = UUID()
        generation = id
        requestedTarget = target
        effectiveTargetLanguage = nil
        state = recognition == nil ? .recognizing : .translating
        showsTranslation = false
        task = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let image = sourceImage()
                guard let pixels = ScreenshotSaving.cgImage(image) else { throw ScreenshotTranslationError.captureFailed }
                let size = image.size
                let lines: [OCRTextLine]
                if let cached = self?.recognition { lines = cached }
                else {
                    lines = try await recognize.recognizeText(in: pixels).lines.filter { line in
                        !redactions.contains { $0.intersects(line.boundingBox) }
                    }
                }
                try Task.checkCancellation()
                guard self?.generation == id else { return }
                self?.recognition = lines
                let activePlan = self?.updatedPlan ?? plan
                self?.updatedPlan = nil
                let outcome = try await activePlan.translate(
                    lines, target: self?.requestedTarget, source: source, apple: translateApple,
                    willTranslate: { target in
                        guard let self, self.generation == id else { return }
                        self.effectiveTargetLanguage = target
                        self.state = .translating
                        self.onChange?()
                    },
                    didTranslateSome: { blocks in self?.renderIntermediate(id, pixels: pixels, blocks: blocks) }
                )
                if outcome.blocks.allSatisfy({ $0.translation == nil }), let issue = outcome.issue {
                    self?.finish(id, with: .failed(issue))
                    return
                }
                self?.state = .compositing
                self?.onChange?()
                if let pendingPreview = self?.previewTask { await pendingPreview.value }
                try Task.checkCancellation()
                let partial = self?.partialLayout
                let renderer = Task.detached(priority: .userInitiated) {
                    try ImageTranslationRenderer.prepare(pixels, blocks: outcome.blocks, previous: partial, retainsSampler: false)
                }
                let layout = try await withTaskCancellationHandler {
                    try await renderer.value
                } onCancel: {
                    renderer.cancel()
                }
                try Task.checkCancellation()
                let result = Result(layout: layout, logicalSize: size, blocks: outcome.blocks)
                self?.finish(id, with: .ready(result))
            } catch is CancellationError {
                self?.finish(id, with: .idle)
            } catch {
                self?.finish(id, with: .failed(ImageTranslationPlan.issue(for: error)))
            }
        }
        onChange?()
    }

    private func finish(_ id: UUID, with state: State) {
        guard generation == id else { return }
        generation = nil
        task = nil
        clearIntermediate()
        self.state = state
        showsTranslation = result?.hasTranslation == true
        onChange?()
    }

    private func renderIntermediate(_ id: UUID, pixels: CGImage, blocks: [ImageTranslationBlock]) {
        guard generation == id,
              blocks.contains(where: { $0.translation != nil && $0.translation != $0.original }) else { return }
        pendingBlocks = blocks
        guard previewTask == nil else { return }
        previewTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == id { self.previewTask = nil }
            }
            while self.generation == id, !Task.isCancelled, let blocks = self.pendingBlocks {
                self.pendingBlocks = nil
                let previous = self.partialLayout
                let renderer = Task.detached(priority: .userInitiated) {
                    try ImageTranslationRenderer.prepare(pixels, blocks: blocks, previous: previous)
                }
                let layout = await withTaskCancellationHandler {
                    try? await renderer.value
                } onCancel: {
                    renderer.cancel()
                }
                guard self.generation == id, !Task.isCancelled else { return }
                if let layout {
                    self.partialLayout = layout
                    if layout.replacedCount > 0 { self.onChange?() }
                }
            }
        }
    }

    private func clearIntermediate() {
        previewTask?.cancel()
        previewTask = nil
        partialLayout = nil
        pendingBlocks = nil
    }
}
