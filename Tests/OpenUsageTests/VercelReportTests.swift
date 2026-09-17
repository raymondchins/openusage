import XCTest
@testable import OpenUsage

final class VercelReportTests: XCTestCase {
    func testUTCCompletedWindow() {
        let now = ISO8601DateFormatter().date(from: "2026-09-14T01:00:00Z")!
        let dates = VercelReport.dates(now: now)
        XCTAssertEqual(dates.start, "2026-08-15")
        XCTAssertEqual(dates.end, "2026-09-13")
    }

    func testPaidReportCacheSurvivesReaderRecreationAndFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let http = FakeHTTPClient(response: .init(statusCode: 200, headers: [:], body: Data(#"{"results":[]}"#.utf8)))
        let now = Date()
        _ = try await VercelReport(cacheDirectory: directory).read(apiKey: "test-only", http: http, now: now)
        _ = try await VercelReport(cacheDirectory: directory).read(apiKey: "test-only", http: http, now: now.addingTimeInterval(100))
        XCTAssertEqual(http.requests.count, 1)
        do {
            _ = try await VercelReport(cacheDirectory: directory).read(apiKey: "different-key", http: http, now: now)
            XCTFail("Changed credentials must not expose old report or bypass daily cap")
        } catch {}
        XCTAssertEqual(http.requests.count, 1)
    }

    func testMalformedReportDoesNotInventUsage() {
        XCTAssertThrowsError(try VercelReport.lines(body: Data(#"{"results":[{"model":"x"}]}"#.utf8), start: "a", end: "b"))
    }

    func testFailedPaidAttemptStillBlocksRetryFor24Hours() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let http = FakeHTTPClient(response: .init(statusCode: 503, headers: [:], body: Data()))
        let now = Date()
        for offset in [0.0, 100.0] {
            do {
                _ = try await VercelReport(cacheDirectory: directory).read(apiKey: "test", http: http, now: now.addingTimeInterval(offset))
                XCTFail("Failed response must not produce a report")
            } catch {}
        }
        XCTAssertEqual(http.requests.count, 1)
    }
}
