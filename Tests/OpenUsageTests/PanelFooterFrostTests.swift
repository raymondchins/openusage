import XCTest
@testable import OpenUsage

/// The footer's frost follows how much content is under it: none at the end of the content (so the
/// footer never sits on a smear of card text), full once a row is under it.
final class PanelFooterFrostTests: XCTestCase {
    func testNoFrostWhenContentEndsAboveTheFooter() {
        XCTAssertEqual(PanelFooterFrost.amount(contentHeight: 300, bottomInset: 40, containerHeight: 340, offset: 0), 0)
        XCTAssertEqual(PanelFooterFrost.amount(contentHeight: 200, bottomInset: 40, containerHeight: 340, offset: 0), 0)
    }

    func testFullFrostWhileContentRunsUnderTheFooter() {
        XCTAssertEqual(PanelFooterFrost.amount(contentHeight: 1_000, bottomInset: 40, containerHeight: 340, offset: 0), 1)
    }

    func testFrostFadesOutOverTheLastPoints() {
        let nearEnd = PanelFooterFrost.amount(contentHeight: 1_000, bottomInset: 40, containerHeight: 340, offset: 694)
        XCTAssertEqual(nearEnd, 6 / PanelFooterFrost.fullFrost, accuracy: 0.0001)
        XCTAssertEqual(PanelFooterFrost.amount(contentHeight: 1_000, bottomInset: 40, containerHeight: 340, offset: 700), 0)
    }
}
