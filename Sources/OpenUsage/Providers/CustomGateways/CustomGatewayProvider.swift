import Foundation

enum CustomGateway: String, Sendable {
    case deepseek, kenari, netra, vercelGateway = "vercelgateway"

    var name: String {
        switch self {
        case .deepseek: "DeepSeek"
        case .kenari: "Kenari"
        case .netra: "Netra Runtime"
        case .vercelGateway: "Vercel AI Gateway"
        }
    }
    var environmentName: String {
        switch self {
        case .deepseek: "DEEPSEEK_API_KEY"
        case .kenari: "KENARI_API_KEY"
        case .netra: "NETRARUNTIME_API_KEY"
        case .vercelGateway: "AI_GATEWAY_API_KEY"
        }
    }
    var endpoint: String {
        switch self {
        case .deepseek: "https://api.deepseek.com/user/balance"
        case .kenari: "https://kenari.id/mcp"
        case .netra: "https://api.netraruntime.com/mcp"
        case .vercelGateway: "https://ai-gateway.vercel.sh/v1/credits"
        }
    }
}

/// Local API-key configuration uses the same store and precedence as OpenRouter.
struct CustomGatewayAuthStore: Sendable {
    let store: UserAPIKeyStore
    init(_ gateway: CustomGateway, credentialID: String? = nil, environmentNames: [String]? = nil,
         files: TextFileAccessing = LocalTextFileAccessor(),
         environment: EnvironmentReading = ProcessEnvironmentReader()) {
        store = UserAPIKeyStore(configPaths: ["~/.config/openusage/\(credentialID ?? gateway.rawValue).json"],
                               environmentNames: environmentNames ?? [gateway.environmentName], files: files,
                               environment: environment, makeError: { _ in CustomGatewayError.keyStorage })
    }
}

@MainActor
final class CustomGatewayProvider: APIKeyManaging {
    let gateway: CustomGateway
    let provider: Provider
    let authStore: CustomGatewayAuthStore
    let client: CustomGatewayUsageClient
    let reportDefaults: UserDefaults
    let credentialEnvironmentName: String
    /// Netra only: false reads the wallet balance alone, skipping the per-request ledger (too large to
    /// page through on every refresh for high-volume keys).
    let tracksUsageHistory: Bool

    init(_ gateway: CustomGateway, authStore: CustomGatewayAuthStore? = nil,
         client: CustomGatewayUsageClient = CustomGatewayUsageClient(), defaults: UserDefaults = .standard,
         providerID: String? = nil, displayName: String? = nil, environmentNames: [String]? = nil,
         tracksUsageHistory: Bool = true) {
        self.gateway = gateway
        self.tracksUsageHistory = tracksUsageHistory
        let resolvedID = providerID ?? gateway.rawValue
        self.provider = Provider(id: resolvedID, displayName: displayName ?? gateway.name,
                                 icon: .providerMark(gateway.rawValue))
        self.authStore = authStore ?? CustomGatewayAuthStore(
            gateway, credentialID: resolvedID, environmentNames: environmentNames
        )
        self.client = client
        self.reportDefaults = defaults
        self.credentialEnvironmentName = environmentNames?.first ?? gateway.environmentName
    }

    var widgetDescriptors: [WidgetDescriptor] {
        switch gateway {
        case .vercelGateway:
            [
                .boundedDollars(id: "vercelgateway.credits", provider: provider, title: "Credits",
                                limit: 1, limitNoun: "total credits")
                    .exportingLimit("credits", unit: "usd"),
                .dollarBalance(id: "vercelgateway.balance", provider: provider, title: "Balance", valueWord: "left")
                    .exportingLimit("balance", kind: .balance, unit: "usd", source: .value(kind: .dollars)),
                .values(id: "vercelgateway.used", provider: provider, title: "Total Used")
                    .exportingLimit("used", unit: "usd", source: .value(kind: .dollars)),
                .values(id: "vercelgateway.requests", provider: provider, title: "30-Day Requests"),
                .values(id: "vercelgateway.input", provider: provider, title: "Input Tokens"),
                .values(id: "vercelgateway.output", provider: provider, title: "Output Tokens"),
                .values(id: "vercelgateway.cached", provider: provider, title: "Cached Input Tokens"),
                .values(id: "vercelgateway.cachewrite", provider: provider, title: "Cache Write Tokens"),
                .badge(id: "vercelgateway.period", provider: provider, title: "Report Period"),
                .badge(id: "vercelgateway.reportStatus", provider: provider, title: "Usage Report")
            ] + WidgetDescriptor.spendTiles(provider: provider).filter { $0.id.hasSuffix(".last30") }.map {
                $0.exportingLimit("last30", unit: "usd", source: .value(kind: .dollars))
            }
        case .netra:
            [
                .dollarBalance(id: "\(provider.id).balance", provider: provider, title: "Organization Balance", metricLabel: "Balance", valueWord: "left")
                    .exportingLimit("balance", kind: .balance, unit: "usd", source: .value(kind: .dollars))
            ] + (tracksUsageHistory ? NetraUsageWidgets.descriptors(provider: provider) : [])
        case .deepseek:
            // DeepSeek's API exposes only the account balance — no usage history or spend limit.
            [
                .dollarBalance(id: "\(provider.id).balance", provider: provider, title: "Balance", valueWord: "left"),
                .values(id: "\(provider.id).toppedUp", provider: provider, title: "Topped Up Balance"),
                .values(id: "\(provider.id).granted", provider: provider, title: "Granted Balance")
            ]
        case .kenari:
            [
                .values(id: "kenari.balance", provider: provider, title: "Balance", selection: .kind(.count))
                    .exportingLimit("balance", kind: .balance, unit: "idr", source: .value(kind: .count)),
                .boundedCount(id: "kenari.weekly", provider: provider, title: "Weekly", limit: 1, suffix: "IDR")
                    .exportingLimit("weekly", unit: "idr"),
                .boundedCount(id: "kenari.monthly", provider: provider, title: "30 Days", limit: 1, suffix: "IDR")
                    .exportingLimit("monthly", unit: "idr")
            ]
        }
    }

    var apiKeyStatus: APIKeyStatus { authStore.store.keyStatus() }
    func currentAPIKey() -> String? { authStore.store.loadKey() }
    func saveAPIKey(_ key: String) throws { try authStore.store.saveKey(key) }
    func deleteAPIKey() throws { try authStore.store.deleteKey() }
    func hasLocalCredentials() async -> Bool {
        await loadOffMainActor { [authStore] in authStore.store.loadKey() } != nil
    }

    func refresh() async -> ProviderSnapshot {
        guard let key = await loadOffMainActor({ [authStore] in authStore.store.loadKey() }) else {
            return .error(provider: provider, message: "Set \(credentialEnvironmentName) or add an API key in Settings.")
        }
        do {
            let mapped: (plan: String?, lines: [MetricLine])
            switch gateway {
            case .vercelGateway:
                var lines = try CustomGatewayUsageMapper.vercel(await client.fetch(gateway, apiKey: key))
                if reportDefaults.bool(forKey: "openusage.vercelPaidReportsEnabled") {
                    do {
                        let report = try await VercelReport.shared.read(apiKey: key, http: client.http)
                        if let body = report.body {
                            lines += try VercelReport.lines(body: body, start: report.start, end: report.end)
                        }
                    } catch {
                        return .make(provider: provider, plan: nil, lines: lines + [
                            .badge(label: "Usage Report", text: "Unavailable — daily query cap retained")
                        ], refreshedAt: Date(), warning: "Balance loaded; paid report unavailable. No automatic paid retry within 24h.")
                    }
                } else {
                    lines.append(.badge(label: "Usage Report", text: "Paid Reporting Disabled"))
                }
                mapped = (nil, lines)
            case .netra:
                let now = Date()
                var lines: [MetricLine] = []
                var warnings: [String] = []
                var balanceError: Error?
                do {
                    lines += try CustomGatewayUsageMapper.netraBalance(
                        await client.fetch(.netra, apiKey: key, tool: "netra_get_balance")
                    )
                } catch {
                    balanceError = error
                    AppLog.warn(LogTag.plugin(provider.id), "Netra balance unavailable: \(error.localizedDescription)")
                    warnings.append("Balance unavailable.")
                }
                guard tracksUsageHistory else {
                    if let balanceError { throw balanceError }
                    return .make(provider: provider, plan: "Shared Wallet", lines: lines, refreshedAt: now)
                }
                do {
                    let details = try await NetraUsageDetailsClient(http: client.http).fetch(apiKey: key, now: now)
                    lines += details.lines(now: now)
                    return .make(provider: provider, plan: "Shared Wallet", lines: lines,
                                 refreshedAt: now, usageHistory: details.history,
                                 warning: warnings.isEmpty ? nil : warnings.joined(separator: " "))
                } catch {
                    AppLog.warn(LogTag.plugin(provider.id), "Netra usage history unavailable: \(error.localizedDescription)")
                    guard !lines.isEmpty else { throw balanceError ?? error }
                    warnings.append("Usage history unavailable.")
                    return .make(provider: provider, plan: "Shared Wallet", lines: lines,
                                 refreshedAt: now, warning: warnings.joined(separator: " "))
                }
            case .deepseek:
                let balance = try CustomGatewayUsageMapper.deepseek(await client.fetch(gateway, apiKey: key))
                return .make(provider: provider, plan: "API Balance", lines: balance.lines, refreshedAt: Date(),
                             warning: balance.isAvailable ? nil : "DeepSeek reports the balance is too low for API calls.")
            case .kenari:
                let balance = try await client.fetch(gateway, apiKey: key, tool: "kenari_balance")
                // Preserve valid PAYG balance even when a plan/quota request is unavailable.
                let lines = try CustomGatewayUsageMapper.kenariBalance(balance)
                do {
                    let quota = try await client.fetch(gateway, apiKey: key, tool: "kenari_quota")
                    let parsed = try CustomGatewayUsageMapper.kenariQuota(quota)
                    mapped = (parsed.plan, lines + parsed.lines)
                } catch {
                    return .make(provider: provider, plan: nil, lines: lines, refreshedAt: Date(),
                                 warning: "Balance loaded; plan quota unavailable.")
                }
            }
            return .make(provider: provider, plan: mapped.plan, lines: mapped.lines, refreshedAt: Date())
        } catch {
            return .error(provider: provider, error: error)
        }
    }
}

enum CustomGatewayError: Error, LocalizedError {
    case keyStorage, invalidResponse, requestFailed(Int), toolFailed
    var errorDescription: String? {
        switch self {
        case .keyStorage: "Couldn't access the saved API key."
        case .invalidResponse: "Usage response format changed or data is incomplete."
        case .requestFailed(let status): "Usage request failed (HTTP \(status)). Check the API key and account."
        case .toolFailed: "Provider couldn't read account usage. Check account-key permissions."
        }
    }
}
