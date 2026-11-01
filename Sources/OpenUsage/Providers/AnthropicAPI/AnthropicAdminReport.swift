import Foundation

/// Reads the Anthropic Usage and Cost Admin API. Both endpoints are read-only organization reports;
/// no inference, key, or member request is ever sent. Requires an Admin API key (`sk-ant-admin…`) —
/// ordinary workspace keys are rejected with HTTP 401, and individual accounts can't create one.
struct AnthropicAdminReportClient: Sendable {
    static let base = "https://api.anthropic.com/v1/organizations"
    var http: any HTTPClient = URLSessionHTTPClient()

    func fetch(adminKey: String, now: Date) async throws -> AnthropicAdminReport {
        let calendar = AnthropicAdminReport.utcCalendar
        // Today plus the previous 30 UTC days: 31 daily buckets, the API's per-page maximum, which
        // always contains the whole current calendar month.
        let start = calendar.date(byAdding: .day, value: -UsageHistoryWindow.previousDays,
                                  to: calendar.startOfDay(for: now))!
        let window = [URLQueryItem(name: "starting_at", value: OpenUsageISO8601.string(from: start)),
                      URLQueryItem(name: "bucket_width", value: "1d"),
                      URLQueryItem(name: "limit", value: "31")]
        var report = AnthropicAdminReport()
        for page in try await pages("cost_report", query: window + [URLQueryItem(name: "group_by[]", value: "description")], key: adminKey) {
            try report.appendCost(page)
        }
        for page in try await pages("usage_report/messages", query: window + [URLQueryItem(name: "group_by[]", value: "model")], key: adminKey) {
            try report.appendUsage(page)
        }
        return report
    }

    private func pages(_ path: String, query: [URLQueryItem], key: String) async throws -> [[String: Any]] {
        var result: [[String: Any]] = []
        var cursor: String?
        for _ in 0..<10 {
            try Task.checkCancellation()
            var components = URLComponents(string: "\(Self.base)/\(path)")!
            components.queryItems = query + (cursor.map { [URLQueryItem(name: "page", value: $0)] } ?? [])
            let response = try await http.send(HTTPRequest(
                method: "GET", url: components.url!,
                headers: ["x-api-key": key, "anthropic-version": "2023-06-01"], timeout: 20))
            guard (200..<300).contains(response.statusCode) else {
                throw CustomGatewayError.requestFailed(response.statusCode)
            }
            guard let object = ProviderParse.jsonObject(response.body),
                  object["data"] is [[String: Any]] else { throw CustomGatewayError.invalidResponse }
            result.append(object)
            guard object["has_more"] as? Bool == true else { return result }
            guard let next = object["next_page"] as? String, !next.isEmpty, next != cursor else {
                throw CustomGatewayError.invalidResponse
            }
            cursor = next
        }
        throw CustomGatewayError.invalidResponse
    }
}

struct AnthropicAdminReport: Sendable {
    static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    struct Entry: Equatable, Sendable {
        var costUSD = 0.0
        var input = 0
        var output = 0
        var cacheRead = 0
        var cacheWrite = 0
        var tokens: Int { input + output + cacheRead + cacheWrite }
    }

    /// day key → model (or cost description for non-token charges) → totals.
    private(set) var entries: [String: [String: Entry]] = [:]

    /// Cost amounts are decimal strings in cents (USD).
    mutating func appendCost(_ page: [String: Any]) throws {
        for (day, results) in try Self.buckets(page) {
            for result in results {
                guard let cents = ProviderParse.number(result["amount"]), cents.isFinite,
                      (result["currency"] as? String ?? "USD") == "USD" else { throw CustomGatewayError.invalidResponse }
                let model = Self.label(result["model"]) ?? Self.label(result["description"]) ?? "Other"
                entries[day, default: [:]][model, default: Entry()].costUSD += cents / 100
            }
        }
    }

    mutating func appendUsage(_ page: [String: Any]) throws {
        for (day, results) in try Self.buckets(page) {
            for result in results {
                let creation = result["cache_creation"] as? [String: Any] ?? [:]
                guard let input = Self.count(result["uncached_input_tokens"]),
                      let output = Self.count(result["output_tokens"]),
                      let read = Self.count(result["cache_read_input_tokens"]),
                      let write1h = Self.count(creation["ephemeral_1h_input_tokens"] ?? 0),
                      let write5m = Self.count(creation["ephemeral_5m_input_tokens"] ?? 0) else {
                    throw CustomGatewayError.invalidResponse
                }
                let model = Self.label(result["model"]) ?? "Other"
                var entry = entries[day, default: [:]][model, default: Entry()]
                entry.input += input
                entry.output += output
                entry.cacheRead += read
                entry.cacheWrite += write1h + write5m
                entries[day, default: [:]][model] = entry
            }
        }
    }

    private static func buckets(_ page: [String: Any]) throws -> [(String, [[String: Any]])] {
        guard let data = page["data"] as? [[String: Any]] else { throw CustomGatewayError.invalidResponse }
        return try data.map { bucket in
            guard let text = bucket["starting_at"] as? String, let date = OpenUsageISO8601.date(from: text),
                  let results = bucket["results"] as? [[String: Any]] else { throw CustomGatewayError.invalidResponse }
            return (DailyUsageAccumulator.dayKey(from: date, calendar: utcCalendar), results)
        }
    }

    private static func label(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return String(text.prefix(256))
    }

    private static func count(_ value: Any?) -> Int? {
        guard let number = ProviderParse.number(value), number.isFinite, number >= 0,
              number < Double(Int.max) / 4000 else { return nil }
        return Int(number)
    }

    var history: ProviderUsageHistory {
        var accumulator = DailyUsageAccumulator()
        for (day, models) in entries {
            for (model, entry) in models { accumulator.add(day: day, tokens: entry.tokens, cost: entry.costUSD, model: model) }
        }
        let scan = accumulator.build()
        return ProviderUsageHistory(series: scan.series, modelUsage: scan.modelUsage)
    }

    private func total(days: Set<String>) -> (entry: Entry, models: [ModelUsageEntry]) {
        var total = Entry()
        var byModel: [String: ModelUsageEntry] = [:]
        for day in days {
            for (model, entry) in entries[day] ?? [:] {
                total.costUSD += entry.costUSD
                total.input += entry.input
                total.output += entry.output
                total.cacheRead += entry.cacheRead
                total.cacheWrite += entry.cacheWrite
                var row = byModel[model] ?? ModelUsageEntry(model: model, totalTokens: 0, costUSD: 0)
                row.totalTokens += entry.tokens
                row.costUSD = (row.costUSD ?? 0) + entry.costUSD
                byModel[model] = row
            }
        }
        let models = byModel.values.sorted {
            if $0.costUSD == $1.costUSD { return $0.model < $1.model }
            return ($0.costUSD ?? 0) > ($1.costUSD ?? 0)
        }
        return (total, models)
    }

    func lines(now: Date, monthlyLimit: Double) -> [MetricLine] {
        let calendar = Self.utcCalendar
        let today = calendar.startOfDay(for: now)
        let key = { DailyUsageAccumulator.dayKey(from: $0, calendar: calendar) }
        let rolling = (0..<30).reversed().map { calendar.date(byAdding: .day, value: -$0, to: today)! }
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: today))!
        let nextMonth = calendar.date(byAdding: .month, value: 1, to: monthStart)!
        let monthDays = Set(rolling.filter { $0 >= monthStart }.map(key))
        let note = "Anthropic Console cost and usage for the whole organization, grouped by UTC day. Last 30 Days includes today. Data can lag about 5 minutes. Monthly Credit is the configured limit minus this calendar month's reported cost — not a balance read from Anthropic."

        var lines: [MetricLine] = [
            .progress(label: "Monthly Credit", used: total(days: monthDays).entry.costUSD, limit: monthlyLimit,
                      format: .dollars, resetsAt: nextMonth)
        ]
        let periods: [(String, Set<String>)] = [
            ("Today", [key(today)]),
            ("Yesterday", [key(calendar.date(byAdding: .day, value: -1, to: today)!)]),
            ("Last 30 Days", Set(rolling.map(key)))
        ]
        for (label, days) in periods {
            let (entry, models) = total(days: days)
            lines.append(.values(label: label, values: [.init(number: entry.costUSD, kind: .dollars),
                                                       .init(number: Double(entry.tokens), kind: .count, label: "tokens")],
                                 modelBreakdown: .init(totalTokens: entry.tokens, totalCostUSD: entry.costUSD,
                                                       models: models, sourceNote: note)))
        }
        lines.append(.chart(label: "Usage Trend", points: rolling.map { date in
            let entry = total(days: [key(date)]).entry
            return MetricChartPoint(value: entry.costUSD, label: key(date),
                                    valueLabel: String(format: "$%.4f · %d tokens", entry.costUSD, entry.tokens))
        }, note: note))
        let month = total(days: Set(rolling.map(key))).entry
        lines += [
            .values(label: "Input · 30 Days", values: [.init(number: Double(month.input), kind: .count, label: "tokens")]),
            .values(label: "Output · 30 Days", values: [.init(number: Double(month.output), kind: .count, label: "tokens")]),
            .values(label: "Cache Read · 30 Days", values: [.init(number: Double(month.cacheRead), kind: .count, label: "tokens")]),
            .values(label: "Cache Write · 30 Days", values: [.init(number: Double(month.cacheWrite), kind: .count, label: "tokens")])
        ]
        return lines
    }
}
