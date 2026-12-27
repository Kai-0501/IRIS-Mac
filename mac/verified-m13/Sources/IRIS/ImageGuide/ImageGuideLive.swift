import AppKit
import ImageGuideCore
import SwiftUI
import UniformTypeIdentifiers

extension ImageGuideCard where Accessory == EmptyView {
    init() {
        self.init(host: ImageGuideLive(), copy: ImageGuideCopy(
            badge: "Offline · Static PNG",
            introduction: "IRIS reads only the image you choose. It does not watch your screen or take actions. Choose a local PNG, up to 12 MiB, that is not synced to a cloud service. IRIS itself works offline. macOS may still contact cloud services while its file panel is open.",
            action: "Choose PNG…",
            idle: "Nothing to preview yet. When you open a PNG, IRIS reads it on this Mac right away.",
            choosing: "Open one PNG to read it on this Mac, or cancel. The chooser expires after 90 seconds.",
            refused: "Stopped. IRIS must stay in front and in view. Start again.",
            capture: ImageGuideLive.windows == nil ? nil : ImageGuideCopy.Capture(
                badge: "Offline · Window snapshot, not live",
                idleBadge: "Offline · Static images only",
                disclosure: "Capture Window: macOS may ask you to allow Screen & System Audio Recording. That permission is broader than what IRIS does. IRIS takes one still snapshot of only the window you choose in the macOS picker: no audio, no background capture, not live. If you cancel or macOS denies access, there is no new snapshot. After allowing access, you may need to quit and reopen IRIS.",
                action: "Capture Window…",
                choosing: "Choose one window in the macOS picker, or cancel there, within 90 seconds. If you use Clear here instead, Capture Window stays off until you reopen IRIS."),
            voice: ImageGuideVoice.isDisclosed
                ? "Speak Question turns the microphone on only after you click it, for one short question. Speech becomes text on this Mac, or not at all. IRIS keeps no audio. The first time, that click only lets macOS ask for Microphone and Speech Recognition access. Answers appear on screen only."
                : nil)) { EmptyView() }
    }
}

/// An action needs a fresh event. The response of an already authorized
/// native sheet needs continuous ownership and visibility, not a second event.
struct ImageGuideScope {
    var owned, active, visible, consoleUsable, unrelatedSheet, foreignKey: Bool

    var safe: Bool {
        owned && active && visible && consoleUsable && !unrelatedSheet && !foreignKey
    }

    /// While the system picker may hold focus, IRIS can be inactive or covered.
    /// Ownership and an unlocked console are still required.
    var survivesHandoff: Bool { owned && consoleUsable && !unrelatedSheet }

    func permitsAction(parentKey: Bool, sameWindow: Bool, direct: Bool,
                       sourcePID: Int64?, age: TimeInterval) -> Bool {
        safe && parentKey && sameWindow && direct && sourcePID == 0 && (0...1).contains(age)
    }
}

@MainActor final class ImageGuideLive: ImageGuideHost {
    weak var window: NSWindow?
    let revocations = [NSApplication.willResignActiveNotification]
    private weak var parent: NSWindow?
    private var sessionID: UUID?
    private var selection: NSOpenPanel?
    // AppKit may still report this sheet as attached or key during completion.
    // Never keep its URLs alive while waiting for a change in key status.
    private weak var sheet: NSOpenPanel?
    // Held only between the panel response and the start of its admission job.
    private var admission: (token: ImageGuideSelection, url: URL)?
    private var eventFloor: TimeInterval = 0
    // Names the window a reply just admitted, until its one snapshot starts.
    private var snapshot: ImageGuideSelection?
    /// `system` lasts from the capture action until its preview is ready, or while
    /// macOS asks for voice access. `returning` lasts from there until IRIS is next
    /// seen in front. A recording never runs in either state.
    private enum Handoff { case settled, system, returning }
    private var handoff = Handoff.settled
    private let voice = ImageGuideVoice()
    private var access: Task<Void, Never>?
    var expectsHandoff: Bool { handoff != .settled }
    var now: Instant { ContinuousClock.now }

    /// Nil where macOS cannot report exactly what its picker returned.
    static var windows: (any ImageGuideWindowSource)? {
        if #available(macOS 15.2, *) { return ImageGuideCapture.shared }
        return nil
    }

    private func scope(_ owner: NSWindow, allowing panel: NSOpenPanel? = nil) -> ImageGuideScope {
        let key = NSApp.keyWindow
        let attached = owner.attachedSheet
        return ImageGuideScope(
            owned: window === owner && (sessionID == nil || parent === owner),
            active: NSApp.isActive && !NSApp.isHidden
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(),
            visible: ImageGuideDisplay.visible(owner),
            consoleUsable: ImageGuideDisplay.consoleUsable(on: owner.screen),
            unrelatedSheet: (attached != nil && attached !== panel)
                || (panel?.sheetParent != nil && panel?.sheetParent !== owner)
                || panel?.attachedSheet != nil,
            foreignKey: key != nil && key !== owner && key !== panel)
    }

    func authorizeAction(_ session: UUID) -> Bool {
        guard sessionID == nil || sessionID == session,
              selection == nil, let window, let event = NSApp.currentEvent,
              event.timestamp > eventFloor else { return false }
        let direct: Bool
        switch event.type {
        case .leftMouseUp:
            direct = window.contentView?.frame.contains(event.locationInWindow) == true
        case .keyDown, .keyUp:
            direct = !event.isARepeat && [36, 49, 76].contains(event.keyCode) // Return, Space, Enter
        default: return false
        }
        guard scope(window).permitsAction(
            parentKey: window.isKeyWindow && NSApp.keyWindow === window,
            sameWindow: event.window === window, direct: direct,
            sourcePID: event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID),
            age: ProcessInfo.processInfo.systemUptime - event.timestamp) else { return false }
        eventFloor = event.timestamp
        handoff = .settled
        parent = window
        sessionID = session
        return true
    }

    func safe(_ session: UUID) -> Bool {
        guard sessionID == session, let parent else { return false }
        let current = scope(parent, allowing: sheet)
        if current.safe {
            if handoff == .returning { handoff = .settled }
            return true
        }
        return expectsHandoff && current.survivesHandoff
    }

    func capture(_ session: UUID, finish: @escaping @MainActor (Selection) -> Void) {
        guard sessionID == session, selection == nil, let window = parent,
              scope(window).safe, window.isKeyWindow, NSApp.keyWindow === window else {
            finish(.failure(.foregroundUnsafe))
            return
        }
        guard let windows = Self.windows else { finish(.failure(.captureFailed)); return }
        handoff = .system
        windows.pick(session) { [weak self] result in
            guard let self, self.sessionID == session else { return }
            switch result {
            case .failure(let cause): finish(.failure(cause))
            case .success:
                let token = ImageGuideSelection()
                self.snapshot = token
                finish(.success(token))
            }
        }
    }

    func choose(_ session: UUID, finish: @escaping @MainActor (Selection) -> Void) {
        guard sessionID == session, selection == nil, let window = parent else {
            finish(.failure(.foregroundUnsafe))
            return
        }
        // Only after a capture was abandoned while macOS was still taking it.
        guard Self.windows?.isShooting != true else { finish(.failure(.workerUnavailable)); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        panel.canDownloadUbiquitousContents = false
        panel.canResolveUbiquitousConflicts = false
        panel.showsHiddenFiles = false
        panel.isRestorable = false
        panel.message = "Choose one local PNG that is not synced to a cloud service. Aliases are not accepted. IRIS reads it on this Mac as soon as you open it."
        guard sessionID == session, scope(window).safe, window.isKeyWindow, NSApp.keyWindow === window else {
            finish(.failure(.foregroundUnsafe))
            return
        }
        selection = panel
        sheet = panel
        panel.beginSheetModal(for: window) { [weak self, weak panel, weak window] response in
            guard let self, let panel, self.sessionID == session, self.selection === panel else { return }
            self.selection = nil
            guard let window, self.parent === window, self.safe(session) else {
                finish(.failure(.foregroundUnsafe))
                return
            }
            guard response == .OK, panel.urls.count == 1, let selected = panel.urls.first else {
                finish(.failure(.cancelled))
                return
            }
            let token = ImageGuideSelection()
            self.admission = (token, selected)
            finish(.success(token))
            // Admission starts inside finish. Drop a URL the controller refused.
            if self.admission?.token == token { self.admission = nil }
        }
    }

    func dismiss(_ session: UUID) {
        guard sessionID == session else { return }
        sessionID = nil
        parent = nil
        sheet = nil
        admission = nil
        snapshot = nil
        handoff = .settled
        access?.cancel()
        access = nil
        Self.windows?.abandon(session)
        let panel = selection
        selection = nil
        panel?.cancel(nil)
    }

    func validate(_ selected: ImageGuideSelection, session: UUID, until limit: Instant,
                  finish: @escaping @MainActor (Result<CGImage, ImageGuideRefusal>) -> Void) -> Bool {
        if snapshot == selected { return shoot(session, until: limit, finish: finish) }
        guard sessionID == session, let admission, admission.token == selected else { return false }
        self.admission = nil
        let url = admission.url
        return decode(session, until: limit, source: { active in
            ImageGuideInput.read(url, active: active)
        }, finish: finish)
    }

    /// One snapshot of the admitted window, then the same decoding as a file.
    private func shoot(_ session: UUID, until limit: Instant,
                       finish: @escaping @MainActor (Result<CGImage, ImageGuideRefusal>) -> Void) -> Bool {
        snapshot = nil
        guard sessionID == session, let windows = Self.windows else { return false }
        return windows.shoot(session) { [weak self] image in
            guard let self, self.sessionID == session else { return }
            guard let image else { finish(.failure(.unreadable)); return }
            let started = self.decode(session, until: limit, source: { active in
                ImageGuideSnapshot.encode(image, active: active)
            }, finish: finish)
            if !started { finish(.failure(.stopped)) }
        }
    }

    private func decode(_ session: UUID, until limit: Instant,
                        source: @escaping (_ active: () -> Bool) -> Result<Data, ImageGuideRefusal>,
                        finish: @escaping @MainActor (Result<CGImage, ImageGuideRefusal>) -> Void) -> Bool {
        ImageGuideWorker.shared.decode(session: session, until: limit, source: source, finish: { [weak self] result in
            guard let self, self.sessionID == session else { return }
            // A click already in flight before preview cannot confirm it.
            self.eventFloor = ProcessInfo.processInfo.systemUptime
            if self.handoff == .system { self.handoff = .returning }
            finish(result)
        })
    }

    func recognize(_ image: CGImage, session: UUID, until limit: Instant,
                   finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool {
        ImageGuideWorker.shared.recognize(image, session: session, until: limit, finish: finish)
    }

    func reason(_ prompt: ImageGuidePrompt) async -> ImageGuidePick {
        await ImageGuideReasoner.shared.pick(prompt)
    }

    func listen(_ session: UUID, until limit: Instant,
                report: @escaping @MainActor (ImageGuideVoiceReport) -> Void) {
        guard sessionID == session, let parent, scope(parent).safe, ImageGuideVoice.isDisclosed else {
            report(.refused(.unavailable))
            return
        }
        switch ImageGuideVoice.access {
        case .granted: voice.listen(until: limit, report: report)
        case .refused: report(.refused(.denied))
        case .undecided:
            // A click that leads to a macOS prompt never records.
            requestVoiceAccess(session)
            report(.refused(.asked))
        }
    }

    /// The macOS prompt may take focus. Only this session may survive that, and
    /// its expiry is not extended.
    private func requestVoiceAccess(_ session: UUID) {
        handoff = .system
        guard access == nil else { return }
        access = Task { [weak self] in
            await ImageGuideVoice.requestAccess()
            guard !Task.isCancelled, let self, self.sessionID == session else { return }
            self.access = nil
            if self.handoff == .system { self.handoff = .returning }
        }
    }

    func finishListening(_ session: UUID) { voice.finish() }

    func silence(_ session: UUID) { voice.cancel() }

    func cancel(_ session: UUID) { ImageGuideWorker.shared.cancel(session) }
}
