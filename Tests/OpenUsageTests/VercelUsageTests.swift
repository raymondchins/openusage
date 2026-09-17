import XCTest
@testable import OpenUsage

final class VercelUsageTests: XCTestCase {
    func testMapperExcludesPlatformFeeFromIncludedCredit() throws {
        let response = VercelUsageResponse(
            period: .init(from: "2026-09-07T07:00:00.000Z", to: "2026-10-07T07:00:00.000Z"),
            context: "personal", pricingUnit: "USD",
            services: [
                .init(name: "Pro", pricingQuantity: 20, pricingUnit: "USD", effectiveCost: 20, billedCost: 0),
                .init(name: "Build CPU Minutes", pricingQuantity: 1.08, pricingUnit: "USD", effectiveCost: 1.08, billedCost: 0),
                .init(name: "Web Analytics Events", pricingQuantity: 0.18, pricingUnit: "USD", effectiveCost: 0.18, billedCost: 0)
            ],
            totals: .init(pricingQuantity: 21.26, effectiveCost: 21.26, billedCost: 0)
        )

        let result = try VercelUsageMapper.map(response)
        XCTAssertEqual(result.plan, "Pro · $20 Credit")
        guard case .progress(let label, let used, let limit, .dollars, let reset, _, _) = result.lines[0] else {
            return XCTFail("Expected included-credit progress")
        }
        XCTAssertEqual(label, "Included Credit")
        XCTAssertEqual(used, 1.26, accuracy: 0.0001)
        XCTAssertEqual(limit, 20)
        XCTAssertEqual(reset, OpenUsageISO8601.date(from: "2026-10-07T07:00:00.000Z"))
    }

    /// Regression: the dashboard showed $15.61 left because `vercel usage` defaults to the calendar
    /// month (Sep 1 LA), while Vercel's meter used the team's Sep 7 – Oct 7 billing cycle ($2.88 used,
    /// $17.12 left). The client must query the team's billing period and reset at its end.
    func testFetchQueriesTeamBillingCycleNotCalendarMonth() throws {
        let auth = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("{}".utf8).write(to: auth)
        defer { try? FileManager.default.removeItem(at: auth) }
        let runner = VercelCLIStub()
        let client = VercelUsageClient(processRunner: runner, executablePaths: ["/bin/sh"], authPaths: [auth.path])

        let response = try client.fetch()

        XCTAssertEqual(runner.calls.map(\.first), ["whoami", "api", "usage"])
        XCTAssertEqual(runner.calls[1], ["api", "/v2/teams/team_abc123", "--raw", "--non-interactive"])
        XCTAssertEqual(runner.calls[2], ["usage", "--json", "--non-interactive",
                                         "--from", "2026-09-07T07:00:00.000Z", "--to", "2026-10-07T07:00:00.000Z"])
        let mapped = try VercelUsageMapper.map(response)
        guard case .progress(_, let used, let limit, .dollars, let reset, _, _) = mapped.lines[0] else {
            return XCTFail("Expected included-credit progress")
        }
        XCTAssertEqual(limit - used, 17.12, accuracy: 0.005)
        XCTAssertEqual(reset, OpenUsageISO8601.date(from: "2026-10-07T07:00:00.000Z"))
    }

    func testMissingBillingPeriodFailsLoudly() throws {
        let auth = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("{}".utf8).write(to: auth)
        defer { try? FileManager.default.removeItem(at: auth) }
        let runner = VercelCLIStub(teamJSON: #"{"billing":{"plan":"pro"}}"#)
        let client = VercelUsageClient(processRunner: runner, executablePaths: ["/bin/sh"], authPaths: [auth.path])

        XCTAssertThrowsError(try client.fetch()) { error in
            XCTAssertEqual(error as? VercelUsageError, .billingPeriodUnavailable)
        }
        XCTAssertEqual(runner.calls.map(\.first), ["whoami", "api"], "Must not fall back to the calendar month")
    }

    func testTeamIDIsValidatedBeforePathInterpolation() {
        XCTAssertTrue(VercelBillingPeriod.isSafeTeamID("team_sS6LXk-9"))
        XCTAssertFalse(VercelBillingPeriod.isSafeTeamID("../v1/user"))
        XCTAssertFalse(VercelBillingPeriod.isSafeTeamID(""))
    }
}

/// Replays the real CLI shapes (values from a live Sep 2026 reconciliation, trimmed to non-zero services).
private final class VercelCLIStub: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    private let teamJSON: String
    var calls: [[String]] { lock.withLock { recorded } }

    init(teamJSON: String = #"{"slug":"team","billing":{"plan":"pro","period":{"start":1788764400000,"end":1791356400000}}}"#) {
        self.teamJSON = teamJSON
    }

    func run(executable: String, arguments: [String], environment: [String: String],
             timeout: TimeInterval) throws -> ProcessResult {
        lock.withLock { recorded.append(arguments) }
        let stdout: String
        switch arguments.first {
        case "whoami": stdout = #"{"username":"u","team":{"id":"team_abc123","slug":"team","name":"Team"}}"#
        case "api": stdout = teamJSON
        case "usage": stdout = Self.cycleUsage
        default: return ProcessResult(exitCode: 1, stdout: "", stderr: "unexpected")
        }
        return ProcessResult(exitCode: 0, stdout: stdout, stderr: "")
    }

    private static let cycleUsage: String = {
        let services: [(String, Double)] = [
            ("Pro", 20), ("Build CPU Minutes", 1.092), ("Speed Insights Plus Events", 0.65),
            ("Observability Events", 0.2872), ("Fast Origin Transfer", 0.2544), ("Web Analytics Events", 0.2159),
            ("Fluid Active CPU", 0.1549), ("Fluid Provisioned Memory", 0.0495), ("ISR Reads", 0.0473),
            ("Image Optimization Transformation", 0.0456), ("Function Invocations", 0.0417),
            ("Image Optimization Cache Writes", 0.0197), ("Edge Requests - Additional CPU Duration", 0.0136),
            ("ISR Writes", 0.0043), ("Image Optimization Cache Reads", 0.0003)
        ]
        let items = services.map {
            #"{"name":"\#($0.0)","pricingQuantity":\#($0.1),"pricingUnit":"USD","effectiveCost":\#($0.1),"billedCost":0}"#
        }
        return #"{"period":{"from":"2026-09-07T07:00:00.000Z","to":"2026-10-07T07:00:00.000Z"},"#
            + #""context":"team","pricingUnit":"USD","services":[\#(items.joined(separator: ","))],"#
            + #""totals":{"pricingQuantity":22.8762,"effectiveCost":22.8762,"billedCost":0},"chargeCount":1}"#
    }()
}
