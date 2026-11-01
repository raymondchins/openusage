import XCTest
@testable import OpenUsage

final class AnthropicAdminReportTests: XCTestCase {
    private func json(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(ProviderParse.jsonObject(Data(text.utf8)))
    }

    func testCostCentsAndUsageTokensMergePerModelAndMonth() throws {
        var report = AnthropicAdminReport()
        try report.appendCost(json(#"""
        {"data":[
          {"starting_at":"2026-09-30T00:00:00Z","ending_at":"2026-10-01T00:00:00Z","results":[{"amount":"1000","currency":"USD","description":"Claude Opus 5.5 Usage - Input Tokens","model":"claude-opus-5-5"}]},
          {"starting_at":"2026-10-15T00:00:00Z","ending_at":"2026-10-16T00:00:00Z","results":[
            {"amount":"250.5","currency":"USD","description":"Claude Opus 5.5 Usage - Output Tokens","model":"claude-opus-5-5"},
            {"amount":"50","currency":"USD","description":"Web Search Usage","model":null}]}
        ],"has_more":false,"next_page":null}
        """#))
        try report.appendUsage(json(#"""
        {"data":[{"starting_at":"2026-10-15T00:00:00Z","ending_at":"2026-10-16T00:00:00Z","results":[
          {"model":"claude-opus-5-5","uncached_input_tokens":100,"output_tokens":20,"cache_read_input_tokens":300,
           "cache_creation":{"ephemeral_1h_input_tokens":5,"ephemeral_5m_input_tokens":7}}]}],"has_more":false}
        """#))
        let now = OpenUsageISO8601.date(from: "2026-10-15T12:00:00Z")!
        let lines = report.lines(now: now, monthlyLimit: 500)
        // September's $10 is outside October's credit meter but inside the rolling 30 days.
        XCTAssertEqual(lines.first, .progress(label: "Monthly Credit", used: 3.005, limit: 500, format: .dollars,
                                              resetsAt: OpenUsageISO8601.date(from: "2026-11-01T00:00:00Z")))
        guard case .values(_, let last30, _, _, _, let breakdown) = lines[3] else { return XCTFail("missing Last 30 Days") }
        XCTAssertEqual(last30.first?.number ?? 0, 13.005, accuracy: 1e-9)
        XCTAssertEqual(breakdown?.totalTokens, 432)
        XCTAssertEqual(breakdown?.models.first?.model, "claude-opus-5-5")
        XCTAssertTrue(breakdown?.models.contains { $0.model == "Web Search Usage" } ?? false)
        XCTAssertEqual(lines.last, .values(label: "Cache Write · 30 Days", values: [.init(number: 12, kind: .count, label: "tokens")]))
    }

    func testMalformedAmountFailsInsteadOfCountingZero() throws {
        var report = AnthropicAdminReport()
        XCTAssertThrowsError(try report.appendCost(json(#"{"data":[{"starting_at":"2026-10-15T00:00:00Z","results":[{"currency":"USD"}]}]}"#)))
    }

    func testClientSendsAdminHeadersAndOnlyReadsReports() async throws {
        let http = FakeHTTPClient(response: HTTPResponse(statusCode: 200, headers: [:],
                                                         body: Data(#"{"data":[],"has_more":false}"#.utf8)))
        _ = try await AnthropicAdminReportClient(http: http).fetch(adminKey: "test-only-key", now: Date())
        XCTAssertEqual(http.requests.count, 2)
        for request in http.requests {
            XCTAssertEqual(request.method, "GET")
            XCTAssertEqual(request.headers["x-api-key"], "test-only-key")
            XCTAssertTrue(request.url.absoluteString.hasPrefix("https://api.anthropic.com/v1/organizations/"))
            XCTAssertTrue(request.url.absoluteString.contains("limit=31"))
        }
    }

    func testUnauthorizedKeyReportsHTTPStatus() async {
        let http = FakeHTTPClient(response: HTTPResponse(statusCode: 401, headers: [:], body: Data()))
        do {
            _ = try await AnthropicAdminReportClient(http: http).fetch(adminKey: "workspace-key", now: Date())
            XCTFail("expected failure")
        } catch CustomGatewayError.requestFailed(let status) {
            XCTAssertEqual(status, 401)
        } catch { XCTFail("unexpected \(error)") }
    }
}
