import Foundation
import Vision

/// Recognizes images for the app in a second Seven process. macOS keeps recognition models in memory
/// until a process ends, so ending this one is what gives the memory back.
enum OCRWorkerHost {
    static let launchArgument = "--ocr-worker"
    /// An app replaced on disk while running would start the new version's worker. Raise this when messages change.
    static let protocolVersion = "1"

    /// Tracks running requests so a cancellation that arrives before Vision starts still counts.
    private final class Jobs: @unchecked Sendable {
        private struct Job {
            var request: VNRequest?
            var isCancelled = false
        }
        private let lock = NSLock()
        private var jobs: [UInt32: Job] = [:]

        func start(_ id: UInt32) { lock.withLock { jobs[id] = Job() } }
        func finish(_ id: UInt32) { lock.withLock { jobs[id] = nil } }

        func checkCancellation(_ id: UInt32) throws {
            if lock.withLock({ jobs[id]?.isCancelled == true }) { throw CancellationError() }
        }

        func willPerform(_ request: VNRequest, for id: UInt32) throws {
            lock.withLock { jobs[id]?.request = request }
            try checkCancellation(id)
        }

        func cancel(_ id: UInt32) {
            let request = lock.withLock {
                jobs[id]?.isCancelled = true
                return jobs[id]?.request
            }
            request?.cancel()
        }
    }

    /// Standard input is the socket. It closes when the app is done with the worker or is gone itself.
    static func run(arguments: [String], socket: Int32 = STDIN_FILENO) -> Never {
        guard arguments == [protocolVersion] else { exit(EXIT_FAILURE) }
        signal(SIGPIPE, SIG_IGN)
        let jobs = Jobs()
        // Each recognition blocks a thread while Vision waits for others. Without a limit, a burst of requests
        // takes every thread the system allows and none of them can finish.
        let recognitions = OperationQueue()
        recognitions.maxConcurrentOperationCount = 2
        recognitions.qualityOfService = .userInitiated
        let replies = DispatchQueue(label: "com.crissun.seven.ocr-worker.replies", qos: .userInitiated)
        while let message = OCRWorkerChannel.receive(OCRWorkerRequest.self, from: socket) {
            let id = message.id
            guard let work = message.work else {
                jobs.cancel(id)
                continue
            }
            guard let image = work.image.receive(from: socket) else { break }
            jobs.start(id)
            // This thread keeps reading, so a cancellation reaches a request that is still running.
            recognitions.addOperation {
                let reply = autoreleasepool {
                    try? {
                        try jobs.checkCancellation(id)
                        return try OCRVision.perform(work.operation, on: image) { try jobs.willPerform($0, for: id) }
                    }()
                }
                jobs.finish(id)
                replies.async { _ = OCRWorkerChannel.send(OCRWorkerResponse(id: id, reply: reply), to: socket) }
            }
        }
        // Skip exit handlers: a recognition may still be running on another thread.
        _exit(EXIT_SUCCESS)
    }
}
