import Foundation

/// One Anthropic Console organization, read through its Admin API key. The monthly credit has no
/// balance endpoint (spend limits are Enterprise-only), so the meter is a configured limit minus the
/// calendar month's reported cost.
@MainActor
final class AnthropicAPIProvider: APIKeyManaging {
    let provider: Provider
    let store: UserAPIKeyStore
    let client: AnthropicAdminReportClient
    let monthlyLimit: Double
    let credentialEnvironmentName: String

    init(providerID: String, displayName: String, environmentNames: [String], monthlyLimit: Double,
         client: AnthropicAdminReportClient = AnthropicAdminReportClient(),
         files: TextFileAccessing = LocalTextFileAccessor(),
         environment: EnvironmentReading = ProcessEnvironmentReader()) {
        provider = Provider(id: providerID, displayName: displayName, icon: .providerMark("claude"))
        store = UserAPIKeyStore(configPaths: ["~/.config/openusage/\(providerID).json"],
                                environmentNames: environmentNames, files: files, environment: environment,
                                makeError: { _ in CustomGatewayError.keyStorage })
        self.client = client
        self.monthlyLimit = monthlyLimit
        credentialEnvironmentName = environmentNames.first ?? "an Admin API key"
    }

    var widgetDescriptors: [WidgetDescriptor] {
        [
            .boundedDollars(id: "\(provider.id).credit", provider: provider, title: "Monthly Credit",
                            limit: monthlyLimit, limitNoun: "monthly credit", valueWord: "spent")
                .exportingLimit("credit", unit: "usd")
        ] + WidgetDescriptor.spendTiles(provider: provider).map {
            $0.exportingLimit($0.id.components(separatedBy: ".").last!, unit: "usd", source: .value(kind: .dollars))
        } + [
            .usageTrend(provider: provider),
            .values(id: "\(provider.id).input", provider: provider, title: "Input · 30 Days", selection: .kind(.count)),
            .values(id: "\(provider.id).output", provider: provider, title: "Output · 30 Days", selection: .kind(.count)),
            .values(id: "\(provider.id).cacheRead", provider: provider, title: "Cache Read · 30 Days", selection: .kind(.count)),
            .values(id: "\(provider.id).cacheWrite", provider: provider, title: "Cache Write · 30 Days", selection: .kind(.count))
        ]
    }

    var apiKeyStatus: APIKeyStatus { store.keyStatus() }
    func currentAPIKey() -> String? { store.loadKey() }
    func saveAPIKey(_ key: String) throws { try store.saveKey(key) }
    func deleteAPIKey() throws { try store.deleteKey() }
    func hasLocalCredentials() async -> Bool {
        await loadOffMainActor { [store] in store.loadKey() } != nil
    }

    func refresh() async -> ProviderSnapshot {
        guard let key = await loadOffMainActor({ [store] in store.loadKey() }) else {
            return .error(provider: provider, message: "Set \(credentialEnvironmentName) or add an Admin API key in Settings.")
        }
        do {
            let now = Date()
            let report = try await client.fetch(adminKey: key, now: now)
            return .make(provider: provider, plan: "API Credit", lines: report.lines(now: now, monthlyLimit: monthlyLimit),
                         refreshedAt: now, usageHistory: report.history)
        } catch {
            AppLog.warn(LogTag.plugin(provider.id), "Anthropic admin report failed: \(error.localizedDescription)")
            return .error(provider: provider, error: error)
        }
    }
}
