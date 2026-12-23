import SlipwayKit

struct HealthRecoveryPolicy {
    enum Action: Equatable { case none, reconnect, failover }
    private(set) var consecutiveFailures = 0
    private var triedRestart = false

    mutating func observe(_ state: TunnelHealth.State) -> Action {
        switch state {
        case .healthy:
            consecutiveFailures = 0
            triedRestart = false
        case .offline:
            consecutiveFailures = 0
        case .degraded:
            consecutiveFailures += 1
            if consecutiveFailures >= 3 {
                consecutiveFailures = 0
                if triedRestart { triedRestart = false; return .failover }
                triedRestart = true
                return .reconnect
            }
        case .checking, .recovering:
            break
        }
        return .none
    }
}
