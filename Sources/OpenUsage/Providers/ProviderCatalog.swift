import Foundation

/// The installed provider set and its canonical order. Both the menu-bar app and one-shot CLI build
/// their runtimes here so credentials, refresh behavior, pricing, and normalization can never drift.
@MainActor
enum ProviderCatalog {
    static func make(
        defaults: UserDefaults = .standard,
        claudeCards: [ClaudeAccountCard] = [],
        codex: CodexAccountDiscovery = CodexAccountDiscovery(),
        claudeIdentityKeys: [String: String] = [:]
    ) -> [ProviderRuntime] {
        // Default provider order (see AGENTS.md "## Providers"): the three established providers first,
        // then every other provider alphabetically by display name.
        var providers: [ProviderRuntime]
        if claudeCards.isEmpty {
            providers = [ClaudeProvider()]
        } else {
            providers = claudeCards.map { card in
                let identity = claudeIdentityKeys[card.id] ?? card.identityKey
                let user = identity.split(separator: "|").first.map(String.init)
                let scanner = ClaudeLogUsageScanner(
                    accountUUID: user, organizationUUID: card.organizationID,
                    allowsUnattributedSessions: card.allowsUnattributedPiUsage,
                    additionalConfigDirectories: card.additionalLogDirectories
                )
                return ClaudeProvider(
                    provider: ClaudeProvider.makeProvider(
                        id: card.id,
                        displayName: claudeCards.count == 1 ? "Claude" : card.displayName
                    ),
                    authStore: ClaudeAuthStore(
                        desktopOrganization: card.organizationID,
                        expectedIdentityKey: identity,
                        desktopOnly: card.usesDesktopCredentials,
                        swapAccount: card.swapAccount,
                        preferOrganizationScopedDesktop: claudeCards.count > 1
                            && card.organizationID != nil && !card.usesDesktopCredentials
                    ),
                    logUsageScanner: scanner,
                    allowsUnattributedPiUsage: card.allowsUnattributedPiUsage
                )
            }
        }
        if codex.cards.isEmpty {
            providers.append(CodexProvider(
                authStore: CodexAuthStore(
                    additionalAuthHomes: codex.plainAuthHomes,
                    writableAuthHomes: Set(codex.plainWritableAuthHomes),
                    piCredentialSources: codex.plainPiCredentialSources
                ),
                logUsageScanner: CodexLogUsageScanner(additionalHomes: codex.plainAuthHomes)
            ))
        } else {
            providers += codex.cards.map { card in
                CodexProvider(
                    provider: CodexProvider.makeProvider(id: card.id, displayName: card.displayName),
                    authStore: CodexAuthStore(
                        expectedIdentity: card.identity,
                        additionalAuthHomes: card.authHomes,
                        writableAuthHomes: Set(card.writableAuthHomes),
                        piCredentialSources: card.piCredentialSources
                    ),
                    historyScope: .account(card.identity, codex.historyHomes, claimsPiUsage: card.claimsPiUsage)
                )
            }
        }
        providers += [
            CursorProvider(),
            AnthropicAPIProvider(
                providerID: "anthropic-api-nalarx",
                displayName: "Anthropic API · HERMES2",
                environmentNames: ["ANTHROPIC_ADMIN_KEY_NALARX"],
                monthlyLimit: 500
            ),
            // Personal Console org: needs an Admin key, which individual accounts can't create
            // until the account is converted to an organization.
            AnthropicAPIProvider(
                providerID: "anthropic-api-hermes",
                displayName: "Anthropic API · HERMES",
                environmentNames: ["ANTHROPIC_ADMIN_KEY_HERMES"],
                monthlyLimit: 200
            ),
            AntigravityProvider(),
            CopilotProvider(defaults: defaults),
            CustomGatewayProvider(.deepseek),
            CustomGatewayProvider(
                .deepseek,
                providerID: "deepseek-dev-nalar",
                displayName: "DeepSeek · Dev Nalar",
                environmentNames: ["DEV_NALAR_DEEPSEEK_API_KEY"]
            ),
            DevinProvider(),
            GrokProvider(),
            CustomGatewayProvider(.kenari),
            CustomGatewayProvider(.netra),
            CustomGatewayProvider(
                .netra,
                providerID: "netra-dev-nalar",
                displayName: "Netra Runtime · Dev Nalar",
                environmentNames: ["DEV_NALAR_NETRARUNTIME_API_KEY"],
                // Thousands of requests a day: the ledger can't be paged per refresh, so balance only.
                tracksUsageHistory: false
            ),
            OllamaProvider(),
            OpenCodeProvider(),
            OpenRouterProvider(),
            OpenRouterProvider(profile: .devNalar),
            RailwayUsageProvider(),
            CustomGatewayProvider(.vercelGateway, defaults: defaults),
            VercelUsageProvider(),
            ZAIProvider()
        ]
        return providers
    }
}
