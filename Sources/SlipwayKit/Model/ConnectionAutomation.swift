import Foundation

public struct ConnectionAutomation: Codable, Hashable, Sendable {
    public var monitorHealth: Bool
    public var automaticFailover: Bool
    public var fallbackProfiles: [ServerProfile]

    public init(monitorHealth: Bool = true, automaticFailover: Bool = false, fallbackProfiles: [ServerProfile] = []) {
        self.monitorHealth = monitorHealth
        self.automaticFailover = automaticFailover
        self.fallbackProfiles = fallbackProfiles
    }

    public func validate() throws {
        guard fallbackProfiles.count <= 16 else { throw ValidationError("Choose at most 16 fallback servers.") }
        for profile in fallbackProfiles { try profile.validate() }
    }
}

public struct TunnelHealth: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case checking, healthy, degraded, offline, recovering }
    public var id = UUID()
    public var profileID: UUID
    public var checkedAt: Date
    public var state: State
    public var dnsOK: Bool
    public var httpsOK: Bool
    public var latencyMilliseconds: Int?
    public var message: String
    public var consecutiveFailures: Int
    public var recoveryCount: Int
    public var failoverCount: Int

    public init(profileID: UUID, state: State, dnsOK: Bool = false, httpsOK: Bool = false,
                latencyMilliseconds: Int? = nil, message: String, consecutiveFailures: Int = 0,
                recoveryCount: Int = 0, failoverCount: Int = 0, checkedAt: Date = Date()) {
        self.profileID = profileID
        self.checkedAt = checkedAt
        self.state = state
        self.dnsOK = dnsOK
        self.httpsOK = httpsOK
        self.latencyMilliseconds = latencyMilliseconds
        self.message = message
        self.consecutiveFailures = consecutiveFailures
        self.recoveryCount = recoveryCount
        self.failoverCount = failoverCount
    }
}

public struct ServerPerformance: Codable, Hashable, Sendable {
    public var successes = 0
    public var failures = 0
    public var latencyMilliseconds: Double?
    public var downloadMbps: Double?
    public var updatedAt: Date?
    public var speedMeasuredAt: Date?
    public var lastFailureAt: Date?
    public var lastHealthCheck: Date?

    public init() {}

    public var reliability: Double { Double(successes + 2) / Double(successes + failures + 4) }

    public mutating func record(success: Bool, latency: Int? = nil, speed: Double? = nil, now: Date = Date()) {
        if let updatedAt, now.timeIntervalSince(updatedAt) > 7 * 86_400 {
            successes /= 2
            failures /= 2
        }
        if successes + failures >= 100 { successes /= 2; failures /= 2 }
        if success { successes += 1 } else { failures += 1; lastFailureAt = now }
        if let latency, latency > 0 {
            latencyMilliseconds = latencyMilliseconds.map { $0 * 0.7 + Double(latency) * 0.3 } ?? Double(latency)
        }
        if let speed, speed.isFinite, speed >= 0 { downloadMbps = speed; speedMeasuredAt = now }
        updatedAt = now
    }

    public func score(now: Date = Date()) -> Double {
        let fresh = updatedAt.map { now.timeIntervalSince($0) < 86_400 } ?? false
        let reliabilityScore = fresh ? reliability : 0.5
        let delayScore = fresh ? latencyMilliseconds.map { 1 / (1 + $0 / 300) } ?? 0.5 : 0.5
        let speedFresh = speedMeasuredAt.map { now.timeIntervalSince($0) < 86_400 } ?? false
        let speedScore = speedFresh ? downloadMbps.map { min($0 / 20, 1) } ?? 0.5 : 0.5
        let coolingDown = lastFailureAt.map { now.timeIntervalSince($0) < 120 } ?? false
        return reliabilityScore * 60 + delayScore * 25 + speedScore * 15 - (coolingDown ? 80 : 0)
    }
}

public enum ServerRanking {
    public static func ranked(_ profiles: [ServerProfile], performance: [UUID: ServerPerformance], now: Date = Date()) -> [ServerProfile] {
        profiles.enumerated().sorted { lhs, rhs in
            let a = (performance[lhs.element.id] ?? ServerPerformance()).score(now: now)
            let b = (performance[rhs.element.id] ?? ServerPerformance()).score(now: now)
            return abs(a - b) > 0.01 ? a > b : lhs.offset < rhs.offset
        }.map(\.element)
    }
}
