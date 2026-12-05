import CodexBarCore
import Foundation

@MainActor
enum ClaudeOrganizationImport {
    static let statusID = "claude-organization-import-status"

    enum Source {
        case browser
        case manual
    }

    static func perform(context: ProviderSettingsContext, source: Source = .browser) async {
        context.setStatusText(self.statusID, L("Importing organizations…"))
        await ProviderSettingsRefreshInteraction.perform {
            do {
                let session = try self.session(
                    source: source, settings: context.settings, browserDetection: context.store.browserDetection)
                let discovery = try await ClaudeWebAPIFetcher.discoverOrganizations(using: session)
                try Task.checkCancellation()
                self.apply(discovery, settings: context.settings)
                context.setStatusText(
                    self.statusID,
                    String(format: L("Imported %d organizations."), discovery.organizations.count))
                await context.store.refreshProvider(.claude, allowDisabled: true)
            } catch is CancellationError {
                context.setStatusText(self.statusID, nil)
            } catch {
                context.setStatusText(self.statusID, error.localizedDescription)
            }
        }
    }

    static func session(source: Source, settings: SettingsStore, browserDetection: BrowserDetection) throws
        -> ClaudeWebAPIFetcher.SessionKeyInfo
    {
        switch source {
        case .manual:
            let header = settings.claudeSettingsSnapshot(tokenOverride: nil).manualCookieHeader ?? ""
            return try ClaudeWebAPIFetcher.sessionKeyInfo(cookieHeader: header)
        case .browser:
            return try ClaudeWebAPIFetcher.sessionKeyInfo(
                browserDetection: browserDetection,
                useDesktopCookies: settings.claudeDesktopCookiesEnabled)
        }
    }

    /// One config write preserves the active account and user-edited labels when a session is reimported.
    static func apply(_ discovery: ClaudeWebAPIFetcher.OrganizationDiscovery, settings: SettingsStore) {
        guard !discovery.organizations.isEmpty else { return }
        let existing = settings.tokenAccountsData(for: .claude)
        let updated = self.merging(discovery, into: existing)
        settings.updateProviderConfig(provider: .claude) { entry in
            entry.tokenAccounts = updated
            entry.cookieSource = .manual
        }
        settings.multiAccountMenuLayout = .stacked
    }

    static func merging(
        _ discovery: ClaudeWebAPIFetcher.OrganizationDiscovery,
        into existing: ProviderTokenAccountData?) -> ProviderTokenAccountData
    {
        var accounts = existing?.accounts ?? []
        let activeID = existing.flatMap { data in
            data.accounts.isEmpty ? nil : data.accounts[data.clampedActiveIndex()].id
        }
        let token = "sessionKey=\(discovery.session.key)"
        let ownerID = discovery.accountID.map { "claude-web:\($0)" }
        for organization in discovery.organizations {
            let index = accounts.firstIndex { account in
                guard account.sanitizedOrganizationID == organization.id,
                      case let .webCookie(header) = ClaudeCredentialRouting.resolve(
                          tokenAccountToken: account.token, manualCookieHeader: nil)
                else { return false }
                // Different members of the same organization have separate limits.
                if let ownerID, let previousOwner = account.externalIdentifier {
                    return previousOwner == ownerID
                }
                return (try? ClaudeWebAPIFetcher.sessionKeyInfo(cookieHeader: header).key) == discovery.session.key
            }
            let previous = index.map { accounts[$0] }
            let account = ProviderTokenAccount(
                id: previous?.id ?? UUID(),
                label: previous?.label ?? organization.name ?? organization.id,
                token: token,
                addedAt: previous?.addedAt ?? Date().timeIntervalSince1970,
                lastUsed: previous?.lastUsed,
                externalIdentifier: ownerID ?? previous?.externalIdentifier,
                usageScope: previous?.usageScope,
                organizationID: organization.id,
                workspaceID: previous?.workspaceID,
                claudeConfigDirectory: previous?.claudeConfigDirectory,
                seatCreditEntitlement: previous?.seatCreditEntitlement,
                modelRateLimits: previous?.modelRateLimits)
            if let index {
                accounts[index] = account
            } else {
                accounts.append(account)
            }
        }
        return ProviderTokenAccountData(
            version: existing?.version ?? 1,
            accounts: accounts,
            activeIndex: activeID.flatMap { id in accounts.firstIndex { $0.id == id } } ?? 0)
    }
}
