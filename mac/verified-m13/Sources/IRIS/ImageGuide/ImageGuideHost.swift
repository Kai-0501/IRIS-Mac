import AppKit

/// The one adapter an executable links behind the shared card. It decides what
/// authorizes an action and where bytes come from. There is no default adapter
/// and no runtime choice between adapters.
@MainActor package protocol ImageGuideHost: ImageGuideEnvironment {
    var window: NSWindow? { get set }
    /// Application notifications that also end a session. These only add to the
    /// card's fixed hide, close, lock, sleep, session and Space revocations.
    var revocations: [Notification.Name] { get }
    /// True only while a system picker or access prompt this session caused may
    /// hold focus. It suspends `revocations` and the Space revocation, never the
    /// others. An adapter must not record while it is true.
    var expectsHandoff: Bool { get }
}

extension ImageGuideHost {
    package var expectsHandoff: Bool { false }
}

/// Window and console facts required by every adapter.
@MainActor package enum ImageGuideDisplay {
    package static func visible(_ window: NSWindow) -> Bool {
        window.isVisible && !window.isMiniaturized && window.isOnActiveSpace
            && window.occlusionState.contains(.visible) && window.alphaValue > 0 && window.screen != nil
    }

    package static func consoleUsable(on screen: NSScreen?) -> Bool {
        guard let display = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              CGDisplayIsActive(display.uint32Value) != 0, CGDisplayIsAsleep(display.uint32Value) == 0,
              NSApp.isProtectedDataAvailable,
              let state = CGSessionCopyCurrentDictionary() as? [String: Any],
              state[kCGSessionOnConsoleKey as String] as? Bool == true,
              state[kCGSessionLoginDoneKey as String] as? Bool == true,
              state[kCGSessionUserIDKey as String] as? UInt32 == getuid() else { return false }
        // The optional lock flag can veto the affirmative console and protected-data checks.
        guard let locked = state["CGSSessionScreenIsLocked"] else { return true }
        return locked as? Bool == false
    }
}
