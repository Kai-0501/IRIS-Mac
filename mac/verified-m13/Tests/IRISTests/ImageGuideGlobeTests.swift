import AppKit
import XCTest
@testable import IRIS

/// Replaces the tap. No test checks a permission, creates a tap or posts an event.
@MainActor final class ScriptedGlobe: ImageGuideGlobeSource {
    var permitted = true, live = true, starts = true
    var flags: CGEventFlags = []
    var presses: UInt32 = 7
    var started = 0, stopped = 0
    var report: (@MainActor (ImageGuideGlobeEdge) -> Void)?

    func start(_ report: @escaping @MainActor (ImageGuideGlobeEdge) -> Void) -> Bool {
        started += 1
        self.report = starts ? report : nil
        return starts
    }

    /// Keeps `report`, so the tests can also deliver late events.
    func stop() { stopped += 1 }
}

@MainActor private final class Rig {
    let source = ScriptedGlobe()
    var usable = true, shown = 0
    var pending: [@MainActor () -> Void] = []
    private(set) var globe: ImageGuideGlobe!

    init(on: Bool = true) {
        globe = ImageGuideGlobe(source: source, usable: { [unowned self] in self.usable },
                                delay: { [unowned self] in self.pending.append($0) })
        globe.show = { [unowned self] in self.shown += 1 }
        if on { globe.turnOn() }
    }

    func press(_ flags: CGEventFlags = .maskSecondaryFn) {
        source.flags = flags
        source.report?(.down(alone: flags.isGlobeAlone))
    }

    func release() {
        source.flags = []
        source.report?(.up)
    }

    /// Ends every delay started so far.
    func elapse() {
        let due = pending
        pending = []
        for finish in due { finish() }
    }
}

@MainActor final class ImageGuideGlobeTests: XCTestCase {
    func testNothingRunsUntilTheUserTurnsItOn() {
        let rig = Rig(on: false)
        XCTAssertEqual(rig.globe.status, .off)
        XCTAssertFalse(rig.globe.check())
        XCTAssertEqual(rig.source.started, 0)
        XCTAssertEqual(ImageGuideMenuBar().globe.status, .off)
        rig.globe.turnOn()
        rig.globe.turnOn()
        XCTAssertEqual(rig.globe.status, .on)
        XCTAssertEqual(rig.source.started, 1)
    }

    func testOneHoldShowsOnceAndNeedsAReleaseBeforeTheNext() {
        let rig = Rig()
        rig.press()
        XCTAssertEqual(rig.shown, 0) // not before the delay
        rig.elapse()
        XCTAssertEqual(rig.shown, 1)
        rig.press() // a repeated edge without a release
        rig.elapse()
        XCTAssertEqual(rig.shown, 1)
        rig.release()
        rig.press()
        rig.elapse()
        XCTAssertEqual(rig.shown, 2)
    }

    func testAShortPressNeverShowsAndItsDelayCannotServeALaterPress() {
        let rig = Rig()
        rig.press()
        rig.release()
        rig.elapse()
        XCTAssertEqual(rig.shown, 0)

        rig.press()
        let early = rig.pending
        rig.pending = []
        rig.release()
        rig.press()
        for finish in early { finish() }
        XCTAssertEqual(rig.shown, 0)
        rig.elapse()
        XCTAssertEqual(rig.shown, 1)
    }

    func testAnyCombinationCancelsUntilRelease() {
        let combinations: [(String, @MainActor (Rig) -> Void)] = [
            ("modifier first", { $0.press([.maskSecondaryFn, .maskCommand]) }),
            ("modifier later", { $0.press(); $0.source.report?(.other) }),
            ("modifier edge missed", { $0.press(); $0.source.flags.insert(.maskShift) }),
            ("other key", { $0.press(); $0.source.presses += 1 }),
            ("release edge missed", { $0.press(); $0.source.flags = [] }),
            ("locked or asleep", { $0.press(); $0.usable = false })
        ]
        for (name, combine) in combinations {
            let rig = Rig()
            combine(rig)
            rig.elapse()
            XCTAssertEqual(rig.shown, 0, name)
            XCTAssertEqual(rig.globe.status, .on, name)
            rig.usable = true
            rig.source.report?(.other)
            rig.release()
            rig.press()
            rig.elapse()
            XCTAssertEqual(rig.shown, 1, name)
        }
    }

    func testAKeyAlreadyHeldWhenItStartsMustBeReleasedFirst() {
        let rig = Rig(on: false)
        rig.source.flags = .maskSecondaryFn
        rig.globe.turnOn()
        rig.press()
        rig.elapse()
        XCTAssertEqual(rig.shown, 0)
        rig.release()
        rig.press()
        rig.elapse()
        XCTAssertEqual(rig.shown, 1)
    }

    func testAMissingPermissionOrTapNeverStarts() {
        let denied = Rig(on: false)
        denied.source.permitted = false
        denied.globe.turnOn()
        XCTAssertEqual(denied.globe.status, .denied)
        XCTAssertEqual(denied.source.started, 0)

        let blocked = Rig(on: false)
        blocked.source.starts = false
        blocked.globe.turnOn()
        XCTAssertEqual(blocked.globe.status, .stopped)
        blocked.source.starts = true
        blocked.source.live = true
        XCTAssertFalse(blocked.globe.check()) // never by itself
        XCTAssertEqual(blocked.source.started, 1)
        blocked.globe.turnOn()
        XCTAssertEqual(blocked.globe.status, .on)
    }

    func testALostPermissionOrTapTurnsItOffForGood() {
        let losses: [(String, ImageGuideGlobe.Status, @MainActor (Rig) -> Void)] = [
            ("revoked, seen on return", .denied, { $0.source.permitted = false; $0.globe.check() }),
            ("revoked, seen by the hold", .denied, { $0.source.permitted = false }),
            ("revoked, reported by the tap", .denied, { $0.source.permitted = false; $0.source.report?(.stopped) }),
            ("disabled, reported by the tap", .stopped, { $0.source.report?(.stopped) }),
            ("disabled, seen by the hold", .stopped, { $0.source.live = false }),
            ("turned off", .off, { $0.globe.turnOff() })
        ]
        for (name, status, lose) in losses {
            let rig = Rig()
            rig.press()
            let stops = rig.source.stopped
            lose(rig)
            rig.elapse()
            XCTAssertEqual(rig.globe.status, status, name)
            XCTAssertEqual(rig.source.stopped, stops + 1, name)
            // Even if everything recovers, only the button starts it again.
            rig.source.permitted = true
            rig.source.live = true
            rig.globe.check()
            rig.release()
            rig.press()
            rig.elapse()
            XCTAssertEqual(rig.globe.status, status, name)
            XCTAssertEqual(rig.shown, 0, name)
            XCTAssertEqual(rig.source.started, 1, name)
        }
    }

    func testOnlyTheHardwareGlobeKeyCounts() {
        func edge(_ flags: CGEventFlags, type: CGEventType = .flagsChanged,
                  key: Int64 = 63, pid: Int64 = 0) -> ImageGuideGlobeEdge {
            ImageGuideGlobeTap.edge(type, keyCode: key, sourcePID: pid, flags: flags)
        }
        XCTAssertEqual(edge(.maskSecondaryFn), .down(alone: true))
        XCTAssertEqual(edge([.maskSecondaryFn, .maskAlphaShift]), .down(alone: true)) // Caps Lock is on
        XCTAssertEqual(edge([]), .up)
        for chord: CGEventFlags in [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskHelp, .maskNumericPad] {
            XCTAssertEqual(edge([.maskSecondaryFn, chord]), .down(alone: false))
        }
        XCTAssertEqual(edge(.maskSecondaryFn, key: 55), .other)
        XCTAssertEqual(edge(.maskSecondaryFn, pid: 501), .other) // posted by a process
        XCTAssertEqual(edge(.maskSecondaryFn, type: .keyDown), .other)
        for type: CGEventType in [.tapDisabledByTimeout, .tapDisabledByUserInput] {
            XCTAssertEqual(edge([], type: type, key: 0), .stopped)
        }
    }
}

/// A clock the tests move by hand.
@MainActor private final class TestClock {
    var now = ContinuousClock.now
    func pass(_ duration: Duration) { now = now.advanced(by: duration) }
}

/// The temporary one-shot test arm over the scripted Globe. No permission, tap,
/// window or event is involved.
@MainActor final class ImageGuideTypeTestArmTests: XCTestCase {
    /// Wired the same way as the menu bar: Globe status gates it, Globe off clears it.
    private func make(_ rig: Rig, _ clock: TestClock) -> ImageGuideTypeTest {
        let test = ImageGuideTypeTest(globeOn: { [unowned rig] in rig.globe.status == .on },
                                      now: { [unowned clock] in clock.now })
        rig.globe.ended = { [weak test] in test?.cancel() }
        return test
    }

    func testOffByDefaultAndArmsOnlyWhileGlobeIsOn() {
        let rig = Rig(on: false), clock = TestClock(), test = make(rig, clock)
        XCTAssertFalse(test.armed)
        XCTAssertFalse(test.consume())
        test.arm()
        XCTAssertFalse(test.armed)
        XCTAssertFalse(test.consume())
        rig.globe.turnOn()
        test.arm()
        XCTAssertTrue(test.armed)
    }

    func testTheNextHoldUsesItUpExactlyOnce() {
        let rig = Rig(), clock = TestClock(), test = make(rig, clock)
        test.arm()
        XCTAssertTrue(test.consume())
        XCTAssertFalse(test.armed)
        XCTAssertFalse(test.consume())
        XCTAssertFalse(test.consume())
    }

    func testItExpiresAfterSixtySecondsAndArmingAgainNeverExtends() {
        let rig = Rig(), clock = TestClock(), test = make(rig, clock)
        test.arm()
        clock.pass(.seconds(59))
        XCTAssertTrue(test.consume())

        test.arm()
        clock.pass(.seconds(60))
        test.refresh()
        XCTAssertFalse(test.armed)
        XCTAssertFalse(test.consume())

        // Expired but not yet refreshed: the hold still uses it up and gets nothing.
        test.arm()
        clock.pass(.seconds(61))
        XCTAssertTrue(test.armed)
        XCTAssertFalse(test.consume())
        XCTAssertFalse(test.armed)

        test.arm()
        clock.pass(.seconds(30))
        test.arm() // already armed: no new 60 seconds
        clock.pass(.seconds(31))
        XCTAssertFalse(test.consume())
    }

    func testCancelClearsIt() {
        let rig = Rig(), clock = TestClock(), test = make(rig, clock)
        test.arm()
        test.cancel()
        XCTAssertFalse(test.armed)
        XCTAssertFalse(test.consume())
    }

    func testGlobeTurningOffForAnyReasonClearsItAndBlocksArming() {
        let losses: [(String, @MainActor (Rig) -> Void)] = [
            ("turned off", { $0.globe.turnOff() }),
            ("permission revoked", { $0.source.permitted = false; $0.globe.check() }),
            ("tap stopped", { $0.source.report?(.stopped) })
        ]
        for (name, lose) in losses {
            let rig = Rig(), clock = TestClock(), test = make(rig, clock)
            test.arm()
            XCTAssertTrue(test.armed, name)
            lose(rig)
            XCTAssertFalse(test.armed, name)
            XCTAssertFalse(test.consume(), name)
            test.arm()
            XCTAssertFalse(test.armed, name)
        }
    }

    /// Even without the clearing hook, a hold after Globe went off gets nothing.
    func testGlobeOffAtTheHoldRefusesWithoutTheHook() {
        let rig = Rig(), clock = TestClock(), test = make(rig, clock)
        rig.globe.ended = nil
        test.arm()
        rig.globe.turnOff()
        XCTAssertFalse(test.consume())
        XCTAssertFalse(test.armed)
    }

    func testTheAppStartsDisarmedAndCannotArmWithGlobeOff() {
        let menuBar = ImageGuideMenuBar()
        XCTAssertFalse(menuBar.typeTest.armed)
        menuBar.typeTest.arm()
        XCTAssertFalse(menuBar.typeTest.armed)
        XCTAssertFalse(menuBar.typeTest.consume())
    }

    func testTheLabelSaysExactlyWhatItWillDo() {
        for armed in [true, false] {
            for globeOn in [true, false] {
                let text = ImageGuideTypeTest.message(armed: armed, globeOn: globeOn)
                for needed in ["“Hello from IRIS”", "ONLY", "unsaved, blank, focused TextEdit document",
                               "next physical Fn hold", "60 seconds"] {
                    XCTAssertTrue(text.contains(needed), needed)
                }
            }
        }
        XCTAssertTrue(ImageGuideTypeTest.message(armed: false, globeOn: false).contains("Turn on Globe Hold first"))
        XCTAssertEqual(ImageGuideTypeTest.lifetime, .seconds(60))
    }
}
