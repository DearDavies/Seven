import AppKit

@MainActor
final class ScreenshotImageTranslation {
    struct Result {
        let image: NSImage
        let blocks: [ImageTranslationBlock]
        let issues: [Int: ImageTranslationBlock.Issue]
        let issue: LocalizedMessage?
        let replacedCount: Int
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
    private var generation: UUID?
    private var recognition: [OCRTextLine]?
    var onChange: (() -> Void)?

    var result: Result? { if case .ready(let result) = state { return result }; return nil }
    var displayedImage: NSImage? { showsTranslation ? result?.image : nil }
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
        guard let result, !visible || result.replacedCount > 0, showsTranslation != visible else { return }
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
                let outcome = try await activePlan.translate(lines, target: self?.requestedTarget, source: source, apple: translateApple) { target in
                    guard let self, self.generation == id else { return }
                    self.effectiveTargetLanguage = target
                    self.state = .translating
                    self.onChange?()
                }
                if outcome.blocks.allSatisfy({ $0.translation == nil }), let issue = outcome.issue {
                    self?.finish(id, with: .failed(issue))
                    return
                }
                self?.state = .compositing
                self?.onChange?()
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
                                    issues: rendered.issues, issue: outcome.issue,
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
