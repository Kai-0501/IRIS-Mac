import XCTest
@testable import IRIS

/// The one-time voice setup over a scripted macOS. No test here reads or
/// requests a real permission, opens a microphone or starts a recognizer.
@MainActor private final class FakeVoiceConsent {
    var access = ImageGuideVoice.Access.undecided
    /// What macOS decides when it is asked.
    var answer = ImageGuideVoice.Access.granted
    private(set) var reads = 0, requests = 0

    func setup(disclosed: Bool = true) -> ImageGuideVoiceSetup {
        ImageGuideVoiceSetup(disclosed: disclosed, read: { [unowned self] in
            self.reads += 1
            return self.access
        }, request: { [unowned self] in
            self.requests += 1
            self.access = self.answer
        })
    }
}

@MainActor final class ImageGuideVoiceSetupTests: XCTestCase {
    func testNothingIsAskedUntilTheClick() {
        let consent = FakeVoiceConsent()
        let setup = consent.setup()
        setup.refresh()
        setup.refresh()
        XCTAssertEqual(setup.status, .needed)
        XCTAssertEqual(consent.requests, 0)
        XCTAssertTrue(setup.status.message.contains("Nothing is recorded"))
    }

    func testOneClickAsksOnceAndShowsTheGrant() async {
        let consent = FakeVoiceConsent()
        let setup = consent.setup()
        let asking = setup.allow()
        XCTAssertEqual(setup.status, .asking)
        // A second click during the prompts asks nothing more.
        XCTAssertNil(setup.allow())
        setup.refresh()
        XCTAssertEqual(setup.status, .asking)
        await asking?.value
        XCTAssertEqual(consent.requests, 1)
        XCTAssertEqual(setup.status, .granted)
        XCTAssertNil(setup.allow())
        XCTAssertEqual(consent.requests, 1)
    }

    func testARefusalIsShownClearlyAndNeverAskedAgain() async {
        let consent = FakeVoiceConsent()
        consent.answer = .refused
        let setup = consent.setup()
        await setup.allow()?.value
        XCTAssertEqual(setup.status, .refused)
        XCTAssertTrue(setup.status.message.contains("won't ask again"))
        XCTAssertTrue(setup.status.message.contains("System Settings"))
        XCTAssertNil(setup.allow())
        XCTAssertEqual(consent.requests, 1)
    }

    func testNoAnswerIsReportedAndTheClickIsNotOfferedAgainThisLaunch() async {
        let consent = FakeVoiceConsent()
        consent.answer = .undecided
        let setup = consent.setup()
        await setup.allow()?.value
        XCTAssertEqual(setup.status, .unanswered)
        XCTAssertNil(setup.allow())
        setup.refresh()
        XCTAssertEqual(setup.status, .unanswered)
        XCTAssertEqual(consent.requests, 1)
    }

    func testAnExistingDecisionIsOnlyShown() {
        for (access, status) in [(ImageGuideVoice.Access.granted, ImageGuideVoiceSetup.Status.granted),
                                 (.refused, .refused)] {
            let consent = FakeVoiceConsent()
            consent.access = access
            let setup = consent.setup()
            XCTAssertEqual(setup.status, status)
            XCTAssertNil(setup.allow())
            XCTAssertEqual(consent.requests, 0)
        }
    }

    /// Without both usage texts macOS would end IRIS on a request, so it never asks.
    func testAnUndisclosedBuildNeverReadsOrAsks() {
        let consent = FakeVoiceConsent()
        let setup = consent.setup(disclosed: false)
        XCTAssertEqual(setup.status, .undisclosed)
        XCTAssertNil(setup.allow())
        setup.refresh()
        XCTAssertEqual(consent.reads, 0)
        XCTAssertEqual(consent.requests, 0)
    }

    /// A choice made later in System Settings shows at the next refresh.
    func testRefreshFollowsAChangeMadeElsewhere() {
        let consent = FakeVoiceConsent()
        let setup = consent.setup()
        consent.access = .granted
        setup.refresh()
        XCTAssertEqual(setup.status, .granted)
        consent.access = .refused
        setup.refresh()
        XCTAssertEqual(setup.status, .refused)
        XCTAssertEqual(consent.requests, 0)
    }
}
