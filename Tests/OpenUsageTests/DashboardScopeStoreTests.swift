import XCTest
@testable import OpenUsage

@MainActor
final class DashboardScopeStoreTests: XCTestCase {
    func testMigratesLegacyObservedOpenRouterToDevNalarOnce() {
        let suiteName = "DashboardScopeStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(["openrouter", "railway"], forKey: "openusage.dashboardScope.observedProviders.v1")

        let store = DashboardScopeStore(
            defaults: defaults,
            defaultObservedProviderIDs: ["openrouter-dev-nalar", "railway"]
        )

        XCTAssertEqual(store.scope(for: "openrouter"), .mine)
        XCTAssertEqual(store.scope(for: "openrouter-dev-nalar"), .observed)
        XCTAssertEqual(store.scope(for: "railway"), .observed)

        store.setScope(.observed, for: "openrouter")
        let restored = DashboardScopeStore(
            defaults: defaults,
            defaultObservedProviderIDs: ["openrouter-dev-nalar", "railway"]
        )
        XCTAssertEqual(restored.scope(for: "openrouter"), .observed, "migration must not overwrite later choices")
    }

    func testDefaultsToMineAndPersistsObservedAssignment() {
        let defaults = makeDefaults()
        let store = DashboardScopeStore(defaults: defaults)

        XCTAssertEqual(store.scope(for: "claude"), .mine)
        store.setScope(.observed, for: "claude")
        XCTAssertEqual(store.scope(for: "claude"), .observed)
        XCTAssertEqual(DashboardScopeStore(defaults: defaults).scope(for: "claude"), .observed)
    }

    func testMovingBackToMineAndResetClearObservedAssignments() {
        let defaults = makeDefaults()
        let store = DashboardScopeStore(defaults: defaults)

        store.setScope(.observed, for: "netra")
        store.setScope(.mine, for: "netra")
        XCTAssertEqual(DashboardScopeStore(defaults: defaults).scope(for: "netra"), .mine)

        store.setScope(.observed, for: "vercelgateway")
        defaults.set(DashboardScope.observed.rawValue, forKey: DashboardScopeStore.selectedScopeKey)
        store.resetToDefaults()
        XCTAssertEqual(store.scope(for: "vercelgateway"), .mine)
        XCTAssertNil(defaults.string(forKey: DashboardScopeStore.selectedScopeKey))
    }

    func testOverviewEmphasisHasScopeSpecificDefaultsAndPersists() {
        let defaults = makeDefaults()
        let store = DashboardScopeStore(defaults: defaults)

        XCTAssertEqual(store.overviewEmphasis(for: .mine), .limits)
        XCTAssertEqual(store.overviewEmphasis(for: .observed), .spend)

        store.setOverviewEmphasis(.spend, for: .mine)
        store.setOverviewEmphasis(.limits, for: .observed)

        let restored = DashboardScopeStore(defaults: defaults)
        XCTAssertEqual(restored.overviewEmphasis(for: .mine), .spend)
        XCTAssertEqual(restored.overviewEmphasis(for: .observed), .limits)
    }

    func testResetRestoresOverviewEmphasisDefaults() {
        let defaults = makeDefaults()
        let store = DashboardScopeStore(defaults: defaults)

        store.setOverviewEmphasis(.spend, for: .mine)
        store.setOverviewEmphasis(.limits, for: .observed)
        store.resetToDefaults()

        XCTAssertEqual(store.overviewEmphasis(for: .mine), .limits)
        XCTAssertEqual(store.overviewEmphasis(for: .observed), .spend)
        let restored = DashboardScopeStore(defaults: defaults)
        XCTAssertEqual(restored.overviewEmphasis(for: .mine), .limits)
        XCTAssertEqual(restored.overviewEmphasis(for: .observed), .spend)
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "DashboardScopeStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}
