import CodexBarCore
import Foundation

enum ClaudeOrganizationPresentation {
    static func isEnterprise(label: String, snapshot: UsageSnapshot?) -> Bool {
        if let plan = snapshot?.identity(for: .claude)?.loginMethod, !plan.isEmpty {
            return plan.localizedCaseInsensitiveContains("enterprise")
        }
        // Keep an unavailable organization in place before its first successful plan lookup.
        return label.localizedCaseInsensitiveContains("enterprise")
    }

    static func orderedSnapshots(
        _ snapshots: [TokenAccountUsageSnapshot],
        provider: UsageProvider) -> [TokenAccountUsageSnapshot]
    {
        guard provider == .claude else { return snapshots }
        let enterprise = snapshots.filter { self.isEnterprise(label: $0.account.label, snapshot: $0.snapshot) }
        let ids = Set(enterprise.map(\.id))
        return snapshots.filter { !ids.contains($0.id) } + enterprise
    }

    static func orderedRows(
        _ rows: [AccountMenuLayoutPlanner.Row],
        accounts: [ProviderAccountUsageSnapshot],
        provider: UsageProvider) -> [AccountMenuLayoutPlanner.Row]
    {
        guard provider == .claude else { return rows }
        let ids = Set(accounts.filter {
            self.isEnterprise(label: $0.displayLabel, snapshot: $0.snapshot)
        }.map(\.id))
        func isEnterprise(_ row: AccountMenuLayoutPlanner.Row) -> Bool {
            switch row {
            case let .card(id): ids.contains(id)
            case let .compact(row): ids.contains(row.accountID)
            case .collapsedHealthy: false
            }
        }
        return rows.filter { !isEnterprise($0) } + rows.filter(isEnterprise)
    }
}
