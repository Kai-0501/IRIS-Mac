import AppKit
import ImageGuideCore
import SwiftUI

/// All that leaves the tap. It never names another key.
enum ImageGuideGlobeEdge: Equatable {
    case down(alone: Bool), up
    /// Another modifier changed, or the event did not come from hardware.
    case other
    /// macOS disabled the tap.
    case stopped
}

@MainActor protocol ImageGuideGlobeSource: AnyObject {
    /// Checks Input Monitoring without ever prompting.
    var permitted: Bool { get }
    var live: Bool { get }
    var flags: CGEventFlags { get }
    /// How many key presses the session has seen. A bare count, never which keys.
    var presses: UInt32 { get }
    func start(_ report: @escaping @MainActor (ImageGuideGlobeEdge) -> Void) -> Bool
    func stop()
}

/// The physical listener has no preference or launch policy. Its status
/// describes this tap only. ImageGuideBackground owns restoration.
@MainActor final class ImageGuideGlobe: ObservableObject {
    enum Status: Equatable { case off, on, denied, stopped }

    var permitted: Bool { source.permitted }

    /// `spent` waits for the key to be released before another hold can count.
    private enum Phase: Equatable { case idle, holding(presses: UInt32), spent }

    @Published private(set) var status = Status.off
    var show: (() -> Void)?
    /// Called every time it turns off, for any reason.
    var ended: (() -> Void)?
    private let source: any ImageGuideGlobeSource
    private let usable: @MainActor () -> Bool
    private let delay: @MainActor (@escaping @MainActor () -> Void) -> Void
    private var phase = Phase.idle
    // A delay that ends after anything else happened no longer matches.
    private var turn = 0
    private var generation = 0

    init(source: any ImageGuideGlobeSource, usable: @escaping @MainActor () -> Bool,
         delay: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void) {
        self.source = source
        self.usable = usable
        self.delay = delay
    }

    convenience init() {
        self.init(source: ImageGuideGlobeTap(),
                  usable: { ImageGuideDisplay.consoleUsable(on: NSScreen.main) },
                  delay: { finish in
                      Task { @MainActor in
                          try? await Task.sleep(for: .milliseconds(550))
                          finish()
                      }
                  })
    }

    func turnOn() {
        guard status != .on else { return }
        guard source.permitted else { end(.denied); return }
        let current = generation
        guard source.start({ [weak self] edge in
            guard let self, self.generation == current else { return }
            self.receive(edge)
        }), source.live else {
            end(source.permitted ? .stopped : .denied)
            return
        }
        // A key already down when this starts must be released first.
        phase = source.flags.contains(.maskSecondaryFn) ? .spent : .idle
        status = .on
    }

    func turnOff() { end(.off) }

    /// Turns itself off if the permission or the tap is gone.
    @discardableResult func check() -> Bool {
        guard status == .on else { return false }
        guard source.permitted else { end(.denied); return false }
        guard source.live else { end(.stopped); return false }
        return true
    }

    private func end(_ result: Status) {
        generation += 1
        turn += 1
        phase = .idle
        source.stop()
        status = result
        ended?()
    }

    private func receive(_ edge: ImageGuideGlobeEdge) {
        guard status == .on else { return }
        turn += 1
        switch (edge, phase) {
        case (.stopped, _):
            end(source.permitted ? .stopped : .denied)
        case (.up, _):
            phase = .idle
        case (.down(alone: true), .idle):
            let presses = source.presses, started = turn
            phase = .holding(presses: presses)
            delay { [weak self] in self?.held(since: started) }
        case (.other, .idle):
            break
        default:
            phase = .spent
        }
    }

    private func held(since started: Int) {
        guard started == turn, case .holding(let presses) = phase else { return }
        phase = .spent
        guard check(), source.flags.isGlobeAlone, source.presses == presses, usable() else { return }
        show?()
    }
}

extension CGEventFlags {
    /// Caps Lock may stay on. It is not a chord.
    var isGlobeAlone: Bool {
        contains(.maskSecondaryFn)
            && isDisjoint(with: [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskHelp, .maskNumericPad])
    }
}

/// Owned by one tap, so a late event from an old tap reaches nobody.
private final class ImageGuideGlobeListener {
    var report: (@MainActor (ImageGuideGlobeEdge) -> Void)?
    init(_ report: @escaping @MainActor (ImageGuideGlobeEdge) -> Void) { self.report = report }
}

/// Runs on the main run loop and always hands the event back untouched.
private let imageGuideGlobeCallback: CGEventTapCallBack = { _, type, event, info in
    if let info {
        let listener = Unmanaged<ImageGuideGlobeListener>.fromOpaque(info).takeUnretainedValue()
        let edge = ImageGuideGlobeTap.edge(
            type, keyCode: event.getIntegerValueField(.keyboardEventKeycode),
            sourcePID: event.getIntegerValueField(.eventSourceUnixProcessID), flags: event.flags)
        if let report = listener.report { MainActor.assumeIsolated { report(edge) } }
    }
    return Unmanaged.passUnretained(event)
}

/// One listen-only tap for modifier changes. It cannot change, hold back or send
/// an event, and it receives no ordinary key.
@MainActor final class ImageGuideGlobeTap: ImageGuideGlobeSource {
    private var running: (port: CFMachPort, loop: CFRunLoopSource, listener: ImageGuideGlobeListener)?

    var permitted: Bool { CGPreflightListenEventAccess() }
    var live: Bool { running.map { CGEvent.tapIsEnabled(tap: $0.port) } ?? false }
    var flags: CGEventFlags { CGEventSource.flagsState(.combinedSessionState) }
    var presses: UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) }

    /// 63 is the hardware Globe/Fn key. Arrow and function keys can carry the same
    /// flag, so the flag alone is not enough.
    nonisolated static func edge(_ type: CGEventType, keyCode: Int64, sourcePID: Int64,
                                 flags: CGEventFlags) -> ImageGuideGlobeEdge {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { return .stopped }
        guard type == .flagsChanged, keyCode == 63, sourcePID == 0 else { return .other }
        return flags.contains(.maskSecondaryFn) ? .down(alone: flags.isGlobeAlone) : .up
    }

    func start(_ report: @escaping @MainActor (ImageGuideGlobeEdge) -> Void) -> Bool {
        stop()
        // Always first: creating a tap without access may make macOS prompt.
        guard permitted else { return false }
        let listener = ImageGuideGlobeListener(report)
        let retained = Unmanaged.passRetained(listener)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: CGEventMask(1) << CGEventMask(CGEventType.flagsChanged.rawValue),
            callback: imageGuideGlobeCallback, userInfo: retained.toOpaque()) else {
            retained.release()
            return false
        }
        guard let loop = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            retained.release()
            return false
        }
        running = (port, loop, listener)
        CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard live else { stop(); return false }
        return true
    }

    func stop() {
        guard let (port, loop, listener) = running else { return }
        running = nil
        listener.report = nil
        CGEvent.tapEnable(tap: port, enable: false)
        // This may run inside the tap's own callback, so free it afterwards.
        DispatchQueue.main.async {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), loop, .commonModes)
            CFMachPortInvalidate(port)
            Unmanaged.passUnretained(listener).release()
        }
    }
}

/// Pausing remains available when a grant is missing or the tap stopped.
@MainActor struct ImageGuideGlobeSwitch: View {
    @ObservedObject var background: ImageGuideBackground

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Button(background.enabled ? "Pause Globe Hold" : "Resume Globe Hold") {
                background.setEnabled(!background.enabled)
            }
            Text(verbatim: background.state.notice ?? "Hold Globe (Fn) alone for one snapshot and spoken question. Hold again to dismiss.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22).padding(.bottom, 16)
    }
}

/// Temporary M9 proof control. Not a mode: one click in the IRIS window arms it,
/// in memory only, and only if Globe hold is on. The next accepted physical
/// Fn hold uses it up, whatever the target or outcome. That one session skips
/// reading, voice and the model, and goes straight to the existing TextEdit
/// binding, recheck and single insertion of the fixed literal. Expiry after 60
/// seconds, Cancel, Globe turning off and quitting all clear it. Nothing reads
/// a preference, an environment variable or a launch argument.
@MainActor final class ImageGuideTypeTest: ObservableObject {
    static let lifetime: Duration = .seconds(60)

    @Published private(set) var armed = false
    private var until: ContinuousClock.Instant?
    private var timer: Task<Void, Never>?
    private let globeOn: @MainActor () -> Bool
    private let now: @MainActor () -> ContinuousClock.Instant

    init(globeOn: @escaping @MainActor () -> Bool,
         now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.globeOn = globeOn
        self.now = now
    }

    /// Only from the user's click. Refused if Globe hold is off. Arming again
    /// when already armed changes nothing, so the 60 seconds are never extended.
    func arm() {
        refresh()
        guard !armed, globeOn() else { return }
        until = now().advanced(by: Self.lifetime)
        armed = true
        timer = Task { [weak self] in
            try? await Task.sleep(for: Self.lifetime + .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// Clears an expired arm, or any arm once Globe hold is off.
    func refresh() {
        if armed && !live { cancel() }
    }

    /// Called once by every accepted Fn hold. Always disarms. True only for a
    /// live arm: armed, Globe hold on, and inside the 60 seconds.
    func consume() -> Bool {
        let use = live
        cancel()
        return use
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        until = nil
        if armed { armed = false }
    }

    private var live: Bool {
        armed && globeOn() && until.map { now() < $0 } == true
    }

    static func message(armed: Bool, globeOn: Bool) -> String {
        if armed {
            return "Armed for the next physical Fn hold, within 60 seconds. It will type the fixed text “Hello from IRIS” ONLY in an unsaved, blank, focused TextEdit document, once. No reading, voice or model. Anything else is refused and nothing is typed. The next hold uses it up either way."
        }
        let start = globeOn ? "Temporary test, off." : "Temporary test, off. Turn on Globe Hold first."
        return start + " When armed, the next physical Fn hold within 60 seconds types the fixed text “Hello from IRIS” ONLY in an unsaved, blank, focused TextEdit document. Not kept after quitting."
    }
}
