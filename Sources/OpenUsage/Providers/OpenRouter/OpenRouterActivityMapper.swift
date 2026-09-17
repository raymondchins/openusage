import Foundation

/// Account-wide billed activity. The endpoint excludes today; never replace key-scoped Today or
/// calendar-month spend with these differently scoped totals. Reasoning tokens are part of completion.
enum OpenRouterActivityMapper {
    struct Result {
        let lines: [MetricLine]
        let usageHistory: ProviderUsageHistory
    }

    private struct Payload: Decodable { var data: [Row] }
    private struct Row: Decodable {
        var date: String
        var model: String
        var prompt_tokens: Int
        var completion_tokens: Int
        var requests: Int
        var usage: Double

        /// The live API currently returns `yyyy-MM-dd HH:mm:ss`, while older fixtures and some
        /// responses use `yyyy-MM-dd`. Period matching is day-based, so normalize both here.
        var dayKey: String { String(date.prefix(10)) }
    }

    static func lines(from body: Data, now: Date) throws -> [MetricLine] {
        try map(from: body, now: now).lines
    }

    static func map(from body: Data, now: Date) throws -> Result {
        let rows = try JSONDecoder().decode(Payload.self, from: body).data
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let today = calendar.startOfDay(for: now)
        let days = (1...30).compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
            .map { formatter.string(from: $0) }
        let validDays = Set(days)
        guard rows.allSatisfy({ row in
            formatter.date(from: row.dayKey) != nil &&
            row.usage.isFinite && row.usage >= 0 && row.prompt_tokens >= 0 &&
            row.completion_tokens >= 0 && row.requests >= 0
        }) else { throw OpenRouterUsageError.invalidResponse }
        let completed = rows.filter { validDays.contains($0.dayKey) }
        let lines: [MetricLine] = [
            line(label: "Yesterday (UTC)", rows: completed.filter { $0.dayKey == days.first }),
            line(label: "30 Completed Days (UTC)", rows: completed),
            .badge(label: "Activity Access", text: "Account History Connected",
                   subtitle: "Billed OpenRouter activity; completed UTC days only. Today/week/month remain key-scoped. BYOK provider charges excluded.")
        ]
        let grouped = Dictionary(grouping: completed, by: \.dayKey)
        let daily = grouped.map { date, items in
            DailyUsageEntry(
                date: date,
                totalTokens: items.reduce(0) { $0 + $1.prompt_tokens + $1.completion_tokens },
                costUSD: items.reduce(0) { $0 + $1.usage }
            )
        }.sorted { $0.date < $1.date }
        let modelDaily = grouped.map { date, items in
            DailyModelUsageEntry(
                date: date,
                models: Dictionary(grouping: items, by: \.model).map { model, modelRows in
                    ModelUsageEntry(
                        model: model,
                        totalTokens: modelRows.reduce(0) { $0 + $1.prompt_tokens + $1.completion_tokens },
                        costUSD: modelRows.reduce(0) { $0 + $1.usage }
                    )
                }
            )
        }.sorted { $0.date < $1.date }
        return Result(
            lines: lines,
            usageHistory: ProviderUsageHistory(
                series: DailyUsageSeries(daily: daily),
                modelUsage: ModelUsageSeries(daily: modelDaily)
            )
        )
    }

    /// `/activity` excludes the current UTC day, so ranges ending today (Month to Date, Last 7 Days,
    /// a custom range) would silently drop today's spend. Fold `/key`'s `usage_daily` (current UTC
    /// day) in as today's cost. It is key-scoped — a lower bound when other keys also spend today —
    /// and carries no tokens or models because `/key` reports neither. The completed-day lines above
    /// are never touched.
    static func addingToday(_ history: ProviderUsageHistory, todayUSD: Double?, now: Date) -> ProviderUsageHistory {
        guard let todayUSD, todayUSD.isFinite, todayUSD > 0 else { return history }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = DailyUsageAccumulator.dayKey(from: now, calendar: calendar)
        guard !history.series.daily.contains(where: { $0.date == today }) else { return history }
        var result = history
        result.series.daily.append(DailyUsageEntry(date: today, totalTokens: 0, costUSD: todayUSD))
        return result
    }

    private static func line(label: String, rows: [Row]) -> MetricLine {
        let dollars = rows.reduce(0) { $0 + $1.usage }
        let tokens = rows.reduce(0) { $0 + $1.prompt_tokens + $1.completion_tokens }
        let requests = rows.reduce(0) { $0 + $1.requests }
        let models = Dictionary(grouping: rows, by: \.model).map { model, items in
            ModelUsageEntry(model: model,
                totalTokens: items.reduce(0) { $0 + $1.prompt_tokens + $1.completion_tokens },
                costUSD: items.reduce(0) { $0 + $1.usage })
        }.sorted { ($0.costUSD ?? 0) > ($1.costUSD ?? 0) }
        return .values(label: label, values: [
            MetricValue(number: dollars, kind: .dollars),
            MetricValue(number: Double(tokens), kind: .count, label: "tokens"),
            MetricValue(number: Double(requests), kind: .count, label: "requests")
        ], modelBreakdown: ModelUsageBreakdown(totalTokens: tokens, totalCostUSD: dollars,
            models: models, sourceNote: "OpenRouter account activity API, completed UTC days; actual billed credits, not CLI price estimates. BYOK external charges excluded."))
    }
}
