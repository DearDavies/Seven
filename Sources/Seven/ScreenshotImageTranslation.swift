import AppKit

@MainActor
final class ScreenshotImageTranslation {
    struct Result {
        let image: NSImage
        let blocks: [ImageTranslationBlock]
        let review: Set<Int>
        let target: String
        let issue: LocalizedMessage?
        let replacedCount: Int
    }

    enum State {
        case idle
        case recognizing
        case translating(Int, Int)
        case ready(Result)
        case failed(LocalizedMessage)
    }

    private(set) var state = State.idle
    private(set) var showsTranslation = false
    private var task: Task<Void, Never>?
    private var generation: UUID?
    private var recognition: [OCRTextLine]?
    var onChange: (() -> Void)?

    var result: Result? { if case .ready(let result) = state { return result }; return nil }
    var displayedImage: NSImage? { showsTranslation ? result?.image : nil }
    var isRunning: Bool { task != nil }

    func setShowsTranslation(_ visible: Bool) {
        guard let result, !visible || result.replacedCount > 0, showsTranslation != visible else { return }
        showsTranslation = visible
        onChange?()
    }

    func reset() {
        cancel()
        recognition = nil
        state = .idle
        showsTranslation = false
        onChange?()
    }

    func cancel() {
        generation = nil
        task?.cancel()
        task = nil
        if case .ready = state { return }
        state = .idle
        onChange?()
    }

    func fail(_ error: Error) {
        cancel()
        state = .failed(ImageTranslationPlan.issue(for: error))
        onChange?()
    }

    func start(
        _ sourceImage: NSImage, plan: ImageTranslationPlan, source: String?, target: String?,
        redactions: [CGRect] = [],
        recognize: any TextRecognizing,
        translateApple: @escaping ImageTranslationPlan.TranslateAppleBatch
    ) {
        cancel()
        guard let pixels = ScreenshotSaving.cgImage(sourceImage) else {
            fail(ScreenshotTranslationError.captureFailed)
            return
        }
        let id = UUID()
        generation = id
        state = .recognizing
        showsTranslation = false
        let size = sourceImage.size
        task = Task { [weak self] in
            do {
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
                let outcome = try await plan.translate(lines, target: target, source: source, apple: translateApple) { done, total in
                    guard let self, self.generation == id else { return }
                    self.state = .translating(done, total)
                    self.onChange?()
                }
                if outcome.blocks.allSatisfy({ $0.translation == nil }), let issue = outcome.issue {
                    self?.finish(id, with: .failed(issue))
                    return
                }
                let renderer = Task.detached(priority: .userInitiated) {
                    try ImageTranslationRenderer.render(pixels, blocks: outcome.blocks)
                }
                let rendered = try await withTaskCancellationHandler {
                    try await renderer.value
                } onCancel: {
                    renderer.cancel()
                }
                try Task.checkCancellation()
                let result = Result(image: NSImage(cgImage: rendered.image, size: size), blocks: outcome.blocks,
                                    review: rendered.review, target: outcome.target, issue: outcome.issue,
                                    replacedCount: rendered.replacedCount)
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
        self.state = state
        showsTranslation = (result?.replacedCount ?? 0) > 0
        onChange?()
    }
}
