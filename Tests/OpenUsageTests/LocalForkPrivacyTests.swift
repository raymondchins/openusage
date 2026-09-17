import XCTest
@testable import OpenUsage

final class LocalForkPrivacyTests: XCTestCase {
    func testPersonalBuildHasNoTelemetryProjectToken() {
        XCTAssertEqual(TelemetryConfig.token, TelemetryConfig.placeholderToken)
    }
}
