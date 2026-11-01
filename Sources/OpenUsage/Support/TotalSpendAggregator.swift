import Foundation

/// The spend period the Total Spend card can show. Fixed report periods reuse the per-provider
/// spend lines; calendar periods aggregate the daily history retained on each snapshot.
enum TotalSpendPeriod: String, CaseIterable, Identifiable, Sendable {
    case today = "Today"
    case yesterday = "Yesterday"
    case last7 = "Last 7 Days"
    case last30 = "Last 30 Days"
    case monthToDate = "Month to Date"
    case custom = "Custom Range"

    var id: String { rawValue }

    /// The metric-line label this period sums across providers (identical to the raw value today,
    /// but kept as its own accessor so the two meanings can diverge without a hunt).
    var lineLabel: String { rawValue }

    /// Compact segment title for the period switcher — "Last 30 Days" doesn't fit three-across
    /// in the 320pt popover without shrinking every segment.
    var shortLabel: String {
        switch self {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .last7: "7 Days"
        case .last30: "30 Days"
        case .monthToDate: "MTD"
        case .custom: "Custom"
        }
    }
}

/// Which quantity the Total Spend card's ring, center, and legend show. The title menu persists this
/// choice; the aggregator always collects both dollars and tokens so flipping modes doesn't re-scan.
/// Raw value `apiSpend` is kept so existing installs don't lose their stored Cost selection.
enum TotalSpendMetric: String, CaseIterable, Identifiable, Sendable {
    /// Menu order is declaration order: Cost → Cost/MTok → Tokens. Cost is the default.
    case cost = "apiSpend"
    case costPerMtok
    case tokens

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cost: "Cost"
        case .costPerMtok: "Cost/MTok"
        case .tokens: "Tokens"
        }
    }

    /// Empty-state copy when no provider qualifies for this metric in the selected period.
    var emptyMessage: String {
        switch self {
        case .cost: "No cost data for this period"
        case .costPerMtok: "No cost-per-token data for this period"
        case .tokens: "No token data for this period"
        }
    }

    /// Dollar-backed modes can inherit the local-estimate note when any contributor's spend is imputed.
    var usesDollarEstimateNote: Bool {
        switch self {
        case .cost, .costPerMtok: true
        case .tokens: false
        }
    }
}

/// One provider's contribution to a period's total: dollars and tokens from the same spend line,
/// plus whether the dollars are a local estimate (log-scanned providers) or measured (Cursor usage events).
struct TotalSpendSlice: Identifiable, Equatable {
    let provider: Provider
    let amountUSD: Double
    let tokenCount: Double
    let estimated: Bool

    var id: String { provider.id }

    /// Dollars per million tokens for this provider alone. `nil` when either side is missing.
    var costPerMtok: Double? {
        guard amountUSD > 0, tokenCount > 0 else { return nil }
        return (amountUSD / tokenCount) * 1_000_000
    }
}

/// One provider's ready-to-draw contribution under a chosen metric: the amount that sizes the ring
/// and ranks the legend, plus the formatted value surfaces read through `MetricFormatter`.
struct TotalSpendProjectedSlice: Identifiable, Equatable {
    let provider: Provider
    let displayAmount: Double
    let estimated: Bool

    var id: String { provider.id }
}

/// A period's cross-provider totals under one metric: ranked slices, center value, and estimate flag.
struct TotalSpendProjection: Equatable {
    let metric: TotalSpendMetric
    let slices: [TotalSpendProjectedSlice]
    let centerValue: Double
    let isEstimated: Bool

    var isEmpty: Bool { slices.isEmpty }
}

/// A period's cross-provider raw totals: every spend-capable provider that contributed dollars and/or
/// tokens. Presentation (include / rank / center) is `projection(for:)`.
struct TotalSpend: Equatable {
    let period: TotalSpendPeriod
    let slices: [TotalSpendSlice]

    var totalUSD: Double { slices.reduce(0) { $0 + $1.amountUSD } }
    var totalTokens: Double { slices.reduce(0) { $0 + $1.tokenCount } }
    /// The combined number is an estimate as soon as any contributor's dollars are imputed locally.
    var isEstimated: Bool { slices.contains(where: \.estimated) }
    /// Raw storage empty — no provider had dollars or tokens for the period.
    var isEmpty: Bool { slices.isEmpty }

    /// Filters, ranks, and computes the center value for the title menu's selected metric.
    func projection(for metric: TotalSpendMetric) -> TotalSpendProjection {
        let included: [(slice: TotalSpendSlice, display: Double)] = slices.compactMap { slice in
            switch metric {
            case .cost:
                guard slice.amountUSD > 0 else { return nil }
                return (slice, slice.amountUSD)
            case .tokens:
                guard slice.tokenCount > 0 else { return nil }
                return (slice, slice.tokenCount)
            case .costPerMtok:
                guard let rate = slice.costPerMtok else { return nil }
                return (slice, rate)
            }
        }

        let ranked = included.sorted { lhs, rhs in
            if lhs.display != rhs.display { return lhs.display > rhs.display }
            return lhs.slice.provider.displayName.localizedStandardCompare(rhs.slice.provider.displayName) == .orderedAscending
        }

        let projected = ranked.map {
            TotalSpendProjectedSlice(provider: $0.slice.provider, displayAmount: $0.display, estimated: $0.slice.estimated)
        }

        let center: Double
        let estimated: Bool
        switch metric {
        case .cost:
            center = ranked.reduce(0) { $0 + $1.slice.amountUSD }
            estimated = ranked.contains { $0.slice.estimated }
        case .tokens:
            center = ranked.reduce(0) { $0 + $1.slice.tokenCount }
            estimated = false
        case .costPerMtok:
            let usd = ranked.reduce(0) { $0 + $1.slice.amountUSD }
            let tokens = ranked.reduce(0) { $0 + $1.slice.tokenCount }
            center = tokens > 0 ? (usd / tokens) * 1_000_000 : 0
            estimated = ranked.contains { $0.slice.estimated }
        }

        return TotalSpendProjection(metric: metric, slices: projected, centerValue: center, isEstimated: estimated)
    }
}

/// Sums per-provider daily spend into one cross-provider total — the data source for the dashboard's
/// Total Spend ring card. Pure and synchronous: it reads already-refreshed `ProviderSnapshot`s and
/// never fetches. A provider contributes when its snapshot carries a `.values` line with the period's
/// label *and* that line has dollars and/or tokens — idle periods (no line) are excluded, never zero.
enum TotalSpendAggregator {
    /// The total for one period across `providers` (pass them in display order; ties keep it).
    /// Slices keep provider display order input only as a stable traversal; metric projection re-ranks.
    static func total(
        for period: TotalSpendPeriod,
        providers: [Provider],
        snapshots: [String: ProviderSnapshot],
        now: Date = Date(),
        customRange: ClosedRange<Date>? = nil
    ) -> TotalSpend {
        let slices = providers.compactMap { provider -> TotalSpendSlice? in
            if let keys = dayKeys(for: period, providerID: provider.id, now: now, customRange: customRange) {
                guard let history = snapshots[provider.id]?.usageHistory else { return nil }
                return historySlice(provider: provider, history: history, dayKeys: keys)
            }
            let isOpenRouter = provider.id == "openrouter" || provider.id.hasPrefix("openrouter-")
            guard let snapshot = snapshots[provider.id],
                  let line = snapshot.line(label: isOpenRouter && period == .last30
                    ? "30 Completed Days (UTC)" : isOpenRouter && period == .yesterday
                    ? "Yesterday (UTC)" : period.lineLabel),
                  case .values(_, let values, _, _, _, _) = line else { return nil }

            let dollars = values.filter { $0.kind == .dollars }
            let amount = dollars.reduce(0) { $0 + $1.number }
            let tokens = values
                .filter { $0.kind == .count && $0.label == "tokens" }
                .reduce(0) { $0 + $1.number }
            guard amount > 0 || tokens > 0 else { return nil }

            return TotalSpendSlice(
                provider: provider,
                amountUSD: max(amount, 0),
                tokenCount: max(tokens, 0),
                estimated: dollars.contains(where: \.estimated)
            )
        }
        return TotalSpend(period: period, slices: slices)
    }

    /// Returns `nil` for periods backed by a provider's pre-aggregated metric line. An empty set is
    /// intentional for an invalid/missing custom range and therefore produces an empty total.
    private static func dayKeys(
        for period: TotalSpendPeriod,
        providerID: String,
        now: Date,
        customRange: ClosedRange<Date>?
    ) -> Set<String>? {
        let usesHistory = providerID == "railway"
            ? period != .monthToDate
            : period == .last7 || period == .monthToDate || period == .custom
        guard usesHistory else { return nil }

        var calendar = Calendar.current
        if APIUsageScope.contains(providerID) { calendar.timeZone = TimeZone(secondsFromGMT: 0)! }
        let today = calendar.startOfDay(for: now)

        switch period {
        case .today:
            return [DailyUsageAccumulator.dayKey(from: today, calendar: calendar)]
        case .yesterday:
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return [] }
            return [DailyUsageAccumulator.dayKey(from: yesterday, calendar: calendar)]
        case .last7:
            return Set((0..<7).compactMap { offset in
                calendar.date(byAdding: .day, value: -offset, to: today)
                    .map { DailyUsageAccumulator.dayKey(from: $0, calendar: calendar) }
            })
        case .last30:
            return Set((0..<30).compactMap { offset in
                calendar.date(byAdding: .day, value: -offset, to: today)
                    .map { DailyUsageAccumulator.dayKey(from: $0, calendar: calendar) }
            })
        case .monthToDate:
            guard let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: today)) else {
                return []
            }
            return inclusiveDayKeys(from: monthStart, through: today, calendar: calendar)
        case .custom:
            guard let customRange else { return [] }
            // A picked date means the same visible yyyy-MM-dd for every provider. Rebuild those date
            // components in the provider's calendar so a positive UTC offset cannot shift API days.
            let displayCalendar = Calendar.current
            let lowerComponents = displayCalendar.dateComponents([.year, .month, .day], from: customRange.lowerBound)
            let upperComponents = displayCalendar.dateComponents([.year, .month, .day], from: customRange.upperBound)
            guard let lower = calendar.date(from: lowerComponents),
                  let upper = calendar.date(from: upperComponents), lower <= upper else { return [] }
            return inclusiveDayKeys(from: lower, through: upper, calendar: calendar)
        }
    }

    private static func inclusiveDayKeys(from start: Date, through end: Date, calendar: Calendar) -> Set<String> {
        var keys = Set<String>()
        var day = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: end)
        while day <= last {
            keys.insert(DailyUsageAccumulator.dayKey(from: day, calendar: calendar))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
            day = next
        }
        return keys
    }

    private static func historySlice(
        provider: Provider,
        history: ProviderUsageHistory,
        dayKeys: Set<String>
    ) -> TotalSpendSlice? {
        let days = history.series.daily.filter { dayKeys.contains($0.date) }
        // Same inclusion rule as the line-backed periods: tokens without priced dollars still count
        // toward Tokens mode (Cost mode drops a zero-dollar slice in `projection(for:)`).
        let cost = days.compactMap(\.costUSD).reduce(0, +)
        let tokens = days.reduce(0) { $0 + $1.totalTokens }
        guard cost > 0 || tokens > 0 else { return nil }
        return TotalSpendSlice(
            provider: provider,
            amountUSD: max(0, cost),
            tokenCount: Double(max(0, tokens)),
            estimated: provider.id == "railway" || !APIUsageScope.contains(provider.id)
        )
    }

    // MARK: - Period coverage

    /// First local day still inside every provider's retained daily history (today plus the previous
    /// `UsageHistoryWindow.previousDays`). Custom ranges starting earlier can only be partial.
    static func retainedHistoryStart(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -UsageHistoryWindow.previousDays, to: today) ?? today
    }

    /// Whether a custom range reaches back before the retained history window, so its total is
    /// missing the earliest days rather than being complete.
    static func customRangeIsPartial(_ range: ClosedRange<Date>?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let range else { return false }
        return calendar.startOfDay(for: range.lowerBound) < retainedHistoryStart(now: now, calendar: calendar)
    }

    /// Whether `providerID`'s source for `period` stops at yesterday, so a period that nominally
    /// includes today silently omits it. OpenRouter's account activity feed and Vercel's paid report
    /// only cover completed UTC days; their Today (key-scoped) line is a separate source.
    static func excludesToday(
        providerID: String,
        period: TotalSpendPeriod,
        now: Date = Date(),
        customRange: ClosedRange<Date>? = nil
    ) -> Bool {
        let isOpenRouter = providerID == "openrouter" || providerID.hasPrefix("openrouter-")
        switch period {
        case .today, .yesterday:
            return false
        case .last30:
            return isOpenRouter || providerID == "vercelgateway"
        case .last7, .monthToDate:
            return isOpenRouter
        case .custom:
            guard isOpenRouter, let customRange else { return false }
            let calendar = Calendar.current
            return calendar.startOfDay(for: customRange.upperBound) >= calendar.startOfDay(for: now)
        }
    }
}
