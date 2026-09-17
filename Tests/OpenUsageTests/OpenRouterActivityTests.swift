import XCTest
@testable import OpenUsage

final class OpenRouterActivityTests: XCTestCase {
    func testCompletedUTCWindowExcludesTodayAndOlderRowsAndCombinesModels() throws {
        let body = Data(#"{"data":[{"date":"2026-09-13 00:00:00","model":"a","prompt_tokens":10,"completion_tokens":20,"requests":2,"usage":0.5},{"date":"2026-09-13","model":"a","prompt_tokens":1,"completion_tokens":2,"requests":1,"usage":0.25},{"date":"2026-09-14 00:00:00","model":"today","prompt_tokens":1,"completion_tokens":1,"requests":1,"usage":99},{"date":"2026-08-14 00:00:00","model":"old","prompt_tokens":1,"completion_tokens":1,"requests":1,"usage":99}]}"#.utf8)
        let now = ISO8601DateFormatter().date(from: "2026-09-14T01:00:00Z")!
        let mapped = try OpenRouterActivityMapper.map(from: body, now: now)
        let lines = mapped.lines
        guard case .values(_, let values, _, _, _, let breakdown) = lines[1] else { return XCTFail("Missing history") }
        XCTAssertEqual(values.map(\.number), [0.75, 33, 3])
        XCTAssertEqual(breakdown?.models.count, 1)
        XCTAssertEqual(breakdown?.models.first?.model, "a")
        XCTAssertEqual(mapped.usageHistory.series.daily, [
            DailyUsageEntry(date: "2026-09-13", totalTokens: 33, costUSD: 0.75)
        ])
        XCTAssertEqual(mapped.usageHistory.modelUsage?.daily.first?.models.first?.model, "a")
    }

    func testAddingTodayUsesUTCDayAndNeverOverwritesOrAddsZero() {
        let history = ProviderUsageHistory(series: DailyUsageSeries(daily: [
            DailyUsageEntry(date: "2026-09-13", totalTokens: 33, costUSD: 0.75)
        ]))
        // 00:10 WIB on the 15th is still the 14th in UTC, OpenRouter's day boundary.
        let now = ISO8601DateFormatter().date(from: "2026-09-14T17:10:00Z")!
        let added = OpenRouterActivityMapper.addingToday(history, todayUSD: 2, now: now)
        XCTAssertEqual(added.series.daily.last, DailyUsageEntry(date: "2026-09-14", totalTokens: 0, costUSD: 2))
        XCTAssertEqual(OpenRouterActivityMapper.addingToday(history, todayUSD: 0, now: now), history)
        XCTAssertEqual(OpenRouterActivityMapper.addingToday(history, todayUSD: nil, now: now), history)
        XCTAssertEqual(OpenRouterActivityMapper.addingToday(added, todayUSD: 9, now: now), added)
    }

    func testMissingFieldsDoNotTurnIntoMeasuredZero() {
        XCTAssertThrowsError(try OpenRouterActivityMapper.lines(from: Data(#"{"data":[{"date":"2026-09-13"}]}"#.utf8), now: Date()))
    }

    func testManagementKeySavedSeparatelyFromInferenceKey() throws {
        let auth = OpenRouterAuthStore(files: FakeFiles(), environment: FakeEnvironment(["OPENROUTER_API_KEY": "inference", "OPENROUTER_MANAGEMENT_KEY": "management-env"]))
        try auth.saveManagementKey("management-saved")
        XCTAssertEqual(auth.loadAPIKey()?.apiKey, "inference")
        XCTAssertEqual(auth.loadManagementKey(), "management-saved")
        try auth.deleteManagementKey()
        XCTAssertEqual(auth.loadManagementKey(), "management-env")
    }
}
