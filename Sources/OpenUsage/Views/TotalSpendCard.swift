import AppKit
import SwiftUI

/// The dashboard's cross-provider Total Spend section: the sticky period picker
/// (Today / 7 Days / 30 Days / MTD / custom range) over a donut ring whose segments are each provider's share of
/// the selected metric, with the total in the center and a ranked legend beside it. The title is a
/// pull-down menu for Cost / Cost/MTok / Tokens. Data comes from `TotalSpendAggregator` over
/// the same snapshots the provider cards render. Shown whenever any enabled provider tracks spend
/// (`LayoutStore.hasSpendCapableProvider`) and the toggle at the top of Settings is on; a period
/// (or metric) with nothing to show uses a quiet empty state instead of hiding the card.
struct TotalSpendCard: View {
    var apiUsage: Bool = false
    var combined: Bool = false
    var showsPeriodPicker: Bool = true
    var providerIDs: Set<String>? = nil
    @Environment(LayoutStore.self) private var layout
    @Environment(WidgetDataStore.self) private var dataStore
    @Environment(\.colorScheme) private var colorScheme

    /// The selected period survives popover closes and relaunches, like the meter-style toggles.
    @AppStorage(TotalSpendSetting.periodKey) private var periodRawValue = TotalSpendPeriod.today.rawValue
    /// The selected metric (Cost / Cost/MTok / Tokens) survives the same way.
    @AppStorage(TotalSpendSetting.metricKey) private var metricRawValue = TotalSpendMetric.cost.rawValue
    @AppStorage(CustomTotalSpendRangeSetting.startKey) private var customStartTimestamp = 0.0
    @AppStorage(CustomTotalSpendRangeSetting.endKey) private var customEndTimestamp = 0.0
    @AppStorage(DensitySetting.key) private var density = DensitySetting.regular

    private var period: TotalSpendPeriod {
        TotalSpendPeriod(rawValue: periodRawValue) ?? .today
    }

    private var metric: TotalSpendMetric {
        TotalSpendMetric(rawValue: metricRawValue) ?? .cost
    }

    /// The spend-tile providers the card may aggregate — capability-based (see
    /// `LayoutStore.spendCapableProviders`), so a provider stays counted even when its own rows are
    /// hidden in Customize, and providers with merely similar-looking dollar rows never leak in.
    private var providers: [Provider] {
        layout.spendCapableProviders.filter { provider in
            (providerIDs?.contains(provider.id) ?? true)
                && (combined || APIUsageScope.contains(provider.id) == apiUsage)
        }
    }

    private var customRange: ClosedRange<Date>? {
        CustomTotalSpendRangeSetting.range(startTimestamp: customStartTimestamp, endTimestamp: customEndTimestamp)
    }

    private var total: TotalSpend {
        TotalSpendAggregator.total(
            for: period,
            providers: providers,
            snapshots: dataStore.snapshots,
            customRange: customRange
        )
    }

    private var projection: TotalSpendProjection {
        total.projection(for: metric)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: density.headerToCardSpacing) {
            header
            card
        }
    }

    // MARK: - Header

    /// Section header matching the provider headers' scale: title menu leading, the share control
    /// trailing where a provider header shows its mark.
    private var header: some View {
        HStack(spacing: 5) {
            metricMenu
            Image(systemName: "info.circle")
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .hoverTooltip(infoTooltip)
            Spacer(minLength: 8)
            shareButton
        }
        .padding(.leading, 4)
        .padding(.trailing, 4)
        .padding(.vertical, 2)
    }

    /// Title that is itself the metric switch — a plain pull-down with zero extra chrome.
    private var metricMenu: some View {
        Menu {
            ForEach(TotalSpendMetric.allCases) { option in
                Button {
                    metricRawValue = option.rawValue
                } label: {
                    if option == metric {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(combined ? "Total \(metric.title)" : apiUsage ? "API \(metric.title)" : "Local \(metric.title)")
                    .font(.system(size: density.headerPointSize, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Total Spend Metric")
        .accessibilityValue(metric.title)
    }

    /// Names the providers actually feeding the ring — the enabled spend-capable set — instead of a
    /// hardcoded list, so disabling a provider (or a new spend provider shipping) can't make the
    /// tooltip lie about what the total reflects.
    private var infoTooltip: String {
        let names = providers.map(\.displayName)
        let explanation = combined
            ? "Combined estimates + API usage; may overlap, not a bill. API uses UTC; 30-day API reports exclude today. Missing data is excluded."
            : apiUsage
            ? "API usage · UTC dates. 7 Days includes today; 30-day reports exclude today. Missing history is excluded, not zero."
            : "Local token-cost estimates — not subscription charges. API billing is shown separately."
        let missing = providers.filter { provider in !total.slices.contains { $0.provider.id == provider.id } }
            .map { "\($0.displayName): no usable data or zero usage for this period" }
        let excludingToday = providers.filter {
            TotalSpendAggregator.excludesToday(providerID: $0.id, period: period, customRange: customRange)
        }.map { "\($0.displayName): completed UTC days only; today is not included" }
        let partial = period == .custom && TotalSpendAggregator.customRangeIsPartial(customRange)
            ? ["Custom range starts before retained daily history (30 days plus today); earlier days are missing."]
            : []
        return ([explanation, "Only includes \(names.formatted(.list(type: .and)))."] + partial + excludingToday + missing)
            .joined(separator: "\n\n")
    }

    private var shareButton: some View {
        CopyFeedbackButton(accessibilityLabel: "Copy \(metric.title) Screenshot") {
            ShareCardRenderer.shareTotalSpend(
                total: total,
                metric: metric,
                appearance: colorScheme,
                layout: layout
            )
        }
    }

    // MARK: - Card

    private var card: some View {
        VStack(spacing: 12) {
            if showsPeriodPicker {
                periodPicker
            }
            if projection.isEmpty {
                emptyState
            } else {
                TotalSpendRingContent(projection: projection)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .cardSurface()
        .animation(Motion.spring, value: periodRawValue)
        .animation(Motion.spring, value: metricRawValue)
        .contextMenu {
            Button("Share Screenshot") {
                ShareCardRenderer.shareTotalSpend(
                    total: total,
                    metric: metric,
                    appearance: colorScheme,
                    layout: layout
                )
            }
        }
    }

    /// A capsule segmented switcher in the app's own design language (the footer's glass capsule
    /// controls), replacing the stock `.segmented` picker whose legacy rounded-rect chrome clashes
    /// with the Tahoe look. The selected segment is a Liquid Glass capsule (frosted material on
    /// macOS 15) that slides between segments via `matchedGeometryEffect`.
    private var periodPicker: some View {
        TotalSpendPeriodPicker()
    }

    /// A metric/period combination with nothing to show mirrors the spend tiles' "No data" rule —
    /// never a fabricated zero ring.
    private var emptyState: some View {
        Text(metric.emptyMessage)
            .font(.system(size: density.supportingPointSize))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
    }
}

/// Persistence and normalization for the calendar range. Timestamps are used instead of formatted
/// strings so `DatePicker` can round-trip without a formatter-dependent migration.
enum CustomTotalSpendRangeSetting {
    static let startKey = "openusage.totalSpend.customRange.start"
    static let endKey = "openusage.totalSpend.customRange.end"

    static func defaultRange(now: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date> {
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(from: calendar.dateComponents([.year, .month], from: end)) ?? end
        return start...end
    }

    static func range(startTimestamp: Double, endTimestamp: Double) -> ClosedRange<Date>? {
        guard startTimestamp > 0, endTimestamp > 0 else { return nil }
        let start = Date(timeIntervalSince1970: startTimestamp)
        let end = Date(timeIntervalSince1970: endTimestamp)
        guard start <= end else { return nil }
        return start...end
    }
}

/// Sticky total-spend period switcher. The calendar button is the custom-range segment: it opens
/// the picker and becomes selected only after the user applies a valid inclusive range.
struct TotalSpendPeriodPicker: View {
    @AppStorage(TotalSpendSetting.periodKey) private var periodRawValue = TotalSpendPeriod.today.rawValue
    @AppStorage(CustomTotalSpendRangeSetting.startKey) private var customStartTimestamp = 0.0
    @AppStorage(CustomTotalSpendRangeSetting.endKey) private var customEndTimestamp = 0.0
    @State private var showsCustomRangePicker = false
    @State private var draftStart = Date()
    @State private var draftEnd = Date()
    @Namespace private var selectionNamespace

    private var period: TotalSpendPeriod {
        TotalSpendPeriod(rawValue: periodRawValue) ?? .today
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach([TotalSpendPeriod.today, .last7, .last30, .monthToDate]) { option in
                periodButton(option)
            }
            customRangeButton
        }
        .padding(3)
        .background(.quinary, in: Capsule())
        .frame(maxWidth: .infinity)
        .animation(Motion.spring, value: periodRawValue)
    }

    private func periodButton(_ option: TotalSpendPeriod) -> some View {
        let selected = period == option
        return Button {
            periodRawValue = option.rawValue
        } label: {
            Text(option.shortLabel)
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .background { selectionBackground(when: selected) }
    }

    private var customRangeButton: some View {
        let selected = period == .custom
        return Button {
            let saved = CustomTotalSpendRangeSetting.range(
                startTimestamp: customStartTimestamp,
                endTimestamp: customEndTimestamp
            ) ?? CustomTotalSpendRangeSetting.defaultRange()
            // A saved range can age past the retained window; reopen it clamped to what exists.
            let earliest = TotalSpendAggregator.retainedHistoryStart()
            draftEnd = max(saved.upperBound, earliest)
            draftStart = min(max(saved.lowerBound, earliest), draftEnd)
            showsCustomRangePicker = true
        } label: {
            Image(systemName: "calendar")
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Custom Date Range")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .background { selectionBackground(when: selected) }
        .popover(isPresented: $showsCustomRangePicker, arrowEdge: .top) {
            customRangePopover
        }
    }

    @ViewBuilder
    private func selectionBackground(when selected: Bool) -> some View {
        if selected {
            Capsule()
                .fill(.background)
                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                .matchedGeometryEffect(id: "totalSpendPeriod", in: selectionNamespace)
        }
    }

    private var customRangePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Custom Date Range")
                .font(.headline)
            // Daily history is retained for today plus the previous 30 days; earlier dates would only
            // produce a silently partial total, so they aren't offered.
            DatePicker("From", selection: $draftStart,
                       in: TotalSpendAggregator.retainedHistoryStart()...draftEnd, displayedComponents: .date)
            DatePicker("To", selection: $draftEnd, in: draftStart...Date(), displayedComponents: .date)
            HStack {
                Spacer()
                Button("Cancel") { showsCustomRangePicker = false }
                Button("Apply") {
                    let calendar = Calendar.current
                    customStartTimestamp = calendar.startOfDay(for: draftStart).timeIntervalSince1970
                    customEndTimestamp = calendar.startOfDay(for: draftEnd).timeIntervalSince1970
                    periodRawValue = TotalSpendPeriod.custom.rawValue
                    showsCustomRangePicker = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 270)
    }
}

/// The ring + legend body, shared by the live card and the share-card export so the PNG can't drift
/// from what's on screen. Slices come ranked by the selected metric from `TotalSpend.projection`,
/// so the ring reads clockwise from 12 o'clock in the same order the legend reads top-down.
///
/// A period or metric switch **morphs** the arcs: each provider's slice slides and resizes to its
/// new share. Swift Charts' `SectorMark` can't do this — it matches sectors by array position when
/// animating, so any re-sort smears one provider's arc into another's color mid-morph (there is no
/// identity hook for sectors). The ring therefore draws its own sectors: one `RingSectorShape` per
/// provider, identity-keyed by provider ID, with the start/end angles as `animatableData`. SwiftUI
/// animates each provider's own arc, and the color can't swap because each arc view owns its
/// provider's color. The shape reproduces the SectorMark look — golden-ratio hole, hairline gaps,
/// rounded sector corners — so nothing changes visually at rest.
struct TotalSpendRingContent: View {
    let projection: TotalSpendProjection

    @AppStorage(DensitySetting.key) private var density = DensitySetting.regular

    private static let ringDiameter: CGFloat = 104

    var body: some View {
        HStack(spacing: 18) {
            ring
            legend
        }
        .frame(minWidth: 0, maxWidth: .infinity)
    }

    // MARK: - Ring

    /// Every slice is guaranteed at least this share of the circle, so a tiny provider next to a
    /// dominant one still shows a visible sliver instead of vanishing. Presentation-only — the
    /// legend and center keep the true amounts.
    private static let minimumSliceShare = 0.025

    private var ring: some View {
        ZStack {
            // Identity is the provider ID: a provider that exists in both states keeps its view,
            // so a switch animates that arc's angles. A provider entering or leaving fades in/out
            // (the default transition) while the survivors re-flow around it.
            ForEach(arcs) { arc in
                RingSectorShape(startFraction: arc.start, endFraction: arc.end)
                    .fill(TotalSpendPalette.color(for: arc.providerID))
            }
            centerLabel
        }
        .frame(width: Self.ringDiameter, height: Self.ringDiameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        let center = formatValue(projection.centerValue, style: .full)
        switch projection.metric {
        case .cost:
            return "Total cost \(center) across \(projection.slices.count) providers"
        case .tokens:
            return "Total tokens \(center) across \(projection.slices.count) providers"
        case .costPerMtok:
            return "Blended cost per megatoken \(center) across \(projection.slices.count) providers"
        }
    }

    private struct RingArc: Identifiable, Equatable {
        let providerID: String
        var start: Double
        var end: Double

        var id: String { providerID }
    }

    /// The ranked slices as cumulative ring fractions, with the minimum-sliver floor applied and the
    /// result renormalized so the ring always closes exactly.
    private var arcs: [RingArc] {
        let totalDisplay = projection.slices.reduce(0) { $0 + $1.displayAmount }
        guard totalDisplay > 0 else { return [] }
        let floored = projection.slices.map { max($0.displayAmount / totalDisplay, Self.minimumSliceShare) }
        let sum = floored.reduce(0, +)
        guard sum > 0 else { return [] }

        var cursor = 0.0
        return zip(projection.slices, floored).map { slice, share in
            let width = share / sum
            defer { cursor += width }
            return RingArc(providerID: slice.provider.id, start: cursor, end: cursor + width)
        }
    }

    /// Quiet two-line center — short primary on top, unit underneath — so Cost/MTok (and big token
    /// totals) never force a long one-liner into the hole. Legend and tooltip still carry the
    /// exact one-line forms.
    private var centerLabel: some View {
        let center = MetricFormatter.totalSpendRingCenter(projection.centerValue, metric: projection.metric)
        return VStack(spacing: 1) {
            Text(center.primary)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(center.unit)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .hoverTooltip(centerTooltip)
    }

    private var centerTooltip: String {
        let exact = formatValue(projection.centerValue, style: .full)
        if projection.isEstimated, projection.metric.usesDollarEstimateNote {
            return "\(exact) · \(WidgetData.localEstimateNote)"
        }
        return exact
    }

    // MARK: - Legend

    /// Rows in the ring's ranked order (largest first), so scanning the ring clockwise from
    /// 12 o'clock matches reading the legend top-down.
    private var legend: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(projection.slices) { slice in
                legendRow(slice)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func legendRow(_ slice: TotalSpendProjectedSlice) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(TotalSpendPalette.color(for: slice.provider.id))
                .frame(width: 8, height: 8)
            Text(slice.provider.displayName)
                .font(.system(size: density.supportingPointSize))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 8)
            // Tokens always abbreviate in the legend (12.4M), matching spend rows elsewhere —
            // `.full` would spill every digit. Cost modes keep cents via `.row` / `.full`.
            Text(formatValue(slice.displayAmount, style: legendValueStyle))
                .font(.system(size: density.supportingPointSize, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    /// Legend amounts: tokens always abbreviated; dollar modes keep exact cents like before.
    private var legendValueStyle: MetricFormatter.Style {
        switch projection.metric {
        case .tokens: .row
        case .cost, .costPerMtok: .full
        }
    }

    private func formatValue(_ value: Double, style: MetricFormatter.Style) -> String {
        switch projection.metric {
        case .cost:
            return MetricFormatter.number(value, kind: .dollars, style: style)
        case .tokens:
            return MetricFormatter.number(value, kind: .count, style: style)
        case .costPerMtok:
            return MetricFormatter.costPerMtok(value, style: style)
        }
    }
}

/// Stable per-provider brand tints for the Total Spend ring and legend — the one place the app maps
/// a provider to a color, so the chart, legend, and share card always agree. Colors are keyed by
/// provider ID only (never by rank or position), so a provider keeps its color across period
/// switches, re-sorts, and launches. Hexes come from the legacy edition's per-plugin `brandColor`
/// values; brands whose color is plain black (Cursor, Grok) get adaptive near-black/near-white
/// dynamic colors so they read on both appearances without both landing on the same gray.
enum TotalSpendPalette {
    private static let byProviderID: [String: Color] = [
        "claude": hex(0xDE7356),                             // Claude terracotta
        "codex": hex(0x10A37F),                              // OpenAI green (#10A37F)
        "cursor": dynamic(light: 0x13120A, dark: 0xF5F5F7),  // brand black (#13120A), flipped near-white in dark mode
        "grok": dynamic(light: 0x8E8E93, dark: 0x98989D),    // brand black, offset to gray next to Cursor
        "opencode": dynamic(light: 0x6E6E73, dark: 0xAEAEB2),  // OpenCode — grayscale brand, medium gray
        "openrouter": hex(0x6467F2),                         // OpenRouter indigo
        "antigravity": hex(0x4285F4),                        // Google blue
        "copilot": hex(0xA855F7),                            // Copilot purple
        "amp": hex(0xF34E3F),
        "factory": dynamic(light: 0x48484A, dark: 0xC7C7CC),
        "kimi": hex(0x0A66FF),
        "minimax": hex(0xF5433C),
        "zai": dynamic(light: 0x2D2D2D, dark: 0xD1D1D6)
    ]

    /// Deterministic backstop hues for a provider that ships without a palette entry — keyed off the
    /// provider ID (not rank), so the color holds steady across periods and launches.
    private static let fallback: [Color] = [
        hex(0x34C759), hex(0x5856D6), hex(0xFF2D55), hex(0xA2845E)
    ]

    static func color(for providerID: String) -> Color {
        if let brand = byProviderID[providerID] { return brand }
        let stableHash = providerID.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return fallback[stableHash % fallback.count]
    }

    private static func hex(_ value: UInt32) -> Color {
        Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// A light/dark-adaptive color, for brands whose mark is pure black — invisible on a dark card
    /// unless flipped.
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}
