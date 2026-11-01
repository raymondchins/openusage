import XCTest
@testable import OpenUsage

final class DashboardOverviewSeverityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func pacedMetric(used: Double, elapsed: Double) -> WidgetData {
        let week: TimeInterval = 7 * 24 * 60 * 60
        var metric = WidgetData(
            title: "Weekly",
            icon: .providerMark("codex"),
            kind: .percent,
            used: used,
            limit: 100,
            displayMode: .remaining
        )
        metric.resetsAt = now.addingTimeInterval(week * (1 - elapsed))
        metric.periodDurationMs = Int(week * 1000)
        return metric
    }

    func testOverviewSeverityIgnoresResetPace() {
        let earlyUsage = pacedMetric(used: 28, elapsed: 0.17)
        XCTAssertEqual(earlyUsage.meterState(now: now).severity, .critical)
        XCTAssertEqual(DashboardOverviewMetric(earlyUsage).severity, .normal)

        let nearlyReset = pacedMetric(used: 93, elapsed: 0.97)
        XCTAssertEqual(nearlyReset.meterState(now: now).severity, .warning)
        XCTAssertEqual(DashboardOverviewMetric(nearlyReset).severity, .critical)
    }
}
