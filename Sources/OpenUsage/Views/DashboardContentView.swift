import SwiftUI

/// The dashboard-only scrolling content. Screen switching, panel sizing, fixed bars, keyboard handling,
/// and close/reset behavior stay with `DashboardView`.
struct DashboardContentView: View {
    let container: AppContainer
    let layout: LayoutStore
    let updater: UpdaterController
    let reorderSpaceName: String
    let horizontalPadding: CGFloat
    let bottomGap: CGFloat

    @Binding var reorderLift: ReorderLift?
    @Binding var scrollPosition: ScrollPosition

    @AppStorage(DensitySetting.key) private var density = DensitySetting.regular
    @AppStorage(TotalSpendSetting.key) private var showTotalSpend = true
    @State private var showsDetail = false
    /// Set by an Overview card tap and consumed only after the Detail list has mounted its scroll
    /// targets. Keeping this pending across the Overview -> Detail view replacement avoids asking
    /// `ScrollPosition` to resolve an id that is not in the hierarchy yet.
    @State private var pendingDetailProviderID: String?
    /// Measured height of the sticky picker bar, folded into the auto-fit content height.
    @State private var headerHeight: CGFloat = 0
    @AppStorage(TotalSpendSetting.periodKey) private var periodRawValue = TotalSpendPeriod.today.rawValue
    @AppStorage(CustomTotalSpendRangeSetting.startKey) private var customStartTimestamp = 0.0
    @AppStorage(CustomTotalSpendRangeSetting.endKey) private var customEndTimestamp = 0.0
    @AppStorage(DashboardScopeStore.selectedScopeKey) private var scopeRawValue = DashboardScope.mine.rawValue

    private var scope: DashboardScope {
        DashboardScope(rawValue: scopeRawValue) ?? .mine
    }

    private var period: TotalSpendPeriod {
        TotalSpendPeriod(rawValue: periodRawValue) ?? .today
    }

    private var scopedProviderIDs: Set<String> {
        Set(container.registry.providers.compactMap { provider in
            guard container.enablement.isEnabled(provider.id),
                  container.dashboardScopes.scope(for: provider.id) == scope else { return nil }
            return provider.id
        })
    }

    private var scopedDisplayGroups: [ProviderGroup] {
        layout.displayGroups.filter { scopedProviderIDs.contains($0.provider.id) }
    }

    private var hasScopedSpendProvider: Bool {
        layout.spendCapableProviders.contains { scopedProviderIDs.contains($0.id) }
    }

    var body: some View {
        // An eager VStack, not a LazyVStack: `PopoverScrollView` measures the content's intrinsic
        // height to auto-fit the panel, and a lazy stack's estimated height shifts as rows realize
        // mid-scroll — each shift resized the panel and made scrolling stutter.
        PopoverScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // A pending update found by a scheduled Sparkle check tops everything — it's the
                // reminder the buried Sparkle window can't deliver for a dockless app.
                if let updateVersion = updater.availableUpdateVersion {
                    UpdateBannerCard(version: updateVersion)
                        .padding(.bottom, density.sectionSpacing)
                        .transition(.scale(scale: 0.95).combined(with: .opacity))
                }
                // The one-time first-run hint sits above the provider sections (and above the
                // empty-state line, which a fresh install can hit while nothing has data yet).
                if container.onboarding.isCustomizeHintPending {
                    CustomizeHintCard()
                        .padding(.bottom, density.sectionSpacing)
                        .transition(.scale(scale: 0.95).combined(with: .opacity))
                }
                widgetContent
            }
            .animation(Motion.spring, value: container.onboarding.isCustomizeHintPending)
            .animation(Motion.spring, value: container.onboarding.isNewVersionNoticeDismissed)
            .animation(Motion.spring, value: updater.availableUpdateVersion)
            // Keep intrinsic widths (long provider labels/notes) inside the native panel.
            .frame(width: DashboardView.popoverWidth - horizontalPadding * 2, alignment: .leading)
            .padding(.horizontal, horizontalPadding)
            .padding(.bottom, bottomGap)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The scope/period pickers stay sticky as a bar pinned outside the scroll content. The panel
        // auto-fit only sees the scroll content's height, so the bar's measured height is added back.
        .pinnedTopBar(spacing: 0) { stickyHeader }
        .transformPreference(ScrollContentHeightKey.self) { height in
            if height > 0 { height += headerHeight }
        }
        .scrollPosition($scrollPosition)
        .onAppear { if periodRawValue == TotalSpendPeriod.yesterday.rawValue { periodRawValue = TotalSpendPeriod.today.rawValue } }
        .onChange(of: scopeRawValue) {
            showsDetail = false
            pendingDetailProviderID = nil
            scrollPosition.scrollTo(edge: .top)
        }
    }

    private var stickyHeader: some View {
        VStack(spacing: 8) {
            DashboardPillPicker(
                options: DashboardScope.allCases,
                selection: Binding(
                    get: { scope },
                    set: { scopeRawValue = $0.rawValue }
                ),
                label: \DashboardScope.label
            )
            if showTotalSpend, hasScopedSpendProvider {
                TotalSpendPeriodPicker()
            }
        }
        .padding(.top, density.contentTopPadding)
        .padding(.bottom, 8)
        .padding(.horizontal, horizontalPadding)
        .frame(maxWidth: .infinity)
        .background(.background)
        .onGeometryChange(for: CGFloat.self) { proxy in proxy.size.height } action: { height in
            headerHeight = height
        }
    }

    @ViewBuilder
    private var widgetContent: some View {
        // The cross-provider Total Spend ring stays visible whenever the user allows it and an enabled
        // provider can track spend, even before fresh data arrives or when every metric row is hidden.
        if showTotalSpend, hasScopedSpendProvider {
            DashboardCostSection(providerIDs: scopedProviderIDs).padding(.bottom, density.sectionSpacing)
        }
        if scopedDisplayGroups.isEmpty {
            if scope == .observed {
                Text("Assign office providers to Observed in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .padding(.horizontal, 16)
            } else {
                EmptyDashboardView {
                    withAnimation(Motion.modeSwitch) { layout.screen = .customize }
                }
            }
        } else {
            DashboardPillPicker(options: [false, true], selection: $showsDetail) {
                $0 ? "Detail" : "Overview"
            }
            .padding(.bottom, 10)
            if showsDetail {
                WidgetGroupedListView(
                    reorderSpaceName: reorderSpaceName,
                    reorderLift: $reorderLift,
                    providerIDs: scopedProviderIDs
                )
                .task(id: pendingDetailProviderID) {
                    guard let providerID = pendingDetailProviderID else { return }
                    // The task starts after Detail mounts; yield once more so the lazy stack has
                    // published its `.scrollTargetLayout()` ids before resolving the destination.
                    await Task.yield()
                    guard !Task.isCancelled,
                          showsDetail,
                          pendingDetailProviderID == providerID
                    else { return }
                    scrollPosition.scrollTo(id: "provider-detail-\(providerID)", anchor: .top)
                    pendingDetailProviderID = nil
                }
            } else {
                DashboardOverviewView(
                    reorderSpaceName: reorderSpaceName,
                    reorderLift: $reorderLift,
                    providerIDs: scopedProviderIDs,
                    emphasis: container.dashboardScopes.overviewEmphasis(for: scope),
                    period: period,
                    customRange: CustomTotalSpendRangeSetting.range(
                        startTimestamp: customStartTimestamp,
                        endTimestamp: customEndTimestamp
                    )
                ) { providerID in
                    pendingDetailProviderID = providerID
                    showsDetail = true
                }
            }
        }
    }

}
