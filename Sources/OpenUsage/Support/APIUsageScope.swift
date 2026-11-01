enum APIUsageScope {
    static func contains(_ providerID: String) -> Bool {
        ["deepseek", "netra", "vercelgateway", "openrouter", "railway"].contains(providerID)
            || providerID.hasPrefix("netra-")
            || providerID.hasPrefix("deepseek-")
            || providerID.hasPrefix("openrouter-")
            || providerID.hasPrefix("anthropic-api-")
    }
}
