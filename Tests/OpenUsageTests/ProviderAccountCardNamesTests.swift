import XCTest
@testable import OpenUsage

/// Multi-account card names: "<Provider> · <alias or email>", with a qualifier only where names repeat.
@MainActor
final class ProviderAccountCardNamesTests: XCTestCase {
    private typealias Fixtures = CodexMultiAccountFixtures

    private func assemble(files: FakeFiles, directories: [String: [String]]) async -> ProviderAccountAssembly {
        let observer = DefaultAccountObserver(environment: FakeEnvironment([:]), files: files,
                                              keychain: FakeKeychain(), homeDirectory: { Fixtures.home })
        return await ProviderAccountAssembly.make(
            observer: observer, accountsStore: ProviderAccountsStore(defaults: makeScratchDefaults()),
            families: ["codex"], listCodexHomeDirectories: { directories[$0] ?? [] }
        )
    }

    func testTwoCodexWorkspacesAreNamedByEmailNotWorkspaceID() async {
        let files = FakeFiles([
            "/Users/dev/.codex/auth.json": Fixtures.codexAuth(accountID: "31237bcc-0000", email: "ray@personal.test"),
            "/Users/dev/.codex-work/auth.json": Fixtures.codexAuth(accountID: "2336546a-0000", email: "ray@work.test"),
        ])

        let assembly = await assemble(files: files, directories: ["/Users/dev": [".codex-work"]])

        XCTAssertEqual(assembly.codexCards.map(\.displayName), ["Codex · ray@personal.test", "Codex · ray@work.test"])
        // Names are display-only: card ids still come from the saved registry identity.
        XCTAssertEqual(assembly.codexCards.map(\.id), [
            "codex", ProviderAccountID.make(family: "codex", identityKey: "2336546a-0000|ray@work.test"),
        ])
    }

    func testOneEmailInTwoWorkspacesAddsTheWorkspaceOnlyThere() async {
        let files = FakeFiles([
            "/Users/dev/.codex/auth.json": Fixtures.codexAuth(accountID: "31237bcc-0000", email: "ray@test"),
            "/Users/dev/.codex-team/auth.json": Fixtures.codexAuth(accountID: "2336546a-0000", email: "ray@test"),
            "/Users/dev/.codex-other/auth.json": Fixtures.codexAuth(accountID: "99999999-0000", email: "other@test"),
        ])

        let assembly = await assemble(files: files, directories: ["/Users/dev": [".codex-team", ".codex-other"]])

        XCTAssertEqual(Set(assembly.codexCards.map(\.displayName)), [
            "Codex · ray@test · Workspace 31237bcc", "Codex · ray@test · Workspace 2336546a", "Codex · other@test",
        ])
    }

    func testCardNamesQualifyOnlyRepeatedNamesAndIgnoreCase() {
        let names = ProviderAccountAssembly.cardNames(provider: "Codex", accounts: [
            CardNameParts(name: "Work", qualifiers: ["a@test", "Workspace 1"]),
            CardNameParts(name: "work", qualifiers: ["b@test", "Workspace 2"]),
            CardNameParts(name: "home@test", qualifiers: ["home@test", "Workspace 3"]),
        ])

        XCTAssertEqual(names, ["Codex · Work · a@test", "Codex · work · b@test", "Codex · home@test"])
    }
}
