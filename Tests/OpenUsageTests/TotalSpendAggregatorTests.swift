import XCTest
@testable import OpenUsage

/// Covers the Total Spend card's aggregation and metric projection: which providers contribute,
/// how slices rank per metric, Cost/MTok math, and when the combined number counts as estimated.
final class TotalSpendAggregatorTests: XCTestCase {
    private let claude = Provider(id: "claude", displayName: "Claude", icon: .providerMark("claude"))
    private let codex = Provider(id: "codex", displayName: "Codex", icon: .providerMark("codex"))
    private let cursor = Provider(id: "cursor", displayName: "Cursor", icon: .providerMark("cursor"))
    private let railway = Provider(id: "railway", displayName: "Railway", icon: .providerMark("railway"))

    private func snapshot(_ provider: Provider, lines: [MetricLine]) -> ProviderSnapshot {
        ProviderSnapshot(
            providerID: provider.id,
            displayName: provider.displayName,
            lines: lines,
            refreshedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    private func spendLine(
        _ label: String,
        dollars: Double? = nil,
        tokens: Double? = 1_000_000,
        estimated: Bool = false
    ) -> MetricLine {
        var values: [MetricValue] = []
        if let dollars {
            values.append(MetricValue(number: dollars, kind: .dollars, estimated: estimated))
        }
        if let tokens {
            values.append(MetricValue(number: tokens, kind: .count, label: "tokens"))
        }
        return .values(label: label, values: values)
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func historySnapshot(_ provider: Provider, days: [DailyUsageEntry]) -> ProviderSnapshot {
        ProviderSnapshot(
            providerID: provider.id,
            displayName: provider.displayName,
            lines: [],
            refreshedAt: date("2026-09-14T12:00:00Z"),
            usageHistory: ProviderUsageHistory(series: DailyUsageSeries(daily: days))
        )
    }

    func testSumsDollarsAndTokensAcrossProviders() {
        let snapshots = [
            "claude": snapshot(claude, lines: [spendLine("Today", dollars: 2.50, tokens: 100_000, estimated: true)]),
            "cursor": snapshot(cursor, lines: [spendLine("Today", dollars: 7.25, tokens: 500_000)])
        ]

        let total = TotalSpendAggregator.total(for: .today, providers: [claude, codex, cursor], snapshots: snapshots)

        XCTAssertEqual(Set(total.slices.map(\.provider.id)), Set(["cursor", "claude"]))
        XCTAssertEqual(total.totalUSD, 9.75, accuracy: 0.0001)
        XCTAssertEqual(total.totalTokens, 600_000, accuracy: 0.0001)

        let spend = total.projection(for: .cost)
        XCTAssertEqual(spend.slices.map(\.provider.id), ["cursor", "claude"])
        XCTAssertEqual(spend.centerValue, 9.75, accuracy: 0.0001)
    }

    func testProviderWithoutPeriodLineIsExcludedNotZero() {
        let snapshots = [
            "claude": snapshot(claude, lines: [spendLine("Today", dollars: 1.00)]),
            // Codex has spend for yesterday only — it must not appear in today's slices.
            "codex": snapshot(codex, lines: [spendLine("Yesterday", dollars: 3.00)])
        ]

        let total = TotalSpendAggregator.total(for: .today, providers: [claude, codex], snapshots: snapshots)

        XCTAssertEqual(total.slices.map(\.provider.id), ["claude"])
    }

    func testDevNalarOpenRouterUsesCompletedUTCLabels() {
        let provider = Provider(
            id: "openrouter-dev-nalar",
            displayName: "OpenRouter · Dev Nalar",
            icon: .providerMark("openrouter")
        )
        let providerSnapshot = snapshot(provider, lines: [
            spendLine("Yesterday (UTC)", dollars: 2, tokens: 200),
            spendLine("30 Completed Days (UTC)", dollars: 30, tokens: 3_000),
        ])

        let yesterday = TotalSpendAggregator.total(
            for: .yesterday,
            providers: [provider],
            snapshots: [provider.id: providerSnapshot]
        )
        let last30 = TotalSpendAggregator.total(
            for: .last30,
            providers: [provider],
            snapshots: [provider.id: providerSnapshot]
        )

        XCTAssertEqual(yesterday.totalUSD, 2, accuracy: 0.0001)
        XCTAssertEqual(last30.totalUSD, 30, accuracy: 0.0001)
    }

    func testTokensOnlyLineContributesTokensButNotSpendOrCostPerMtok() {
        let tokensOnly = spendLine("Today", dollars: nil, tokens: 500_000)
        let snapshots = ["claude": snapshot(claude, lines: [tokensOnly])]

        let total = TotalSpendAggregator.total(for: .today, providers: [claude], snapshots: snapshots)

        XCTAssertFalse(total.isEmpty)
        XCTAssertEqual(total.slices.first?.tokenCount, 500_000)
        XCTAssertEqual(total.slices.first?.amountUSD, 0)

        XCTAssertTrue(total.projection(for: .cost).isEmpty)
        XCTAssertTrue(total.projection(for: .costPerMtok).isEmpty)

        let tokens = total.projection(for: .tokens)
        XCTAssertEqual(tokens.slices.map(\.provider.id), ["claude"])
        XCTAssertEqual(tokens.centerValue, 500_000, accuracy: 0.0001)
    }

    func testDollarsOnlyLineContributesSpendButNotCostPerMtok() {
        let dollarsOnly = spendLine("Today", dollars: 4.00, tokens: nil)
        let snapshots = ["claude": snapshot(claude, lines: [dollarsOnly])]

        let total = TotalSpendAggregator.total(for: .today, providers: [claude], snapshots: snapshots)

        XCTAssertEqual(total.projection(for: .cost).centerValue, 4.00, accuracy: 0.0001)
        XCTAssertTrue(total.projection(for: .tokens).isEmpty)
        XCTAssertTrue(total.projection(for: .costPerMtok).isEmpty)
    }

    func testTotalIsEstimatedWhenAnySliceIsEstimated() {
        let snapshots = [
            "claude": snapshot(claude, lines: [spendLine("Today", dollars: 2.00, estimated: true)]),
            "cursor": snapshot(cursor, lines: [spendLine("Today", dollars: 4.00)])
        ]

        let total = TotalSpendAggregator.total(for: .today, providers: [claude, cursor], snapshots: snapshots)

        XCTAssertTrue(total.isEstimated)
        XCTAssertTrue(total.projection(for: .cost).isEstimated)
        XCTAssertTrue(total.projection(for: .costPerMtok).isEstimated)
        XCTAssertFalse(total.projection(for: .tokens).isEstimated)
    }

    func testCostPerMtokRanksByRateAndBlendsTotals() {
        // Claude: $10 / 1M tokens = $10/MTok
        // Cursor: $30 / 1M tokens = $30/MTok — ranks first by rate
        let snapshots = [
            "claude": snapshot(claude, lines: [spendLine("Today", dollars: 10, tokens: 1_000_000)]),
            "cursor": snapshot(cursor, lines: [spendLine("Today", dollars: 30, tokens: 1_000_000)])
        ]

        let total = TotalSpendAggregator.total(for: .today, providers: [claude, cursor], snapshots: snapshots)
        let rates = total.projection(for: .costPerMtok)

        XCTAssertEqual(rates.slices.map(\.provider.id), ["cursor", "claude"])
        XCTAssertEqual(rates.slices[0].displayAmount, 30, accuracy: 0.0001)
        XCTAssertEqual(rates.slices[1].displayAmount, 10, accuracy: 0.0001)
        // Blended center: ($40 / 2M) * 1e6 = $20/MTok
        XCTAssertEqual(rates.centerValue, 20, accuracy: 0.0001)
    }

    func testCostPerMtokExcludesIncompleteProvidersFromBlend() {
        let snapshots = [
            "claude": snapshot(claude, lines: [spendLine("Today", dollars: 10, tokens: 1_000_000)]),
            "codex": snapshot(codex, lines: [spendLine("Today", dollars: nil, tokens: 9_000_000)]),
            "cursor": snapshot(cursor, lines: [spendLine("Today", dollars: 5, tokens: nil)])
        ]

        let total = TotalSpendAggregator.total(for: .today, providers: [claude, codex, cursor], snapshots: snapshots)
        let rates = total.projection(for: .costPerMtok)

        XCTAssertEqual(rates.slices.map(\.provider.id), ["claude"])
        XCTAssertEqual(rates.centerValue, 10, accuracy: 0.0001)
    }

    func testTokensProjectionRanksByTokenCount() {
        let snapshots = [
            "claude": snapshot(claude, lines: [spendLine("Today", dollars: 50, tokens: 100_000)]),
            "cursor": snapshot(cursor, lines: [spendLine("Today", dollars: 1, tokens: 900_000)])
        ]

        let total = TotalSpendAggregator.total(for: .today, providers: [claude, cursor], snapshots: snapshots)
        let tokens = total.projection(for: .tokens)

        XCTAssertEqual(tokens.slices.map(\.provider.id), ["cursor", "claude"])
        XCTAssertEqual(tokens.centerValue, 1_000_000, accuracy: 0.0001)
    }

    func testEmptyProjectionWhenNothingQualifies() {
        let total = TotalSpendAggregator.total(for: .today, providers: [claude], snapshots: [:])
        XCTAssertTrue(total.isEmpty)
        XCTAssertTrue(total.projection(for: .cost).isEmpty)
        XCTAssertTrue(total.projection(for: .tokens).isEmpty)
        XCTAssertTrue(total.projection(for: .costPerMtok).isEmpty)
    }

    func testMonthToDateUsesOnlyCurrentMonthThroughToday() {
        let days = [
            DailyUsageEntry(date: "2026-08-31", totalTokens: 900, costUSD: 9),
            DailyUsageEntry(date: "2026-09-01", totalTokens: 100, costUSD: 1),
            DailyUsageEntry(date: "2026-09-14", totalTokens: 200, costUSD: 2),
            DailyUsageEntry(date: "2026-09-15", totalTokens: 800, costUSD: 8)
        ]
        let total = TotalSpendAggregator.total(
            for: .monthToDate,
            providers: [claude],
            snapshots: [claude.id: historySnapshot(claude, days: days)],
            now: date("2026-09-14T12:00:00Z")
        )

        XCTAssertEqual(total.totalUSD, 3, accuracy: 0.0001)
        XCTAssertEqual(total.totalTokens, 300, accuracy: 0.0001)
    }

    func testCustomRangeIsInclusiveAndExcludesOutsideHistory() {
        let days = [
            DailyUsageEntry(date: "2026-09-07", totalTokens: 700, costUSD: 7),
            DailyUsageEntry(date: "2026-09-08", totalTokens: 100, costUSD: 1),
            DailyUsageEntry(date: "2026-09-10", totalTokens: 300, costUSD: 3),
            DailyUsageEntry(date: "2026-09-11", totalTokens: 900, costUSD: 9)
        ]
        let total = TotalSpendAggregator.total(
            for: .custom,
            providers: [claude],
            snapshots: [claude.id: historySnapshot(claude, days: days)],
            customRange: date("2026-09-08T00:00:00Z")...date("2026-09-10T00:00:00Z")
        )

        XCTAssertEqual(total.totalUSD, 4, accuracy: 0.0001)
        XCTAssertEqual(total.totalTokens, 400, accuracy: 0.0001)
    }

    func testCalendarPeriodsDoNotFallBackToPreAggregatedLinesWithoutHistory() {
        let snapshot = snapshot(claude, lines: [spendLine("Last 30 Days", dollars: 30)])

        XCTAssertTrue(TotalSpendAggregator.total(
            for: .monthToDate, providers: [claude], snapshots: [claude.id: snapshot]
        ).isEmpty)
        XCTAssertTrue(TotalSpendAggregator.total(
            for: .custom, providers: [claude], snapshots: [claude.id: snapshot],
            customRange: date("2026-09-01T00:00:00Z")...date("2026-09-14T00:00:00Z")
        ).isEmpty)
    }

    func testRailwayUsesDailyHistoryExceptForExactMonthToDateLine() {
        let now = date("2026-09-14T12:00:00Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = calendar.startOfDay(for: now)
        var days: [DailyUsageEntry] = []
        for offset in 0..<31 {
            let day = calendar.date(byAdding: .day, value: -offset, to: today)!
            days.append(DailyUsageEntry(
                date: DailyUsageAccumulator.dayKey(from: day, calendar: calendar),
                totalTokens: 0,
                costUSD: Double(offset + 1)
            ))
        }
        let snapshot = ProviderSnapshot(
            providerID: railway.id,
            displayName: railway.displayName,
            lines: [spendLine("Month to Date", dollars: 500, tokens: nil, estimated: true)],
            refreshedAt: date("2026-09-14T12:00:00Z"),
            usageHistory: ProviderUsageHistory(series: DailyUsageSeries(daily: days))
        )
        let snapshots = [railway.id: snapshot]
        XCTAssertEqual(TotalSpendAggregator.total(
            for: .today, providers: [railway], snapshots: snapshots, now: now
        ).totalUSD, 1, accuracy: 0.0001)
        XCTAssertEqual(TotalSpendAggregator.total(
            for: .last7, providers: [railway], snapshots: snapshots, now: now
        ).totalUSD, 28, accuracy: 0.0001)
        XCTAssertEqual(TotalSpendAggregator.total(
            for: .last30, providers: [railway], snapshots: snapshots, now: now
        ).totalUSD, 465, accuracy: 0.0001)
        XCTAssertEqual(TotalSpendAggregator.total(
            for: .monthToDate, providers: [railway], snapshots: snapshots, now: now
        ).totalUSD, 500, accuracy: 0.0001)
        XCTAssertEqual(TotalSpendAggregator.total(
            for: .custom,
            providers: [railway],
            snapshots: snapshots,
            now: now,
            customRange: date("2026-09-12T00:00:00Z")...date("2026-09-13T00:00:00Z")
        ).totalUSD, 5, accuracy: 0.0001)
        XCTAssertTrue(TotalSpendAggregator.total(
            for: .today, providers: [railway], snapshots: snapshots, now: now
        ).isEstimated)
    }
}
