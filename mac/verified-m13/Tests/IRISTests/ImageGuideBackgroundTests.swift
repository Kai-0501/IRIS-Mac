import AppKit
import XCTest
@testable import IRIS

/// A new rig is a fresh process model. Only the isolated defaults domain is
/// shared. No system preflight, event tap, user interface or session is started.
@MainActor private final class BackgroundRig {
    let source = ScriptedGlobe()
    var access = ImageGuideBackground.Access(supported: true, screen: true, voice: (true, true))
    var reads = 0, shown = 0, cancelled = 0
    var pending: [@MainActor () -> Void] = []
    lazy var globe = ImageGuideGlobe(source: source, usable: { true },
                                    delay: { [unowned self] in self.pending.append($0) })
    lazy var arm = ImageGuideTypeTest(globeOn: { [unowned self] in self.globe.status == .on })
    private(set) var background: ImageGuideBackground!

    init(_ defaults: UserDefaults) {
        globe.show = { [unowned self] in self.shown += 1 }
        background = ImageGuideBackground(globe: globe, defaults: defaults) { [unowned self] in
            self.reads += 1
            return self.access
        }
        background.cancelSession = { [unowned self] in
            self.arm.cancel()
            self.cancelled += 1
        }
    }

    func press() {
        source.flags = .maskSecondaryFn
        source.report?(.down(alone: true))
    }

    func elapse() {
        let due = pending
        pending.removeAll()
        for finish in due { finish() }
    }
}

@MainActor final class ImageGuideBackgroundTests: XCTestCase {
    private func withDefaults(_ test: (UserDefaults) throws -> Void) throws {
        let name = "IRIS.Tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try test(defaults)
    }

    func testInitialStateAndGrantedMigrationAreQuietAndIdempotent() throws {
        try withDefaults { defaults in
            let rig = BackgroundRig(defaults)
            rig.background.refresh() // early activation before launch
            XCTAssertEqual(rig.background.state, .idle)
            XCTAssertEqual(rig.reads, 0)
            XCTAssertEqual(rig.source.started, 0)
            XCTAssertFalse(rig.arm.armed)
            for _ in 0..<4 {
                rig.background.start()
                rig.background.refresh()
            }
            XCTAssertEqual(rig.background.state, .ready)
            XCTAssertNil(rig.background.state.notice)
            XCTAssertTrue(rig.background.enabled)
            XCTAssertEqual(rig.source.started, 1)
            XCTAssertEqual(rig.shown, 0)
            XCTAssertNil(defaults.object(forKey: ImageGuideBackground.preference))
            rig.background.terminate()
            let upgrade = BackgroundRig(defaults)
            upgrade.background.start()
            XCTAssertEqual(upgrade.background.state, .ready)
            XCTAssertEqual(upgrade.source.started, 1)
            XCTAssertEqual(upgrade.shown, 0)
        }
    }

    func testPauseAndResumeSurviveFreshInstancesAndDoNotRestoreAnArm() throws {
        try withDefaults { defaults in
            let first = BackgroundRig(defaults)
            first.background.start()
            first.arm.arm()
            first.press()
            first.background.setEnabled(false)
            first.elapse()
            XCTAssertFalse(first.arm.armed)
            XCTAssertEqual(first.shown, 0)
            XCTAssertEqual(first.cancelled, 1)
            first.background.terminate()

            let paused = BackgroundRig(defaults)
            paused.background.start()
            paused.background.suspend(.lock)
            paused.background.resume(.lock)
            paused.background.refresh()
            XCTAssertEqual(paused.background.state, .paused)
            XCTAssertFalse(paused.background.enabled)
            XCTAssertEqual(paused.source.started, 0)
            XCTAssertEqual(paused.reads, 0)
            paused.background.setEnabled(true)
            XCTAssertEqual(paused.background.state, .ready)
            paused.background.terminate()
            XCTAssertEqual(defaults.object(forKey: ImageGuideBackground.preference) as? Bool, true)

            let resumed = BackgroundRig(defaults)
            resumed.background.start()
            XCTAssertEqual(resumed.source.started, 1)
            XCTAssertFalse(resumed.arm.armed)
            XCTAssertEqual(resumed.shown, 0)
        }
    }

    func testEachMissingGrantBlocksTheListenerWithoutLosingIntent() throws {
        try withDefaults { defaults in
            for grant in ImageGuideBackground.Grant.allCases {
                let rig = BackgroundRig(defaults)
                switch grant {
                case .input: rig.source.permitted = false
                case .screen: rig.access.screen = false
                case .microphone: rig.access.voice = (false, true)
                case .speech: rig.access.voice = (true, false)
                }
                rig.background.start()
                XCTAssertEqual(rig.background.state, .missing([grant]))
                XCTAssertTrue(rig.background.state.notice?.contains(grant.rawValue) == true)
                XCTAssertTrue(rig.background.enabled)
                XCTAssertEqual(rig.source.started, 0)
                rig.source.permitted = true
                rig.access.screen = true
                rig.access.voice = (true, true)
                rig.background.refresh()
                XCTAssertEqual(rig.background.state, .ready)
                XCTAssertEqual(rig.source.started, 1)
                rig.background.terminate()
            }
        }
    }

    func testMissingGrantsCanBePausedAndNeverEnableAnIncompleteBuild() throws {
        try withDefaults { defaults in
            let rig = BackgroundRig(defaults)
            rig.source.permitted = false
            rig.access.screen = false
            rig.access.voice = (false, false)
            rig.background.start()
            XCTAssertEqual(rig.background.state, .missing(ImageGuideBackground.Grant.allCases))
            rig.background.setEnabled(false)
            rig.background.terminate()
            let next = BackgroundRig(defaults)
            next.background.start()
            XCTAssertEqual(next.background.state, .paused)
            next.access.voice = nil
            next.background.setEnabled(true)
            XCTAssertEqual(next.background.state, .undisclosed)
            next.access.supported = false
            next.background.refresh()
            XCTAssertEqual(next.background.state, .unsupported)
            XCTAssertEqual(next.source.started, 0)
        }
    }

    func testRevocationStopsTheSessionButRestartUsesFreshGrants() throws {
        try withDefaults { defaults in
            let rig = BackgroundRig(defaults)
            rig.background.start()
            rig.background.setEnabled(true)
            rig.press()
            rig.elapse()
            XCTAssertEqual(rig.shown, 1)
            rig.access.screen = false
            rig.background.refresh()
            XCTAssertEqual(rig.cancelled, 1)
            XCTAssertEqual(rig.globe.status, .off)
            XCTAssertEqual(rig.background.state, .missing([.screen]))
            rig.background.terminate()
            let next = BackgroundRig(defaults)
            next.background.start()
            XCTAssertEqual(next.background.state, .ready)
            XCTAssertEqual(next.shown, 0)
        }
    }

    func testOverlappingInterruptionsDiscardHoldsAndStaleListeners() throws {
        try withDefaults { defaults in
            let rig = BackgroundRig(defaults)
            rig.background.start()
            let stale = try XCTUnwrap(rig.source.report)
            rig.press()
            rig.arm.arm()
            for reason in [ImageGuideBackground.Interruption.lock, .display, .computer, .session, .lock] {
                rig.background.suspend(reason)
            }
            XCTAssertEqual(rig.cancelled, 1)
            XCTAssertFalse(rig.arm.armed)
            for reason in [ImageGuideBackground.Interruption.computer, .session, .display, .display] {
                rig.background.resume(reason)
                rig.background.refresh()
                XCTAssertEqual(rig.background.state, .suspended)
                XCTAssertEqual(rig.source.started, 1)
            }
            rig.background.resume(.lock)
            rig.background.resume(.lock)
            XCTAssertEqual(rig.source.started, 2)
            stale(.stopped)
            stale(.up)
            rig.press() // held across wake
            rig.elapse()
            XCTAssertEqual(rig.shown, 0)
            XCTAssertEqual(rig.background.state, .ready)
            rig.source.report?(.up)
            rig.press()
            rig.elapse()
            XCTAssertEqual(rig.shown, 1)
            rig.background.terminate()
            rig.background.refresh()
            rig.background.resume(.lock)
            XCTAssertEqual(rig.cancelled, 2)
            XCTAssertEqual(rig.source.started, 2)
            XCTAssertEqual(rig.background.state, .idle)
        }
    }

    func testWakeRechecksAccessAndCannotUndoPause() throws {
        try withDefaults { defaults in
            let rig = BackgroundRig(defaults)
            rig.background.start()
            rig.background.suspend(.display)
            rig.source.permitted = false
            rig.background.resume(.display)
            XCTAssertEqual(rig.background.state, .missing([.input]))
            rig.background.suspend(.computer)
            rig.background.setEnabled(false)
            rig.source.permitted = true
            rig.background.resume(.computer)
            XCTAssertEqual(rig.background.state, .paused)
            XCTAssertEqual(rig.source.started, 1)
        }
    }

    func testTapFailureAndLossNeverClaimReadinessOrWritePause() throws {
        try withDefaults { defaults in
            let rig = BackgroundRig(defaults)
            rig.source.starts = false
            rig.background.start()
            XCTAssertEqual(rig.background.state, .stopped)
            rig.source.starts = true
            rig.background.refresh()
            XCTAssertEqual(rig.source.started, 1)
            rig.background.refresh(retryStopped: true)
            XCTAssertEqual(rig.background.state, .ready)
            rig.source.report?(.stopped)
            XCTAssertEqual(rig.background.state, .stopped)
            XCTAssertTrue(rig.background.enabled)
            XCTAssertNil(defaults.object(forKey: ImageGuideBackground.preference))
            XCTAssertEqual(rig.source.started, 2)
            XCTAssertEqual(rig.shown, 0)
        }
    }
}
