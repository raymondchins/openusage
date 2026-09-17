import XCTest
@testable import OpenUsage

final class SevenDayCostTests: XCTestCase {
    func testSevenDaysIncludesTodayAndExcludesOlderAndFutureDays() {
        let provider = Provider(id: "netra", displayName: "Netra", icon: .providerMark("netra"))
        let now = ISO8601DateFormatter().date(from: "2026-09-14T12:00:00Z")!
        let history = ProviderUsageHistory(series: DailyUsageSeries(daily: [
            DailyUsageEntry(date: "2026-09-07", totalTokens: 100, costUSD: 100),
            DailyUsageEntry(date: "2026-09-08", totalTokens: 20, costUSD: 2),
            DailyUsageEntry(date: "2026-09-14", totalTokens: 30, costUSD: 3),
            DailyUsageEntry(date: "2026-09-15", totalTokens: 200, costUSD: 200)
        ]))
        let snapshot = ProviderSnapshot(providerID: provider.id, displayName: provider.displayName,
            lines: [], refreshedAt: now, usageHistory: history)
        let total = TotalSpendAggregator.total(for: .last7, providers: [provider],
            snapshots: [provider.id: snapshot], now: now)
        XCTAssertEqual(total.totalUSD, 5)
        XCTAssertEqual(total.totalTokens, 50)
        XCTAssertFalse(total.isEstimated)
    }

    func testMissingDailyHistoryIsNotReplacedWithMonthlyTotal() {
        let provider = Provider(id: "vercelgateway", displayName: "Vercel", icon: .providerMark("vercelgateway"))
        let snapshot = ProviderSnapshot(providerID: provider.id, displayName: provider.displayName, lines: [])
        let total = TotalSpendAggregator.total(for: .last7, providers: [provider], snapshots: [provider.id: snapshot])
        XCTAssertTrue(total.isEmpty)
    }
}
