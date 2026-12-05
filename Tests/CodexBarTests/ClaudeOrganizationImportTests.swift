import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ClaudeOrganizationImportTests {
    @Test
    func `imports one account per organization and selects the first`() {
        let result = ClaudeOrganizationImport.merging(Self.discovery(), into: nil)
        #expect(result.accounts.map(\.label) == ["Team A", "Team B"])
        #expect(result.accounts.map(\.organizationID) == ["team-a", "team-b"])
        #expect(result.accounts.allSatisfy { $0.token == "sessionKey=sk-ant-session" })
        #expect(result.accounts.allSatisfy { $0.externalIdentifier == "claude-web:member-1" })
        #expect(result.activeIndex == 0)
    }

    @Test
    func `reimport renews credentials without duplicates or changing user labels and selection`() {
        let settings = testSettingsStore(suiteName: "ClaudeOrganizationImportTests-reimport")
        ClaudeOrganizationImport.apply(Self.discovery(), settings: settings)
        let original = settings.tokenAccounts(for: .claude)
        settings.updateTokenAccount(provider: .claude, accountID: original[0].id, label: "My team")
        settings.setActiveTokenAccountIndex(1, for: .claude)

        ClaudeOrganizationImport.apply(Self.discovery(key: "sk-ant-renewed"), settings: settings)

        let accounts = settings.tokenAccounts(for: .claude)
        #expect(accounts.map(\.id) == original.map(\.id))
        #expect(accounts.map(\.label) == ["My team", "Team B"])
        #expect(accounts.allSatisfy { $0.token == "sessionKey=sk-ant-renewed" })
        #expect(settings.selectedTokenAccount(for: .claude)?.id == original[1].id)
        #expect(settings.claudeCookieSource == .manual)
        #expect(settings.multiAccountMenuLayout == .stacked)
    }

    @Test
    func `members of the same organization retain separate credentials`() {
        let first = ClaudeOrganizationImport.merging(Self.discovery(), into: nil)
        let result = ClaudeOrganizationImport.merging(
            Self.discovery(key: "sk-ant-other", owner: "member-2"), into: first)
        #expect(result.accounts.count == 4)
        #expect(result.accounts[0].token == "sessionKey=sk-ant-session")
        #expect(result.accounts[2].token == "sessionKey=sk-ant-other")
    }

    @Test
    func `without owner evidence only the identical session is updated`() {
        let first = ClaudeOrganizationImport.merging(Self.discovery(owner: nil), into: nil)
        let repeated = ClaudeOrganizationImport.merging(Self.discovery(owner: nil), into: first)
        #expect(repeated.accounts.count == 2)
        let other = ClaudeOrganizationImport.merging(
            Self.discovery(key: "sk-ant-other", owner: nil), into: first)
        #expect(other.accounts.count == 4)
    }

    @Test
    func `existing OAuth accounts and unrelated memberships are preserved`() {
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Claude Code",
            token: "Bearer sk-ant-oat-original",
            addedAt: 1,
            lastUsed: nil,
            externalIdentifier: "claude-web:member-1",
            organizationID: "team-a")
        let existing = ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0)
        let result = ClaudeOrganizationImport.merging(Self.discovery(), into: existing)
        #expect(result.accounts.count == 3)
        #expect(result.accounts[0].id == account.id)
        #expect(result.accounts[0].token == account.token)
        #expect(result.activeIndex == 0)
    }

    @Test
    func `every organization is fetched and displayed beyond six accounts while other providers keep their limit`() {
        let settings = testSettingsStore(suiteName: "ClaudeOrganizationImportTests-limit")
        let accounts = (0..<9).map { index in
            ProviderTokenAccount(
                id: UUID(),
                label: "Team \(index)",
                token: "sk-ant-session",
                addedAt: 0,
                lastUsed: nil,
                organizationID: "team-\(index)")
        }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        #expect(store.limitedTokenAccounts(accounts, selected: accounts[8], provider: .claude).count == 9)
        #expect(store.limitedTokenAccounts(accounts, selected: accounts[8], provider: .cursor).count == 6)
    }

    @Test
    func `browser reimport reads a fresh session even when saved accounts select manual cookies`() throws {
        let settings = testSettingsStore(suiteName: "ClaudeOrganizationImportTests-fresh-browser")
        ClaudeOrganizationImport.apply(Self.discovery(), settings: settings)
        let freshSession = ClaudeWebAPIFetcher.SessionKeyInfo(
            key: "sk-ant-fresh-browser", sourceLabel: "Test browser", cookieCount: 1)
        let session = try ClaudeWebSessionKeyImport.$overrideForTesting.withValue(freshSession) {
            try ClaudeOrganizationImport.session(
                source: .browser, settings: settings, browserDetection: BrowserDetection(cacheTTL: 0))
        }
        #expect(session.key == "sk-ant-fresh-browser")
        let manual = try ClaudeOrganizationImport.session(
            source: .manual, settings: settings, browserDetection: BrowserDetection(cacheTTL: 0))
        #expect(manual.key == "sk-ant-session")
    }

    @Test
    func `imported accounts route web requests to their own organizations`() {
        let settings = testSettingsStore(suiteName: "ClaudeOrganizationImportTests-routing")
        ClaudeOrganizationImport.apply(Self.discovery(), settings: settings)
        for account in settings.tokenAccounts(for: .claude) {
            let snapshot = settings.claudeSettingsSnapshot(tokenOverride: .init(provider: .claude, account: account))
            #expect(snapshot.usageDataSource == .web)
            #expect(snapshot.organizationID == account.organizationID)
            #expect(snapshot.manualCookieHeader == "sessionKey=sk-ant-session")
        }
    }

    private static func discovery(key: String = "sk-ant-session", owner: String? = "member-1")
        -> ClaudeWebAPIFetcher.OrganizationDiscovery
    {
        .init(
            organizations: [.init(id: "team-a", name: "Team A"), .init(id: "team-b", name: "Team B")],
            session: .init(key: key, sourceLabel: "Test", cookieCount: 1),
            accountID: owner)
    }
}
