import Foundation
import CryptoKit
import Darwin

/// Paid reports are account-wide. A persistent, process-shared attempt gate caps queries even
/// across app/CLI refreshes and failures. Only aggregate metadata is cached, never credentials.
actor VercelReport {
    static let shared = VercelReport()
    private let cacheDirectory: URL?
    init(cacheDirectory: URL? = nil) { self.cacheDirectory = cacheDirectory }
    struct Cache: Codable {
        var keyHash: String
        var attemptedAt: Date
        var start: String
        var end: String
        var body: Data?
    }
    enum ReportError: Error { case dailyLimit, unavailable }

    static func dates(now: Date) -> (start: String, end: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = calendar.startOfDay(for: now)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return (formatter.string(from: calendar.date(byAdding: .day, value: -30, to: today)!),
                formatter.string(from: calendar.date(byAdding: .day, value: -1, to: today)!))
    }

    func read(apiKey: String, http: any HTTPClient, now: Date = Date()) async throws -> Cache {
        let directory = cacheDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/OpenUsage/Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("vercel.json")
        let fd = Darwin.open(directory.appendingPathComponent("vercel.lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw ReportError.unavailable }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw ReportError.dailyLimit }
        defer { flock(fd, LOCK_UN) }
        let hash = SHA256.hash(data: Data(apiKey.utf8)).map { String(format: "%02x", $0) }.joined()
        if FileManager.default.fileExists(atPath: file.path) {
            // Fail closed on a corrupt cache rather than accidentally making another paid query.
            let cache = try JSONDecoder().decode(Cache.self, from: Data(contentsOf: file))
            if now.timeIntervalSince(cache.attemptedAt) < 86_400 {
                guard cache.keyHash == hash, cache.body != nil else { throw ReportError.dailyLimit }
                return cache
            }
        }
        let dates = Self.dates(now: now)
        var cache = Cache(keyHash: hash, attemptedAt: now, start: dates.start, end: dates.end, body: nil)
        func save(_ value: Cache) throws {
            try JSONEncoder().encode(value).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        try save(cache) // Persist BEFORE networking; force refresh cannot bypass the paid-query cap.
        var url = URLComponents(string: "https://ai-gateway.vercel.sh/v1/report")!
        url.queryItems = [.init(name: "start_date", value: dates.start), .init(name: "end_date", value: dates.end),
                          .init(name: "group_by", value: "model")]
        let response = try await http.send(HTTPRequest(method: "GET", url: url.url!,
            headers: ["Authorization": "Bearer \(apiKey)", "Accept": "application/json"], timeout: 20))
        guard response.statusCode == 200 else { throw CustomGatewayError.requestFailed(response.statusCode) }
        _ = try Self.lines(body: response.body, start: cache.start, end: cache.end)
        cache.body = response.body
        try save(cache)
        return cache
    }

    static func lines(body: Data, start: String, end: String) throws -> [MetricLine] {
        guard let object = ProviderParse.jsonObject(body), let rows = object["results"] as? [[String: Any]] else {
            throw CustomGatewayError.invalidResponse
        }
        var cost = 0.0, input = 0, output = 0, cached = 0, created = 0, requests = 0
        var models: [ModelUsageEntry] = []
        for row in rows {
            func count(_ name: String) throws -> Int {
                guard let n = ProviderParse.number(row[name]), n.isFinite, n >= 0, n < Double(Int.max / 1000) else {
                    throw CustomGatewayError.invalidResponse
                }
                return Int(n)
            }
            guard let model = row["model"] as? String,
                  let amount = ProviderParse.number(row["total_cost"]), amount.isFinite, amount >= 0 else {
                throw CustomGatewayError.invalidResponse
            }
            let i = try count("input_tokens"), o = try count("output_tokens")
            let c = try count("cached_input_tokens"), w = try count("cache_creation_input_tokens")
            requests += try count("request_count")
            input += i; output += o; cached += c; created += w; cost += amount
            models.append(.init(model: model, totalTokens: i + o + c + w, costUSD: amount))
        }
        let tokens = input + output + cached + created
        let note = "Account-wide Vercel billed usage, \(start)–\(end) UTC (30 completed days). Updated at most once per 24h. Cached/cache-write input counted separately; reasoning is included in output. Not subscription estimates."
        return [
            .values(label: "Last 30 Days", values: [.init(number: cost, kind: .dollars),
                .init(number: Double(tokens), kind: .count, label: "tokens")],
                modelBreakdown: .init(totalTokens: tokens, totalCostUSD: cost,
                    models: models.sorted { ($0.costUSD ?? 0) > ($1.costUSD ?? 0) }, sourceNote: note)),
            .values(label: "30-Day Requests", values: [.init(number: Double(requests), kind: .count)]),
            .values(label: "Input Tokens", values: [.init(number: Double(input), kind: .count)]),
            .values(label: "Output Tokens", values: [.init(number: Double(output), kind: .count)]),
            .values(label: "Cached Input Tokens", values: [.init(number: Double(cached), kind: .count)]),
            .values(label: "Cache Write Tokens", values: [.init(number: Double(created), kind: .count)]),
            .badge(label: "Report Period", text: "\(start) – \(end) UTC")
        ]
    }
}
