import XCTest
@testable import OpenUsage

/// Regression: Overview cards for providers without a quota (Netra Runtime) stayed on a static
/// "Today" row whatever period the sticky picker selected. They must follow the period with the same
/// slice the Total Spend ring legend uses, and say "No data" honestly when the period is empty.
final class DashboardOverviewPeriodTests: XCTestCase {
    private let netra = Provider(id: "netra", displayName: "Netra Runtime", icon: .providerMark("netra"))
    private let now = ISO8601DateFormatter().date(from: "2026-09-14T12:00:00Z")!

    private func netraSnapshot() -> ProviderSnapshot {
        let history = ProviderUsageHistory(series: DailyUsageSeries(daily: [
            DailyUsageEntry(date: "2026-08-20", totalTokens: 1_000, costUSD: 0.5),
            DailyUsageEntry(date: "2026-09-10", totalTokens: 50_000, costUSD: 0.02),
            DailyUsageEntry(date: "2026-09-14", totalTokens: 952_800, costUSD: 0.10)
        ]))
        return ProviderSnapshot(
            providerID: netra.id, displayName: netra.displayName,
            lines: [.values(label: "Today", values: [
                MetricValue(number: 0.10, kind: .dollars),
                MetricValue(number: 952_800, kind: .count, label: "tokens")
            ])],
            refreshedAt: now, usageHistory: history
        )
    }

    private func todayRow() -> WidgetData {
        var row = WidgetData(title: "Today", icon: netra.icon, kind: .dollars, used: 0.10)
        row.isUsagePeriod = true
        row.values = [MetricValue(number: 0.10, kind: .dollars),
                      MetricValue(number: 952_800, kind: .count, label: "tokens")]
        return row
    }

    private func select(_ period: TotalSpendPeriod, emphasis: DashboardOverviewEmphasis = .limits,
                        metrics: [WidgetData]? = nil) -> DashboardOverviewMetric? {
        let snapshots = [netra.id: netraSnapshot()]
        return DashboardOverviewMetricSelector.select(
            emphasis: emphasis,
            metrics: metrics ?? [todayRow()],
            followsPeriod: true,
            period: DashboardOverviewPeriodMetric.make(
                provider: netra, period: period, snapshots: snapshots, customRange: nil, now: now
            )
        )
    }

    func testUnboundedCardFollowsSelectedPeriodInMineScope() {
        XCTAssertEqual(select(.today), DashboardOverviewMetric(title: "Today", headline: "$0.10 · 952.8K tokens"))
        XCTAssertEqual(select(.monthToDate), DashboardOverviewMetric(title: "MTD", headline: "$0.12 · 1M tokens"))
        XCTAssertEqual(select(.last7)?.title, "7 Days")
        XCTAssertNotEqual(select(.monthToDate)?.title, "Today")
    }

    func testCardNumbersMatchRingSliceForEveryPeriod() {
        let snapshots = [netra.id: netraSnapshot()]
        for period in [TotalSpendPeriod.today, .last7, .monthToDate] {
            let slice = TotalSpendAggregator.total(
                for: period, providers: [netra], snapshots: snapshots, now: now
            ).slices.first
            XCTAssertEqual(select(period)?.headline, slice.map(DashboardOverviewPeriodMetric.headline(for:)),
                           period.rawValue)
        }
    }

    func testEmptyPeriodSaysNoDataInsteadOfStaleToday() {
        let custom = ISO8601DateFormatter().date(from: "2026-09-01T12:00:00Z")!
        let result = DashboardOverviewMetricSelector.select(
            emphasis: .limits,
            metrics: [todayRow()],
            followsPeriod: true,
            period: DashboardOverviewPeriodMetric.make(
                provider: netra, period: .custom, snapshots: [netra.id: netraSnapshot()],
                customRange: custom...custom, now: now
            )
        )
        XCTAssertEqual(result?.headline, "No data")
        XCTAssertNotEqual(result?.title, "Today")
    }

    func testLoadingProviderKeepsWaitingStateInsteadOfNoData() {
        let loading = DashboardOverviewPeriodMetric.make(
            provider: netra, period: .last7, snapshots: [:], customRange: nil, now: now
        )
        for emphasis in DashboardOverviewEmphasis.allCases {
            XCTAssertNil(DashboardOverviewMetricSelector.select(
                emphasis: emphasis, metrics: [], followsPeriod: true, period: loading
            ))
        }
    }

    func testBoundedLimitStillWinsInMineScope() {
        let weekly = WidgetData(title: "Weekly", icon: netra.icon, kind: .percent, used: 40, limit: 100)
        XCTAssertEqual(select(.monthToDate, metrics: [weekly, todayRow()])?.title, "Weekly")
        // Observed (spend emphasis) always follows the period.
        XCTAssertEqual(select(.monthToDate, emphasis: .spend, metrics: [weekly, todayRow()])?.title, "MTD")
    }

    func testProviderWithoutPeriodDataKeepsItsOwnLabel() {
        var lastFourWeeks = WidgetData(title: "Last 4 Weeks", icon: netra.icon, kind: .dollars, used: 3)
        lastFourWeeks.values = [MetricValue(number: 3, kind: .dollars)]
        let result = DashboardOverviewMetricSelector.select(
            emphasis: .limits, metrics: [lastFourWeeks], followsPeriod: false,
            period: .init(metric: nil, noData: DashboardOverviewMetric(title: "7 Days", headline: "No data"))
        )
        XCTAssertEqual(result?.title, "Last 4 Weeks")
    }

    func testObservedKeepsWalletBalanceAlongsideSelectedPeriod() {
        var balance = WidgetData(title: "Organization Balance", icon: netra.icon, kind: .dollars, used: 998)
        balance.values = [MetricValue(number: 998, kind: .dollars)]
        let result = select(.monthToDate, emphasis: .spend, metrics: [balance, todayRow()])
        XCTAssertEqual(result?.title, "Organization Balance")
        XCTAssertEqual(result?.secondaryLine, "MTD · $0.12 · 1M tokens")
        XCTAssertNil(result?.fraction)
    }

    func testCompletedDaySourcesAreLabeledExcludingToday() {
        XCTAssertEqual(DashboardOverviewPeriodMetric.title(for: .last7, providerID: "openrouter-dev-nalar",
                                                           customRange: nil, now: now), "7 Days (Excl. Today)")
        XCTAssertEqual(DashboardOverviewPeriodMetric.title(for: .last30, providerID: "vercelgateway",
                                                           customRange: nil, now: now), "30 Days (Excl. Today)")
        XCTAssertEqual(DashboardOverviewPeriodMetric.title(for: .today, providerID: "openrouter",
                                                           customRange: nil, now: now), "Today")
        XCTAssertEqual(DashboardOverviewPeriodMetric.title(for: .last7, providerID: "netra",
                                                           customRange: nil, now: now), "7 Days")
    }

    func testCustomRangeOlderThanRetainedHistoryIsMarkedPartial() {
        let old = ISO8601DateFormatter().date(from: "2026-07-01T12:00:00Z")!
        XCTAssertTrue(TotalSpendAggregator.customRangeIsPartial(old...now, now: now))
        XCTAssertFalse(TotalSpendAggregator.customRangeIsPartial(now...now, now: now))
        XCTAssertTrue(DashboardOverviewPeriodMetric.title(for: .custom, providerID: "netra",
                                                          customRange: old...now, now: now).hasSuffix("(Partial)"))
    }

    func testVercelUsageBillingCycleIsShownUnderItsRealScope() {
        let provider = Provider(id: "vercelusage", displayName: "Vercel Usage", icon: .providerMark("vercelusage"))
        let snapshot = ProviderSnapshot(providerID: provider.id, displayName: provider.displayName,
            lines: [.values(label: "Usage Credit", values: [MetricValue(number: 4.2, kind: .dollars)])],
            refreshedAt: now)
        let mtd = DashboardOverviewPeriodMetric.make(provider: provider, period: .monthToDate,
            snapshots: [provider.id: snapshot], customRange: nil, now: now)
        XCTAssertEqual(mtd.metric, DashboardOverviewMetric(title: "Billing Cycle", headline: "$4.20 used"))
        let week = DashboardOverviewPeriodMetric.make(provider: provider, period: .last7,
            snapshots: [provider.id: snapshot], customRange: nil, now: now)
        XCTAssertNil(week.metric)
    }

    func testTokensOnlyHistoryStillCountsForTokens() {
        let provider = Provider(id: "claude", displayName: "Claude", icon: .providerMark("claude"))
        let snapshot = ProviderSnapshot(providerID: provider.id, displayName: provider.displayName, lines: [],
            refreshedAt: now, usageHistory: ProviderUsageHistory(series: DailyUsageSeries(daily: [
                DailyUsageEntry(date: "2026-09-13", totalTokens: 5_000, costUSD: nil)
            ])))
        let total = TotalSpendAggregator.total(for: .last7, providers: [provider],
                                               snapshots: [provider.id: snapshot], now: now)
        XCTAssertEqual(total.totalTokens, 5_000)
        XCTAssertTrue(total.projection(for: .cost).isEmpty)
        XCTAssertEqual(total.projection(for: .tokens).slices.map(\.provider.id), ["claude"])
    }
}
