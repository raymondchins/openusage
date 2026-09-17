import XCTest
@testable import OpenUsage

final class NetraUsageDetailsTests: XCTestCase {
    private let now = OpenUsageISO8601.date(from: "2026-09-14T12:00:00Z")!
    private let start = OpenUsageISO8601.date(from: "2026-08-15T00:00:00Z")!

    private func page(_ rows: [[String: Any]], more: Bool = false, cursor: String? = nil) throws -> Data {
        var payload: [String: Any] = ["scope": "authenticated_api_key", "has_more": more, "items": rows]
        if let cursor { payload["next_cursor"] = cursor }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONSerialization.data(withJSONObject: ["result": ["content": [["text": String(decoding: data, as: UTF8.self)]]]])
    }

    private func row(_ id: String, date: String, model: String = "test/model") -> [String: Any] {
        ["request_id": id, "ts": date, "model": model, "cost_nanos": "100000000",
         "prompt_tokens": 100, "completion_tokens": 20, "cached_tokens": 80]
    }

    func testUTCPeriodsIncludeTodayInRollingMonthAndDeduplicatePages() throws {
        var details = NetraUsageDetails()
        let yesterday = row("yesterday", date: "2026-09-13T23:59:00Z")
        XCTAssertEqual(try details.appendPage(page([yesterday], more: true, cursor: "next"), start: start, end: now), "next")
        XCTAssertNil(try details.appendPage(page([yesterday, row("today", date: "2026-09-14T00:01:00Z")]), start: start, end: now))
        let counts = details.counts(now: now)
        XCTAssertEqual(counts.requests, 2)
        XCTAssertEqual(counts.promptTokens, 200)
        XCTAssertEqual(counts.cachedTokens, 160)
        let lines = details.lines(now: now)
        for (label, cost, tokens) in [("Today", 0.1, 120), ("Yesterday", 0.1, 120), ("Last 30 Days", 0.2, 240)] {
            guard case .values(_, let values, _, _, _, let breakdown) = lines.first(where: { $0.label == label }) else {
                return XCTFail("Missing period \(label)")
            }
            XCTAssertEqual(values.first?.number ?? 0, cost, accuracy: 1e-12, label)
            XCTAssertEqual(breakdown?.totalTokens, tokens, label)
            XCTAssertEqual(breakdown?.models.first?.model, "test/model")
            XCTAssertTrue(breakdown?.sourceNote.contains("UTC") == true)
        }
        guard case .chart(_, let points, _) = lines.first(where: { $0.label == "Usage Trend" }) else {
            return XCTFail("Missing chart")
        }
        XCTAssertEqual(points.count, 30)
        XCTAssertEqual(points.first?.label, "2026-08-16")
        XCTAssertEqual(points.last?.label, "2026-09-14")
        XCTAssertEqual(points.reduce(0) { $0 + $1.value }, 0.2, accuracy: 1e-12)
    }

    /// Regression: Netra's 30 Days tile used to exclude today, so the Total Spend ring showed less for
    /// 30 Days than for Today or MTD. Values mirror the live 2026-09-14 ledger (UTC) for this key.
    func testTotalSpendPeriodsFollowNetraHistoryAndLines() throws {
        let now = OpenUsageISO8601.date(from: "2026-09-14T17:09:40Z")!
        func item(_ id: String, _ ts: String, nanos: String, prompt: Int, completion: Int) -> [String: Any] {
            ["request_id": id, "ts": ts, "model": "test/model", "cost_nanos": nanos,
             "prompt_tokens": prompt, "completion_tokens": completion, "cached_tokens": NSNull()]
        }
        var details = NetraUsageDetails()
        XCTAssertNil(try details.appendPage(page([
            item("today", "2026-09-14T09:00:00Z", nanos: "98339300", prompt: 928_807, completion: 23_991),
            item("yesterday", "2026-09-13T09:00:00Z", nanos: "19764400", prompt: 50_663, completion: 19_878),
            item("last-month", "2026-08-20T09:00:00Z", nanos: "500000000", prompt: 1_000, completion: 0)
        ]), start: start, end: now))
        let provider = Provider(id: "netra", displayName: "Netra Runtime", icon: .providerMark("netra"))
        let snapshots = ["netra": ProviderSnapshot.make(provider: provider, plan: "API Key Usage",
                                                        lines: details.lines(now: now), refreshedAt: now,
                                                        usageHistory: details.history)]
        func total(_ period: TotalSpendPeriod, _ range: ClosedRange<Date>? = nil) -> (Double, Double)? {
            TotalSpendAggregator.total(for: period, providers: [provider], snapshots: snapshots, now: now,
                                       customRange: range).slices.first.map { ($0.amountUSD, $0.tokenCount) }
        }
        let expectations: [(TotalSpendPeriod, Double, Double)] = [
            (.today, 0.0983393, 952_798), (.yesterday, 0.0197644, 70_541),
            (.last7, 0.1181037, 1_023_339), (.monthToDate, 0.1181037, 1_023_339),
            (.last30, 0.6181037, 1_024_339)
        ]
        for (period, usd, tokens) in expectations {
            let value = try XCTUnwrap(total(period), period.rawValue)
            XCTAssertEqual(value.0, usd, accuracy: 1e-9, period.rawValue)
            XCTAssertEqual(value.1, tokens, period.rawValue)
        }
        let day = OpenUsageISO8601.date(from: "2026-09-13T12:00:00Z")!
        let custom = try XCTUnwrap(total(.custom, day...day))
        XCTAssertEqual(custom.0, 0.0197644, accuracy: 1e-9)
    }

    /// The fetch window keeps UTC day -30 so month-to-date stays complete on a month's 31st day.
    func testMonthStartThirtyDaysAgoStaysInHistoryButOutsideRollingThirtyDays() throws {
        let now = OpenUsageISO8601.date(from: "2026-08-31T10:00:00Z")!
        let start = OpenUsageISO8601.date(from: "2026-08-01T00:00:00Z")!
        var details = NetraUsageDetails()
        XCTAssertNil(try details.appendPage(page([row("first", date: "2026-08-01T01:00:00Z")]), start: start, end: now))
        XCTAssertEqual(details.history.series.daily.map(\.date), ["2026-08-01"])
        XCTAssertEqual(details.counts(now: now).requests, 0)
        guard case .values(_, let values, _, _, _, _) = details.lines(now: now).first(where: { $0.label == "Last 30 Days" }) else {
            return XCTFail("Missing Last 30 Days")
        }
        XCTAssertEqual(values.first?.number, 0)
    }

    func testIncompletePagingOrInvalidMetadataFails() throws {
        var details = NetraUsageDetails()
        XCTAssertThrowsError(try details.appendPage(page([], more: true), start: start, end: now))
        var malformed = row("invalid", date: "2026-09-13T10:00:00Z")
        malformed["cost_nanos"] = "NaN"
        XCTAssertThrowsError(try details.appendPage(page([malformed]), start: start, end: now))
    }

    func testNullableCacheMetadataDoesNotDiscardValidBilledUsage() throws {
        var details = NetraUsageDetails()
        var item = row("cache-unreported", date: "2026-09-13T10:00:00Z")
        item["cached_tokens"] = NSNull()
        XCTAssertNil(try details.appendPage(page([item]), start: start, end: now))
        let counts = details.counts(now: now)
        XCTAssertEqual(counts.requests, 1)
        XCTAssertEqual(counts.promptTokens, 100)
        XCTAssertEqual(counts.completionTokens, 20)
        XCTAssertFalse(counts.cachedReportingComplete)
        XCTAssertEqual(details.history.series.daily.first?.costUSD, 0.1)
        guard case .values(_, let values, _, _, _, _) = details.lines(now: now).first(where: { $0.label == "Cached Input · 30 Days" }) else {
            return XCTFail("Missing cache count")
        }
        XCTAssertEqual(values.first?.label, "reported tokens (partial)")
    }

    func testEmptyLedgerProducesMeasuredZeroPeriodsWithoutModelClaims() throws {
        var details = NetraUsageDetails()
        _ = try details.appendPage(page([]), start: start, end: now)
        let today = details.lines(now: now).first { $0.label == "Today" }
        guard case .values(_, let values, _, _, _, let breakdown) = today else { return XCTFail("Missing today") }
        XCTAssertEqual(values.first?.number, 0)
        XCTAssertEqual(breakdown?.models, [])
    }
}
