import XCTest
@testable import OpenUsage

final class RailwayUsageTests: XCTestCase {
    func testMapperBuildsProCreditAndResourceBreakdown() throws {
        let snapshot = RailwayUsageSnapshot(
            plans: ["PRO"],
            measurements: [
                "CPU_USAGE": 1_000,
                "MEMORY_USAGE_GB": 2_000,
                "NETWORK_TX_GB": 10,
                "NETWORK_RX_GB": 20,
                "DISK_USAGE_GB": 3_000,
                "BACKUP_USAGE_GB": 4_000
            ],
            agentUsedDollars: 2.46,
            agentLimitDollars: 20,
            resetAt: Date(timeIntervalSince1970: 1_800_000_000),
            billingCycleUsageDollars: 301.46
        )

        let mapped = try RailwayUsageMapper.map(snapshot)
        XCTAssertEqual(mapped.plan, "Pro · $20 Credit")
        XCTAssertNil(mapped.warning)
        guard case .progress(let label, let used, let limit, .dollars, _, _, _) = mapped.lines[0] else {
            return XCTFail("Expected included-credit progress")
        }
        XCTAssertEqual(label, "This Month Spend")
        XCTAssertEqual(limit, 20)
        // Regression: the meter resets with the billing cycle, so it uses Railway's cycle usage, not
        // the calendar-month estimate (live 2026-09-14: $301.46 vs $221.91).
        XCTAssertEqual(used, 301.46, accuracy: 0.0001)
        // Regression: backups bill at the volume rate (4,000 GB-min × $0.000003472).
        guard case .values(_, let monthToDate, _, _, _, _) = try XCTUnwrap(
            mapped.lines.first { $0.label == "Month to Date" }
        ) else { return XCTFail("Expected month-to-date spend line") }
        XCTAssertEqual(try XCTUnwrap(monthToDate.first?.number), 3.909305555555, accuracy: 0.000001)
        XCTAssertTrue(mapped.lines.contains { $0.label == "CPU" })
        guard case .values(_, let backup, _, _, _, _) = try XCTUnwrap(
            mapped.lines.first { $0.label == "Backup Storage" }
        ) else { return XCTFail("Expected backup line") }
        XCTAssertEqual(try XCTUnwrap(backup.first { $0.kind == .dollars }?.number), 0.013888888888, accuracy: 0.000001)
    }

    func testMapperOmitsCreditMeterAndWarnsWhenBillingCycleUsageIsUnavailable() throws {
        let snapshot = RailwayUsageSnapshot(
            plans: ["PRO"], measurements: ["CPU_USAGE": 1_000], agentUsedDollars: 0,
            agentLimitDollars: nil, resetAt: nil, billingCycleUsageDollars: nil
        )

        let mapped = try RailwayUsageMapper.map(snapshot)

        XCTAssertNil(mapped.lines.first { $0.label == "This Month Spend" })
        XCTAssertNotNil(mapped.warning)
        XCTAssertNotNil(mapped.lines.first { $0.label == "Month to Date" })
    }

    func testMapperBuildsDailyResourceHistoryWithoutAssigningMonthlyAgentSpend() throws {
        let snapshot = RailwayUsageSnapshot(
            plans: ["PRO"],
            measurements: ["CPU_USAGE": 10],
            agentUsedDollars: 12,
            agentLimitDollars: nil,
            resetAt: nil,
            dailyMeasurements: [
                RailwayDailyUsage(date: "2026-09-14", measurements: ["CPU_USAGE": 100]),
                RailwayDailyUsage(date: "2026-09-13", measurements: ["NETWORK_TX_GB": 2])
            ]
        )

        let mapped = try RailwayUsageMapper.map(snapshot)

        XCTAssertEqual(mapped.usageHistory.series.daily, [
            DailyUsageEntry(date: "2026-09-14", totalTokens: 0, costUSD: 0.0463),
            DailyUsageEntry(date: "2026-09-13", totalTokens: 0, costUSD: 0.10)
        ])
        guard case .values(_, let values, _, _, _, _) = try XCTUnwrap(
            mapped.lines.first { $0.label == "Month to Date" }
        ) else { return XCTFail("Expected month-to-date spend line") }
        XCTAssertEqual(try XCTUnwrap(values.first?.number), 12.00463, accuracy: 0.000001)
    }

    func testClientFetchesThirtyOneExactUTCDayBucketsBelowRailwayConcurrencyLimit() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-09-14T12:00:00Z")!
        let http = RoutingHTTPClient { request in
            let body = try XCTUnwrap(request.body)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let query = try XCTUnwrap(object["query"] as? String)
            let variables = object["variables"] as? [String: Any] ?? [:]
            let data: [String: Any]
            if query.contains("apiToken") {
                data = ["apiToken": ["workspaces": [["id": "workspace-1"]]]]
            } else if query.contains("customer") {
                data = ["workspace": ["customer": [
                    "currentUsage": 301.46,
                    "billingPeriod": ["start": "2026-08-27T12:51:24.000Z", "end": "2026-09-27T12:51:24.000Z"]
                ]]]
            } else if query.contains("workspace(workspaceId:") {
                data = [
                    "workspace": ["plan": "PRO"],
                    "workspaceUsageTotals": [["measurement": "CPU_USAGE", "value": 10.0]],
                    "agentUsage": ["totalUsedCents": 0, "hardLimitCents": 0]
                ]
            } else {
                let aliases = variables.keys.compactMap { key -> String? in
                    guard key.hasPrefix("day"), key.hasSuffix("Start") else { return nil }
                    return String(key.dropLast("Start".count))
                }
                data = Dictionary(uniqueKeysWithValues: aliases.map { alias in
                    (alias, [["measurement": "CPU_USAGE", "value": alias == "day0" ? 1.0 : 0.0]])
                })
            }
            let responseBody = try JSONSerialization.data(withJSONObject: ["data": data])
            return HTTPResponse(statusCode: 200, headers: [:], body: responseBody)
        }

        let snapshot = try await RailwayUsageClient(http: http, now: { now }).fetch(apiToken: "secret")

        XCTAssertEqual(http.requests.count, 11)
        XCTAssertEqual(snapshot.billingCycleUsageDollars, 301.46)
        XCTAssertEqual(snapshot.resetAt, ISO8601DateFormatter().date(from: "2026-09-27T12:51:24Z"))
        XCTAssertEqual(snapshot.dailyMeasurements.count, 31)
        XCTAssertEqual(snapshot.dailyMeasurements.first?.date, "2026-09-14")
        XCTAssertEqual(snapshot.dailyMeasurements.last?.date, "2026-08-15")
        XCTAssertEqual(snapshot.dailyMeasurements.first?.measurements["CPU_USAGE"], 1)
        let dailyQueries = try http.requests.dropFirst(2).map { request -> String in
            let body = try XCTUnwrap(request.body)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            return try XCTUnwrap(object["query"] as? String)
        }.filter { !$0.contains("customer") }
        XCTAssertEqual(
            dailyQueries.map { $0.components(separatedBy: "workspaceUsageTotals(").count - 1 },
            [4, 4, 4, 4, 4, 4, 4, 3]
        )
    }
}
