import Foundation
import SlipwayKit
import Testing
@testable import SlipwayHelper

@Suite("Connection recovery")
struct HealthTests {
    @Test func cachedEndpointsExpireWithoutRenewingTheirTimestamp() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let entry = CachedEndpoint(addresses: ["203.0.113.7"], resolvedAt: date)
        let restored = try JSONDecoder().decode(CachedEndpoint.self, from: JSONEncoder().encode(entry))
        #expect(restored.resolvedAt == date)
        #expect(restored.isFresh(now: date.addingTimeInterval(86_399)))
        #expect(!restored.isFresh(now: date.addingTimeInterval(86_400)))
        #expect(!CachedEndpoint(addresses: ["not-an-ip"], resolvedAt: date).isFresh(now: date))
    }
    @Test func threeFailuresRestartThenFailOver() {
        var policy = HealthRecoveryPolicy()
        #expect(policy.observe(.degraded) == .none)
        #expect(policy.observe(.degraded) == .none)
        #expect(policy.observe(.degraded) == .reconnect)
        #expect(policy.observe(.degraded) == .none)
        #expect(policy.observe(.degraded) == .none)
        #expect(policy.observe(.degraded) == .failover)
    }

    @Test func healthyRoundAndOfflinePeriodsBreakFailureStreak() {
        var policy = HealthRecoveryPolicy()
        _ = policy.observe(.degraded)
        _ = policy.observe(.degraded)
        #expect(policy.observe(.offline) == .none)
        #expect(policy.consecutiveFailures == 0)
        _ = policy.observe(.degraded)
        _ = policy.observe(.degraded)
        #expect(policy.observe(.degraded) == .reconnect)
        _ = policy.observe(.healthy)
        _ = policy.observe(.degraded)
        _ = policy.observe(.degraded)
        #expect(policy.observe(.degraded) == .reconnect)
    }

    @Test func checksActualTunnelAndTriesSecondSite() async {
        let runner = HealthRunner(firstStatus: 503)
        let result = await TunnelHealthProbe(run: runner.run, resolve: runner.resolve).check(interface: "utun42", profileID: UUID())
        #expect(result.state == .healthy)
        #expect(result.latencyMilliseconds == 125)
        let curl = await runner.calls.filter { $0.first == "/usr/bin/curl" }
        #expect(curl.count == 2)
        #expect(curl.allSatisfy { $0.contains("utun42") && $0.contains("--noproxy") && $0.contains("--resolve") && $0[1] == "-q" })
    }

    @Test(arguments: [200, 302, 403, 503])
    func unexpectedHTTPStatusIsNotHealthy(status: Int) async {
        let runner = HealthRunner(firstStatus: status, secondStatus: status)
        let result = await TunnelHealthProbe(run: runner.run, resolve: runner.resolve).check(interface: "utun42", profileID: UUID())
        #expect(result.state == .degraded)
        #expect(result.dnsOK)
        #expect(!result.httpsOK)
    }

    @Test func DNSFailureDoesNotFallBackToSystemOrDirectHTTP() async {
        let runner = HealthRunner(dnsFails: true)
        let result = await TunnelHealthProbe(run: runner.run, resolve: runner.resolve).check(interface: "utun42", profileID: UUID())
        #expect(!result.dnsOK)
        #expect(result.state == .degraded)
        #expect(await runner.calls.allSatisfy { $0.first == "/usr/bin/dig" })
    }

    @Test func systemResolverFailureCannotBeHiddenByExplicitDNS() async {
        let runner = HealthRunner()
        let result = await TunnelHealthProbe(run: runner.run, resolve: { _ in [] }).check(interface: "utun42", profileID: UUID())
        #expect(result.state == .degraded)
        #expect(!result.dnsOK)
        #expect(await runner.calls.isEmpty)
    }
}

private actor HealthRunner {
    let firstStatus: Int
    let secondStatus: Int
    let dnsFails: Bool
    var calls: [[String]] = []

    init(firstStatus: Int = 204, secondStatus: Int = 204, dnsFails: Bool = false) {
        self.firstStatus = firstStatus
        self.secondStatus = secondStatus
        self.dnsFails = dnsFails
    }

    func resolve(_ host: String) async throws -> [String] { [XrayConfigBuilder.healthCheckAddress] }

    func run(_ path: String, _ arguments: [String]) async throws -> CommandOutput {
        calls.append([path] + arguments)
        if path == "/usr/bin/dig" { return CommandOutput(status: 0, stdout: dnsFails ? "" : "203.0.113.7\n", stderr: "") }
        let status = arguments.last?.contains("cloudflare") == true ? secondStatus : firstStatus
        return CommandOutput(status: 0, stdout: "\(status) 0.125", stderr: "")
    }
}
