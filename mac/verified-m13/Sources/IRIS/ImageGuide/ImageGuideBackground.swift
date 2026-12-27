import Combine
import Foundation

/// The only persisted value is the user's choice. M11 kept it in memory, so
/// absence means automatic readiness with a complete, fresh set of grants.
/// A missing grant, sleep, tap failure or quit must never write a pause.
@MainActor final class ImageGuideBackground: ObservableObject {
    static let preference = "IRIS.globeHoldEnabled"

    enum Grant: String, CaseIterable {
        case input = "Input Monitoring"
        case screen = "Screen Recording"
        case microphone = "Microphone"
        case speech = "Speech Recognition"
    }

    struct Access {
        var supported: Bool
        var screen: Bool
        var voice: (microphone: Bool, speech: Bool)?

        @MainActor static func current() -> Self {
            guard #available(macOS 15.2, *) else {
                return Self(supported: false, screen: false, voice: nil)
            }
            return Self(supported: true, screen: ImageGuideCapture.automaticPermitted,
                        voice: ImageGuideVoice.grants)
        }
    }

    enum State: Equatable {
        case idle, paused, suspended, ready, stopped, unsupported, undisclosed
        case missing([Grant])

        var notice: String? {
            switch self {
            case .idle, .ready: return nil
            case .paused: return "Globe Hold is paused until you resume it."
            case .suspended: return "Globe Hold is suspended."
            case .stopped: return "Globe listener stopped. Check again to retry."
            case .unsupported: return "Fn questions require macOS 15.2 or later."
            case .undisclosed: return "This build lacks voice usage descriptions."
            case .missing(let grants):
                return "Check " + grants.map(\.rawValue).joined(separator: ", ") + " in Privacy & Security."
            }
        }
    }

    enum Interruption { case computer, display, session, lock }

    private let globe: ImageGuideGlobe
    private let defaults: UserDefaults
    private let read: () -> Access
    private var running = false
    private var interruptions = Set<Interruption>()
    @Published private(set) var enabled: Bool
    @Published private(set) var state = State.idle {
        didSet { if oldValue != state { changed?() } }
    }
    var changed: (() -> Void)?
    var cancelSession: (() -> Void)?

    init(globe: ImageGuideGlobe, defaults: UserDefaults, read: @escaping () -> Access) {
        self.globe = globe
        self.defaults = defaults
        self.read = read
        enabled = defaults.object(forKey: Self.preference) == nil || defaults.bool(forKey: Self.preference)
        globe.ended = { [weak self] in self?.listenerEnded() }
    }

    func start() {
        guard !running else { return }
        running = true
        refresh()
    }

    func setEnabled(_ value: Bool) {
        defaults.set(value, forKey: Self.preference)
        enabled = value
        refresh()
    }

    func refresh(retryStopped: Bool = false) {
        guard running else { return }
        guard enabled else { stop(.paused); return }
        guard interruptions.isEmpty else { stop(.suspended); return }
        // Menu validation and repeated activation must not spin up failed taps.
        guard state != .stopped || retryStopped else { return }

        let access = read()
        guard access.supported else { stop(.unsupported); return }
        guard let voice = access.voice else { stop(.undisclosed); return }
        var missing: [Grant] = []
        if !globe.permitted { missing.append(.input) }
        if !access.screen { missing.append(.screen) }
        if !voice.microphone { missing.append(.microphone) }
        if !voice.speech { missing.append(.speech) }
        guard missing.isEmpty else { stop(.missing(missing)); return }

        if globe.status == .on {
            // A lost tap cancels the current session before any later retry.
            guard globe.check() else { return }
        } else {
            globe.turnOn()
        }
        if globe.status == .on { state = .ready }
    }

    func suspend(_ reason: Interruption) {
        guard running, interruptions.insert(reason).inserted else { return }
        stop(enabled ? .suspended : .paused)
    }

    func resume(_ reason: Interruption) {
        guard running, interruptions.remove(reason) != nil, interruptions.isEmpty else { return }
        refresh()
    }

    func terminate() {
        running = false
        interruptions.removeAll()
        stop(.idle)
    }

    private func stop(_ result: State) {
        if globe.status != .off { globe.turnOff() }
        state = result
    }

    private func listenerEnded() {
        cancelSession?()
        switch globe.status {
        case .denied: state = .missing([.input])
        case .stopped: state = .stopped
        case .off, .on: break
        }
    }
}
