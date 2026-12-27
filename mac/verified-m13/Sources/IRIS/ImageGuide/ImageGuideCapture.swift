import CoreGraphics
import Foundation
import ImageGuideCore
@preconcurrency import ScreenCaptureKit

/// One window chosen in the system picker, then one still image of it.
@MainActor protocol ImageGuideWindowSource: AnyObject {
    /// True until a started snapshot call returns, even if its session ended.
    var isShooting: Bool { get }
    func pick(_ session: UUID, finish: @escaping @MainActor (Result<Void, ImageGuideController.Cause>) -> Void)
    func shoot(_ session: UUID, finish: @escaping @MainActor (CGImage?) -> Void) -> Bool
    func abandon(_ session: UUID)
}

/// The only file that touches ScreenCaptureKit. The native picker remains
/// explicit; the Fn session admits only the foreground process's frontmost
/// normal window, confirmed by exact window number and owner in both system
/// lists, after checking existing OS consent.
    /// Never requests broader permission, starts a stream, or captures audio.
@available(macOS 15.2, *)
@MainActor final class ImageGuideCapture: ImageGuideWindowSource {
    static let shared = ImageGuideCapture()

    private struct Prior {
        let active: Bool
        let configuration: SCContentSharingPickerConfiguration
    }

    /// Belongs to one request. The picker does not promise a callback thread.
    private final class Listener: NSObject, SCContentSharingPickerObserver {
        enum Reply: @unchecked Sendable { case chosen(SCContentFilter), cancelled, failed }
        private let deliver: @MainActor @Sendable (Reply, _ streamless: Bool) -> Void

        init(_ deliver: @escaping @MainActor @Sendable (Reply, _ streamless: Bool) -> Void) {
            self.deliver = deliver
            super.init()
        }

        private nonisolated func send(_ reply: Reply, streamless: Bool) {
            let deliver = self.deliver
            Task { @MainActor in deliver(reply, streamless) }
        }

        nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
                                              for stream: SCStream?) {
            send(.chosen(filter), streamless: stream == nil)
        }

        nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
            send(.cancelled, streamless: stream == nil)
        }

        nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
            send(.failed, streamless: true)
        }
    }

    private var gate = ImageGuideWindowGate()
    private var listener: Listener?
    private var prior: Prior?
    private var chosen: (filter: SCContentFilter, size: ImageGuideSnapshotSize)?
    private var automaticInFlight = false

    private init() {}

    var isShooting: Bool { gate.isShooting || automaticInFlight }

    func pick(_ session: UUID, finish: @escaping @MainActor (Result<Void, ImageGuideController.Cause>) -> Void) {
        guard !automaticInFlight else { finish(.failure(.workerUnavailable)); return }
        guard !gate.isLocked else { finish(.failure(.captureLocked)); return }
        guard let ownBundle = Bundle.main.bundleIdentifier else { finish(.failure(.captureFailed)); return }
        guard gate.begin(session) else { finish(.failure(.workerUnavailable)); return }

        let picker = SCContentSharingPicker.shared
        prior = Prior(active: picker.isActive, configuration: picker.defaultConfiguration)
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = .singleWindow
        configuration.allowsChangingSelectedContent = false
        configuration.excludedBundleIDs = [ownBundle]
        let listener = Listener { [weak self] reply, streamless in
            self?.receive(reply, streamless: streamless, session: session, ownBundle: ownBundle, finish: finish)
        }
        self.listener = listener
        picker.defaultConfiguration = configuration
        picker.add(listener)
        picker.isActive = true
        picker.present(using: .window)
    }

    private func receive(_ reply: Listener.Reply, streamless: Bool, session: UUID, ownBundle: String,
                         finish: @MainActor (Result<Void, ImageGuideController.Cause>) -> Void) {
        switch gate.answer(session, streamless: streamless) {
        case .ignored: return // stale, duplicate or abandoned
        case .foreign:
            restore()
            finish(.failure(.captureLocked))
            return
        case .accepted: stopListening()
        }
        switch reply {
        case .cancelled:
            settle(session)
            finish(.failure(.cancelled))
        case .failed:
            settle(session)
            finish(.failure(.captureFailed))
        case .chosen(let filter):
            guard let size = Self.facts(filter).admitted(ownProcess: getpid(), ownBundle: ownBundle) else {
                settle(session)
                finish(.failure(.windowRefused))
                return
            }
            // The picker stays active, because its grant covers this one filter.
            chosen = (filter, size)
            finish(.success(()))
        }
    }

    private static func facts(_ filter: SCContentFilter) -> ImageGuideWindowFacts {
        let windows = filter.includedWindows
        let owner = windows.first?.owningApplication
        return ImageGuideWindowFacts(
            windowStyle: filter.style == .window, windows: windows.count,
            displays: filter.includedDisplays.count, applications: filter.includedApplications.count,
            owner: owner?.processID, ownerBundle: owner?.bundleIdentifier,
            rect: filter.contentRect, scale: Double(filter.pointPixelScale))
    }

    func shoot(_ session: UUID, finish: @escaping @MainActor (CGImage?) -> Void) -> Bool {
        guard let chosen, gate.shoot(session) else { return false }
        self.chosen = nil
        Task { @MainActor [self] in
            let image = await Self.snapshot(chosen.filter, size: chosen.size)
            settle(session)
            finish(image)
        }
        return true
    }

    /// Do not prompt. The user must grant standard Screen Recording separately.
    static var automaticPermitted: Bool { CGPreflightScreenCaptureAccess() }

    /// One shareable list, one front-to-back metadata list, one chosen window,
    /// one still capture. No title, other window image, full-display fallback,
    /// or persistent data.
    func captureCurrent(owner: Int32, valid: @escaping @MainActor () -> Bool,
                        finish: @escaping @MainActor (Result<ImageGuidePillShot, ImageGuidePillCaptureFailure>) -> Void) {
        guard Self.automaticPermitted else { finish(.failure(.permission)); return }
        guard !automaticInFlight, gate.isIdle else { finish(.failure(.busy)); return }
        guard owner > 0, owner != getpid(), valid() else { finish(.failure(.stopped)); return }
        automaticInFlight = true
        Task { @MainActor [self] in
            defer { automaticInFlight = false }
            guard valid(), Self.automaticPermitted else { finish(.failure(.stopped)); return }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
                  valid(), Self.automaticPermitted else { finish(.failure(.stopped)); return }
            // Read right after the await, with no suspension before the next check.
            let ordered = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]).flatMap(ImageGuideListedWindow.list)
            guard valid(), Self.automaticPermitted else { finish(.failure(.stopped)); return }
            let shareable = content.windows.map {
                ImageGuideShareableWindow(id: $0.windowID, owner: $0.owningApplication?.processID,
                                          layer: $0.windowLayer, onScreen: $0.isOnScreen)
            }
            guard let chosen = ImageGuideActiveWindow.choose(owner: owner, ownProcess: getpid(),
                                                             ordered: ordered, shareable: shareable),
                  let window = content.windows.first(where: { $0.windowID == chosen }),
                  window.owningApplication?.processID == owner,
                  // Geometry of the same listed window, so a later target can be tied to it.
                  let bounds = ordered?.first(where: { $0.id == chosen })?.bounds,
                  let ownBundle = Bundle.main.bundleIdentifier else { finish(.failure(.ambiguous)); return }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            guard let size = Self.facts(filter).admitted(ownProcess: getpid(), ownBundle: ownBundle),
                  valid(), Self.automaticPermitted else { finish(.failure(.stopped)); return }
            let image = await Self.snapshot(filter, size: size)
            guard valid(), Self.automaticPermitted else { finish(.failure(.stopped)); return }
            guard let image else { finish(.failure(.failed)); return }
            finish(.success(ImageGuidePillShot(image: image, bounds: bounds)))
        }
    }

    private static func snapshot(_ filter: SCContentFilter, size: ImageGuideSnapshotSize) async -> CGImage? {
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.ignoreShadowsSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
              size.admits(width: image.width, height: image.height) else { return nil }
        return image
    }

    /// Ends a session's claim. Without a reply, capture stays locked until IRIS
    /// is opened again, because a later request could receive the old reply.
    func abandon(_ session: UUID) {
        if gate.abandon(session) { restore() }
    }

    private func settle(_ session: UUID) {
        gate.finish(session)
        restore()
    }

    private func stopListening() {
        guard let listener else { return }
        self.listener = nil
        SCContentSharingPicker.shared.remove(listener)
    }

    private func restore() {
        stopListening()
        chosen = nil
        guard let prior else { return }
        self.prior = nil
        let picker = SCContentSharingPicker.shared
        picker.defaultConfiguration = prior.configuration
        picker.isActive = prior.active
    }
}
