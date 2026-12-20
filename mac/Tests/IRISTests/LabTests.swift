import XCTest
import LabCore

final class LabTests: XCTestCase {
    func testExact() {
        XCTAssertEqual(Target.exact("SHOW Cards"), .cards)
        XCTAssertNil(Target.exact("Don't click Grid"))
    }
    func testGuide() {
        var lab = Lab()
        let t = lab.begin(act: false, now: 0)
        lab.offer(.grid, ticket: t, now: 1)
        XCTAssertEqual(lab.highlight, .grid)
        XCTAssertNil(lab.pending)
        lab.confirm(.grid, ticket: t, now: 2)
        XCTAssertFalse(lab.grid)
    }
    func testSingleUse() {
        var lab = Lab()
        let t = lab.begin(act: true, now: 0)
        lab.offer(.grid, ticket: t, now: 1)
        lab.confirm(.grid, ticket: t, now: 2)
        lab.confirm(.grid, ticket: t, now: 3)
        XCTAssertTrue(lab.grid)
    }
    func testExpiry() {
        var lab = Lab()
        let t = lab.begin(act: true, now: 1)
        lab.offer(.cards, ticket: t, now: 2)
        lab.confirm(.cards, ticket: t, now: 11)
        XCTAssertEqual(lab.layout, .list)
    }
    func testStopAndManualOnly() {
        var lab = Lab()
        let t = lab.begin(act: true, now: 1)
        lab.stop()
        lab.offer(.list, ticket: t, now: 2)
        XCTAssertNil(lab.pending)
        let newer = lab.begin(act: true, now: 3)
        lab.offer(.send, ticket: newer, now: 4)
        XCTAssertNil(lab.pending)
    }
}
