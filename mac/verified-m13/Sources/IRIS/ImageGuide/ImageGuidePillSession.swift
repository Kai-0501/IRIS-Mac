import AppKit
import ImageGuideCore

enum ImageGuidePillCaptureFailure: Error { case permission, ambiguous, stopped, failed, busy }

/// One still image of the foreground window, with that window's bounds from the
/// system window list. Geometry only, never a title or any content.
struct ImageGuidePillShot {
    let image: CGImage
    let bounds: CGRect
}

/// The one production driver reuses the current capture, OCR, voice and
/// reasoning adapters. Tests can exercise session lifecycle with inert inputs.
@MainActor protocol ImageGuidePillDriver: AnyObject {
    var accessProblem: String? { get }
    func capture(owner: Int32, valid: @escaping @MainActor () -> Bool,
                 finish: @escaping @MainActor (Result<ImageGuidePillShot, ImageGuidePillCaptureFailure>) -> Void)
    func recognize(_ image: CGImage, session: UUID, until limit: ContinuousClock.Instant,
                   finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool
    func listen(until limit: ContinuousClock.Instant, report: @escaping @MainActor (ImageGuideVoiceReport) -> Void)
    func answer(_ text: String, from evidence: ImageGuideEvidence) async -> String?
    /// Fixed name of the supported app the last binding matched. Messages only.
    var typingApp: String? { get }
    /// Chrome uses a separate grammar only when the resolver matched Chrome.
    var chromeMatched: Bool { get }
    func insertChromeLiteral(_ literal: ImageGuideChromeLiteral, token: ImageGuideTypeToken,
                             valid: () -> Bool) -> ImageGuideTypeOutcome
    func bindTyping(owner: Int32, window: CGRect, scope: ImageGuideTypeScope) -> ImageGuideTypeBinding
    /// Rechecks the bound target, then at most one insertion of the fixed literal.
    func insertLiteral(_ token: ImageGuideTypeToken, valid: () -> Bool) -> ImageGuideTypeOutcome
    func releaseTyping()
    func silence()
    func cancelRead(_ session: UUID)
}

extension ImageGuidePillDriver {
    var chromeMatched: Bool { false }
    func insertChromeLiteral(_ literal: ImageGuideChromeLiteral, token: ImageGuideTypeToken,
                             valid: () -> Bool) -> ImageGuideTypeOutcome { .refused(.stopped) }
}

@MainActor private final class ImageGuidePillLiveDriver: ImageGuidePillDriver {
    private let voice = ImageGuideVoice()
    private let typing = ImageGuideTypingTargets(textEdit: ImageGuideSemanticTyping(), chrome: ImageGuideChromeTyping())
    var accessProblem: String? {
        guard #available(macOS 15.2, *) else { return "Window context isn't available on this Mac." }
        guard ImageGuideCapture.automaticPermitted else { return "Allow IRIS Screen Recording in Settings." }
        guard ImageGuideVoice.isDisclosed else { return "Voice is off in this build." }
        switch ImageGuideVoice.access {
        case .granted: return nil
        // The pill never asks. The one-time setup in the IRIS window does, on a click.
        case .undecided: return "Open IRIS and click Allow Voice Access first."
        case .refused: return "Allow IRIS Microphone and Speech Recognition in Settings."
        }
    }
    func capture(owner: Int32, valid: @escaping @MainActor () -> Bool,
                 finish: @escaping @MainActor (Result<ImageGuidePillShot, ImageGuidePillCaptureFailure>) -> Void) {
        guard #available(macOS 15.2, *) else { finish(.failure(.failed)); return }
        ImageGuideCapture.shared.captureCurrent(owner: owner, valid: valid, finish: finish)
    }
    func recognize(_ image: CGImage, session: UUID, until limit: ContinuousClock.Instant,
                   finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool {
        ImageGuideWorker.shared.recognize(image, session: session, until: limit, finish: finish)
    }
    func listen(until limit: ContinuousClock.Instant, report: @escaping @MainActor (ImageGuideVoiceReport) -> Void) {
        guard ImageGuideVoice.access == .granted else { report(.refused(.denied)); return }
        voice.listen(until: limit, report: report)
    }
    func answer(_ text: String, from evidence: ImageGuideEvidence) async -> String? {
        await ImageGuideReasoner.shared.answer(text, from: evidence)
    }
    var typingApp: String? { typing.matchedApp }
    var chromeMatched: Bool { typing.chromeMatched }
    func insertChromeLiteral(_ literal: ImageGuideChromeLiteral, token: ImageGuideTypeToken,
                             valid: () -> Bool) -> ImageGuideTypeOutcome {
        typing.insert(token, literal: literal, valid: valid)
    }
    func bindTyping(owner: Int32, window: CGRect, scope: ImageGuideTypeScope) -> ImageGuideTypeBinding {
        typing.bind(owner: owner, window: window, scope: scope)
    }
    func insertLiteral(_ token: ImageGuideTypeToken, valid: () -> Bool) -> ImageGuideTypeOutcome {
        typing.insert(token, valid: valid)
    }
    func releaseTyping() { typing.release() }
    func silence() { voice.cancel() }
    func cancelRead(_ session: UUID) { ImageGuideWorker.shared.cancel(session) }
}

/// One explicit Fn session. Never requests OS permissions, captures again,
/// records after dismissal, or retains context after the answer. Its only
/// action is one insertion into a verified selection in a supported app,
/// and only the exact spoken command can start it. Screen text and model output
/// never reach that route. The one exception is the temporary test arm: a
/// session started with `typeTest` skips reading, voice and the model and goes
/// to the same binding, recheck and one insertion.
@MainActor final class ImageGuidePillSession {
    enum Stage: Equatable {
        case reading, listening, thinking, answer(String), message(String)
        var text: String {
            switch self {
            case .reading: return "Looking…"
            case .listening: return "Listening…"
            case .thinking: return "Thinking…"
            case .answer(let text), .message(let text): return text
            }
        }
        var expanded: Bool {
            switch self { case .answer, .message: return true; default: return false }
        }
    }

    private let driver: any ImageGuidePillDriver
    init(driver: any ImageGuidePillDriver) { self.driver = driver }
    convenience init() { self.init(driver: ImageGuidePillLiveDriver()) }

    private var session: UUID?
    private var evidence: ImageGuideEvidence?
    private var typing: ImageGuideTypeBinding?
    private var typingApp: String?
    private var reasoning: Task<Void, Never>?
    private var expires: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private var validSurface: (() -> Bool)?
    private var update: ((Stage) -> Void)?
    private var close: (() -> Void)?

    private func valid(_ id: UUID) -> Bool {
        session == id && validSurface?() == true
            && deadline.map { ContinuousClock.now < $0 } == true
    }

    /// `typeTest` is true only for the one Fn hold that used up a live
    /// `ImageGuideTypeTest` arm. Every gate before the capture is the same.
    func start(owner: Int32, typeTest: Bool = false, validSurface: @escaping () -> Bool,
               update: @escaping (Stage) -> Void, close: @escaping () -> Void) {
        cancel()
        let id = UUID()
        session = id
        deadline = ContinuousClock.now.advanced(by: .seconds(25))
        self.validSurface = validSurface
        self.update = update
        self.close = close
        guard valid(id), owner != getpid() else { settle(.message("Switch to another app, then hold Fn.")); return }
        if let problem = driver.accessProblem { settle(.message(problem)); return }
        update(.reading)
        expires = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, self?.session == id else { return }
            self?.close?()
        }
        driver.capture(owner: owner, valid: { [weak self] in self?.valid(id) == true }) { [weak self] result in
            guard let self, self.valid(id) else { return }
            switch result {
            case .failure(.ambiguous): self.settle(.message("I can't identify one active window."))
            case .failure(.permission): self.settle(.message("Allow IRIS Screen Recording in Settings."))
            case .failure: self.settle(.message("I couldn't read this window."))
            case .success(let shot):
                guard let limit = self.deadline else { return }
                // The captured window, and only if it belongs to a supported app.
                self.typing = self.driver.bindTyping(owner: owner, window: shot.bounds,
                                                     scope: typeTest ? .blankTest : .caret)
                self.typingApp = self.driver.typingApp
                // Armed test: the snapshot gave the bound geometry only and is dropped
                // here. No reading, no voice, no model, no command parser. The same
                // single insertion as the spoken command, which refuses unless bound.
                if typeTest { self.insert(id, typeTest: true); return }
                let started = self.driver.recognize(shot.image, session: id, until: limit) { [weak self] evidence in
                    guard let self, self.valid(id) else { return }
                    if let evidence {
                        self.evidence = evidence
                    } else {
                        // A blank document can show no text. Only a bound
                        // target may go on without a reading. Every other case abstains.
                        switch self.typing {
                        case .bound?: break
                        case .refused(let reason)?: self.settle(.message(self.refusal(reason))); return
                        default: self.settle(.message("I couldn't read clear text.")); return
                        }
                    }
                    self.listen(id)
                }
                if !started { self.settle(.message("IRIS is busy. Try again in a moment.")) }
            }
        }
    }

    private func listen(_ id: UUID) {
        guard valid(id), let deadline, driver.accessProblem == nil else {
            settle(.message("Microphone unavailable.")); return
        }
        driver.listen(until: min(deadline, ContinuousClock.now.advanced(by: .seconds(7)))) { [weak self] report in
            guard let self, self.valid(id) else { return }
            switch report {
            case .recording: self.update?(.listening)
            case .refused: self.settle(.message("I didn't catch that question."))
            case .heard(let text):
                // Only a final transcript can supply literal text. Never run
                // Chrome speech through the punctuation-folding TextEdit parser.
                if self.driver.chromeMatched {
                    if let literal = ImageGuideChromeLiteral(text) {
                        self.insert(id, literal: literal)
                        return
                    }
                    if ImageGuideChromeLiteral.hasVerb(text) {
                        let limit = ImageGuideChromeLiteral.maximumUnits
                        self.settle(.message("Say Type followed by up to \(limit) UTF-16 units of text on one line."))
                        return
                    }
                } else if ImageGuideTypeCommand.matches(text) { self.insert(id); return }
                self.releaseTyping()
                guard let evidence = self.evidence else { self.settle(.message("No clear text to answer from.")); return }
                self.evidence = nil
                self.update?(.thinking)
                let driver = self.driver
                self.reasoning = Task { [weak self] in
                    let result = await driver.answer(text, from: evidence)
                    guard !Task.isCancelled, let self, self.valid(id) else { return }
                    self.settle(result.map(Stage.answer) ?? .message("I couldn't find a clear answer."))
                }
            }
        }
    }

    /// One attempt per session. The binding is consumed before the attempt.
    private func insert(_ id: UUID, typeTest: Bool = false, literal: ImageGuideChromeLiteral? = nil) {
        evidence = nil
        let binding = typing
        typing = nil
        guard valid(id), case .bound(let token)? = binding else {
            // Keep the matched route until the refusal is rendered. settle releases it.
            if case .refused(let reason)? = binding {
                settle(.message(refusal(reason, typeTest: typeTest)))
            } else {
                settle(.message(valid(id) ? refusal(.target, typeTest: typeTest) : refusal(.stopped)))
            }
            return
        }
        let outcome: ImageGuideTypeOutcome
        if let literal {
            outcome = driver.insertChromeLiteral(literal, token: token, valid: { self.valid(id) })
        } else {
            outcome = driver.insertLiteral(token, valid: { self.valid(id) })
        }
        switch outcome {
        case .typed:
            settle(.answer(literal == nil ? "Typed “" + ImageGuideTypeCommand.greeting.rawValue + "”." : "Typed in Chrome."))
        case .unconfirmed: settle(.message("I couldn't confirm the typing. It was not retried."))
        case .refused(let reason): settle(.message(refusal(reason, typeTest: typeTest)))
        }
    }

    /// Keep field contents out of all messages. The test arm is TextEdit only.
    private func refusal(_ reason: ImageGuideTypeRefusal, typeTest: Bool = false) -> String {
        let app = typingApp ?? "TextEdit"
        switch reason {
        case .target:
            if driver.chromeMatched { return "Chrome changed. Nothing was typed." }
            return typeTest ? "I can only type into a blank TextEdit document."
                            : "I can only type into a " + app + " document."
        case .consent: return "macOS hasn't allowed IRIS to type in " + app + "."
        case .chromeAX: return "Chrome AX check failed."
        case .postEvent: return "Post Event check failed."
        case .context, .role:
            if driver.chromeMatched { return "Focus one editable webpage text field in Chrome." }
            return typeTest ? "Click in a blank TextEdit document, then try again."
                            : "Place the insertion point in an editable " + app + " document."
        case .secure: return "I won't type into that field."
        case .notBlank: return "Use a new, blank TextEdit document."
        case .selection:
            return driver.chromeMatched ? "I couldn't verify the Chrome selection. Nothing was typed."
                                        : "Clear the selection in " + app + " first."
        case .unverifiable: return "I couldn't verify the text and insertion point. Nothing was typed."
        case .changed: return app + " changed. Nothing was typed."
        case .stopped: return "Stopped. Nothing was typed."
        case .failed: return app + " didn't answer. Nothing was typed."
        }
    }

    private func releaseTyping() {
        typing = nil
        typingApp = nil
        driver.releaseTyping()
    }

    private func settle(_ stage: Stage) {
        driver.silence()
        if let session { driver.cancelRead(session) }
        evidence = nil
        releaseTyping()
        expires?.cancel()
        // Keep only the displayed answer, not the raw OCR or question.
        update?(stage)
        session = nil
        validSurface = nil
        deadline = nil
        reasoning = nil
        expires = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.close?()
        }
    }

    func cancel() {
        if let session { driver.cancelRead(session) }
        session = nil
        driver.silence()
        evidence = nil
        releaseTyping()
        deadline = nil
        validSurface = nil
        update = nil
        close = nil
        reasoning?.cancel()
        reasoning = nil
        expires?.cancel()
        expires = nil
    }
}
