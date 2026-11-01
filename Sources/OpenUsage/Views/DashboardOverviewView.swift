import SwiftUI

/// One compact entry per enabled provider; reuse resolved metrics, never fabricate quota data.
struct DashboardOverviewView: View {
    @Environment(LayoutStore.self) private var layout
    @Environment(WidgetDataStore.self) private var dataStore
    let reorderSpaceName: String
    @Binding var reorderLift: ReorderLift?
    var providerIDs: Set<String>? = nil
    var emphasis: DashboardOverviewEmphasis = .limits
    var period: TotalSpendPeriod = .today
    var customRange: ClosedRange<Date>? = nil
    let onSelect: (String) -> Void

    @State private var frameStore = ReorderFrameStore()
    @State private var activeProviderID: String?

    var body: some View {
        VStack(spacing: 6) {
            ForEach(layout.displayGroups.filter { providerIDs?.contains($0.provider.id) ?? true }) { group in
                overviewRow(group)
                    .opacity(activeProviderID == group.id ? 0 : 1)
                    .reorderFrame(id: group.id, in: .named(reorderSpaceName))
                    .highPriorityGesture(providerDragGesture(for: group))
            }
            if layout.displayGroups.filter({ providerIDs?.contains($0.provider.id) ?? true }).isEmpty {
                Text("Enable Providers in Customize").foregroundStyle(.secondary)
            }
        }
        .onPreferenceChange(ReorderFramePreferenceKey.self) { frameStore.frames = $0 }
        .animation(Motion.spring, value: visibleProviderIDs)
    }

    private func overviewRow(_ group: ProviderGroup) -> some View {
        let warning = dataStore.headerNotice(for: group.id) != nil
            || dataStore.stalenessHint(for: group.id) != nil
        return Button { onSelect(group.id) } label: {
            DashboardOverviewCardContent(
                provider: group.provider,
                plan: dataStore.plan(for: group.id),
                metric: overviewPrimaryMetric(for: group),
                warning: warning
            )
        }
        .buttonStyle(.plain)
    }

    private var visibleProviderIDs: [String] {
        layout.displayGroups.compactMap { group in
            providerIDs?.contains(group.id) ?? true ? group.id : nil
        }
    }

    private func providerDragGesture(for group: ProviderGroup) -> some Gesture {
        reorderDragGesture(
            id: group.id,
            coordinateSpaceName: reorderSpaceName,
            frameStore: frameStore,
            active: $activeProviderID,
            lift: $reorderLift,
            makeLift: { value in
                ReorderLift.make(
                    id: group.id,
                    payload: .dashboardOverviewProvider(
                        provider: group.provider,
                        plan: dataStore.plan(for: group.id),
                        metric: overviewPrimaryMetric(for: group),
                        warning: dataStore.headerNotice(for: group.id) != nil
                            || dataStore.stalenessHint(for: group.id) != nil
                    ),
                    value: value,
                    frames: frameStore.frames
                )
            },
            orderedIDs: { visibleProviderIDs },
            reorder: { layout.reorderProvider(dragged: group.id, target: $0) }
        )
    }

    private func overviewPrimaryMetric(for group: ProviderGroup) -> DashboardOverviewMetric? {
        let metrics = group.widgets.compactMap { layout.descriptor(for: $0) }
            .map { descriptor in
                var metric = dataStore.data(for: descriptor)
                // Railway's primary meter is spend against included credit. The useful skim value is
                // dollars spent, not a zeroed "credit left" once usage exceeds the plan minimum.
                metric.displayMode = descriptor.id == "railway.includedCredit" ? .used : .remaining
                return metric
            }.filter { $0.hasData && !$0.isChart }
        // Period-capable = the ring can aggregate this provider (spend tiles) or it retains daily history.
        let followsPeriod = layout.spendCapableProviders.contains { $0.id == group.id }
            || dataStore.snapshots[group.id]?.usageHistory != nil
        return DashboardOverviewMetricSelector.select(
            emphasis: emphasis,
            metrics: metrics,
            followsPeriod: followsPeriod,
            period: DashboardOverviewPeriodMetric.make(
                provider: group.provider,
                period: period,
                snapshots: dataStore.snapshots,
                customRange: customRange
            )
        )
    }
}

/// Chooses the one line an Overview card shows. Pure so the period/limit precedence is testable.
enum DashboardOverviewMetricSelector {
    static func select(
        emphasis: DashboardOverviewEmphasis,
        metrics: [WidgetData],
        followsPeriod: Bool,
        period: DashboardOverviewPeriodMetric.Result
    ) -> DashboardOverviewMetric? {
        // Nothing resolved yet (loading or failed): let the card say "Waiting for Data" / "Connection
        // Needs Attention" instead of claiming the period had no usage.
        let periodLine = period.metric ?? (metrics.isEmpty ? nil : period.noData)
        if emphasis == .spend {
            if let balance = metrics.first(where: { $0.title.localizedCaseInsensitiveContains("balance") }) {
                var result = DashboardOverviewMetric(balance)
                result.secondaryLine = periodLine.map { "\($0.title) · \($0.headline)" }
                return result
            }
            return periodLine
        }

        // Prefer the provider-wide weekly quota for comparable overview rows.
        // Keep real nonweekly limits as the fallback; never relabel a session as weekly.
        let bounded = metrics.filter(\.isBounded)
        let limit = bounded.first { $0.title.caseInsensitiveCompare("Weekly") == .orderedSame }
            ?? bounded.filter { $0.periodDurationMs == 604_800_000 }
                .min { $0.remainingFraction < $1.remainingFraction }
            ?? bounded.min { $0.remainingFraction < $1.remainingFraction }
            ?? metrics.first { $0.title.localizedCaseInsensitiveContains("balance") }
        if let limit { return DashboardOverviewMetric(limit) }

        // No quota: a provider with period data follows the sticky period picker (same slice as the
        // ring legend) instead of a fixed "Today" row. Others keep their own honestly labeled row.
        if followsPeriod { return periodLine }
        return (metrics.first { $0.isUsagePeriod } ?? metrics.first).map(DashboardOverviewMetric.init)
    }
}

/// The selected-period line for one provider, read from the exact `TotalSpendAggregator` slice the
/// Total Spend ring uses, so a card and its ring legend row always show the same numbers.
enum DashboardOverviewPeriodMetric {
    struct Result: Equatable {
        /// The period's spend/tokens, or `nil` when the provider has nothing for this period.
        let metric: DashboardOverviewMetric?
        /// Honest empty line for the same period title ("7 Days · No data").
        let noData: DashboardOverviewMetric
    }

    static func make(
        provider: Provider,
        period: TotalSpendPeriod,
        snapshots: [String: ProviderSnapshot],
        customRange: ClosedRange<Date>?,
        now: Date = Date()
    ) -> Result {
        let title = title(for: period, providerID: provider.id, customRange: customRange, now: now)
        let noData = DashboardOverviewMetric(title: title, headline: "No data")
        let total = TotalSpendAggregator.total(
            for: period,
            providers: [provider],
            snapshots: snapshots,
            now: now,
            customRange: customRange
        )
        if let slice = total.slices.first {
            return Result(metric: DashboardOverviewMetric(title: title, headline: headline(for: slice)), noData: noData)
        }
        // Vercel Usage only reports its current billing cycle (not daily history, not necessarily the
        // calendar month). Show it under its real scope when MTD is selected rather than as "MTD".
        if period == .monthToDate, provider.id == "vercelusage",
           case .values(_, let values, _, _, _, _)? = snapshots[provider.id]?.line(label: "Usage Credit"),
           let amount = values.first(where: { $0.kind == .dollars })?.number {
            let headline = "\(MetricFormatter.number(amount, kind: .dollars, style: .full)) used"
            return Result(metric: DashboardOverviewMetric(title: "Billing Cycle", headline: headline), noData: noData)
        }
        return Result(metric: nil, noData: noData)
    }

    /// Dollars exactly as the ring legend's Cost mode prints them (`.full`), tokens as its Tokens mode
    /// prints them (`.row`). A side with nothing measured is omitted rather than shown as zero.
    static func headline(for slice: TotalSpendSlice) -> String {
        var parts: [String] = []
        if slice.amountUSD > 0 {
            parts.append(MetricFormatter.number(slice.amountUSD, kind: .dollars, style: .full))
        }
        if slice.tokenCount > 0 {
            parts.append("\(MetricFormatter.number(slice.tokenCount, kind: .count, style: .row)) tokens")
        }
        return parts.joined(separator: " · ")
    }

    static func title(
        for period: TotalSpendPeriod,
        providerID: String,
        customRange: ClosedRange<Date>?,
        now: Date = Date()
    ) -> String {
        var title = period.shortLabel
        if period == .custom, let customRange {
            let style = Date.FormatStyle.dateTime.month(.abbreviated).day()
            let lower = customRange.lowerBound.formatted(style)
            let upper = customRange.upperBound.formatted(style)
            title = lower == upper ? lower : "\(lower) – \(upper)"
            if TotalSpendAggregator.customRangeIsPartial(customRange, now: now) { title += " (Partial)" }
        }
        if TotalSpendAggregator.excludesToday(providerID: providerID, period: period, now: now, customRange: customRange) {
            title += " (Excl. Today)"
        }
        return title
    }
}

struct DashboardOverviewMetric: Hashable {
    var secondaryLine: String? = nil
    let title: String
    let headline: String
    let resetLabel: String?
    let fraction: Double?
    /// Absolute remaining-limit severity. Overview deliberately ignores reset timing and pace.
    let severity: WidgetData.MeterSeverity?

    init(
        title: String,
        headline: String,
        resetLabel: String? = nil,
        fraction: Double? = nil,
        severity: WidgetData.MeterSeverity? = nil
    ) {
        self.title = title
        self.headline = headline
        self.resetLabel = resetLabel
        self.fraction = fraction
        self.severity = severity
    }

    init(_ metric: WidgetData) {
        title = metric.title
        headline = metric.isBounded ? metric.boundedHeadline : metric.unboundedDetail
        resetLabel = metric.isBounded ? metric.resetLabel : nil
        fraction = metric.isBounded ? metric.fraction : nil
        severity = metric.isBounded ? metric.absoluteLevelSeverity : nil
    }
}

/// Shared by the resting Overview row and its drag lift so reordering does not introduce a second
/// card design or a grip/icon that only exists during editing.
struct DashboardOverviewCardContent: View {
    let provider: Provider
    let plan: String?
    let metric: DashboardOverviewMetric?
    let warning: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                ProviderIcon(source: provider.icon, inset: 0.04)
                    .frame(width: 16, height: 16)
                Text(provider.displayName).font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let plan, !plan.isEmpty {
                    Text(plan)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 2)
                if warning {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            if let metric, let fraction = metric.fraction {
                HStack {
                    Text("\(metric.title) · \(metric.headline)")
                    Spacer(minLength: 0)
                    if let reset = metric.resetLabel {
                        Text(reset).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
                GeometryReader { proxy in
                    Capsule().fill(.quaternary)
                    // Overview is an absolute remaining-limit summary (blue / yellow / red).
                    Capsule()
                        .fill(metric.severity.map(Theme.meterFill) ?? AnyShapeStyle(Color.secondary))
                        .frame(width: proxy.size.width * fraction)
                }
                .frame(height: 3)
                .accessibilityLabel("\(metric.title): \(metric.headline)")
            } else {
                if let metric {
                    (Text("\(metric.title) · ").foregroundColor(.secondary)
                        + Text(metric.headline).foregroundColor(.primary).fontWeight(.semibold))
                        .font(.system(size: 11))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    if let secondaryLine = metric.secondaryLine {
                        Text(secondaryLine).font(.system(size: 10)).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                } else {
                    Text(warning ? "Connection Needs Attention" : "Waiting for Data")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .cardSurface()
        .contentShape(Rectangle())
    }
}
