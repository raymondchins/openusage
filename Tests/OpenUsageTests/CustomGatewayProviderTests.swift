import XCTest
@testable import OpenUsage

final class CustomGatewayProviderTests: XCTestCase {
    func testNetraMCPAcceptIncludesEventStreamAndOnlyUsageTool() async throws {
        let http = FakeHTTPClient(response: HTTPResponse(statusCode: 200, headers: [:], body: Data()))
        _ = try await CustomGatewayUsageClient(http: http).fetch(.netra, apiKey: "test-only-key", tool: "netra_usage_summary")
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.headers["Accept"], "application/json, text/event-stream")
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.absoluteString, "https://api.netraruntime.com/mcp")
        let object = try XCTUnwrap(ProviderParse.jsonObject(try XCTUnwrap(request.body)))
        XCTAssertEqual((object["params"] as? [String: Any])?["name"] as? String, "netra_usage_summary")
    }

    private func envelope(_ text: String, error: Bool = false) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1,
            "result": ["content": [["type": "text", "text": text]], "isError": error]])
    }

    func testVercelParsesDecimalStringsWithoutInventingMissingValues() throws {
        let lines = try CustomGatewayUsageMapper.vercel(Data(#"{"balance":"68.700377493","total_used":"6.299622507"}"#.utf8))
        XCTAssertEqual(lines.first, .values(label: "Balance", values: [.init(number: 68.700377493, kind: .dollars)]))
        XCTAssertThrowsError(try CustomGatewayUsageMapper.vercel(Data(#"{"balance":0}"#.utf8)))
        XCTAssertEqual(lines.last, .progress(label: "Credits", used: 6.299622507, limit: 75, format: .dollars))
    }

    func testDeepSeekBalanceUsesUSDAndFailsOnMissingFields() async throws {
        let body = #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"10.00","granted_balance":"0.00","topped_up_balance":"10.00"},{"currency":"USD","total_balance":"15.71","granted_balance":"0.50","topped_up_balance":"15.21"}]}"#
        let parsed = try CustomGatewayUsageMapper.deepseek(Data(body.utf8))
        XCTAssertTrue(parsed.isAvailable)
        XCTAssertEqual(parsed.lines, [
            .values(label: "Balance", values: [.init(number: 15.71, kind: .dollars)]),
            .values(label: "Topped Up Balance", values: [.init(number: 15.21, kind: .dollars)]),
            .values(label: "Granted Balance", values: [.init(number: 0.5, kind: .dollars)])
        ])
        let cny = try CustomGatewayUsageMapper.deepseek(Data(#"{"is_available":false,"balance_infos":[{"currency":"CNY","total_balance":"1","granted_balance":"0","topped_up_balance":"1"}]}"#.utf8))
        XCTAssertFalse(cny.isAvailable)
        XCTAssertEqual(cny.lines.first, .values(label: "Balance", values: [.init(number: 1, kind: .count, label: "CNY")]))
        XCTAssertThrowsError(try CustomGatewayUsageMapper.deepseek(Data(#"{"is_available":true,"balance_infos":[{"currency":"USD"}]}"#.utf8)))

        let http = FakeHTTPClient(response: HTTPResponse(statusCode: 200, headers: [:], body: Data()))
        _ = try await CustomGatewayUsageClient(http: http).fetch(.deepseek, apiKey: "test-only-key")
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.url.absoluteString, "https://api.deepseek.com/user/balance")
    }

    func testVercelEmptyCreditAccountHasNoInventedLimit() throws {
        let lines = try CustomGatewayUsageMapper.vercel(Data(#"{"balance":0,"total_used":0}"#.utf8))
        XCTAssertEqual(lines.count, 2)
    }

    func testKenariZeroBalanceAndIndieQuotaRemainIDR() throws {
        XCTAssertEqual(try CustomGatewayUsageMapper.kenariBalance(envelope("Saldo: Rp 0")),
                       [.values(label: "Balance", values: [.init(number: 0, kind: .count, label: "IDR")])])
        let quota = try CustomGatewayUsageMapper.kenariQuota(envelope("Paket Indie aktif.\nJendela minggu: terpakai Rp 65.258, sisa Rp 9.742.\nJendela 30 hari: terpakai Rp 65.258, sisa Rp 234.742."))
        XCTAssertEqual(quota.plan, "Indie")
        XCTAssertEqual(quota.lines, [
            .progress(label: "Weekly", used: 65258, limit: 75000, format: .count(suffix: "IDR")),
            .progress(label: "30 Days", used: 65258, limit: 300000, format: .count(suffix: "IDR"))])
    }

    func testNetraNanosAndTokensNotDoubleCountingCachedTokens() throws {
        let data = try envelope(#"{"has_more":false,"items":[{"currency":"USD","cost_nanos":"105515800","prompt_tokens":906885,"completion_tokens":39740,"cached_tokens":638208}]}"#)
        XCTAssertEqual(try CustomGatewayUsageMapper.netra(data), [.values(label: "Last 24 Hours", values: [
            .init(number: 0.1055158, kind: .dollars), .init(number: 946625, kind: .count, label: "tokens")])])
        XCTAssertThrowsError(try CustomGatewayUsageMapper.netra(envelope(#"{"has_more":true,"items":[]}"#)))
    }

    func testNetraBalanceMapsRemainingNanoUSDAndUsesBalanceTool() async throws {
        let data = try envelope(#"{"balance":{"currency":"USD","remaining_credit_nanos":"998485688600","open_lease_credit_nanos":"0"}}"#)
        XCTAssertEqual(try CustomGatewayUsageMapper.netraBalance(data), [
            .values(label: "Balance", values: [.init(number: 998.4856886, kind: .dollars)])
        ])
        XCTAssertThrowsError(try CustomGatewayUsageMapper.netraBalance(
            envelope(#"{"balance":{"currency":"EUR","remaining_credit_nanos":"1"}}"#)
        ))

        let http = FakeHTTPClient(response: HTTPResponse(statusCode: 200, headers: [:], body: Data()))
        _ = try await CustomGatewayUsageClient(http: http).fetch(.netra, apiKey: "test-only-key", tool: "netra_get_balance")
        let request = try XCTUnwrap(http.requests.first)
        let object = try XCTUnwrap(ProviderParse.jsonObject(try XCTUnwrap(request.body)))
        XCTAssertEqual((object["params"] as? [String: Any])?["name"] as? String, "netra_get_balance")
    }

    func testMCPToolErrorAndSSE() throws {
        XCTAssertThrowsError(try CustomGatewayUsageMapper.mcpText(envelope("not authorized", error: true)))
        let json = String(decoding: try envelope("Saldo: Rp 1.234"), as: UTF8.self)
        XCTAssertEqual(try CustomGatewayUsageMapper.mcpText(Data("event: message\ndata: \(json)\n\n".utf8)), "Saldo: Rp 1.234")
        XCTAssertThrowsError(try CustomGatewayUsageMapper.kenariBalance(envelope("format changed")))
    }

    @MainActor
    func testNetraRetainsBalanceWhenLedgerFailsAndUsageWhenBalanceFails() async throws {
        let auth = CustomGatewayAuthStore(.netra, files: FakeFiles(),
            environment: FakeEnvironment(["NETRARUNTIME_API_KEY": "test-only-key"]))
        for balanceWorks in [true, false] {
            let payload = balanceWorks
                ? #"{"balance":{"currency":"USD","remaining_credit_nanos":"0"}}"#
                : #"{"scope":"authenticated_api_key","has_more":false,"items":[]}"#
            let http = FakeHTTPClient(response: .init(statusCode: 200, headers: [:], body: try envelope(payload)))
            let provider = CustomGatewayProvider(.netra, authStore: auth, client: .init(http: http))
            let snapshot = await provider.refresh()
            XCTAssertFalse(snapshot.lines.contains(where: \.isError))
            XCTAssertEqual(snapshot.line(label: "Balance") != nil, balanceWorks)
            XCTAssertEqual(snapshot.usageHistory != nil, !balanceWorks)
            XCTAssertEqual(snapshot.warning, balanceWorks ? "Usage history unavailable." : "Balance unavailable.")
            XCTAssertEqual(http.requests.count, 2)
        }
    }

    /// Regression: Dev Nalar's ledger outgrew the 2,000-request reader, so its card carried a permanent
    /// "Usage history unavailable" warning. A balance-only card never reads the ledger.
    @MainActor
    func testBalanceOnlyNetraSkipsLedgerAndWarning() async throws {
        let auth = CustomGatewayAuthStore(.netra, files: FakeFiles(),
            environment: FakeEnvironment(["NETRARUNTIME_API_KEY": "test-only-key"]))
        let http = FakeHTTPClient(response: .init(statusCode: 200, headers: [:], body: try envelope(
            #"{"balance":{"currency":"USD","remaining_credit_nanos":"926500000000"}}"#)))
        let provider = CustomGatewayProvider(.netra, authStore: auth, client: .init(http: http),
                                             providerID: "netra-dev-nalar", tracksUsageHistory: false)
        let snapshot = await provider.refresh()
        XCTAssertNil(snapshot.warning)
        XCTAssertNotNil(snapshot.line(label: "Balance"))
        XCTAssertNil(snapshot.usageHistory)
        XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(provider.widgetDescriptors.map(\.id), ["netra-dev-nalar.balance"])
    }

    func testAuthReadsOnlyProviderKeyAndHonorsSavedOverride() {
        let auth = CustomGatewayAuthStore(.kenari, files: FakeFiles(),
                                          environment: FakeEnvironment(["KENARI_API_KEY": "test-only-key"]))
        XCTAssertEqual(auth.store.loadKey(), "test-only-key")
        let other = CustomGatewayAuthStore(.netra, files: FakeFiles(),
                                           environment: FakeEnvironment(["KENARI_API_KEY": "test-only-key"]))
        XCTAssertNil(other.store.loadKey())
    }
}
