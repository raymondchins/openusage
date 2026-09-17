import Foundation

enum VercelUsageError: Error, LocalizedError, Equatable {
    case cliUnavailable
    case notLoggedIn
    case commandFailed
    case invalidResponse
    case billingPeriodUnavailable

    var errorDescription: String? {
        switch self {
        case .cliUnavailable: "Vercel CLI not found. Install it and run `vercel login`."
        case .notLoggedIn: "Vercel login not found. Run `vercel login`."
        case .commandFailed: "Vercel usage request failed. Run `vercel usage` in Terminal to check access."
        case .invalidResponse: "Vercel usage response was incomplete or changed format."
        case .billingPeriodUnavailable:
            "Vercel billing cycle not found. Update the Vercel CLI and run `vercel whoami` to check the current team."
        }
    }
}

struct VercelUsageClient: Sendable {
    var processRunner: any ProcessRunning = SystemProcessRunner()
    var executablePaths = ["/opt/homebrew/bin/vercel", "/usr/local/bin/vercel"]
    var authPaths = [
        "~/Library/Application Support/com.vercel.cli/auth.json",
        "~/.local/share/com.vercel.cli/auth.json",
        "~/.vercel/auth.json"
    ]

    func hasLocalCredentials() -> Bool {
        executablePaths.contains(where: FileManager.default.isExecutableFile(atPath:))
            && authPaths.contains { FileManager.default.fileExists(atPath: expandHome($0)) }
    }

    func fetch() throws -> VercelUsageResponse {
        guard let executable = executablePaths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw VercelUsageError.cliUnavailable
        }
        guard authPaths.contains(where: { FileManager.default.fileExists(atPath: expandHome($0)) }) else {
            throw VercelUsageError.notLoggedIn
        }
        // `vercel usage` without dates reports the calendar month (midnight LA), but Vercel's
        // Included Credit meter follows the team's billing cycle (e.g. the 7th to the 7th).
        // Read the cycle from the team's billing record and query exactly that window.
        let period = try billingPeriod(executable: executable)
        let range = VercelBillingPeriod.cliRange(period)
        return try run(executable, ["usage", "--json", "--non-interactive", "--from", range.from, "--to", range.to],
                       as: VercelUsageResponse.self, failure: .commandFailed)
    }

    private func billingPeriod(executable: String) throws -> VercelBillingPeriod {
        let whoami = try run(executable, ["whoami", "--format", "json", "--non-interactive"],
                             as: VercelWhoami.self, failure: .billingPeriodUnavailable)
        guard let teamID = whoami.team?.id, VercelBillingPeriod.isSafeTeamID(teamID) else {
            throw VercelUsageError.billingPeriodUnavailable
        }
        let team = try run(executable, ["api", "/v2/teams/\(teamID)", "--raw", "--non-interactive"],
                           as: VercelTeam.self, failure: .billingPeriodUnavailable)
        guard let period = team.billing?.period, period.end > period.start else {
            throw VercelUsageError.billingPeriodUnavailable
        }
        return period
    }

    private func run<T: Decodable>(_ executable: String, _ arguments: [String], as type: T.Type,
                                   failure: VercelUsageError) throws -> T {
        let result = try processRunner.run(
            executable: executable,
            arguments: arguments,
            environment: ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"],
            timeout: 30
        )
        guard result.succeeded else { throw failure }
        guard let data = result.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            throw failure == .commandFailed ? VercelUsageError.invalidResponse : failure
        }
        return decoded
    }
}

/// The team's current billing cycle from `GET /v2/teams/{id}` (`billing.period`, epoch milliseconds).
struct VercelBillingPeriod: Decodable, Sendable, Equatable {
    let start: Double
    let end: Double

    /// Exact cycle bounds; `vercel usage --from/--to` accepts full ISO timestamps.
    static func cliRange(_ period: VercelBillingPeriod) -> (from: String, to: String) {
        (OpenUsageISO8601.string(from: Date(timeIntervalSince1970: period.start / 1000)),
         OpenUsageISO8601.string(from: Date(timeIntervalSince1970: period.end / 1000)))
    }

    /// The id is interpolated into an API path, so only accept Vercel's id alphabet.
    static func isSafeTeamID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }
}

struct VercelWhoami: Decodable, Sendable {
    struct Team: Decodable, Sendable { let id: String }
    let team: Team?
}

struct VercelTeam: Decodable, Sendable {
    struct Billing: Decodable, Sendable { let period: VercelBillingPeriod? }
    let billing: Billing?
}

struct VercelUsageResponse: Decodable, Sendable {
    struct Period: Decodable, Sendable { let from: String; let to: String }
    struct Totals: Decodable, Sendable {
        let pricingQuantity: Double
        let effectiveCost: Double
        let billedCost: Double
    }
    struct Service: Decodable, Sendable {
        let name: String
        let pricingQuantity: Double
        let pricingUnit: String
        let effectiveCost: Double
        let billedCost: Double
    }

    let period: Period
    let context: String
    let pricingUnit: String
    let services: [Service]
    let totals: Totals
}

@MainActor
final class VercelUsageProvider: ProviderRuntime {
    let provider = Provider(
        id: "vercelusage",
        displayName: "Vercel Usage",
        icon: .providerMark("vercelusage"),
        links: [.init(label: "Usage", url: "https://vercel.com/dashboard/usage")]
    )
    let client: VercelUsageClient

    init(client: VercelUsageClient = VercelUsageClient()) {
        self.client = client
    }

    var widgetDescriptors: [WidgetDescriptor] {
        [
            .boundedDollars(id: "vercelusage.includedCredit", provider: provider, title: "Included Credit",
                            limit: VercelUsageMapper.proIncludedCredit, limitNoun: "monthly credit")
                .exportingLimit("includedCredit", unit: "usd"),
            .values(id: "vercelusage.usage", provider: provider, title: "Usage Credit", valueWord: "used"),
            .values(id: "vercelusage.onDemand", provider: provider, title: "On-Demand Charges", valueWord: "billed"),
        ] + VercelUsageMapper.resourceMetrics.map { metric in
            .values(id: "vercelusage.\(metric.id)", provider: provider, title: metric.name, valueWord: "used")
        }
    }

    func hasLocalCredentials() async -> Bool {
        await loadOffMainActor { [client] in client.hasLocalCredentials() }
    }

    func refresh() async -> ProviderSnapshot {
        do {
            let response = try await loadOffMainActor { [client] in try client.fetch() }
            let mapped = try VercelUsageMapper.map(response)
            return .make(provider: provider, plan: mapped.plan, lines: mapped.lines, refreshedAt: Date())
        } catch {
            return .error(provider: provider, error: error)
        }
    }
}

enum VercelUsageMapper {
    static let proIncludedCredit = 20.0
    static let resourceMetrics: [(id: String, name: String)] = [
        ("buildCPU", "Build CPU Minutes"),
        ("speedInsights", "Speed Insights Plus Events"),
        ("fastOriginTransfer", "Fast Origin Transfer"),
        ("observability", "Observability Events"),
        ("webAnalytics", "Web Analytics Events"),
        ("fluidCPU", "Fluid Active CPU"),
        ("isrReads", "ISR Reads"),
        ("imageOptimization", "Image Optimization Transformation"),
        ("fluidMemory", "Fluid Provisioned Memory"),
        ("functionInvocations", "Function Invocations")
    ]

    static func map(_ response: VercelUsageResponse) throws -> (plan: String, lines: [MetricLine]) {
        guard response.pricingUnit == "USD",
              response.services.allSatisfy({ $0.effectiveCost.isFinite && $0.effectiveCost >= 0
                  && $0.billedCost.isFinite && $0.billedCost >= 0 }) else {
            throw VercelUsageError.invalidResponse
        }
        // The CLI includes the prorated Pro platform fee as a service. The dashboard's Included Credit
        // meter covers usage resources only, matching Vercel's Usage page rather than invoice total.
        let usageServices = response.services.filter { $0.name != "Pro" }
        let usageCost = usageServices.reduce(0.0) { $0 + $1.effectiveCost }
        let billedCost = usageServices.reduce(0.0) { $0 + $1.billedCost }
        let onDemand = billedCost < 0.005 ? 0 : billedCost
        // The client queries the exact billing cycle, so the response's period end is the credit reset.
        guard let reset = OpenUsageISO8601.date(from: response.period.to) else {
            throw VercelUsageError.invalidResponse
        }

        var lines: [MetricLine] = [
            .progress(label: "Included Credit", used: usageCost, limit: proIncludedCredit,
                      format: .dollars, resetsAt: reset),
            .values(label: "Usage Credit", values: [.init(number: usageCost, kind: .dollars)]),
            .values(label: "On-Demand Charges", values: [.init(number: onDemand, kind: .dollars)])
        ]
        let costs = Dictionary(uniqueKeysWithValues: usageServices.map { ($0.name, $0.effectiveCost) })
        for metric in resourceMetrics {
            guard let cost = costs[metric.name], cost > 0 else { continue }
            lines.append(.values(label: metric.name, values: [.init(number: cost, kind: .dollars)]))
        }
        return ("Pro · $20 Credit", lines)
    }
}
