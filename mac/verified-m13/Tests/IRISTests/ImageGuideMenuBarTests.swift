import AppKit
import XCTest
@testable import IRIS
@testable import ImageGuideCore

/// Records window requests instead of performing them, so nothing is ever
/// ordered onto the screen or given the keyboard.
@MainActor private final class StageWindow: NSWindow {
    var shown = true, minimized = false, key = false
    var recordedSheet: NSWindow?
    var calls: [String] = []

    override var isVisible: Bool { shown && !minimized }
    override var isMiniaturized: Bool { minimized }
    override var isKeyWindow: Bool { key }
    override var attachedSheet: NSWindow? { recordedSheet }
    override func deminiaturize(_ sender: Any?) { calls.append("restore"); minimized = false }
    override func orderFrontRegardless() { calls.append("front") }
    /// Not enough while another app is active, so every expectation below rejects it.
    override func orderFront(_ sender: Any?) { calls.append("front if active") }
    override func makeKey() { calls.append("key"); key = true }
    override func makeKeyAndOrderFront(_ sender: Any?) { calls.append("both") }

    static func make() -> StageWindow {
        _ = NSApplication.shared
        let window = StageWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 660),
                                 styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }
}

/// The production door and delegate with a recording window. No status item is
/// created, no click is posted and IRIS is never activated here.
@MainActor final class ImageGuideMenuBarTests: XCTestCase {
    func testAVisibleWindowIsRaisedAndNeverReopenedHoweverOftenItIsAsked() {
        let door = ImageGuideDoor(), window = StageWindow.make()
        var opens = 0
        door.window = window
        door.open = { opens += 1 }
        for _ in 0..<5 { XCTAssertEqual(door.present(), .raised) }
        XCTAssertEqual(window.calls, ["front", "key", "front", "front", "front", "front"])
        XCTAssertTrue(door.isFocused)
        XCTAssertEqual(opens, 0)
        XCTAssertTrue(door.window === window)
    }

    func testAMinimizedWindowIsRestoredOnceThenOnlyRaised() {
        let door = ImageGuideDoor(), window = StageWindow.make()
        var opens = 0
        door.window = window
        door.open = { opens += 1 }
        window.minimized = true
        XCTAssertFalse(door.isShowing)
        XCTAssertEqual(door.present(), .restored)
        XCTAssertEqual(door.present(), .raised)
        XCTAssertEqual(window.calls, ["restore", "front", "key", "front"])
        XCTAssertEqual(opens, 0)
    }

    func testAClosedOrReleasedWindowIsReopenedOnlyThroughTheScene() {
        let door = ImageGuideDoor(), window = StageWindow.make()
        XCTAssertEqual(door.present(), .unlinked) // before the scene exists
        var opens = 0
        door.window = window
        door.open = { opens += 1; window.shown = true }
        window.shown = false
        XCTAssertEqual(door.present(), .opened)
        XCTAssertEqual(window.calls, []) // a closed window is never ordered in by hand
        XCTAssertEqual(door.present(), .raised)
        XCTAssertEqual(opens, 1)

        door.window = nil
        XCTAssertEqual(door.present(), .opened)
        XCTAssertEqual(opens, 2)
    }

    func testAnAttachedSheetKeepsTheKeyboard() {
        let door = ImageGuideDoor(), window = StageWindow.make(), sheet = StageWindow.make()
        door.window = window
        door.open = { XCTFail("The window is already open") }
        window.recordedSheet = sheet
        XCTAssertEqual(door.present(), .raised)
        XCTAssertEqual(door.present(), .raised)
        XCTAssertEqual(window.calls, ["front", "front"])
        XCTAssertEqual(sheet.calls, ["key"])
        XCTAssertTrue(window.attachedSheet === sheet)
        XCTAssertTrue(door.isFocused)
    }

    func testTheLinkFollowsTheSceneWindowAndIgnoresALateDeparture() {
        let door = ImageGuideDoor(), first = StageWindow.make(), second = StageWindow.make()
        let old = ImageGuideDoorLink.Link(door), new = ImageGuideDoorLink.Link(door)
        first.contentView?.addSubview(old)
        XCTAssertTrue(door.window === first)
        second.contentView?.addSubview(new)
        XCTAssertTrue(door.window === second)
        old.removeFromSuperview()
        XCTAssertTrue(door.window === second)
    }

    func testClosingDoesNotQuitAndTheDockReopensOnlyAMissingWindow() {
        let menuBar = ImageGuideMenuBar(), window = StageWindow.make(), app = NSApplication.shared
        var opens = 0
        menuBar.door.window = window
        menuBar.door.open = { opens += 1; window.shown = true }
        XCTAssertFalse(menuBar.applicationShouldTerminateAfterLastWindowClosed(app))
        for visible in [true, false] {
            XCTAssertTrue(menuBar.applicationShouldHandleReopen(app, hasVisibleWindows: visible))
        }
        XCTAssertEqual(window.calls, [])
        window.shown = false
        // The menu bar item may itself be reported as a visible window.
        XCTAssertTrue(menuBar.applicationShouldHandleReopen(app, hasVisibleWindows: true))
        XCTAssertTrue(menuBar.applicationShouldHandleReopen(app, hasVisibleWindows: true))
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(window.calls, [])
    }

    func testPillStaysBelowNotchAndCentersOnSelectedDisplay() {
        let screen = NSRect(x: -1440, y: 0, width: 1440, height: 900)
        let visible = NSRect(x: -1440, y: 60, width: 1440, height: 840)
        let frame = ImageGuidePill.frame(visible: visible, screen: screen, safeTop: 32)
        XCTAssertEqual(frame.midX, screen.midX)
        XCTAssertEqual(frame.maxY, screen.maxY - 32 - 6)
        XCTAssertEqual(frame.size, ImageGuidePill.size)
        XCTAssertTrue(visible.contains(frame))
    }

    func testPillUsesVisibleTopOnExternalDisplay() {
        let screen = NSRect(x: 1440, y: 200, width: 1920, height: 1080)
        let visible = NSRect(x: 1440, y: 250, width: 1920, height: 1000)
        let frame = ImageGuidePill.frame(visible: visible, screen: screen, safeTop: 0)
        XCTAssertEqual(frame.midX, visible.midX)
        XCTAssertEqual(frame.maxY, visible.maxY - 6)
        XCTAssertTrue(visible.contains(frame))
    }

    func testPillPanelCannotBecomeKeyOrMain() {
        _ = NSApplication.shared
        let panel = ImageGuidePillPanel(contentRect: NSRect(origin: .zero, size: ImageGuidePill.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.isVisible)
    }
}


@MainActor private final class InertPillDriver: ImageGuidePillDriver {
    var accessProblem: String?
    var captures = 0, reads = 0, listens = 0, answers = 0, silences = 0, cancelled = 0
    var binds = 0, inserts = 0
    var captureFinish: (@MainActor (Result<ImageGuidePillShot, ImageGuidePillCaptureFailure>) -> Void)?
    var readFinish: (@MainActor (ImageGuideEvidence?) -> Void)?
    var voiceReport: (@MainActor (ImageGuideVoiceReport) -> Void)?
    func capture(owner: Int32, valid: @escaping @MainActor () -> Bool,
                 finish: @escaping @MainActor (Result<ImageGuidePillShot, ImageGuidePillCaptureFailure>) -> Void) {
        captures += 1; captureFinish = finish
    }
    var typingApp: String? { nil }
    /// Not TextEdit: the read-only question path must behave exactly as before.
    func bindTyping(owner: Int32, window: CGRect, scope: ImageGuideTypeScope) -> ImageGuideTypeBinding { binds += 1; return .unsupported }
    func insertLiteral(_ token: ImageGuideTypeToken, valid: () -> Bool) -> ImageGuideTypeOutcome {
        inserts += 1; return .refused(.stopped)
    }
    func releaseTyping() {}
    func recognize(_ image: CGImage, session: UUID, until limit: ContinuousClock.Instant,
                   finish: @escaping @MainActor (ImageGuideEvidence?) -> Void) -> Bool {
        reads += 1; readFinish = finish; return true
    }
    func listen(until limit: ContinuousClock.Instant, report: @escaping @MainActor (ImageGuideVoiceReport) -> Void) {
        listens += 1; voiceReport = report; report(.recording)
    }
    func answer(_ text: String, from evidence: ImageGuideEvidence) async -> String? {
        answers += 1
        // Real deterministic response path, no on-device model call.
        return await ImageGuideReasoner.shared.answer(text, from: evidence)
    }
    func silence() { silences += 1 }
    func cancelRead(_ session: UUID) { cancelled += 1 }
}

@MainActor final class ImageGuidePillSessionTests: XCTestCase {
    private func image() throws -> CGImage {
        try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
            bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
    }
    private func shot() throws -> ImageGuidePillShot {
        ImageGuidePillShot(image: try image(), bounds: CGRect(x: 0, y: 0, width: 2, height: 2))
    }
    private func evidence() throws -> ImageGuideEvidence {
        try XCTUnwrap(ImageGuideEvidence.reduce(count: 1) { _ in ("Quarterly Summary", 1) })
    }
    func testOneInvocationReadsListensAndAnswers() async throws {
        let driver = InertPillDriver(), session = ImageGuidePillSession(driver: driver)
        var stages: [ImageGuidePillSession.Stage] = []
        let answered = expectation(description: "silent answer")
        session.start(owner: getpid() + 1, validSurface: { true }, update: {
            stages.append($0); if case .answer = $0 { answered.fulfill() }
        }, close: {})
        XCTAssertEqual(stages, [.reading])
        XCTAssertEqual(driver.captures, 1)
        XCTAssertEqual(driver.listens, 0)
        driver.captureFinish?(.success(try shot()))
        XCTAssertEqual(driver.reads, 1)
        driver.readFinish?(try evidence())
        XCTAssertEqual(stages, [.reading, .listening])
        driver.voiceReport?(.heard("Quarterly Summary"))
        await fulfillment(of: [answered], timeout: 2)
        XCTAssertEqual(stages, [.reading, .listening, .thinking, .answer("Quarterly Summary")])
        XCTAssertEqual(driver.answers, 1)
        XCTAssertEqual(driver.binds, 1)
        XCTAssertEqual(driver.inserts, 0)
        XCTAssertEqual(driver.captures, 1)
        XCTAssertEqual(driver.listens, 1)
        session.cancel()
    }
    func testDeniedAccessNeverCapturesOrListens() {
        let driver = InertPillDriver(), session = ImageGuidePillSession(driver: driver)
        driver.accessProblem = "permission"
        var stages: [ImageGuidePillSession.Stage] = []
        session.start(owner: getpid() + 1, validSurface: { true }, update: { stages.append($0) }, close: {})
        XCTAssertEqual(stages, [.message("permission")])
        XCTAssertEqual(driver.captures, 0)
        XCTAssertEqual(driver.listens, 0)
        session.cancel()
    }
    func testDismissalDiscardsLateCaptureAndRead() throws {
        let driver = InertPillDriver(), session = ImageGuidePillSession(driver: driver)
        var stages: [ImageGuidePillSession.Stage] = []
        session.start(owner: getpid() + 1, validSurface: { true }, update: { stages.append($0) }, close: {})
        driver.captureFinish?(.success(try shot()))
        session.cancel()
        driver.captureFinish?(.success(try shot()))
        driver.readFinish?(try evidence())
        XCTAssertEqual(stages, [.reading])
        XCTAssertEqual(driver.reads, 1)
        XCTAssertEqual(driver.listens, 0)
        XCTAssertGreaterThan(driver.cancelled, 0)
    }
    func testForegroundChangeDiscardsLateCapture() throws {
        let driver = InertPillDriver(), session = ImageGuidePillSession(driver: driver)
        var valid = true
        session.start(owner: getpid() + 1, validSurface: { valid }, update: { _ in }, close: {})
        valid = false
        driver.captureFinish?(.success(try shot()))
        XCTAssertEqual(driver.reads, 0)
        XCTAssertEqual(driver.listens, 0)
        session.cancel()
    }
}
