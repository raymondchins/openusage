import Foundation

struct CodexAccountCard: Equatable, Sendable {
    let id: String
    let identity: CodexAccountIdentity
    let displayName: String
    let authHomes: [String]
    /// Canonical paths of the account's own Codex homes — never one xswap manages — whose tokens
    /// OpenUsage may refresh and write back.
    let writableAuthHomes: [String]
    let piCredentialSources: [CodexPiCredentialSource]
    /// pi's usage logs name no account, so they count for the account in pi's `openai-codex` login.
    let claimsPiUsage: Bool
}

/// What the Codex account pass found: account cards once more than one account is known, otherwise the
/// read-only logins the plain `codex` card may fall back to when its only account lives in a sibling
/// home or in pi.
struct CodexAccountDiscovery: Equatable, Sendable {
    var cards: [CodexAccountCard] = []
    /// The homes the account cards divide between them; unused by the plain card.
    var historyHomes = CodexHistoryHomes(homes: [], defaultHome: "", registeredOwners: [:])
    var plainAuthHomes: [String] = []
    /// The independent homes among `plainAuthHomes`; see `CodexAccountCard.writableAuthHomes`.
    var plainWritableAuthHomes: [String] = []
    var plainPiCredentialSources: [CodexPiCredentialSource] = []
}

extension ProviderAccountAssembly {
    /// One card per ChatGPT account found across Codex homes, pi logins, Swap slots, and the Keychain.
    /// A lone account stays on the plain `codex` provider; cards appear once a second account is
    /// known, or once Swap or the saved registry already made this a multi-account install.
    static func makeCodexCards(
        readout: ProviderAccountDiscoveryReadout.Codex,
        accountsStore: ProviderAccountsStore
    ) -> CodexAccountDiscovery {
        let homeDirectory = readout.homeDirectory
        let swaps = readout.swaps
        let managedHomes = readout.managedHomes
        let homeLogins = readout.homeLogins
        let canonicalHomesByPath = readout.canonicalHomesByPath
        let piScan = readout.piScan
        let keychainIdentity = readout.keychainIdentity
        let configuredHomes = readout.configuredHomes
        guard readout.buildsCards else {
            let plainHomes = homeLogins.map(\.home).filter { !configuredHomes.contains($0) }
            return CodexAccountDiscovery(
                plainAuthHomes: plainHomes,
                plainWritableAuthHomes: Set(plainHomes.map {
                    canonicalHomesByPath[$0] ?? $0
                }).subtracting(managedHomes).sorted(),
                plainPiCredentialSources: piScan.logins.map {
                    CodexPiCredentialSource(path: $0.authPath, providerID: $0.providerID)
                }
            )
        }

        var observations: [ProviderAccountsStore.Observation] = []
        var identities: [CodexAccountIdentity] = []
        /// The first name the user chose for an account in xswap or pi; it beats the email.
        var aliases: [String: String] = [:]

        func observe(_ identity: CodexAccountIdentity, alias: String? = nil, source: ProviderAccountSource) {
            accountsStore.upgradeCodexIdentity(identity)
            if let index = observations.firstIndex(where: { $0.identityKey == identity.key }) {
                if !observations[index].sources.contains(source) { observations[index].sources.append(source) }
            } else {
                identities.append(identity)
                observations.append(.init(family: "codex", identityKey: identity.key,
                                          label: identity.email, sources: [source]))
            }
            if let alias = alias?.nilIfEmpty, aliases[identity.key] == nil { aliases[identity.key] = alias }
        }

        var assignedDefault = false
        for login in homeLogins {
            let isConfigured = configuredHomes.contains(login.home)
            let holdsDefault = isConfigured && !assignedDefault
            if holdsDefault { assignedDefault = true }
            observe(login.identity, source: .init(kind: isConfigured ? .defaultHome : .codexHome, anchor: login.home,
                                  holdsDefaultSource: holdsDefault))
        }
        // The Keychain login comes before saved slots so it retains the default card on a first launch.
        if let keychainIdentity {
            observe(keychainIdentity, source: .init(kind: .defaultHome, anchor: nil, holdsDefaultSource: !assignedDefault))
            assignedDefault = true
        }
        for swap in swaps {
            observe(swap.identity, alias: swap.alias, source: .init(kind: .codexSwap, anchor: swap.home, holdsDefaultSource: false))
        }
        for login in piScan.logins {
            observe(login.identity, alias: login.label, source: .init(kind: .pi, anchor: login.providerID, holdsDefaultSource: false))
        }

        let records = accountsStore.reconcile(with: observations)
        func standardized(_ home: String) -> String {
            CodexHomeScanner.standardizedHome(home, homeDirectory: homeDirectory)
        }
        let swapHomes = swaps.flatMap { [$0.mainHome, $0.home] }.map(standardized)
        let defaultHome = standardized(readout.codexHome ?? "~/.codex")
        // xswap's main home follows whoever is signed in there; only its separate account homes keep
        // the registered owner when their own auth.json is missing.
        var registeredOwners: [String: CodexAccountIdentity] = [:]
        for swap in swaps where standardized(swap.home) != standardized(swap.mainHome) {
            registeredOwners[standardized(swap.home)] = swap.identity
        }
        let historyHomes = CodexHistoryHomes(
            homes: configuredHomes.union(homeLogins.map(\.home)).union(swapHomes).union([defaultHome]).sorted(),
            defaultHome: defaultHome, registeredOwners: registeredOwners
        )
        let piUsageOwner = piScan.logins.first { $0.providerID == PiCodexLoginScanner.providerPrefix }?.identity
        // Registry order is persistent; observation order follows the current default login.
        // Even an uncustomized layout must keep its cards in place after a switch and relaunch.
        let accounts = records.compactMap { record -> (id: String, identity: CodexAccountIdentity)? in
            guard record.family == "codex", !record.removedTombstone,
                  let identity = identities.first(where: { $0.key == record.identityKey })
            else { return nil }
            return (record.id, identity)
        }
        let names = cardNames(provider: "Codex", accounts: accounts.map { cardNameParts(for: $0.identity, alias: aliases[$0.identity.key]) })
        let cards = zip(accounts, names).map { account, name -> CodexAccountCard in
            let (id, identity) = account
            let matchingHomes = homeLogins.filter { $0.identity == identity }.map(\.home)
            let matchingSwapHomes = swaps.filter { $0.identity == identity }.flatMap { [$0.mainHome, $0.home] }
            let matchingPi = piScan.logins.filter { $0.identity == identity }.map {
                CodexPiCredentialSource(path: $0.authPath, providerID: $0.providerID)
            }
            let writableHomes = Set(matchingHomes.map { canonicalHomesByPath[$0] ?? $0 })
                .subtracting(managedHomes)
            return CodexAccountCard(id: id, identity: identity, displayName: name,
                authHomes: Set(matchingHomes + matchingSwapHomes).sorted(),
                writableAuthHomes: writableHomes.sorted(),
                piCredentialSources: matchingPi, claimsPiUsage: piUsageOwner == identity)
        }
        return CodexAccountDiscovery(cards: cards, historyHomes: historyHomes)
    }

    /// A Codex card is named by the user's xswap/pi alias, else the email; the workspace id shows only
    /// when nothing else tells two cards apart (one email in two ChatGPT workspaces).
    static func cardNameParts(for identity: CodexAccountIdentity, alias: String?) -> CardNameParts {
        let workspace = "Workspace \(identity.accountID.isEmpty ? "Unknown" : String(identity.accountID.prefix(8)))"
        let email = identity.email?.nilIfEmpty
        return CardNameParts(name: alias ?? email ?? workspace, qualifiers: [email, workspace].compactMap { $0 })
    }
}
