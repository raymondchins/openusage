import Foundation

struct OpenRouterAuth: Hashable, Sendable {
    var apiKey: String
}

enum OpenRouterAuthError: Error, LocalizedError, Equatable {
    case missingKey
    case invalidKey
    case saveFailed
    case deleteFailed

    init(_ failure: UserAPIKeyStore.Failure) {
        switch failure {
        case .missingKey: self = .missingKey
        case .saveFailed: self = .saveFailed
        case .deleteFailed: self = .deleteFailed
        }
    }

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "No OpenRouter API key. Set OPENROUTER_API_KEY or add it to ~/.config/openusage/openrouter.json."
        case .invalidKey:
            return "OpenRouter API key invalid. Check your key at openrouter.ai/keys."
        case .saveFailed:
            return "Couldn't save the OpenRouter API key."
        case .deleteFailed:
            return "Couldn't remove the saved OpenRouter API key."
        }
    }
}

enum OpenRouterCredentialProfile: Sendable {
    case personal
    case devNalar

    var apiKeyConfigPaths: [String] {
        switch self {
        case .personal: ["~/.config/openusage/openrouter-personal.json"]
        case .devNalar: ["~/.config/openusage/openrouter.json"]
        }
    }

    var apiKeyEnvironmentNames: [String] {
        switch self {
        case .personal: ["OPENROUTER_API_KEY", "OPENROUTER_KEY"]
        // Never fall back to the personal environment key for the observed work account.
        case .devNalar: []
        }
    }

    var managementKeyConfigPaths: [String] {
        switch self {
        case .personal: ["~/.config/openusage/openrouter-personal-management.json"]
        case .devNalar: ["~/.config/openusage/openrouter-management.json"]
        }
    }

    var managementKeyEnvironmentNames: [String] {
        switch self {
        case .personal: ["OPENROUTER_MANAGEMENT_KEY"]
        // The work account's privileged credential must stay in its explicit private config file.
        case .devNalar: []
        }
    }
}

/// Reads one OpenRouter account's credentials from sources that cannot overlap another account.
/// Personal defaults to the shared/login-shell environment; Dev Nalar defaults to the existing
/// `~/.config/openusage/openrouter*.json` files. Each profile also has a separate optional in-app
/// override path, so saving a key can never replace or shadow the other account.
struct OpenRouterAuthStore: Sendable {
    static let personalConfigPaths = OpenRouterCredentialProfile.personal.apiKeyConfigPaths
    static let devNalarConfigPaths = OpenRouterCredentialProfile.devNalar.apiKeyConfigPaths
    static let personalManagementConfigPaths = OpenRouterCredentialProfile.personal.managementKeyConfigPaths
    static let devNalarManagementConfigPaths = OpenRouterCredentialProfile.devNalar.managementKeyConfigPaths

    private let store: UserAPIKeyStore
    private let managementStore: UserAPIKeyStore

    init(
        profile: OpenRouterCredentialProfile = .personal,
        files: TextFileAccessing = LocalTextFileAccessor(),
        environment: EnvironmentReading = ProcessEnvironmentReader()
    ) {
        managementStore = UserAPIKeyStore(
            configPaths: profile.managementKeyConfigPaths,
            environmentNames: profile.managementKeyEnvironmentNames, files: files,
            environment: environment, makeError: { OpenRouterAuthError($0) }
        )
        store = UserAPIKeyStore(
            configPaths: profile.apiKeyConfigPaths,
            environmentNames: profile.apiKeyEnvironmentNames,
            files: files,
            environment: environment,
            makeError: { OpenRouterAuthError($0) }
        )
    }

    func loadAPIKey() -> OpenRouterAuth? { store.loadKey().map(OpenRouterAuth.init(apiKey:)) }
    func loadManagementKey() -> String? {
        managementStore.loadKey()
    }
    func managementKeyStatus() -> APIKeyStatus { managementStore.keyStatus() }
    func saveManagementKey(_ key: String) throws { try managementStore.saveKey(key) }
    func deleteManagementKey() throws { try managementStore.deleteKey() }
    func currentAPIKey() -> String? { store.loadKey() }
    func keyStatus() -> APIKeyStatus { store.keyStatus() }
    func saveAPIKey(_ key: String) throws { try store.saveKey(key) }
    func deleteAPIKey() throws { try store.deleteKey() }
}
