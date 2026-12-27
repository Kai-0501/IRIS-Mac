import CoreGraphics
import Foundation
@preconcurrency import Vision

/// A cancelled operation drops queued input and undelivered output. A framework
/// call already in progress must unwind on its own. Never queue a replacement.
final class ImageGuideJob: @unchecked Sendable {
    typealias Delivery = @MainActor () -> Void
    typealias Operation = (ImageGuideJob) -> Delivery
    let session: UUID
    let deadline: ContinuousClock.Instant
    private let lock = NSLock()
    private var operation: Operation?
    private var delivery: Delivery?
    private var request: VNRecognizeTextRequest?
    private var cancelled = false

    init(session: UUID, deadline: ContinuousClock.Instant, operation: @escaping Operation) {
        self.session = session
        self.deadline = deadline
        self.operation = operation
    }

    func active() -> Bool {
        lock.withLock { !cancelled && ContinuousClock.now < deadline }
    }

    func run() {
        let work = lock.withLock {
            defer { operation = nil }
            return operation
        }
        guard let work, active() else { return }
        let result = work(self)
        lock.withLock {
            if !cancelled && ContinuousClock.now < deadline { delivery = result }
        }
    }

    @MainActor func deliver() {
        let completion = lock.withLock {
            defer { delivery = nil }
            return delivery
        }
        if active() { completion?() }
    }

    func cancel() {
        let running = lock.withLock {
            cancelled = true
            operation = nil
            delivery = nil
            defer { request = nil }
            return request
        }
        running?.cancel()
    }

    private func perform(_ image: CGImage) -> [VNRecognizedTextObservation]? {
        let reader = VNRecognizeTextRequest()
        reader.recognitionLevel = .accurate
        reader.recognitionLanguages = ["en-US"]
        reader.usesLanguageCorrection = false
        lock.withLock { if !cancelled { request = reader } }
        defer { lock.withLock { request = nil } }
        guard active() else { return nil }
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        guard active() else { return nil }
        do {
            try handler.perform([reader])
        } catch { return nil }
        return active() ? reader.results : nil
    }

    func recognize(_ image: CGImage) -> ImageGuideEvidence? {
        guard let observations = perform(image) else { return nil }
        return ImageGuideEvidence.reduce(count: observations.count) { index in
            guard active(), let top = observations[index].topCandidates(1).first else { return nil }
            return (top.string, top.confidence)
        }
    }
}

@MainActor package final class ImageGuideWorker {
    package static let shared = ImageGuideWorker()
    private let queue = DispatchQueue(label: "iris.image-guide", qos: .userInitiated)
    private var running: ImageGuideJob?

    private func start(_ job: ImageGuideJob) -> Bool {
        guard running == nil, job.active() else { return false }
        running = job
        // Cancellation must not depend on the chooser's run-loop mode or
        // wait behind the synchronous framework call on the serial queue.
        let deadline = job.deadline
        let timeout = Task.detached { [weak job] in
            do { try await Task.sleep(until: deadline, clock: .continuous) }
            catch { return }
            job?.cancel()
        }
        queue.async { [self] in
            autoreleasepool { job.run() }
            timeout.cancel()
            DispatchQueue.main.async { [self] in
                guard running === job else { return }
                running = nil
                job.deliver()
            }
        }
        return true
    }

    /// The adapter supplies encoded bytes on the worker queue. Decoding is always
    /// the shared strict PNG path. The source must stop when its check turns false.
    package func decode(session: UUID, until limit: ContinuousClock.Instant,
                        source: @escaping (_ active: () -> Bool) -> Result<Data, ImageGuideRefusal>,
                        finish: @escaping @MainActor (Result<CGImage, ImageGuideRefusal>) -> Void) -> Bool {
        start(ImageGuideJob(session: session, deadline: limit) { job in
            let result = source(job.active).flatMap { bytes -> Result<CGImage, ImageGuideRefusal> in
                guard let raster = ImageGuidePNG.decode(bytes, active: job.active) else { return .failure(.image) }
                return .success(raster)
            }
            return { finish(result) }
        })
    }

    package func recognize(_ image: CGImage, session: UUID, until limit: ContinuousClock.Instant,
                           finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool {
        start(ImageGuideJob(session: session, deadline: limit) { job in
            let result = job.recognize(image)
            return { finish(result) }
        })
    }

    package func cancel(_ session: UUID) {
        guard running?.session == session else { return }
        running?.cancel()
    }
}
