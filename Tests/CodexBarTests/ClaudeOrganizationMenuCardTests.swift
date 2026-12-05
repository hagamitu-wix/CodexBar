import AppKit
import CodexBarCore
import SwiftUI
import Testing
import XCTest
@testable import CodexBar

@MainActor
struct ClaudeOrganizationMenuCardTests {
    @Test
    func `organizations sharing an email and plan have distinct card headings`() throws {
        let store = ClaudeOrganizationMenuCardFixture.store()
        let models = try ClaudeOrganizationMenuCardFixture.records().map { record in
            try #require(store.tokenAccountMenuCardModel(for: .claude, accountSnapshot: record))
        }
        #expect(models.map(\.providerName) == ["Acme Design", "Nimbus Engineering", "Acme Enterprise"])
        #expect(models.map(\.compactOrganizationCard) == [true, true, true])
        #expect(models.allSatisfy { $0.email == "member@example.com" })
        #expect(models[0].planText == models[1].planText)
        #expect(models[0].metrics.first?.percent == 0)
        #expect(models[1].metrics.first?.percent == 93)
    }

    @Test
    func `enterprise stays last in stacked cards even when usage is unavailable`() {
        let records = ClaudeOrganizationMenuCardFixture.records()
        let enterprise = TokenAccountUsageSnapshot(
            account: records[2].account, snapshot: nil, error: "Unavailable", sourceLabel: nil, cacheKey: "test")
        let input = [records[0], enterprise, records[1]]
        #expect(ClaudeOrganizationPresentation.orderedSnapshots(input, provider: .claude).map(\.id)
            == [records[0].id, records[1].id, enterprise.id])
        #expect(ClaudeOrganizationPresentation.orderedSnapshots(input, provider: .cursor).map(\.id)
            == input.map(\.id))
        #expect(!ClaudeOrganizationPresentation.isEnterprise(
            label: "Enterprise development",
            snapshot: records[0].snapshot))
        #expect(ClaudeOrganizationPresentation.isEnterprise(label: "Custom label", snapshot: records[2].snapshot))
    }

    @Test
    func `enterprise stays last in compact rows even when it is active`() {
        let records = ClaudeOrganizationMenuCardFixture.records()
        var accounts: [ProviderAccountUsageSnapshot] = []
        for index in 0..<4 {
            let identity = ProviderAccountIdentity(source: "test", opaqueID: String(index))
            let usage = index == 0 ? records[2].snapshot : records[0].snapshot
            let account = ProviderAccountUsageSnapshot(
                id: identity,
                provider: UsageProvider.claude,
                displayLabel: "Organization " + String(index),
                isActive: index == 0,
                snapshot: usage,
                error: nil,
                sourceLabel: "web")
            accounts.append(account)
        }
        let plan = AccountMenuLayoutPlanner.plan(accounts: accounts, healthyTailExpanded: true)
        let rows = ClaudeOrganizationPresentation.orderedRows(plan.rows, accounts: accounts, provider: .claude)
        #expect(rows.last == AccountMenuLayoutPlanner.Row.card(accounts[0].id))
        #expect(rows.count == accounts.count)
    }

    @Test
    func `model specific quotas are hidden by default and restored from settings`() throws {
        let store = ClaudeOrganizationMenuCardFixture.store()
        let record = try #require(ClaudeOrganizationMenuCardFixture.records().first)
        let original = try #require(record.snapshot)
        let snapshot = original.with(extraRateWindows: [NamedRateWindow(
            id: "claude-weekly-scoped-fable", title: "Fable", window: RateWindow(
                usedPercent: 15, windowMinutes: 10080, resetsAt: nil, resetDescription: nil))])
        let scoped = TokenAccountUsageSnapshot(
            account: record.account, snapshot: snapshot, error: nil, sourceLabel: "web", cacheKey: "test")
        #expect(!store.settings.claudeModelScopedWeeklyUsageVisible)
        let hidden = try #require(store.tokenAccountMenuCardModel(for: .claude, accountSnapshot: scoped))
        #expect(!hidden.metrics.contains { $0.id == "claude-weekly-scoped-fable" })
        store.settings.claudeModelScopedWeeklyUsageVisible = true
        let visible = try #require(store.tokenAccountMenuCardModel(for: .claude, accountSnapshot: scoped))
        #expect(visible.metrics.contains { $0.id == "claude-weekly-scoped-fable" })
    }

    @Test
    func `organization labels remain visible when their usage is unavailable`() throws {
        let store = ClaudeOrganizationMenuCardFixture.store()
        let record = try #require(ClaudeOrganizationMenuCardFixture.records().first)
        let failed = TokenAccountUsageSnapshot(
            account: record.account, snapshot: nil, error: "Session expired", sourceLabel: nil, cacheKey: "test")
        let model = try #require(store.tokenAccountMenuCardModel(for: .claude, accountSnapshot: failed))
        #expect(model.providerName == "Acme Design")
        #expect(model.subtitleStyle == .error)
    }

    @Test
    func `private mode hides organization headings and email addresses`() throws {
        let store = ClaudeOrganizationMenuCardFixture.store()
        store.settings.hidePersonalInfo = true
        for record in ClaudeOrganizationMenuCardFixture.records() {
            let model = try #require(store.tokenAccountMenuCardModel(for: .claude, accountSnapshot: record))
            #expect(model.providerName == "Claude")
            #expect(!model.email.contains("member@example.com"))
            #expect(!model.heightFingerprint(section: "card").contains(record.account.label))
        }
    }

    @Test
    func `other providers and Claude accounts without organizations keep their provider heading`() throws {
        let store = ClaudeOrganizationMenuCardFixture.store()
        let record = try #require(ClaudeOrganizationMenuCardFixture.records().first)
        let other = try #require(store.tokenAccountMenuCardModel(for: .sub2api, accountSnapshot: record))
        #expect(other.providerName == store.metadata(for: .sub2api).displayName)

        let account = ProviderTokenAccount(
            id: UUID(), label: "Personal", token: "fixture", addedAt: 0, lastUsed: nil)
        let personal = TokenAccountUsageSnapshot(
            account: account, snapshot: record.snapshot, error: nil, sourceLabel: "web", cacheKey: "test")
        let model = try #require(store.tokenAccountMenuCardModel(for: .claude, accountSnapshot: personal))
        #expect(model.providerName == "Claude")
    }
}

@MainActor
enum ClaudeOrganizationMenuCardFixture {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func store() -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "ClaudeOrganizationMenuCardTests", userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        store._cancelPlanUtilizationHistoryLoadForTesting()
        store.planUtilizationHistory = [:]
        return store
    }

    static func records() -> [TokenAccountUsageSnapshot] {
        ["Acme Design", "Nimbus Engineering", "Acme Enterprise"].enumerated().map { index, label in
            let organizationID = "organization-\(index)"
            let account = ProviderTokenAccount(
                id: UUID(),
                label: label,
                token: "sessionKey=sk-ant-fixture",
                addedAt: 0,
                lastUsed: nil,
                organizationID: organizationID)
            let snapshot = UsageSnapshot(
                primary: index == 2 ? nil : RateWindow(
                    usedPercent: index == 0 ? 100 : 7,
                    windowMinutes: 300,
                    resetsAt: self.now.addingTimeInterval(3600),
                    resetDescription: nil),
                secondary: index == 2 ? nil : RateWindow(
                    usedPercent: index == 0 ? 81 : 34,
                    windowMinutes: 10080,
                    resetsAt: self.now.addingTimeInterval(5 * 86400),
                    resetDescription: nil),
                providerCost: index == 2 ? ProviderCostSnapshot(
                    used: 0, limit: 350, currencyCode: "USD", period: "Monthly cap", updatedAt: self.now) : nil,
                updatedAt: self.now,
                identity: ProviderIdentitySnapshot(
                    providerID: .claude,
                    accountEmail: "member@example.com",
                    accountOrganization: label,
                    loginMethod: index == 2 ? "Claude Enterprise" : "Claude Team Premium"))
            return TokenAccountUsageSnapshot(
                account: account, snapshot: snapshot, error: nil, sourceLabel: "web", cacheKey: "test")
        }
    }
}

@MainActor
final class ClaudeOrganizationMenuRenderTests: XCTestCase {
    func test_renderOrganizationHeadings() throws {
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_ORGANIZATION_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_ORGANIZATION_SCREENSHOT_DIR to render synthetic organization cards.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ClaudeOrganizationMenuCardFixture.store()
        let models = try ClaudeOrganizationMenuCardFixture.records().map { record in
            try XCTUnwrap(store.tokenAccountMenuCardModel(for: .claude, accountSnapshot: record))
        }
        let content = VStack(spacing: 0) {
            ForEach(Array(models.enumerated()), id: \.offset) { index, model in
                if index > 0 { Divider().padding(.horizontal, 16) }
                UsageMenuCardView(model: model, width: 308)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .light)
        let hosting = NSHostingView(rootView: content)
        hosting.appearance = NSAppearance(named: .aqua)
        let png = try XCTUnwrap(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
        try png.write(to: directory.appendingPathComponent("claude-organization-headings.png"))
    }
}
