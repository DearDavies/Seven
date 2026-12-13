import AppKit
import Observation
import SwiftUI
import Translation

@available(macOS 15, *)
@MainActor @Observable
final class ImageAppleTranslationHost {
    struct Batch {
        let id: UUID
        let texts: [String]
        let source: String
        let target: String
    }

    private(set) var batch: Batch?
    @ObservationIgnored private var continuation: CheckedContinuation<[String], Error>?
    @ObservationIgnored private weak var hostingView: NSView?

    func cancel() {
        if let id = batch?.id { finish(id, with: .failure(CancellationError())) }
        hostingView?.removeFromSuperview()
        hostingView = nil
    }

    func translate(texts: [String], source: String, target: String, in parent: NSView) async throws -> [String] {
        try Task.checkCancellation()
        let batch = Batch(id: UUID(), texts: texts, source: source, target: target)
        if hostingView == nil {
            let view = NSHostingView(rootView: ImageAppleTranslationBridge(host: self))
            view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            parent.addSubview(view, positioned: .below, relativeTo: nil)
            hostingView = view
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                if let id = self.batch?.id { finish(id, with: .failure(CancellationError())) }
                self.continuation = continuation
                self.batch = batch
            }
        } onCancel: {
            Task { @MainActor in self.finish(batch.id, with: .failure(CancellationError())) }
        }
    }

    func run(_ batch: Batch, using session: TranslationSession) async {
        await run(batch) { try await session.translations(from: $0) }
    }

    func run(
        _ batch: Batch, translate: ([TranslationSession.Request]) async throws -> [TranslationSession.Response]
    ) async {
        let requests = batch.texts.enumerated().map {
            TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
        }
        do {
            let responses = try await translate(requests)
            var translated = [String?](repeating: nil, count: requests.count)
            for item in responses {
                guard let identifier = item.clientIdentifier, let index = Int(identifier),
                      translated.indices.contains(index), translated[index] == nil else {
                    throw TranslationError.malformed
                }
                translated[index] = item.targetText
            }
            let result = translated.compactMap { $0 }
            guard result.count == requests.count else { throw TranslationError.malformed }
            finish(batch.id, with: .success(result))
        } catch { finish(batch.id, with: .failure(error)) }
    }

    private func finish(_ id: UUID, with result: Result<[String], Error>) {
        guard self.batch?.id == id else { return }
        let reply = continuation
        continuation = nil
        batch = nil
        reply?.resume(with: result)
    }
}
