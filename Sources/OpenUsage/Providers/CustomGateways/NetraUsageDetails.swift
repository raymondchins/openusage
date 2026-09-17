import Foundation

/// Netra exposes key-scoped, recorded request metadata, never prompt or response content.
struct NetraUsageDetailsClient: Sendable {
    var http: any HTTPClient

    func fetch(apiKey: String, now: Date) async throws -> NetraUsageDetails {
        let calendar = NetraUsageDetails.utcCalendar
        let start = calendar.date(byAdding: .day, value: -UsageHistoryWindow.previousDays,
                                  to: calendar.startOfDay(for: now))!
        let from = OpenUsageISO8601.string(from: start)
        let to = OpenUsageISO8601.string(from: now)
        var result = NetraUsageDetails()
        var cursor: String?
        var seenCursors: Set<String> = []
        // CEILING: 2,000 requests per refresh — add incremental ledger caching for larger accounts.
        // Never display silently truncated history as a complete month.
        for _ in 0..<20 {
            try Task.checkCancellation()
            var arguments: [String: Any] = ["from": from, "to": to, "limit": 100]
            if let cursor { arguments["cursor"] = cursor }
            let body = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": "netra_list_requests", "arguments": arguments]
            ])
            let response = try await http.send(HTTPRequest(
                method: "POST", url: URL(string: CustomGateway.netra.endpoint)!,
                headers: ["Authorization": "Bearer \(apiKey)", "Content-Type": "application/json",
                          "Accept": "application/json, text/event-stream"], body: body, timeout: 15))
            guard (200..<300).contains(response.statusCode) else {
                throw CustomGatewayError.requestFailed(response.statusCode)
            }
            let next = try result.appendPage(response.body, start: start, end: now)
            guard let next else { return result }
            guard seenCursors.insert(next).inserted else { throw CustomGatewayError.invalidResponse }
            cursor = next
        }
        throw NetraDetailsError.tooManyRequests
    }
}

struct NetraUsageDetails: Sendable {
    static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    /// Rolling UTC days in "Last 30 Days", today included — the same window the Total Spend ring
    /// builds from `usageHistory` for its 7-day, month-to-date and custom periods.
    static let rollingDays = 30

    struct Counts: Equatable, Sendable {
        var requests = 0
        var promptTokens = 0
        var completionTokens = 0
        var cachedTokens = 0
        var cachedReportingComplete = true
    }

    private var accumulator = DailyUsageAccumulator()
    private var seenRequests: Set<String> = []
    private var countsByDay: [String: Counts] = [:]

    /// Validate every required ledger field. IDs are retained in memory only for deduplication.
    mutating func appendPage(_ body: Data, start: Date, end: Date) throws -> String? {
        let text = try CustomGatewayUsageMapper.mcpText(body)
        guard let object = ProviderParse.jsonObject(Data(text.utf8)),
              object["scope"] as? String == "authenticated_api_key",
              let items = object["items"] as? [[String: Any]],
              let hasMore = object["has_more"] as? Bool else { throw CustomGatewayError.invalidResponse }
        for item in items {
            guard let id = item["request_id"] as? String, !id.isEmpty,
                  let timestamp = item["ts"] as? String, let date = OpenUsageISO8601.date(from: timestamp),
                  date >= start, date < end,
                  let model = item["model"] as? String, !model.isEmpty, model.count <= 256,
                  let nanos = ProviderParse.number(item["cost_nanos"]), nanos.isFinite, nanos >= 0,
                  let prompt = Self.tokenCount(item["prompt_tokens"]),
                  let completion = Self.tokenCount(item["completion_tokens"]) else {
                throw CustomGatewayError.invalidResponse
            }
            // Netra legitimately returns null when cache usage wasn't reported. It isn't a missing
            // cost/input/output measurement and must not blank the entire usage history.
            let cacheValue = item["cached_tokens"]
            let cacheMissing = cacheValue == nil || cacheValue is NSNull
            let cached = cacheMissing ? nil : Self.tokenCount(cacheValue)
            if !cacheMissing && (cached == nil || cached! > prompt) {
                throw CustomGatewayError.invalidResponse
            }
            guard seenRequests.insert(id).inserted else { continue }
            let (tokens, overflow) = prompt.addingReportingOverflow(completion)
            guard !overflow else { throw CustomGatewayError.invalidResponse }
            let day = DailyUsageAccumulator.dayKey(from: date, calendar: Self.utcCalendar)
            accumulator.add(day: day, tokens: tokens, cost: nanos / 1_000_000_000, model: model)
            var counts = countsByDay[day] ?? Counts()
            counts.requests += 1
            counts.promptTokens += prompt
            counts.completionTokens += completion
            counts.cachedTokens += cached ?? 0
            if cacheMissing { counts.cachedReportingComplete = false }
            countsByDay[day] = counts
        }
        guard hasMore else { return nil }
        guard let next = object["next_cursor"] as? String, !next.isEmpty else {
            throw CustomGatewayError.invalidResponse
        }
        return next
    }

    private static func tokenCount(_ value: Any?) -> Int? {
        guard let number = ProviderParse.number(value), number.isFinite, number >= 0,
              number < Double(Int.max) / 4000, number.rounded(.towardZero) == number else { return nil }
        return Int(number)
    }

    var history: ProviderUsageHistory {
        let scan = accumulator.build()
        return ProviderUsageHistory(series: scan.series, modelUsage: scan.modelUsage)
    }

    /// The rolling window's UTC days, oldest first: today plus the previous `rollingDays - 1` days.
    static func rollingDates(now: Date) -> [Date] {
        let today = utcCalendar.startOfDay(for: now)
        return (0..<rollingDays).reversed().map { utcCalendar.date(byAdding: .day, value: -$0, to: today)! }
    }

    /// Request/token counters over the rolling 30 UTC days ending today (same window as Last 30 Days).
    func counts(now: Date) -> Counts {
        Self.rollingDates(now: now).reduce(into: Counts()) { total, date in
            guard let day = countsByDay[DailyUsageAccumulator.dayKey(from: date, calendar: Self.utcCalendar)] else { return }
            total.requests += day.requests
            total.promptTokens += day.promptTokens
            total.completionTokens += day.completionTokens
            total.cachedTokens += day.cachedTokens
            total.cachedReportingComplete = total.cachedReportingComplete && day.cachedReportingComplete
        }
    }

    func lines(now: Date) -> [MetricLine] {
        let history = history
        let note = "Netra recorded usage for this API key only, grouped by UTC day. Last 30 Days includes today. Billed USD; ledger may lag. Cached tokens are included in input tokens; cache totals include only reported metadata."
        let calendar = Self.utcCalendar
        let todayDate = calendar.startOfDay(for: now)
        let today = DailyUsageAccumulator.dayKey(from: now, calendar: calendar)
        let yesterday = DailyUsageAccumulator.dayKey(from: calendar.date(byAdding: .day, value: -1, to: todayDate)!, calendar: calendar)
        let dates = Self.rollingDates(now: now)
        let rollingDays = Set(dates.map { DailyUsageAccumulator.dayKey(from: $0, calendar: calendar) })
        var lines: [MetricLine] = []
        for (label, days) in [("Today", Set([today])), ("Yesterday", Set([yesterday])), ("Last 30 Days", rollingDays)] {
            let daily = history.series.daily.filter { days.contains($0.date) }
            let totalTokens = daily.reduce(0) { $0 + $1.totalTokens }
            let cost = daily.reduce(0.0) { $0 + ($1.costUSD ?? 0) }
            var byModel: [String: ModelUsageEntry] = [:]
            for day in history.modelUsage?.daily ?? [] where days.contains(day.date) {
                for model in day.models {
                    var entry = byModel[model.model] ?? ModelUsageEntry(model: model.model, totalTokens: 0, costUSD: 0)
                    entry.totalTokens += model.totalTokens
                    entry.costUSD = (entry.costUSD ?? 0) + (model.costUSD ?? 0)
                    byModel[model.model] = entry
                }
            }
            let models = byModel.values.sorted {
                if $0.costUSD == $1.costUSD { return $0.model < $1.model }
                return ($0.costUSD ?? 0) > ($1.costUSD ?? 0)
            }
            lines.append(.values(label: label, values: [.init(number: cost, kind: .dollars),
                                                       .init(number: Double(totalTokens), kind: .count, label: "tokens")],
                                 modelBreakdown: .init(totalTokens: totalTokens, totalCostUSD: cost, models: models, sourceNote: note)))
        }
        let points = dates.map { date in
            let key = DailyUsageAccumulator.dayKey(from: date, calendar: calendar)
            let day = history.series.daily.first { $0.date == key }
            let tokens = day?.totalTokens ?? 0
            let cost = day?.costUSD ?? 0
            return MetricChartPoint(value: cost, label: key,
                                    valueLabel: String(format: "$%.4f · %d tokens", cost, tokens))
        }
        lines.append(.chart(label: "Usage Trend", points: points, note: note))
        let counts = counts(now: now)
        lines += [
            .values(label: "Requests · 30 Days", values: [.init(number: Double(counts.requests), kind: .count, label: "requests")]),
            .values(label: "Input · 30 Days", values: [.init(number: Double(counts.promptTokens), kind: .count, label: "tokens")]),
            .values(label: "Output · 30 Days", values: [.init(number: Double(counts.completionTokens), kind: .count, label: "tokens")]),
            .values(label: "Cached Input · 30 Days", values: [.init(number: Double(counts.cachedTokens), kind: .count,
                label: counts.cachedReportingComplete ? "tokens" : "reported tokens (partial)")])
        ]
        return lines
    }
}

enum NetraDetailsError: Error, LocalizedError {
    case tooManyRequests
    var errorDescription: String? {
        "Netra history exceeds 2,000 requests. Increase the reader limit or add incremental caching; partial totals are not shown."
    }
}

@MainActor
enum NetraUsageWidgets {
    static func descriptors(provider: Provider) -> [WidgetDescriptor] {
        WidgetDescriptor.spendTiles(provider: provider).map {
            $0.exportingLimit($0.id.components(separatedBy: ".").last!, unit: "usd", source: .value(kind: .dollars))
        } + [
            .usageTrend(provider: provider),
            .values(id: "\(provider.id).requests", provider: provider, title: "Requests · 30 Days", selection: .kind(.count))
                .exportingLimit("requests", unit: "requests", source: .value(kind: .count)),
            .values(id: "\(provider.id).input", provider: provider, title: "Input · 30 Days", selection: .kind(.count)),
            .values(id: "\(provider.id).output", provider: provider, title: "Output · 30 Days", selection: .kind(.count)),
            .values(id: "\(provider.id).cached", provider: provider, title: "Cached Input · 30 Days", selection: .kind(.count))
        ]
    }
}
