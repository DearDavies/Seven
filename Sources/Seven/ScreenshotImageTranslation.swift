import AppKit

@MainActor
final class ScreenshotImageTranslation {
    struct Result {
        let image: NSImage
        let exportImage: NSImage?
        let blocks: [ImageTranslationBlock]
        let issues: [Int: ImageTranslationBlock.Issue]
        let issue: LocalizedMessage?
        let replacedCount: Int
        let notes: [ImageTranslationRenderer.Note]

        var hasTranslation: Bool { replacedCount > 0 || !notes.isEmpty }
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
    private var partialImage: NSImage?
    private var partialNotes: [ImageTranslationRenderer.Note] = []
    private var generation: UUID?
    private var recognition: [OCRTextLine]?
    var onChange: (() -> Void)?

    var result: Result? { if case .ready(let result) = state { return result }; return nil }
    var displayedImage: NSImage? { showsTranslation ? result?.image : partialImage }
    var displayedNotes: [ImageTranslationRenderer.Note] { showsTranslation ? result?.notes ?? [] : partialNotes }
    var isRunning: Bool { task != nil }
    var hasRecognition: Bool { recognition != nil }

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
                    didTranslateSome: { blocks in self?.renderIntermediate(id, pixels: pixels, size: size, blocks: blocks) }
                )
                if outcome.blocks.allSatisfy({ $0.translation == nil }), let issue = outcome.issue {
                    self?.finish(id, with: .failed(issue))
                    return
                }
                self?.state = .compositing
                self?.onChange?()
                let renderer = Task.detached(priority: .userInitiated) {
                    let rendered = try ImageTranslationRenderer.render(pixels, blocks: outcome.blocks)
                    return (rendered, try? ImageTranslationRenderer.export(rendered.image, notes: rendered.notes))
                }
                let (rendered, export) = try await withTaskCancellationHandler {
                    try await renderer.value
                } onCancel: {
                    renderer.cancel()
                }
                try Task.checkCancellation()
                let preview = NSImage(cgImage: rendered.image, size: size)
                let exportImage = rendered.notes.isEmpty ? preview : export.map {
                    let scale = size.width / CGFloat(rendered.image.width)
                    return NSImage(cgImage: $0, size: CGSize(width: CGFloat($0.width) * scale, height: CGFloat($0.height) * scale))
                }
                let result = Result(image: preview, exportImage: exportImage, blocks: outcome.blocks,
                                    issues: rendered.issues, issue: outcome.issue,
                                    replacedCount: rendered.replacedCount, notes: rendered.notes)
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

    private func renderIntermediate(_ id: UUID, pixels: CGImage, size: CGSize, blocks: [ImageTranslationBlock]) {
        // Publish one early preview. Final composition handles every block and the full export.
        guard generation == id, previewTask == nil, pixels.width <= 16_000_000 / max(1, pixels.height),
              blocks.contains(where: { $0.translation != nil && $0.translation != $0.original }) else { return }
        previewTask = Task { [weak self] in
            let renderer = Task.detached(priority: .userInitiated) {
                try ImageTranslationRenderer.render(pixels, blocks: blocks)
            }
            let rendered = await withTaskCancellationHandler {
                try? await renderer.value
            } onCancel: {
                renderer.cancel()
            }
            guard let self, self.generation == id, !Task.isCancelled,
                  let rendered, rendered.replacedCount > 0 || !rendered.notes.isEmpty else { return }
            partialImage = NSImage(cgImage: rendered.image, size: size)
            partialNotes = rendered.notes
            onChange?()
        }
    }

    private func clearIntermediate() {
        previewTask?.cancel()
        previewTask = nil
        partialImage = nil
        partialNotes = []
    }
}
