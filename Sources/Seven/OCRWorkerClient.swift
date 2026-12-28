import AppKit
import os

/// Starts the recognition worker when needed and ends it after a quiet period.
/// Recognition never falls back to the app's own process, which would keep the models in memory until Seven quits.
final class OCRWorkerClient: OCRPerforming, @unchecked Sendable {
    static let shared = OCRWorkerClient(executable: Bundle.main.executableURL)
    /// Long enough to keep repeated captures fast; a new worker only costs a fraction of a second.
    static let idleLifetime: TimeInterval = 30
    /// A worker confirms a cancellation at once, even while it recognizes. One that stays silent this long is stuck.
    static let responseLimit: TimeInterval = 5
    /// A worker always keeps reading, so one that takes no more of an image for this long is stuck.
    static let writeLimit: TimeInterval = 20

    private let executable: URL?
    private let idleLifetime: TimeInterval
    private let responseLimit: TimeInterval
    private let writeLimit: TimeInterval
    private let lock = NSLock()
    private var connection: OCRWorkerConnection?
    private var activeRequests = 0
    private var idleTimer: DispatchWorkItem?
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))

    init(executable: URL?, idleLifetime: TimeInterval = OCRWorkerClient.idleLifetime,
         responseLimit: TimeInterval = OCRWorkerClient.responseLimit, writeLimit: TimeInterval = OCRWorkerClient.writeLimit) {
        self.executable = executable
        self.idleLifetime = idleLifetime
        self.responseLimit = responseLimit
        self.writeLimit = writeLimit
        memoryPressure.setEventHandler { [weak self] in self?.endIdleWorker() }
        memoryPressure.activate()
    }

    deinit { memoryPressure.cancel() }

    /// Loads the models while the user is still selecting an area. The very first use is left to the real request,
    /// because macOS may compile the models for minutes and only that request explains the wait.
    func prepare() {
        if OCRPreparation.shared.isPrepared { loadModels() }
    }

    /// Not counted as a request: nobody waits for it, so a stuck one must not keep the worker from ending when idle.
    /// Every call restarts the idle period, so the worker does not end while the user is still selecting.
    func loadModels() {
        guard let sample = Self.sample else { return }
        let connection = lock.withLock {
            let connection = currentConnection()
            if activeRequests == 0 { scheduleIdleEnd() }
            return connection
        }
        guard connection.beginLoadingModels() else { return }
        Task.detached(priority: .userInitiated) {
            _ = try? await connection.perform(.lines(OCRTextRequest(minimumTextHeight: 0.001), separatesImageMetadata: false), on: sample)
        }
    }

    /// The recognition model only loads for an image that contains text.
    private static let sample: CGImage? = {
        guard let context = CGContext(data: nil, width: 320, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 80))
        context.textPosition = CGPoint(x: 20, y: 28)
        let font = CTFontCreateUIFontForLanguage(.system, 32, nil) as Any
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Seven 文字", attributes: [.font: font])), context)
        return context.makeImage()
    }()

    /// Set while a worker is running.
    var workerProcessID: pid_t? { lock.withLock { connection }?.processID }

    func perform(_ operation: OCROperation, on image: CGImage) async throws -> OCRReply {
        // A lost worker is replaced once. Waiting has no time limit: macOS may compile its models for minutes on first use.
        for _ in 0..<2 {
            try Task.checkCancellation()
            let connection = acquire()
            defer { release() }
            do {
                return try await connection.perform(operation, on: image)
            } catch is OCRWorkerConnection.Lost {
                continue
            }
        }
        try Task.checkCancellation()
        throw OCRFailure.recognitionFailed
    }

    private func acquire() -> OCRWorkerConnection {
        lock.withLock {
            idleTimer?.cancel()
            idleTimer = nil
            activeRequests += 1
            return currentConnection()
        }
    }

    /// Call with `lock` held.
    private func currentConnection() -> OCRWorkerConnection {
        if let connection, !connection.isLost { return connection }
        let started = OCRWorkerConnection(executable: executable, responseLimit: responseLimit, writeLimit: writeLimit)
        connection = started
        return started
    }

    private func release() {
        lock.withLock {
            activeRequests -= 1
            if activeRequests == 0 { scheduleIdleEnd() }
        }
    }

    /// Call with `lock` held.
    private func scheduleIdleEnd() {
        idleTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in self?.endIdleWorker() }
        idleTimer = timer
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + idleLifetime, execute: timer)
    }

    /// Detaching and counting share one lock, so a new request never reaches a worker that is being closed.
    func endIdleWorker() {
        let idle = lock.withLock { () -> OCRWorkerConnection? in
            guard activeRequests == 0 else { return nil }
            defer { connection = nil }
            return connection
        }
        idle?.end()
    }
}

/// One worker process and the requests waiting for it.
private final class OCRWorkerConnection: @unchecked Sendable {
    /// The worker could not start or ended before replying.
    struct Lost: Error {}

    private struct Request {
        let continuation: CheckedContinuation<OCRReply, any Error>
        /// The worker knows about this request, or will once the write in progress is done.
        var isSent = false
    }

    private static let log = Logger(subsystem: "com.crissun.seven", category: "ocr")
    private static let socketBufferBytes: Int32 = 1_024 * 1_024
    /// Time to exit after the socket closes, before the worker is killed.
    private static let exitLimit: TimeInterval = 2

    /// Owns launching, writing and closing, so a socket number is never reused while something still writes to it.
    private let queue = DispatchQueue(label: "com.crissun.seven.ocr-worker.requests", qos: .userInitiated)
    private let process = Process()
    private let responseLimit: TimeInterval
    private let writeLimit: TimeInterval

    /// Guards everything below.
    private let lock = NSLock()
    private var socket: Int32 = -1
    private var launchedID: pid_t?
    private var waiting: [UInt32: Request] = [:]
    private var unconfirmedCancellations: Set<UInt32> = []
    private var lastID: UInt32 = 0
    private var lost = false
    private var ended = false
    private var hasLoadedModels = false

    var isLost: Bool { lock.withLock { lost } }
    var processID: pid_t? { lock.withLock { lost ? nil : launchedID } }

    init(executable: URL?, responseLimit: TimeInterval, writeLimit: TimeInterval) {
        self.responseLimit = responseLimit
        self.writeLimit = writeLimit
        queue.async { self.launch(executable) }
    }

    /// True once per worker, and only while no text request has loaded the models already.
    func beginLoadingModels() -> Bool {
        lock.withLock {
            defer { hasLoadedModels = true }
            return !hasLoadedModels
        }
    }

    func perform(_ operation: OCROperation, on image: CGImage) async throws -> OCRReply {
        let id = lock.withLock {
            lastID &+= 1
            return lastID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let accepted = lock.withLock {
                    if !lost { waiting[id] = Request(continuation: continuation) }
                    return !lost
                }
                guard accepted else {
                    continuation.resume(throwing: Lost())
                    return
                }
                // The handler below finds nothing to cancel when it runs before this point.
                if Task.isCancelled { cancel(id) }
                queue.async { self.send(operation, on: image, id: id) }
            }
        } onCancel: {
            cancel(id)
        }
    }

    /// The worker sees the end of its input and exits. This also interrupts a write to a worker that stopped reading,
    /// so it must not wait for `queue`.
    func end() {
        let isFirst = lock.withLock {
            defer { ended = true }
            if socket >= 0 { shutdown(socket, SHUT_RDWR) }
            return !ended
        }
        lose()
        guard isFirst else { return }
        queue.asyncAfter(deadline: .now() + Self.exitLimit) {
            if self.process.isRunning { kill(self.process.processIdentifier, SIGKILL) }
        }
    }

    private func launch(_ executable: URL?) {
        var ends: [Int32] = [-1, -1]
        guard let executable, !isLost, socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { return lose() }
        var bufferBytes = Self.socketBufferBytes
        for end in ends {
            // A copy inherited by another child process would hide that one side is gone.
            _ = fcntl(end, F_SETFD, FD_CLOEXEC)
            setsockopt(end, SOL_SOCKET, SO_SNDBUF, &bufferBytes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(end, SOL_SOCKET, SO_RCVBUF, &bufferBytes, socklen_t(MemoryLayout<Int32>.size))
        }
        // Writing to a worker that just ended must not terminate the app.
        var enabled: Int32 = 1
        setsockopt(ends[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        let wait = writeLimit / Double(OCRWorkerChannel.stalledWaits)
        var writeWait = timeval(tv_sec: Int(wait), tv_usec: Int32(wait.truncatingRemainder(dividingBy: 1) * 1_000_000))
        setsockopt(ends[0], SOL_SOCKET, SO_SNDTIMEO, &writeWait, socklen_t(MemoryLayout<timeval>.size))

        process.executableURL = executable
        process.arguments = [OCRWorkerHost.launchArgument, OCRWorkerHost.protocolVersion]
        process.standardInput = FileHandle(fileDescriptor: ends[1], closeOnDealloc: false)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        do {
            try process.run()
        } catch {
            ends.forEach { Darwin.close($0) }
            return lose()
        }
        Darwin.close(ends[1])
        let socket = ends[0]
        lock.withLock {
            self.socket = socket
            launchedID = process.processIdentifier
            if ended { shutdown(socket, SHUT_RDWR) }
        }
        let reader = Thread { self.readReplies(from: socket) }
        reader.name = "com.crissun.seven.ocr-worker.replies"
        reader.qualityOfService = .userInitiated
        reader.start()
    }

    private func readReplies(from socket: Int32) {
        while let response = OCRWorkerChannel.receive(OCRWorkerResponse.self, from: socket) {
            // Cancelled requests are no longer waiting; their late replies are dropped here.
            let continuation = lock.withLock {
                unconfirmedCancellations.remove(response.id)
                return waiting.removeValue(forKey: response.id)?.continuation
            }
            if let reply = response.reply {
                continuation?.resume(returning: reply)
            } else {
                continuation?.resume(throwing: OCRFailure.recognitionFailed)
            }
        }
        end()
        queue.async {
            self.lock.withLock { self.socket = -1 }
            Darwin.close(socket)
        }
    }

    private func send(_ operation: OCROperation, on image: CGImage, id: UInt32) {
        guard let description = OCRWorkerImage(image) else {
            lock.withLock { waiting.removeValue(forKey: id) }?.continuation.resume(throwing: OCRFailure.imageUnavailable)
            return
        }
        let socket = lock.withLock { () -> Int32? in
            guard !lost, waiting[id] != nil else { return nil }
            waiting[id]?.isSent = true
            return self.socket
        }
        guard let socket else { return }
        // After a partial write the worker can no longer find the next message, so this one has to end.
        guard OCRWorkerChannel.send(OCRWorkerRequest(id: id, work: .init(operation: operation, image: description)), to: socket),
              description.send(image, to: socket) else { return end() }
        if case .qrCodes = operation { return }
        lock.withLock { hasLoadedModels = true }
    }

    private func cancel(_ id: UInt32) {
        guard let request = lock.withLock({ waiting.removeValue(forKey: id) }) else { return }
        request.continuation.resume(throwing: CancellationError())
        // `send` skips a request that is no longer waiting, so the worker never hears about this one.
        guard request.isSent else { return }
        queue.async {
            let socket = self.lock.withLock { () -> Int32? in
                guard !self.lost else { return nil }
                self.unconfirmedCancellations.insert(id)
                return self.socket
            }
            guard let socket else { return }
            guard OCRWorkerChannel.send(OCRWorkerRequest(id: id), to: socket) else { return self.end() }
            // Counted from here, because this message may have waited behind the image of another request.
            // Requests still waiting then move to a new worker, as after a crash.
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + self.responseLimit) {
                if self.lock.withLock({ !self.lost && self.unconfirmedCancellations.contains(id) }) { self.end() }
            }
        }
    }

    private func lose() {
        let interrupted = lock.withLock {
            lost = true
            defer { waiting = [:] }
            return waiting
        }
        if !interrupted.isEmpty { Self.log.error("ocr_worker_lost waiting=\(interrupted.count, privacy: .public)") }
        interrupted.values.forEach { $0.continuation.resume(throwing: Lost()) }
    }
}
