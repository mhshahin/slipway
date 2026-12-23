import Foundation
import Testing
import SlipwayKit
@testable import SlipwayHelper

@Suite("Tunnel routing")
struct TunnelNetworkTests {
    @Test func routesBothFamiliesAndChecksDNSAndPhysicalEgress() async throws {
        let commands = FakeNetwork()
        let network = try TunnelNetwork(interface: "utun42", run: commands.run, resolve: commands.resolve)
        try await network.activate(physicalInterface: "en0", serverAddresses: ["203.0.113.7"])
        try await network.checkDNS()
        let calls = await commands.calls
        #expect(calls.filter { $0.contains("add") }.count == 4)
        #expect(calls.contains(["/sbin/route", "-n", "add", "-inet6", "-net", "::/1", "-interface", "utun42"]))
        #expect(calls.contains(["/sbin/route", "-n", "get", "-inet", XrayConfigBuilder.tunDNSServer]))
        #expect(calls.contains(["/sbin/route", "-n", "get", "-inet", "-ifscope", "en0", "203.0.113.7"]))
        #expect(calls.filter { $0.first == "/usr/bin/dig" }.count == 2)
    }

    @Test func partialFailureRollsBackOnlyAddedRoutes() async throws {
        let commands = FakeNetwork(failAdd: "::/1")
        let network = try TunnelNetwork(interface: "utun42", run: commands.run, resolve: commands.resolve)
        await #expect(throws: CommandError.self) {
            try await network.activate(physicalInterface: "en0", serverAddresses: ["203.0.113.7"])
        }
        let deletes = await commands.calls.filter { $0.contains("delete") }
        #expect(deletes.map { $0[5] } == ["128.0.0.0/1", "0.0.0.0/1"])
    }

    @Test(arguments: ["198.18.0.1", "203.0.113.7", "9000::1"])
    func wrongRouteFailsAndRollsBack(address: String) async throws {
        let commands = FakeNetwork(wrongRoute: address)
        let network = try TunnelNetwork(interface: "utun42", run: commands.run, resolve: commands.resolve)
        await #expect(throws: ValidationError.self) {
            try await network.activate(physicalInterface: "en0", serverAddresses: ["203.0.113.7"])
        }
        #expect(await commands.calls.filter { $0.contains("delete") }.count == 4)
    }

    @Test func cleanupLeavesForeignRoutesAlone() async throws {
        let commands = FakeNetwork(foreignCleanup: true)
        let network = try TunnelNetwork(interface: "utun42", run: commands.run, resolve: commands.resolve)
        await network.remove()
        #expect(await commands.calls.allSatisfy { !$0.contains("delete") })
    }

    @Test(arguments: ["+notcp", "+tcp"])
    func emptyDNSAnswerFails(transport: String) async throws {
        let commands = FakeNetwork(failDNS: transport)
        let network = try TunnelNetwork(interface: "utun42", run: commands.run, resolve: commands.resolve)
        await #expect(throws: ValidationError.self) { try await network.checkDNS() }
    }

    @Test func existingScopedDefaultIsNeverClaimed() async {
        let commands = FakeNetwork(failAdd: "default")
        let owned = await ScopedRoute.add(interface: "en0", router: "192.168.1.1", run: commands.run)
        #expect(owned == nil)
    }

    @Test func scopedCleanupLeavesChangedGatewayAlone() async {
        let commands = FakeNetwork()
        await ScopedRoute(interface: "en0", router: "192.168.1.1").remove(run: commands.run)
        #expect(await commands.calls.allSatisfy { !$0.contains("delete") })
    }

    @Test func systemResolverMustUseTunnelDNS() async throws {
        let commands = FakeNetwork(failSystemDNS: true)
        let network = try TunnelNetwork(interface: "utun42", run: commands.run, resolve: commands.resolve)
        await #expect(throws: ValidationError.self) { try await network.checkDNS() }
        #expect(await commands.calls.filter { $0.first == "/usr/bin/dig" }.count == 2)
    }

    @Test func zeroExitWithRouteErrorIsFailure() {
        #expect(!RouteCommand.didSucceed(CommandOutput(status: 0, stdout: "add net default: gateway 192.168.1.1: File exists\n", stderr: "")))
    }

    @Test func invalidInterfaceNeverRunsCommands() async {
        #expect(throws: ValidationError.self) { try TunnelNetwork(interface: "utun42 all") }
    }
}

private actor FakeNetwork {
    var calls: [[String]] = []
    let failAdd: String?
    let wrongRoute: String?
    let foreignCleanup: Bool
    let failDNS: String?
    let failSystemDNS: Bool

    init(failAdd: String? = nil, wrongRoute: String? = nil, foreignCleanup: Bool = false, failDNS: String? = nil, failSystemDNS: Bool = false) {
        self.failAdd = failAdd
        self.wrongRoute = wrongRoute
        self.foreignCleanup = foreignCleanup
        self.failDNS = failDNS
        self.failSystemDNS = failSystemDNS
    }

    func resolve(_ host: String) async throws -> [String] { failSystemDNS ? [] : [XrayConfigBuilder.healthCheckAddress] }

    func run(_ path: String, _ arguments: [String]) async throws -> CommandOutput {
        calls.append([path] + arguments)
        if arguments.contains("add"), let failAdd, arguments.contains(failAdd) {
            return CommandOutput(status: 0, stdout: "add net: File exists\n", stderr: "route: writing to routing socket: File exists\n")
        }
        if arguments.contains("get") {
            let scoped = arguments.contains("-ifscope")
            let wrong = arguments.last == wrongRoute || (foreignCleanup && arguments.contains("-net"))
            return CommandOutput(status: 0, stdout: "   interface: \(wrong ? "utun99" : scoped ? "en0" : "utun42")\n   gateway: 192.168.1.254\n", stderr: "")
        }
        if path == "/usr/bin/dig" {
            let fails = failDNS.map { arguments.contains($0) } ?? false
            return CommandOutput(status: 0, stdout: fails ? "" : XrayConfigBuilder.healthCheckAddress + "\n", stderr: "")
        }
        return CommandOutput(status: 0, stdout: "", stderr: "")
    }
}
