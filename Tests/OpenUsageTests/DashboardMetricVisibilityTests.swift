import XCTest
@testable import OpenUsage

final class DashboardMetricVisibilityTests: XCTestCase {
    func testMissingSuccessfulMetricIsHidden() {
        XCTAssertFalse(DashboardMetricVisibility.shouldShow(hasData: false, hasSnapshot: true, hasError: false))
    }
    func testLoadingAndErrorsRemainVisible() {
        XCTAssertTrue(DashboardMetricVisibility.shouldShow(hasData: false, hasSnapshot: false, hasError: false))
        XCTAssertTrue(DashboardMetricVisibility.shouldShow(hasData: false, hasSnapshot: true, hasError: true))
    }
    func testMetricReturnsWhenDataArrivesIncludingZero() {
        XCTAssertTrue(DashboardMetricVisibility.shouldShow(hasData: true, hasSnapshot: true, hasError: false))
    }
}
