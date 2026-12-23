import Foundation
import Testing
@testable import SlipwayKit

@Suite("Server quality and metrics")
struct AutomationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func latencyThroughputAndReliabilityAffectRanking() {
        var good = ServerPerformance()
        var slow = ServerPerformance()
        for _ in 0..<10 {
            good.record(success: true, latency: 100, speed: 12, now: now)
            slow.record(success: true, latency: 1800, speed: 0.1, now: now)
        }
        #expect(good.score(now: now) > slow.score(now: now))
        good.record(success: false, now: now)
        #expect(good.score(now: now) < slow.score(now: now))
        #expect(good.score(now: now.addingTimeInterval(121)) > slow.score(now: now.addingTimeInterval(121)))
    }

    @Test func oldMeasurementsBecomeNeutralAndHistoryIsBounded() {
        var history = ServerPerformance()
        for _ in 0..<300 { history.record(success: true, latency: 10, speed: 100, now: now) }
        #expect(history.successes + history.failures <= 100)
        #expect(history.score(now: now.addingTimeInterval(2 * 86_400)) == ServerPerformance().score(now: now))
    }

    @Test func equalScoresPreserveUserOrder() throws {
        let a = try ShareLinkParser.parse("vless://11111111-2222-3333-4444-555555555555@203.0.113.1:443?security=tls#A")
        let b = try ShareLinkParser.parse("vless://11111111-2222-3333-4444-555555555555@203.0.113.2:443?security=tls#B")
        #expect(ServerRanking.ranked([b, a], performance: [:], now: now).map(\.id) == [b.id, a.id])
    }

    @Test func byteRatesResetOnCoreChangeCounterResetAndSleepGap() {
        var sampler = TrafficRateSampler()
        #expect(sampler.sample(.init(uplink: 100, downlink: 1000), source: 1, uptime: 10).upload == 0)
        let next = sampler.sample(.init(uplink: 300, downlink: 5000), source: 1, uptime: 12)
        #expect(next.upload == 100)
        #expect(next.download == 2000)
        #expect(sampler.sample(.init(uplink: 1, downlink: 2), source: 2, uptime: 13).download == 0)
        #expect(sampler.sample(.init(uplink: 0, downlink: 0), source: 2, uptime: 14).upload == 0)
        #expect(sampler.sample(.init(uplink: 100, downlink: 100), source: 2, uptime: 100).upload == 0)
    }

    @Test func sumsProxyAndDirectOutboundsOnly() throws {
        let data = Data(#"{"stats":{"outbound":{"proxy":{"uplink":10,"downlink":20},"direct":{"uplink":30,"downlink":40},"block":{"uplink":999}}},"memstats":{"HeapAlloc":1024,"Sys":4096,"NumGC":7,"PauseNs":[1,2,3]}}"#.utf8)
        let total = try #require(TrafficCounters(metricsJSON: data))
        #expect(total.uplink == 40 && total.downlink == 60)
        #expect(total.proxied == 30 && total.direct == 70)
    }

    @Test func toleratesMissingOrNegativeCounters() throws {
        let empty = try #require(TrafficCounters(metricsJSON: Data(#"{"stats":{}}"#.utf8)))
        #expect(empty == TrafficCounters())
        let partial = try #require(TrafficCounters(metricsJSON: Data(#"{"stats":{"outbound":{"proxy":{"uplink":-5},"direct":{"downlink":7}}}}"#.utf8)))
        #expect(partial.uplink == 0 && partial.downlink == 7)
        #expect(partial.proxied == 0 && partial.direct == 7)
        #expect(TrafficCounters(metricsJSON: Data(#"{"memstats":{}}"#.utf8)) == nil)
        #expect(TrafficCounters(metricsJSON: Data("not json".utf8)) == nil)
    }

    @Test func automationRejectsTooManyOrInvalidFallbacks() throws {
        let profile = try ShareLinkParser.parse("vless://11111111-2222-3333-4444-555555555555@203.0.113.1:443?security=tls#A")
        #expect(throws: ValidationError.self) { try ConnectionAutomation(fallbackProfiles: Array(repeating: profile, count: 17)).validate() }
    }
}
