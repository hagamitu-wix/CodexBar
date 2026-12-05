import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeOrganizationDiscoveryTests {
    private static let organizations = """
    [
      {"uuid":"api","name":"API only","capabilities":["api"]},
      {"uuid":"team-a","name":" Team A ","capabilities":["chat","claude_team"]},
      {"uuid":"team-b","name":"Team B","capabilities":["chat","claude_team"]},
      {"uuid":"team-a","name":"Duplicate","capabilities":["chat"]},
      {"uuid":"legacy","name":"   "},
      {"uuid":" ","name":"Invalid"}
    ]
    """

    @Test
    func `discovers every subscription organization and retains renewed session and owner`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            switch url.path {
            case "/api/organizations":
                #expect(request.value(forHTTPHeaderField: "Cookie") == "sessionKey=sk-ant-original")
                return Self.response(url, body: Self.organizations, renewedKey: "sk-ant-renewed")
            case "/api/account":
                #expect(request.value(forHTTPHeaderField: "Cookie") == "sessionKey=sk-ant-renewed")
                return Self.response(url, body: #"{"uuid":"member-1","email_address":"member@example.com"}"#)
            default:
                Issue.record("Discovery must not request usage or change the active organization")
                throw URLError(.unsupportedURL)
            }
        }
        let discovery = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.discoverOrganizations(using: Self.session())
        }
        #expect(discovery.organizations.map(\.id) == ["team-a", "team-b", "legacy"])
        #expect(discovery.organizations.map(\.name) == ["Team A", "Team B", nil])
        #expect(discovery.session.key == "sk-ant-renewed")
        #expect(discovery.accountID == "member-1")
    }

    @Test(arguments: ["[]", #"[{"uuid":"api","capabilities":["api"]}]"#])
    func `empty or API only memberships fail without importing an account`(body: String) async {
        let transport = ProviderHTTPTransportHandler { request in
            try Self.response(#require(request.url), body: body)
        }
        await #expect(throws: ClaudeWebAPIFetcher.FetchError.self) {
            try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
                try await ClaudeWebAPIFetcher.discoverOrganizations(using: Self.session())
            }
        }
    }

    @Test(arguments: [401, 403, 429, 500])
    func `organization discovery exposes HTTP errors`(status: Int) async {
        let transport = ProviderHTTPTransportHandler { request in
            try Self.response(#require(request.url), body: "{}", status: status)
        }
        await #expect(throws: ClaudeWebAPIFetcher.FetchError.self) {
            try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
                try await ClaudeWebAPIFetcher.discoverOrganizations(using: Self.session())
            }
        }
    }

    @Test
    func `missing optional owner profile does not discard discovered organizations`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            return url.path == "/api/account"
                ? Self.response(url, body: "{}", status: 503)
                : Self.response(url, body: Self.organizations)
        }
        let discovery = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.discoverOrganizations(using: Self.session())
        }
        #expect(discovery.organizations.count == 3)
        #expect(discovery.accountID == nil)
    }

    @Test
    func `each organization returns its own quotas and seat plan`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            if url.path == "/api/organizations" { return Self.response(url, body: Self.organizations) }
            if url.path == "/api/account" {
                return Self.response(url, body: """
                {"uuid":"member-1","memberships":[
                  {"seat_tier":"team_standard","organization":{"uuid":"team-a","rate_limit_tier":"claude_team"}},
                  {"seat_tier":"team_tier_1","organization":{"uuid":"team-b","rate_limit_tier":"claude_team"}}
                ]}
                """)
            }
            let utilization = url.path.contains("/team-a/") ? 15 : 85
            #expect(url.path.hasSuffix("/usage"))
            return Self.response(url, body: """
            {"five_hour":{"utilization":\(utilization)},"seven_day":{"utilization":\(utilization)}}
            """)
        }
        try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            for (id, percent, plan) in [
                ("team-a", 15.0, "Claude Team Standard"),
                ("team-b", 85.0, "Claude Team Premium"),
            ] {
                let usage = try await ClaudeWebAPIFetcher.fetchUsage(
                    cookieHeader: "sessionKey=sk-ant-original",
                    targetOrganizationID: id,
                    includeUsageDetails: false,
                    includePrepaidBalance: false)
                #expect(usage.accountOrganizationID == id)
                #expect(usage.sessionPercentUsed == percent)
                #expect(usage.weeklyPercentUsed == percent)
                #expect(usage.loginMethod == plan)
            }
        }
    }

    private static func session() -> ClaudeWebAPIFetcher.SessionKeyInfo {
        .init(key: "sk-ant-original", sourceLabel: "Test", cookieCount: 1)
    }

    private static func response(
        _ url: URL,
        body: String,
        status: Int = 200,
        renewedKey: String? = nil) -> (Data, HTTPURLResponse)
    {
        var headers = ["Content-Type": "application/json"]
        if let renewedKey { headers["Set-Cookie"] = "sessionKey=\(renewedKey); Path=/; Secure; HttpOnly" }
        return (Data(body.utf8), HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}
