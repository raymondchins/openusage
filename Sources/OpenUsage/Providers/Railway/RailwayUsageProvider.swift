import Foundation

enum RailwayUsageError: Error, LocalizedError {
    case keyStorage
    case invalidResponse
    case requestFailed(Int)
    case noWorkspace

    var errorDescription: String? {
        switch self {
        case .keyStorage: "Couldn't access the saved Railway API token."
        case .invalidResponse: "Railway usage response was incomplete or changed format."
        case .requestFailed(let status): "Railway usage request failed (HTTP \(status))."
        case .noWorkspace: "Railway API token has no accessible workspace."
        }
    }
}

struct RailwayUsageSnapshot: Sendable {
    var plans: [String]
    var measurements: [String: Double]
    var agentUsedDollars: Double
    var agentLimitDollars: Double?
    var resetAt: Date?
    var dailyMeasurements: [RailwayDailyUsage] = []
    /// Railway's own `customer.currentUsage` for the current billing cycle (not the calendar month),
    /// summed across workspaces. `nil` when any workspace's billing read failed.
    var billingCycleUsageDollars: Double? = nil
}

struct RailwayDailyUsage: Sendable {
    var date: String
    var measurements: [String: Double]
}

struct RailwayUsageClient: Sendable {
    private static let endpoint = URL(string: "https://backboard.railway.com/graphql/v2")!

    var http: any HTTPClient = URLSessionHTTPClient()
    var now: @Sendable () -> Date = Date.init

    func fetch(apiToken: String) async throws -> RailwayUsageSnapshot {
        let context = try await request(
            query: "query { apiToken { workspaces { id } } }",
            variables: [:],
            apiToken: apiToken
        )
        guard let workspaceObjects = ((context["apiToken"] as? [String: Any])?["workspaces"] as? [[String: Any]]),
              !workspaceObjects.isEmpty else {
            throw RailwayUsageError.noWorkspace
        }

        let workspaceIDs = workspaceObjects.compactMap { $0["id"] as? String }
        guard workspaceIDs.count == workspaceObjects.count else { throw RailwayUsageError.invalidResponse }

        let current = now()
        let start = Self.monthStart(for: current)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        var plans: [String] = []
        var totals: [String: Double] = [:]
        var agentUsed = 0.0
        var agentLimit = 0.0
        var hasAgentLimit = false
        var resetDates: [Date] = []
        var dailyTotals: [String: [String: Double]] = [:]
        var billingUsage: Double? = 0
        var billingEnds: [Date] = []

        for workspaceID in workspaceIDs {
            let data = try await request(
                query: Self.usageQuery,
                variables: [
                    "workspaceId": workspaceID,
                    "start": formatter.string(from: start),
                    "end": formatter.string(from: current),
                    "measurements": Self.measurements
                ],
                apiToken: apiToken
            )

            guard let workspace = data["workspace"] as? [String: Any],
                  let plan = workspace["plan"] as? String,
                  let usage = data["workspaceUsageTotals"] as? [[String: Any]] else {
                throw RailwayUsageError.invalidResponse
            }
            plans.append(plan)
            for row in usage {
                guard let measurement = row["measurement"] as? String,
                      let value = row["value"] as? Double,
                      value.isFinite, value >= 0 else { continue }
                totals[measurement, default: 0] += value
            }

            if let agent = data["agentUsage"] as? [String: Any] {
                if let cents = agent["totalUsedCents"] as? Int { agentUsed += Double(cents) / 100 }
                if let cents = agent["hardLimitCents"] as? Int, cents > 0 {
                    agentLimit += Double(cents) / 100
                    hasAgentLimit = true
                }
                if let text = agent["billingPeriodEnd"] as? String,
                   let date = OpenUsageISO8601.date(from: text) {
                    resetDates.append(date)
                }
            }

            // The included credit applies per billing cycle (e.g. the 27th to the 27th), not per
            // calendar month. Railway reports that cycle's usage directly; read it separately so a
            // token without billing access keeps the calendar-month estimate instead of failing.
            do {
                let billing = try await request(
                    query: Self.billingQuery, variables: ["workspaceId": workspaceID], apiToken: apiToken
                )
                guard let customer = (billing["workspace"] as? [String: Any])?["customer"] as? [String: Any],
                      let usage = ProviderParse.number(customer["currentUsage"]), usage.isFinite, usage >= 0 else {
                    throw RailwayUsageError.invalidResponse
                }
                billingUsage = billingUsage.map { $0 + usage }
                if let end = (customer["billingPeriod"] as? [String: Any])?["end"] as? String,
                   let date = OpenUsageISO8601.date(from: end) {
                    billingEnds.append(date)
                }
            } catch {
                billingUsage = nil
                AppLog.error(LogTag.plugin("railway"), "billing-cycle usage unavailable: \(error.localizedDescription)")
            }

            // Railway limits concurrent usage resolvers per token/workspace. GraphQL aliases execute
            // concurrently, and another app refresh can still occupy slots after its HTTP response,
            // so keep substantial headroom below the documented 16-query client ceiling.
            for batch in Self.dailyRanges(through: current).chunked(maxCount: 4) {
                let dailyData = try await request(
                    query: Self.dailyUsageQuery(for: batch),
                    variables: Self.dailyUsageVariables(
                        workspaceID: workspaceID,
                        measurements: Self.measurements,
                        ranges: batch,
                        formatter: formatter
                    ),
                    apiToken: apiToken
                )
                for range in batch {
                    guard let rows = dailyData[range.alias] as? [[String: Any]] else {
                        throw RailwayUsageError.invalidResponse
                    }
                    for row in rows {
                        guard let measurement = row["measurement"] as? String,
                              let value = row["value"] as? Double,
                              value.isFinite, value >= 0 else { continue }
                        dailyTotals[range.dayKey, default: [:]][measurement, default: 0] += value
                    }
                }
            }
        }

        return RailwayUsageSnapshot(
            plans: plans,
            measurements: totals,
            agentUsedDollars: agentUsed,
            agentLimitDollars: hasAgentLimit ? agentLimit : nil,
            resetAt: billingEnds.min() ?? resetDates.min()
                ?? Calendar(identifier: .gregorian).date(byAdding: .month, value: 1, to: start),
            dailyMeasurements: dailyTotals.map { RailwayDailyUsage(date: $0.key, measurements: $0.value) }
                .sorted { $0.date > $1.date },
            billingCycleUsageDollars: billingUsage
        )
    }

    private func request(query: String, variables: [String: Any], apiToken: String) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let response = try await http.send(HTTPRequest(
            method: "POST",
            url: Self.endpoint,
            headers: [
                "Authorization": "Bearer \(apiToken)",
                "Content-Type": "application/json",
                "Accept": "application/json"
            ],
            body: body,
            timeout: 20
        ))
        guard (200..<300).contains(response.statusCode) else {
            throw RailwayUsageError.requestFailed(response.statusCode)
        }
        guard let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              object["errors"] == nil,
              let data = object["data"] as? [String: Any] else {
            throw RailwayUsageError.invalidResponse
        }
        return data
    }

    private static func monthStart(for date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    private static let measurements = [
        "CPU_USAGE", "MEMORY_USAGE_GB", "NETWORK_TX_GB", "NETWORK_RX_GB",
        "DISK_USAGE_GB", "BACKUP_USAGE_GB"
    ]

    private struct DailyRange {
        var alias: String
        var dayKey: String
        var start: Date
        var end: Date
    }

    private static func dailyRanges(through now: Date) -> [DailyRange] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = calendar.startOfDay(for: now)
        return (0...UsageHistoryWindow.previousDays).compactMap { offset in
            guard let start = calendar.date(byAdding: .day, value: -offset, to: today),
                  let nextDay = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
            return DailyRange(
                alias: "day\(offset)",
                dayKey: DailyUsageAccumulator.dayKey(from: start, calendar: calendar),
                start: start,
                end: min(nextDay, now)
            )
        }
    }

    private static func dailyUsageQuery(for ranges: [DailyRange]) -> String {
        let dateVariables = ranges.flatMap { ["$\($0.alias)Start: DateTime!", "$\($0.alias)End: DateTime!"] }
        let definitions = (["$workspaceId: String!", "$measurements: [MetricMeasurement!]!"] + dateVariables)
            .joined(separator: ", ")
        let selections = ranges.map { range in
            """
            \(range.alias): workspaceUsageTotals(
              workspaceId: $workspaceId
              startDate: $\(range.alias)Start
              endDate: $\(range.alias)End
              measurements: $measurements
            ) { measurement value }
            """
        }.joined(separator: "\n")
        return "query(\(definitions)) {\n\(selections)\n}"
    }

    private static func dailyUsageVariables(
        workspaceID: String,
        measurements: [String],
        ranges: [DailyRange],
        formatter: ISO8601DateFormatter
    ) -> [String: Any] {
        var variables: [String: Any] = ["workspaceId": workspaceID, "measurements": measurements]
        for range in ranges {
            variables["\(range.alias)Start"] = formatter.string(from: range.start)
            variables["\(range.alias)End"] = formatter.string(from: range.end)
        }
        return variables
    }

    private static let billingQuery = """
    query($workspaceId: String!) {
      workspace(workspaceId: $workspaceId) { customer { currentUsage billingPeriod { start end } } }
    }
    """

    private static let usageQuery = """
    query($workspaceId: String!, $start: DateTime, $end: DateTime, $measurements: [MetricMeasurement!]!) {
      workspace(workspaceId: $workspaceId) { plan }
      workspaceUsageTotals(
        workspaceId: $workspaceId
        startDate: $start
        endDate: $end
        measurements: $measurements
      ) { measurement value }
      agentUsage(workspaceId: $workspaceId) {
        billingPeriodEnd
        hardLimitCents
        totalUsedCents
      }
    }
    """
}

enum RailwayUsageMapper {
    // Railway publishes minute rates for compute/storage and a per-GB egress rate. These are estimates,
    // not invoice line items; discounts, custom pricing, and committed spend are excluded. Backups bill
    // at the volume rate: with them, these rates reproduce Railway's `currentUsage` within 0.2%
    // (live 2026-09-14: $301.00 vs $301.46); without them the estimate ran 5% low.
    static let cpuPerMinute = 0.000463
    static let memoryPerGBMinute = 0.000231
    static let volumePerGBMinute = 0.000003472222222
    static let egressPerGB = 0.05

    static func map(_ snapshot: RailwayUsageSnapshot) throws -> (
        plan: String, lines: [MetricLine], usageHistory: ProviderUsageHistory, warning: String?
    ) {
        guard snapshot.measurements.values.allSatisfy({ $0.isFinite && $0 >= 0 }),
              snapshot.dailyMeasurements.allSatisfy({
                  $0.measurements.values.allSatisfy { $0.isFinite && $0 >= 0 }
              }) else {
            throw RailwayUsageError.invalidResponse
        }

        let cpu = snapshot.measurements["CPU_USAGE", default: 0]
        let memory = snapshot.measurements["MEMORY_USAGE_GB", default: 0]
        let egress = snapshot.measurements["NETWORK_TX_GB", default: 0]
        let ingress = snapshot.measurements["NETWORK_RX_GB", default: 0]
        let volume = snapshot.measurements["DISK_USAGE_GB", default: 0]
        let backup = snapshot.measurements["BACKUP_USAGE_GB", default: 0]

        let cpuCost = cpu * cpuPerMinute
        let memoryCost = memory * memoryPerGBMinute
        let egressCost = egress * egressPerGB
        let volumeCost = volume * volumePerGBMinute
        let backupCost = backup * volumePerGBMinute
        let resourceEstimate = cpuCost + memoryCost + egressCost + volumeCost + backupCost
        let totalEstimate = resourceEstimate + snapshot.agentUsedDollars
        let credit = snapshot.plans.reduce(0) { $0 + includedCredit(for: $1) }

        var lines: [MetricLine] = []
        var warning: String?
        // The included credit resets with the billing cycle, so meter it with Railway's own cycle usage.
        // The calendar-month estimate below has a different window and must not stand in for it.
        if credit > 0 {
            if let cycleUsage = snapshot.billingCycleUsageDollars {
                lines.append(.progress(label: "This Month Spend", used: cycleUsage, limit: credit,
                                       format: .dollars, resetsAt: snapshot.resetAt))
            } else {
                warning = "Billing-cycle usage unavailable; showing the calendar-month estimate only."
            }
        }
        lines.append(.values(label: "Month to Date", values: [
            .init(number: totalEstimate, kind: .dollars, estimated: true)
        ]))
        lines.append(.values(label: "Current Usage Estimate", values: [
            .init(number: totalEstimate, kind: .dollars, estimated: true)
        ]))
        if snapshot.agentUsedDollars > 0 {
            if let limit = snapshot.agentLimitDollars, limit > 0 {
                lines.append(.progress(label: "Railway Agent", used: snapshot.agentUsedDollars,
                                       limit: limit, format: .dollars, resetsAt: snapshot.resetAt))
            } else {
                lines.append(.values(label: "Railway Agent", values: [
                    .init(number: snapshot.agentUsedDollars, kind: .dollars)
                ]))
            }
        }
        appendResource(&lines, label: "CPU", amount: cpu, unit: "vCPU-min", cost: cpuCost)
        appendResource(&lines, label: "Memory", amount: memory, unit: "GB-min", cost: memoryCost)
        appendResource(&lines, label: "Network Egress", amount: egress, unit: "GB", cost: egressCost)
        appendResource(&lines, label: "Volume Storage", amount: volume, unit: "GB-min", cost: volumeCost)
        if ingress > 0 {
            lines.append(.values(label: "Network Ingress", values: [
                .init(number: ingress, kind: .count, label: "GB")
            ]))
        }
        appendResource(&lines, label: "Backup Storage", amount: backup, unit: "GB-min", cost: backupCost)

        let uniquePlans = Set(snapshot.plans.map(planName))
        let plan = uniquePlans.count == 1 ? uniquePlans.first! : "\(snapshot.plans.count) Workspaces"
        let daily = snapshot.dailyMeasurements.map {
            DailyUsageEntry(date: $0.date, totalTokens: 0, costUSD: resourceCost($0.measurements))
        }
        return (
            credit > 0 ? "\(plan) · $\(Int(credit)) Credit" : plan,
            lines,
            ProviderUsageHistory(series: DailyUsageSeries(daily: daily)),
            warning
        )
    }

    private static func resourceCost(_ measurements: [String: Double]) -> Double {
        measurements["CPU_USAGE", default: 0] * cpuPerMinute
            + measurements["MEMORY_USAGE_GB", default: 0] * memoryPerGBMinute
            + measurements["NETWORK_TX_GB", default: 0] * egressPerGB
            + measurements["DISK_USAGE_GB", default: 0] * volumePerGBMinute
            + measurements["BACKUP_USAGE_GB", default: 0] * volumePerGBMinute
    }

    private static func appendResource(
        _ lines: inout [MetricLine], label: String, amount: Double, unit: String, cost: Double
    ) {
        guard amount > 0 else { return }
        lines.append(.values(label: label, values: [
            .init(number: cost, kind: .dollars, estimated: true),
            .init(number: amount, kind: .count, label: unit)
        ]))
    }

    private static func includedCredit(for plan: String) -> Double {
        switch plan.uppercased() {
        case "PRO": 20
        case "HOBBY": 5
        case "FREE": 1
        case "TRIAL": 5
        default: 0
        }
    }

    private static func planName(_ plan: String) -> String {
        plan.lowercased().capitalized
    }
}

@MainActor
final class RailwayUsageProvider: APIKeyManaging {
    let provider = Provider(
        id: "railway",
        displayName: "Railway",
        icon: .providerMark("railway"),
        links: [.init(label: "Usage", url: "https://railway.com/workspace/usage")]
    )
    let authStore: UserAPIKeyStore
    let client: RailwayUsageClient

    init(
        authStore: UserAPIKeyStore? = nil,
        client: RailwayUsageClient = RailwayUsageClient()
    ) {
        self.authStore = authStore ?? UserAPIKeyStore(
            configPaths: ["~/.config/openusage/railway.json"],
            environmentNames: ["RAILWAY_API_TOKEN"],
            files: LocalTextFileAccessor(),
            environment: ProcessEnvironmentReader(),
            makeError: { _ in RailwayUsageError.keyStorage }
        )
        self.client = client
    }

    var widgetDescriptors: [WidgetDescriptor] {
        [
            .boundedDollars(id: "railway.includedCredit", provider: provider, title: "This Month Spend",
                            limit: 20, limitNoun: "included credit", valueWord: "spent"),
            .values(id: "railway.currentUsage", provider: provider, title: "Current Usage Estimate",
                    selection: .kind(.dollars), valueWord: "used"),
            .boundedDollars(id: "railway.agent", provider: provider, title: "Railway Agent",
                            limit: 20, limitNoun: "limit", valueWord: "used"),
            .values(id: "railway.cpu", provider: provider, title: "CPU"),
            .values(id: "railway.memory", provider: provider, title: "Memory"),
            .values(id: "railway.egress", provider: provider, title: "Network Egress"),
            .values(id: "railway.volume", provider: provider, title: "Volume Storage"),
            .values(id: "railway.ingress", provider: provider, title: "Network Ingress"),
            .values(id: "railway.backup", provider: provider, title: "Backup Storage")
        ]
    }

    var apiKeyStatus: APIKeyStatus { authStore.keyStatus() }
    func currentAPIKey() -> String? { authStore.loadKey() }
    func saveAPIKey(_ key: String) throws { try authStore.saveKey(key) }
    func deleteAPIKey() throws { try authStore.deleteKey() }
    func hasLocalCredentials() async -> Bool {
        await loadOffMainActor { [authStore] in authStore.loadKey() } != nil
    }

    func refresh() async -> ProviderSnapshot {
        guard let token = await loadOffMainActor({ [authStore] in authStore.loadKey() }) else {
            return .error(provider: provider, message: "Set RAILWAY_API_TOKEN or add a token in Settings.")
        }
        do {
            let snapshot = try await client.fetch(apiToken: token)
            let mapped = try RailwayUsageMapper.map(snapshot)
            return .make(
                provider: provider,
                plan: mapped.plan,
                lines: mapped.lines,
                refreshedAt: Date(),
                usageHistory: mapped.usageHistory,
                warning: mapped.warning
            )
        } catch {
            return .error(provider: provider, error: error)
        }
    }
}

private extension Array {
    func chunked(maxCount: Int) -> [[Element]] {
        guard maxCount > 0 else { return [] }
        return stride(from: 0, to: count, by: maxCount).map {
            Array(self[$0..<Swift.min($0 + maxCount, count)])
        }
    }
}
