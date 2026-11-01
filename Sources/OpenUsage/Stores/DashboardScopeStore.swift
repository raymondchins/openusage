import Foundation
import Observation

/// Separates personal usage from accounts and gateways that are only being monitored for work.
/// Provider snapshots and credentials stay owned by their existing runtimes; this store owns only
/// the dashboard assignment, so moving a card never copies or exposes credential material.
enum DashboardScope: String, CaseIterable, Identifiable, Sendable {
    case mine
    case observed

    var id: Self { self }

    var label: String {
        switch self {
        case .mine: "Mine"
        case .observed: "Observed"
        }
    }
}

/// Controls which kind of provider metric is prioritized in a scope's compact overview.
/// This is intentionally scope-level rather than provider-level: Mine is primarily a quota
/// dashboard, while Observed is primarily a cost-monitoring dashboard.
enum DashboardOverviewEmphasis: String, CaseIterable, Identifiable, Sendable {
    case limits
    case spend

    var id: Self { self }

    var label: String {
        switch self {
        case .limits: "Limits"
        case .spend: "Spend"
        }
    }
}

@MainActor
@Observable
final class DashboardScopeStore {
    static let selectedScopeKey = "openusage.dashboardScope.selected.v1"
    private static let observedProviderIDsKey = "openusage.dashboardScope.observedProviders.v1"
    private static let mineOverviewEmphasisKey = "openusage.dashboardScope.mineOverviewEmphasis.v1"
    private static let observedOverviewEmphasisKey = "openusage.dashboardScope.observedOverviewEmphasis.v1"
    private static let openRouterAccountSplitMigrationKey = "openusage.dashboardScope.openRouterAccountSplit.v1"
    private static let deepSeekDevNalarMigrationKey = "openusage.dashboardScope.deepSeekDevNalar.v1"

    private(set) var observedProviderIDs: Set<String>
    private(set) var overviewEmphasisByScope: [DashboardScope: DashboardOverviewEmphasis]
    private let defaults: UserDefaults
    private let defaultObservedProviderIDs: Set<String>

    init(defaults: UserDefaults = .standard, defaultObservedProviderIDs: Set<String> = []) {
        self.defaults = defaults
        self.defaultObservedProviderIDs = defaultObservedProviderIDs
        var observedProviderIDs = Set(
            defaults.stringArray(forKey: Self.observedProviderIDsKey) ?? Array(defaultObservedProviderIDs)
        )
        // The single pre-split OpenRouter runtime was the Dev Nalar account. Move that persisted
        // assignment to the new observed runtime once, leaving the personal runtime in Mine.
        if !defaults.bool(forKey: Self.openRouterAccountSplitMigrationKey) {
            let hadLegacyObservedRuntime = observedProviderIDs.remove("openrouter") != nil
            if hadLegacyObservedRuntime {
                observedProviderIDs.insert("openrouter-dev-nalar")
                defaults.set(observedProviderIDs.sorted(), forKey: Self.observedProviderIDsKey)
            }
            if hadLegacyObservedRuntime || defaultObservedProviderIDs.contains("openrouter-dev-nalar") {
                defaults.set(true, forKey: Self.openRouterAccountSplitMigrationKey)
            }
        }
        // DeepSeek Dev Nalar arrived after observed lists were already saved; place it once.
        if !defaults.bool(forKey: Self.deepSeekDevNalarMigrationKey),
           defaultObservedProviderIDs.contains("deepseek-dev-nalar") {
            if defaults.stringArray(forKey: Self.observedProviderIDsKey) != nil,
               observedProviderIDs.insert("deepseek-dev-nalar").inserted {
                defaults.set(observedProviderIDs.sorted(), forKey: Self.observedProviderIDsKey)
            }
            defaults.set(true, forKey: Self.deepSeekDevNalarMigrationKey)
        }
        self.observedProviderIDs = observedProviderIDs
        self.overviewEmphasisByScope = [
            .mine: Self.persistedEmphasis(
                in: defaults,
                key: Self.mineOverviewEmphasisKey,
                fallback: .limits
            ),
            .observed: Self.persistedEmphasis(
                in: defaults,
                key: Self.observedOverviewEmphasisKey,
                fallback: .spend
            ),
        ]
    }

    func scope(for providerID: String) -> DashboardScope {
        observedProviderIDs.contains(providerID) ? .observed : .mine
    }

    func setScope(_ scope: DashboardScope, for providerID: String) {
        let before = observedProviderIDs
        switch scope {
        case .mine:
            observedProviderIDs.remove(providerID)
        case .observed:
            observedProviderIDs.insert(providerID)
        }
        guard before != observedProviderIDs else { return }
        defaults.set(observedProviderIDs.sorted(), forKey: Self.observedProviderIDsKey)
    }

    func overviewEmphasis(for scope: DashboardScope) -> DashboardOverviewEmphasis {
        overviewEmphasisByScope[scope] ?? Self.defaultOverviewEmphasis(for: scope)
    }

    func setOverviewEmphasis(_ emphasis: DashboardOverviewEmphasis, for scope: DashboardScope) {
        guard overviewEmphasisByScope[scope] != emphasis else { return }
        overviewEmphasisByScope[scope] = emphasis
        defaults.set(emphasis.rawValue, forKey: Self.overviewEmphasisKey(for: scope))
    }

    func resetToDefaults() {
        observedProviderIDs = defaultObservedProviderIDs
        if defaultObservedProviderIDs.isEmpty {
            defaults.removeObject(forKey: Self.observedProviderIDsKey)
        } else {
            defaults.set(defaultObservedProviderIDs.sorted(), forKey: Self.observedProviderIDsKey)
        }
        defaults.removeObject(forKey: Self.selectedScopeKey)
        defaults.removeObject(forKey: Self.mineOverviewEmphasisKey)
        defaults.removeObject(forKey: Self.observedOverviewEmphasisKey)
        overviewEmphasisByScope = [
            .mine: Self.defaultOverviewEmphasis(for: .mine),
            .observed: Self.defaultOverviewEmphasis(for: .observed),
        ]
    }

    private static func defaultOverviewEmphasis(for scope: DashboardScope) -> DashboardOverviewEmphasis {
        switch scope {
        case .mine: .limits
        case .observed: .spend
        }
    }

    private static func overviewEmphasisKey(for scope: DashboardScope) -> String {
        switch scope {
        case .mine: mineOverviewEmphasisKey
        case .observed: observedOverviewEmphasisKey
        }
    }

    private static func persistedEmphasis(
        in defaults: UserDefaults,
        key: String,
        fallback: DashboardOverviewEmphasis
    ) -> DashboardOverviewEmphasis {
        guard let rawValue = defaults.string(forKey: key),
              let emphasis = DashboardOverviewEmphasis(rawValue: rawValue) else { return fallback }
        return emphasis
    }
}
