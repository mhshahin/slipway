import Darwin
import Foundation
import Network

public struct LatencyResult: Hashable, Sendable {
    public enum Value: Hashable, Sendable {
        case milliseconds(Int)
        case megabitsPerSecond(Double)
        case failed(String)
    }

    public var value: Value
    public var measuredAt = Date()

    public init(value: Value, measuredAt: Date = Date()) {
        self.value = value
        self.measuredAt = measuredAt
    }

    public var milliseconds: Int? {
        if case .milliseconds(let value) = value { return value }
        return nil
    }
}

public enum HTTPProbe {
    public static let latencyURL = URL(string: "https://www.gstatic.com/generate_204")!
    public static let tunnelTraceURL = URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!
    /// Real-IP lookups, tried in order. Their hosts are routed direct while connected.
    public static let directLookupURLs = [
        URL(string: "https://one.one.one.one/cdn-cgi/trace")!,
        URL(string: "https://api.ipify.org")!,
        URL(string: "https://icanhazip.com")!,
        URL(string: "https://ifconfig.me/ip")!,
    ]

    /// A fresh session per call so every measurement opens a new connection through the proxy,
    /// which is what makes it a real relay delay instead of a cached keep-alive round trip.
    public static func session(socksPort: Int?, timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpShouldUsePipelining = false
        configuration.httpMaximumConnectionsPerHost = 1
        if let socksPort, let port = NWEndpoint.Port(rawValue: UInt16(socksPort)) {
            configuration.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: port))]
        }
        return URLSession(configuration: configuration)
    }

    public static func latency(throughSOCKSPort port: Int?, timeout: TimeInterval = 8) async -> LatencyResult {
        let session = session(socksPort: port, timeout: timeout)
        defer { session.invalidateAndCancel() }
        let clock = ContinuousClock()
        let start = clock.now
        do {
            let (_, response) = try await session.data(from: latencyURL)
            guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<400).contains(status) else {
                return LatencyResult(value: .failed("Bad response"))
            }
            let elapsed = clock.now - start
            let milliseconds = Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
            return LatencyResult(value: .milliseconds(max(milliseconds, 1)))
        } catch let error as URLError where error.code == .timedOut {
            return LatencyResult(value: .failed("Timeout"))
        } catch {
            return LatencyResult(value: .failed("Failed"))
        }
    }

    public static let speedTestURL = URL(string: "https://speed.cloudflare.com/__down?bytes=4000000")!

    /// Downloads up to 4 MB for at most 12 seconds and reports the rate, counting partial data
    /// so a throttled server shows a small number instead of just "failed".
    public static func downloadSpeed(throughSOCKSPort port: Int?, limit: Duration = .seconds(12)) async -> LatencyResult {
        let session = session(socksPort: port, timeout: 15)
        defer { session.invalidateAndCancel() }
        let clock = ContinuousClock()
        let start = clock.now
        var received = 0
        do {
            let (bytes, response) = try await session.bytes(from: speedTestURL)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return LatencyResult(value: .failed("Failed")) }
            for try await _ in bytes {
                received += 1
                if received % 65_536 == 0, clock.now - start > limit { break }
            }
        } catch {
            if received == 0 { return LatencyResult(value: .failed("Failed")) }
        }
        let elapsed = clock.now - start
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return LatencyResult(value: .megabitsPerSecond(Double(received) * 8 / max(seconds, 0.001) / 1_000_000))
    }

    public static func trace(_ url: URL, socksPort: Int?) async throws -> IPTrace {
        let session = session(socksPort: socksPort, timeout: 10)
        defer { session.invalidateAndCancel() }
        let (data, _) = try await session.data(from: url)
        guard let trace = IPTrace(body: String(decoding: data.prefix(4096), as: UTF8.self)) else {
            throw URLError(.cannotParseResponse)
        }
        return trace
    }

    /// The public IP of the direct path, trying each lookup service until one answers.
    public static func realIP() async -> IPTrace? {
        for url in directLookupURLs {
            if let trace = try? await trace(url, socksPort: nil) { return trace }
        }
        return nil
    }
}

public enum MetricsReader {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    /// Proxy plus direct outbound byte totals for the running core.
    public static func traffic(port: Int) async throws -> TrafficCounters {
        let url = URL(string: "http://127.0.0.1:\(port)/debug/vars")!
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let counters = TrafficCounters(metricsJSON: data) else {
            throw URLError(.cannotParseResponse)
        }
        return counters
    }
}

public struct FetchedSubscription: Sendable {
    public var profiles: [ServerProfile]
    public var title: String?
    public var usage: SubscriptionUsage?
    public var updateIntervalHours: Int?
    public var skipped: Int
}

public enum SubscriptionFetcher {
    public static func fetch(_ url: URL) async throws -> FetchedSubscription {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let userAgent = "Slipway/\(version)"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let http: HTTPURLResponse
        do {
            let (body, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            data = body
            http = response
        } catch let error as URLError where error.code == .networkConnectionLost || error.code == .timedOut {
            try Task.checkCancellation()
            guard let retry = try await SubscriptionRetry.fetch(url, userAgent: userAgent) else { throw error }
            (data, http) = retry
        }
        guard http.statusCode == 200 else { throw ValidationError("The provider answered with HTTP \(http.statusCode).") }
        guard data.count <= SubscriptionRetry.maxBodySize else { throw ValidationError("The subscription is too large.") }

        let decoded = SubscriptionDecoder.decode(data)
        guard !decoded.profiles.isEmpty else { throw ValidationError("The subscription has no supported configs.") }
        return FetchedSubscription(
            profiles: decoded.profiles,
            title: http.value(forHTTPHeaderField: "profile-title").flatMap(SubscriptionDecoder.title(fromHeader:)),
            usage: http.value(forHTTPHeaderField: "subscription-userinfo").flatMap(SubscriptionUsage.init(header:)),
            updateIntervalHours: http.value(forHTTPHeaderField: "profile-update-interval").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) },
            skipped: decoded.skippedLines
        )
    }
}

public enum CoreReleaseChecker {
    /// Stable Xray versions published on GitHub, newest first (`26.11.9`, …).
    public static func releases() async throws -> [String] {
        var request = URLRequest(url: CoreRelease.releasesAPI, timeoutInterval: 20)
        request.setValue("Slipway", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, case .array(let items) = try JSONDecoder().decode(JSONValue.self, from: data) else {
            throw URLError(.badServerResponse)
        }
        let versions = items.compactMap { item -> String? in
            guard item["prerelease"] != .bool(true), item["draft"] != .bool(true),
                  let tag = item["tag_name"]?.stringValue, CoreRelease.isValidTag(tag)
            else { return nil }
            return String(tag.dropFirst())
        }
        return CoreRelease.sortedDescending(versions)
    }
}

public enum ResourceUsage {
    /// Same number Activity Monitor shows as "Memory".
    public static func footprint(of pid: pid_t = getpid()) -> UInt64? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }
}
