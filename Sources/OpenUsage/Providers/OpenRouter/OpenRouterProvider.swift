import Foundation

enum OpenRouterProfile: Sendable {
    case personal
    case devNalar

    var providerID: String {
        switch self {
        case .personal: "openrouter"
        case .devNalar: "openrouter-dev-nalar"
        }
    }

    var displayName: String {
        switch self {
        case .personal: "OpenRouter"
        case .devNalar: "OpenRouter · Dev Nalar"
        }
    }

    var credentialProfile: OpenRouterCredentialProfile {
        switch self {
        case .personal: .personal
        case .devNalar: .devNalar
        }
    }
}

@MainActor
final class OpenRouterProvider: ProviderRuntime {
    let provider: Provider

    let authStore: OpenRouterAuthStore
    let usageClient: OpenRouterUsageClient
    let now: @Sendable () -> Date

    init(
        profile: OpenRouterProfile = .personal,
        authStore: OpenRouterAuthStore? = nil,
        usageClient: OpenRouterUsageClient = OpenRouterUsageClient(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.provider = Provider(
            id: profile.providerID,
            displayName: profile.displayName,
            icon: .providerMark("openrouter"),
            links: [
                ProviderLink(label: "Activity", url: "https://openrouter.ai/activity"),
                ProviderLink(label: "Credits", url: "https://openrouter.ai/settings/credits")
            ]
        )
        self.authStore = authStore ?? OpenRouterAuthStore(profile: profile.credentialProfile)
        self.usageClient = usageClient
        self.now = now
    }

    var widgetDescriptors: [WidgetDescriptor] {
        let id = provider.id
        let descriptors: [WidgetDescriptor] = [
            .boundedDollars(id: "\(id).credits", provider: provider, title: "Credits",
                            metricLabel: "Credits", limit: 100, limitNoun: "purchased")
                .exportingLimit("credits", unit: "usd"),
            .dollarBalance(id: "\(id).balance", provider: provider, title: "Balance",
                           metricLabel: "Balance", valueWord: "left")
                .exportingLimit("balance", kind: .balance, unit: "usd", source: .value(kind: .dollars)),
            .values(id: "\(id).today", provider: provider, title: "Today",
                    metricLabel: "Today", selection: .kind(.dollars), isUsagePeriod: true),
            .values(id: "\(id).week", provider: provider, title: "This Week",
                    metricLabel: "This Week", selection: .kind(.dollars), isUsagePeriod: true),
            .values(id: "\(id).month", provider: provider, title: "This Month",
                    metricLabel: "This Month", selection: .kind(.dollars), isUsagePeriod: true),
            .values(id: "\(id).yesterday", provider: provider, title: "Yesterday (UTC)",
                    metricLabel: "Yesterday (UTC)", selection: .all, isUsagePeriod: true),
            .values(id: "\(id).last30", provider: provider, title: "30 Completed Days (UTC)",
                    metricLabel: "30 Completed Days (UTC)", selection: .all, isUsagePeriod: true),
            .badge(id: "\(id).historyStatus", provider: provider, title: "Activity Access",
                   metricLabel: "Activity Access"),
            .boundedDollars(id: "\(id).keyLimit", provider: provider, title: "Key Limit",
                            metricLabel: "Key Limit", limit: 100, valueWord: "spent")
                .exportingLimit("keyLimit", unit: "usd")
        ]
        return descriptors.map { descriptor in
            guard ["\(id).yesterday", "\(id).last30"].contains(descriptor.id) else { return descriptor }
            return WidgetDescriptor(id: descriptor.id, providerID: descriptor.providerID,
                metricLabel: descriptor.metricLabel, sample: descriptor.sample, pinnable: descriptor.pinnable,
                isSpendTile: true, limitResources: descriptor.limitResources, historyResource: descriptor.historyResource)
        }
    }

    func hasLocalCredentials() async -> Bool {
        // Same source as `refresh()`: a stored or environment-exported API key.
        await loadOffMainActor { [authStore] in authStore.loadAPIKey() } != nil
    }

    func refresh() async -> ProviderSnapshot {
        guard let auth = await loadOffMainActor({ [authStore] in authStore.loadAPIKey() }) else {
            return ProviderSnapshot.error(provider: provider, error: OpenRouterAuthError.missingKey)
        }

        // Both endpoints are fetched independently and mapped from whatever succeeds. `/credits` carries
        // the balance and `/key` the tier + period spend; OpenRouter gates some endpoints to specific key
        // types, so one returning 403 must not blank out the data the other returned.
        let credits = await load { try await usageClient.fetchCredits(apiKey: auth.apiKey) }
        let key = await load { try await usageClient.fetchKey(apiKey: auth.apiKey) }

        var lines: [MetricLine] = []
        var plan: String?
        var usageHistory: ProviderUsageHistory?
        if case .success(let data) = credits {
            lines += OpenRouterUsageMapper.creditsLines(from: data)
        }
        if case .success(let data) = key {
            let mapped = OpenRouterUsageMapper.keyMetrics(from: data)
            plan = mapped.plan
            lines += mapped.lines
        }

        if !lines.isEmpty {
            let managementKey = await loadOffMainActor { [authStore] in authStore.loadManagementKey() }
            let primaryIsManagement: Bool
            if case .success(let data) = key {
                primaryIsManagement = data["is_management_key"] as? Bool == true
            } else {
                primaryIsManagement = false
            }
            if let activityKey = managementKey ?? (primaryIsManagement ? auth.apiKey : nil) {
                do {
                    let response = try await usageClient.fetchActivity(apiKey: activityKey)
                    guard (200..<300).contains(response.statusCode) else { throw OpenRouterUsageError.requestFailed(response.statusCode) }
                    let refreshedAt = now()
                    let activity = try OpenRouterActivityMapper.map(from: response.body, now: refreshedAt)
                    lines += activity.lines
                    var todayUSD: Double?
                    if case .success(let data) = key { todayUSD = ProviderParse.number(data["usage_daily"]) }
                    usageHistory = OpenRouterActivityMapper.addingToday(
                        activity.usageHistory, todayUSD: todayUSD, now: refreshedAt
                    )
                } catch {
                    AppLog.error(.auth, "OpenRouter activity history unavailable; balance/key metrics retained")
                    lines.append(.badge(label: "Activity Access", text: "History Unavailable", subtitle: error.localizedDescription))
                }
            } else {
                lines.append(.badge(label: "Activity Access", text: "Management Key Required",
                    subtitle: "Yesterday, 30-day history, models, tokens and requests need OPENROUTER_MANAGEMENT_KEY. Today/week/month show this API key only."))
            }
            return ProviderSnapshot.make(
                provider: provider,
                plan: plan,
                lines: lines,
                refreshedAt: now(),
                usageHistory: usageHistory
            )
        }

        // Nothing usable came back. Only call the key invalid when BOTH endpoints rejected it
        // (401/403) — OpenRouter gates some endpoints to specific key types, so a single 403 (e.g.
        // `/credits` forbidden) while `/key` succeeded means the key is valid but gated, not invalid.
        if credits.isAuthFailure && key.isAuthFailure {
            return ProviderSnapshot.error(provider: provider, error: OpenRouterAuthError.invalidKey)
        }
        let error = credits.failureError ?? key.failureError ?? OpenRouterUsageError.invalidResponse
        return ProviderSnapshot.error(provider: provider, error: error)
    }

    /// Run one endpoint call and classify the outcome: a parsed data object on 2xx, an auth failure on
    /// 401/403, or a typed failure for any other non-2xx, transport error, or unparsable body.
    private func load(_ call: () async throws -> HTTPResponse) async -> EndpointResult {
        do {
            let response = try await call()
            if response.statusCode == 401 || response.statusCode == 403 { return .authFailure }
            guard (200..<300).contains(response.statusCode) else {
                return .failed(.requestFailed(response.statusCode))
            }
            guard let data = OpenRouterUsageMapper.dataObject(response.body) else {
                return .failed(.invalidResponse)
            }
            return .success(data)
        } catch {
            return .failed(.connectionFailed)
        }
    }
}

extension OpenRouterProvider: APIKeyManaging {
    var apiKeyStatus: APIKeyStatus { authStore.keyStatus() }
    func currentAPIKey() -> String? { authStore.currentAPIKey() }
    func saveAPIKey(_ key: String) throws { try authStore.saveAPIKey(key) }
    func deleteAPIKey() throws { try authStore.deleteAPIKey() }
}

private enum EndpointResult {
    case success([String: Any])
    case authFailure
    case failed(OpenRouterUsageError)

    var isAuthFailure: Bool {
        if case .authFailure = self { return true }
        return false
    }

    var failureError: OpenRouterUsageError? {
        if case .failed(let error) = self { return error }
        return nil
    }
}
