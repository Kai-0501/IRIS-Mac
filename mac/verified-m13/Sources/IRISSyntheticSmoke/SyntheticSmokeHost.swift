import AppKit
import Combine
import ImageGuideCore

/// Facts about the smoke window. Focus, key status and event origin are left out
/// on purpose: automation may press a control while another app is in front.
/// Acceptable only because this target can reach nothing but its own fixture.
struct SyntheticSmokeScope {
    var visible, consoleUsable, hidden, attachedSheet: Bool
    var safe: Bool { visible && consoleUsable && !hidden && !attachedSheet }

    @MainActor static func current(_ window: NSWindow) -> Self {
        Self(visible: ImageGuideDisplay.visible(window),
             consoleUsable: ImageGuideDisplay.consoleUsable(on: window.screen),
             hidden: NSApplication.shared.isHidden, attachedSheet: window.attachedSheet != nil)
    }
}

@MainActor final class SyntheticSmokeHost: ObservableObject, ImageGuideHost {
    typealias Probe = @MainActor (NSWindow) -> SyntheticSmokeScope
    typealias Reader = @MainActor (CGImage, UUID, ContinuousClock.Instant,
                                   @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool
    typealias Reasoner = @MainActor (ImageGuidePrompt) async -> ImageGuidePick

    weak var window: NSWindow?
    let revocations: [Notification.Name] = []
    /// Accepted by the worker since launch. In memory only, and kept across
    /// Clear so an unexpected second start stays visible.
    @Published private(set) var recognitionStarts = 0
    /// The scripted voice. No microphone, no speech framework and no sound: a
    /// recording always yields this one question.
    static let spokenQuestion = "What is the quarterly summary?"
    private var recording: (@MainActor (ImageGuideVoiceReport) -> Void)?

    private let probe: Probe
    private let reader: Reader
    private let reasoner: Reasoner
    private let fixture: SyntheticSmokeFixture
    private weak var parent: NSWindow?
    private var sessionID: UUID?
    private var selection: ImageGuideSelection?
    private var previewed: CGImage?
    var now: Instant { ContinuousClock.now }

    /// The parameters are for offline tests. The app always uses the defaults.
    init(probe: @escaping Probe = { SyntheticSmokeScope.current($0) },
         reader: @escaping Reader = {
             ImageGuideWorker.shared.recognize($0, session: $1, until: $2, finish: $3)
         },
         reasoner: @escaping Reasoner = { await ImageGuideReasoner.shared.pick($0) },
         fixture: SyntheticSmokeFixture = .bundled) {
        self.probe = probe
        self.reader = reader
        self.reasoner = reasoner
        self.fixture = fixture
    }

    func authorizeAction(_ session: UUID) -> Bool {
        guard let window, sessionID == nil || (sessionID == session && parent === window),
              probe(window).safe else { return false }
        parent = window
        sessionID = session
        return true
    }

    func safe(_ session: UUID) -> Bool {
        guard sessionID == session, let parent, window === parent else { return false }
        return probe(parent).safe
    }

    func choose(_ session: UUID, finish: @escaping @MainActor (Selection) -> Void) {
        guard safe(session), selection == nil else {
            finish(.failure(.foregroundUnsafe))
            return
        }
        let token = ImageGuideSelection()
        selection = token
        finish(.success(token))
    }

    func validate(_ selected: ImageGuideSelection, session: UUID, until limit: Instant,
                  finish: @escaping @MainActor (Result<CGImage, ImageGuideRefusal>) -> Void) -> Bool {
        guard sessionID == session, selection == selected else { return false }
        selection = nil
        let fixture = self.fixture
        return ImageGuideWorker.shared.decode(session: session, until: limit, source: { active in
            fixture.load(active: active)
        }, finish: { [weak self] result in
            guard let self, self.sessionID == session else { return }
            self.previewed = try? result.get()
            finish(result)
        })
    }

    func recognize(_ image: CGImage, session: UUID, until limit: Instant,
                   finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool {
        // Only the fixture raster this session previewed, and only once.
        guard sessionID == session, let approved = previewed, approved === image else { return false }
        previewed = nil
        guard reader(image, session, limit, finish) else { return false }
        recognitionStarts += 1
        return true
    }

    func reason(_ prompt: ImageGuidePrompt) async -> ImageGuidePick { await reasoner(prompt) }

    func listen(_ session: UUID, until limit: Instant,
                report: @escaping @MainActor (ImageGuideVoiceReport) -> Void) {
        guard safe(session) else { report(.refused(.unavailable)); return }
        recording = report
        report(.recording)
    }

    func finishListening(_ session: UUID) {
        guard sessionID == session, let report = recording else { return }
        recording = nil
        report(.heard(Self.spokenQuestion))
    }

    func silence(_ session: UUID) { recording = nil }

    func cancel(_ session: UUID) { ImageGuideWorker.shared.cancel(session) }

    func dismiss(_ session: UUID) {
        guard sessionID == session else { return }
        sessionID = nil
        parent = nil
        selection = nil
        previewed = nil
    }
}
