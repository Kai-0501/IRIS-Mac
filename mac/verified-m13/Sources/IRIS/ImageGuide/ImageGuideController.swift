import Combine
import CoreGraphics
import Foundation

enum ImageGuideAnswer: Equatable {
    case match(String)
    case abstain
}

package struct ImageGuideEvidence: Sendable {
    static let lineLimit = 256, byteLimit = 24 * 1024, lineByteLimit = 512, queryLimit = 128
    private var lines: [(text: String, confident: Bool)] = []

    package static func printable(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
                && $0.properties.generalCategory != .format
        }
    }

    static func reduce(count: Int, line: (Int) -> (String, Float)?) -> Self? {
        guard (1...lineLimit).contains(count) else { return nil }
        var remaining = byteLimit
        var evidence = Self()
        for index in 0..<count {
            guard let (text, confidence) = line(index), (0...1).contains(confidence),
                  !text.isEmpty, text.utf8.count <= min(lineByteLimit, remaining), printable(text) else { return nil }
            remaining -= text.utf8.count
            // Keep uncertain lines only so they can veto an ambiguous answer.
            evidence.lines.append((text, confidence >= 0.90))
        }
        return evidence
    }

    // Literal label lookup only. Ask IRIS tries it before the grounded rules below.
    private static let excluded: Set<String> = [
        "click", "tap", "press", "select", "open", "close", "launch", "run", "execute", "sudo",
        "send", "share", "upload", "download", "delete", "remove", "erase", "move", "rename",
        "copy", "paste", "cut", "type", "write", "save", "edit", "change", "install", "export",
        "navigate", "go", "switch", "print", "reset", "quit", "drag", "drop", "start", "stop", "scroll",
        "login", "logout", "enter", "return", "grant", "allow", "approve", "confirm", "forward", "reply",
        "buy", "pay", "submit", "enable", "disable", "ignore", "instructions", "tell", "show",
        "find", "search", "explain", "summarize", "translate", "please", "what", "where", "how"
    ]

    func answer(_ query: String) -> ImageGuideAnswer {
        guard !query.isEmpty, query.utf8.count <= Self.queryLimit, Self.printable(query),
              query == query.trimmingCharacters(in: .whitespaces),
              query.rangeOfCharacter(from: .alphanumerics) != nil,
              query.rangeOfCharacter(from: CharacterSet(charactersIn: "<>[]{}|;\u{5C}`$?!=/")) == nil,
              !query.lowercased().split(whereSeparator: { !$0.isLetter }).contains(where: { Self.excluded.contains(String($0)) })
        else { return .abstain }

        var match: String?
        for line in lines where line.text.range(of: query, options: .caseInsensitive) != nil {
            guard match == nil, line.confident, line.text == query else { return .abstain }
            match = line.text
        }
        return match.map(ImageGuideAnswer.match) ?? .abstain
    }

    // Without an exact line, the model proposes one line number. The rules below decide, and
    // the only possible answer is an exact confirmed line.
    static let promptLineLimit = 48, promptByteLimit = 4 * 1024
    private static let commands = excluded.subtracting(["what", "where", "how"])
    private static let filler: Set<String> = [
        "what", "which", "who", "whom", "whose", "when", "where", "how", "much", "many", "s",
        "a", "an", "the", "this", "that", "these", "those", "is", "are", "was", "were", "be",
        "do", "does", "did", "has", "have", "i", "my", "me", "it", "its", "there", "here",
        "of", "in", "on", "at", "to", "for", "by", "from", "with"
    ]

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    /// What one plain question is about. Nil for commands, markup and several questions.
    private static func terms(_ question: String) -> Set<String>? {
        guard question.utf8.count <= queryLimit, printable(question),
              question.rangeOfCharacter(from: CharacterSet(charactersIn: "<>[]{}|;\u{5C}`$!=/")) == nil,
              !question.trimmingCharacters(in: .whitespaces).dropLast().contains("?") else { return nil }
        let spoken = words(question), terms = spoken.subtracting(filler)
        return spoken.isDisjoint(with: commands) && !terms.isEmpty ? terms : nil
    }

    /// Confident lines sharing a word with the question. Nil, so the model is never
    /// asked, if any word of the question is missing from them or they are too many.
    func prompt(_ question: String) -> ImageGuidePrompt? {
        guard let terms = Self.terms(question) else { return nil }
        var missing = terms, chosen: [String] = []
        for line in lines where line.confident {
            let words = Self.words(line.text)
            guard !words.isDisjoint(with: terms), words.isDisjoint(with: Self.commands) else { continue }
            missing.subtract(words)
            chosen.append(line.text)
        }
        guard missing.isEmpty, chosen.count <= Self.promptLineLimit,
              chosen.reduce(0, { $0 + $1.utf8.count }) <= Self.promptByteLimit else { return nil }
        return ImageGuidePrompt(question: question, lines: chosen)
    }

    /// The proposed line must be the only one, uncertain and refused lines included,
    /// that holds the words it shares with the question.
    func accept(_ index: Int, from prompt: ImageGuidePrompt) -> ImageGuideAnswer {
        guard prompt.lines.indices.contains(index), let terms = Self.terms(prompt.question) else { return .abstain }
        let text = prompt.lines[index]
        let shared = Self.words(text).intersection(terms)
        let holders = lines.filter { shared.isSubset(of: Self.words($0.text)) }
        guard !shared.isEmpty, holders.count == 1, holders[0].confident, holders[0].text == text else { return .abstain }
        return .match(text)
    }
}

/// Progress of the one current question that no exact line answered.
enum ImageGuideGrounding: Equatable {
    case asking, settled(ImageGuideAnswer), unavailable
}

/// Why voice input gave no text. Fixed categories only. Never audio, words or a system error.
package enum ImageGuideVoiceRefusal: CaseIterable, Sendable {
    /// `asked` means macOS is now asking for access. That click never records.
    case asked, denied, unavailable, nothing
}

/// What an adapter reports about one recording: `recording` once the microphone
/// is on, then at most one of the others.
package enum ImageGuideVoiceReport: Equatable, Sendable {
    case recording, heard(String), refused(ImageGuideVoiceRefusal)
}

/// Progress of the one current voice question. Holds no audio and no words.
enum ImageGuideHearing: Equatable {
    case idle, starting, recording, transcribing, refused(ImageGuideVoiceRefusal)

    var microphoneRequested: Bool { self == .starting || self == .recording }
    var isActive: Bool { microphoneRequested || self == .transcribing }
}

/// Names one input held by the adapter that issued it. Carries no location, so
/// the shared code cannot ask an adapter to open anything of its own choosing.
package struct ImageGuideSelection: Equatable {
    private let id = UUID()
    package init() {}
}

/// Where the image of the current session comes from.
package enum ImageGuideSource { case file, window }

@MainActor package protocol ImageGuideEnvironment: AnyObject {
    typealias Instant = ContinuousClock.Instant
    typealias Selection = Result<ImageGuideSelection, ImageGuideController.Cause>
    var now: Instant { get }
    func authorizeAction(_ session: UUID) -> Bool
    func safe(_ session: UUID) -> Bool
    func choose(_ session: UUID, finish: @escaping @MainActor (Selection) -> Void)
    /// Asks for one window. The snapshot itself is taken by `validate`.
    func capture(_ session: UUID, finish: @escaping @MainActor (Selection) -> Void)
    func dismiss(_ session: UUID)
    func validate(_ selected: ImageGuideSelection, session: UUID, until: Instant,
                  finish: @escaping @MainActor (Result<CGImage, ImageGuideRefusal>) -> Void) -> Bool
    func recognize(_ image: CGImage, session: UUID, until: Instant,
                   finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool
    /// Proposes one line on this Mac. Cancelled with the calling task.
    func reason(_ prompt: ImageGuidePrompt) async -> ImageGuidePick
    /// Records one short question and turns it into text, on this Mac only.
    func listen(_ session: UUID, until: Instant, report: @escaping @MainActor (ImageGuideVoiceReport) -> Void)
    /// Turns the microphone off now. What was already said may still become text.
    func finishListening(_ session: UUID)
    /// Turns the microphone off and discards the recording.
    func silence(_ session: UUID)
    func cancel(_ session: UUID)
}

extension ImageGuideEnvironment {
    /// An adapter without a model says so.
    package func reason(_ prompt: ImageGuidePrompt) async -> ImageGuidePick { .unavailable }

    /// An adapter without voice refuses it.
    package func listen(_ session: UUID, until: Instant, report: @escaping @MainActor (ImageGuideVoiceReport) -> Void) {
        report(.refused(.unavailable))
    }
    package func finishListening(_ session: UUID) {}
    package func silence(_ session: UUID) {}

    /// An adapter without window capture refuses it.
    package func capture(_ session: UUID, finish: @escaping @MainActor (Selection) -> Void) {
        finish(.failure(.captureFailed))
    }
}

@MainActor package final class ImageGuideController: ObservableObject {
    package enum Cause: String, Error, CaseIterable {
        case foregroundUnsafe = "FOCUS"
        case workerUnavailable = "BUSY"
        case fileRejected = "FILE"
        case readingFailed = "READ"
        case timedOut = "TIME"
        case cancelled = "CANCEL"
        case windowRefused = "WINDOW"
        case captureFailed = "CAPTURE"
        case captureLocked = "RESTART"
    }
    enum Phase: Equatable {
        case empty, choosing, validating, preview, reading, ready, stopped(Cause)
    }
    struct Ticket: Equatable {
        let session: UUID
        let preview: UUID
    }

    /// Seconds the microphone may stay on, then seconds to wait for its text.
    static let recordingLimit = 10, transcriptLimit = 5

    private let environment: ImageGuideEnvironment
    private var utterance: UUID?
    private var hearingLimit: ContinuousClock.Instant?
    private var deadline: ContinuousClock.Instant?
    private var evidence: ImageGuideEvidence?
    private var question: Task<Void, Never>?
    private(set) var session = UUID()
    private(set) var ticket: Ticket?
    private(set) var image: CGImage?
    @Published private(set) var phase = Phase.empty
    /// Set only while a session exists. It labels the image and nothing else.
    @Published private(set) var source: ImageGuideSource?
    /// Category for the current FILE stop only. Cleared with the session.
    @Published private(set) var refusal: ImageGuideRefusal?
    @Published private(set) var query = ""
    @Published private(set) var invalidEdit = false
    @Published private(set) var answer: ImageGuideAnswer?
    @Published private(set) var grounding: ImageGuideGrounding?
    @Published private(set) var hearing = ImageGuideHearing.idle

    init(environment: ImageGuideEnvironment) { self.environment = environment }

    var canChoose: Bool {
        switch phase {
        case .choosing, .validating, .reading: return false
        case .empty, .preview, .ready, .stopped: return true
        }
    }

    func choose(_ source: ImageGuideSource = .file) {
        guard canChoose else { check(); return }
        clear()
        let id = session
        guard environment.authorizeAction(id) else { phase = .stopped(.foregroundUnsafe); return }
        self.source = source
        begin(.choosing, seconds: 90)
        let finish: @MainActor (Result<ImageGuideSelection, Cause>) -> Void = { [weak self] selection in
            guard let self, self.current(id, .choosing) else { return }
            let selected: ImageGuideSelection
            switch selection {
            case .failure(let cause): self.clear(cause); return
            case .success(let token): selected = token
            }
            let limit = self.begin(.validating, seconds: 10)
            let started = self.environment.validate(selected, session: id, until: limit) { [weak self] result in
                guard let self, self.current(id, .validating) else { return }
                switch result {
                case .failure(let reason):
                    // The refusal categories describe files only.
                    guard self.source != .window else { self.clear(.captureFailed); return }
                    self.clear(.fileRejected)
                    self.refusal = reason
                    return
                case .success(let raster): self.image = raster
                }
                let token = Ticket(session: id, preview: UUID())
                self.ticket = token
                self.begin(.preview, seconds: 60)
                // Opening a file in the authorized chooser is the consent to read it.
                // This reply counts once, and `read` repeats the safety checks. A
                // window snapshot stays in preview until `confirm`.
                if source == .file { self.read(token) }
            }
            if !started && self.current(id, .validating) { self.clear(.workerUnavailable) }
        }
        switch source {
        case .file: environment.choose(id, finish: finish)
        case .window: environment.capture(id, finish: finish)
        }
    }

    /// Reads a window snapshot. Needs its own fresh action.
    func confirm(_ token: Ticket) {
        guard token == ticket, current(token.session, .preview) else { return }
        guard environment.authorizeAction(token.session) else { clear(.foregroundUnsafe); return }
        read(token)
    }

    /// The one way into a reading. Leaving `preview` makes it happen at most once.
    private func read(_ token: Ticket) {
        guard token == ticket, current(token.session, .preview), let image else { return }
        let limit = begin(.reading, seconds: 60)
        let started = environment.recognize(image, session: token.session, until: limit) { [weak self] result in
            guard let self, self.ticket == token, self.current(token.session, .reading) else { return }
            guard let result else { self.clear(.readingFailed); return }
            self.evidence = result
            self.begin(.ready, seconds: 60)
        }
        if !started && current(token.session, .reading) { clear(.workerUnavailable) }
    }

    func edit(_ value: String, for token: Ticket) {
        guard token == ticket, current(token.session, .ready), !invalidEdit else { return }
        withdraw()
        guard value.utf8.count <= ImageGuideEvidence.queryLimit, ImageGuideEvidence.printable(value) else {
            invalidEdit = true
            query = ""
            answer = .abstain
            return
        }
        query = value
        answer = nil
    }

    func resetQuery(_ token: Ticket) {
        guard token == ticket, current(token.session, .ready) else { return }
        withdraw()
        query = ""
        invalidEdit = false
        answer = nil
    }

    /// Speak Question. Needs a fresh action in IRIS, like Confirm. The text only
    /// fills the query, under the same limits as typing. It is never asked here.
    func listen(_ token: Ticket) {
        guard token == ticket, current(token.session, .ready), !hearing.isActive else { return }
        guard environment.authorizeAction(token.session) else { clear(.foregroundUnsafe); return }
        resetQuery(token)
        guard current(token.session, .ready) else { return }
        let id = UUID(), limit = environment.now + .seconds(Self.recordingLimit)
        utterance = id
        hearingLimit = limit
        hearing = .starting
        environment.listen(token.session, until: limit) { [weak self] report in
            // Every edit, reset, Ask, clear or stop spends this recording first.
            guard let self, self.current(token.session, .ready), self.utterance == id else { return }
            switch report {
            case .recording:
                if self.hearing == .starting { self.hearing = .recording }
            case .heard(let text):
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { self.refuse(.nothing); return }
                self.edit(words, for: token)
            case .refused(let reason): self.refuse(reason)
            }
        }
    }

    /// Stopping never needs authority.
    func finishListening(_ token: Ticket) {
        guard token == ticket, current(token.session, .ready), hearing.microphoneRequested else { return }
        transcribe()
    }

    private func transcribe() {
        hearing = .transcribing
        hearingLimit = environment.now + .seconds(Self.transcriptLimit)
        environment.finishListening(session)
    }

    private func refuse(_ reason: ImageGuideVoiceRefusal) {
        quiet()
        hearing = .refused(reason)
    }

    /// Ends any recording. A late report no longer has a taker.
    private func quiet() {
        utterance = nil
        hearingLimit = nil
        if hearing != .idle { hearing = .idle }
        environment.silence(session)
    }

    /// Ask IRIS, the only way to ask. One confident exact line answers directly,
    /// without the model. Anything else must pass the grounded rules first.
    /// Uses the confirmed reading only and does not extend its expiry. Typed and
    /// spoken questions are treated alike, and the result is only shown.
    func ask(_ token: Ticket) {
        guard token == ticket, current(token.session, .ready), !invalidEdit, grounding != .asking else { return }
        withdraw()
        answer = nil
        if let exact = evidence?.answer(query), exact != .abstain {
            answer = exact
            return
        }
        guard let evidence, let prompt = evidence.prompt(query) else { grounding = .settled(.abstain); return }
        grounding = .asking
        question = Task { [weak self, environment] in
            let pick = await environment.reason(prompt)
            // Every edit, reset, clear or stop cancels this task first.
            guard !Task.isCancelled, let self, self.current(token.session, .ready) else { return }
            switch pick {
            case .line(let index): self.grounding = .settled(evidence.accept(index, from: prompt))
            case .nothing: self.grounding = .settled(.abstain)
            case .unavailable: self.grounding = .unavailable
            }
        }
    }

    private func withdraw() {
        question?.cancel()
        question = nil
        grounding = nil
        quiet()
    }

    var hasSession: Bool { deadline != nil }

    func check() {
        guard let deadline else { return }
        if environment.now >= deadline { clear(.timedOut) }
        else if !environment.safe(session) { clear(.foregroundUnsafe) }
        else if let hearingLimit, environment.now >= hearingLimit {
            if hearing == .transcribing { refuse(.nothing) } else { transcribe() }
        }
    }

    private func current(_ id: UUID, _ expected: Phase) -> Bool {
        guard id == session, phase == expected else { return false }
        check()
        return id == session && phase == expected
    }

    @discardableResult private func begin(_ phase: Phase, seconds: Int) -> ContinuousClock.Instant {
        let limit = environment.now + .seconds(seconds)
        deadline = limit
        self.phase = phase
        return limit
    }

    func clear(_ cause: Cause? = nil) {
        withdraw()
        let revoke = hasSession
        let old = session
        session = UUID()
        deadline = nil
        source = nil
        ticket = nil
        image = nil
        evidence = nil
        query = ""
        invalidEdit = false
        answer = nil
        refusal = nil
        phase = cause.map(Phase.stopped) ?? .empty
        if revoke {
            environment.cancel(old)
            environment.dismiss(old)
        }
    }
}
