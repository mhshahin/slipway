import CFNetwork
import Foundation

enum SubscriptionRetry {
    static let maxBodySize = 8 * 1024 * 1024
    private static let footer = "\nSlipway subscription response\n"
    private static let headers = ["profile-title", "subscription-userinfo", "profile-update-interval"]

    static func fetch(_ url: URL, userAgent: String) async throws -> (Data, HTTPURLResponse)? {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]],
              proxies.count == 1, proxies.first?[kCFProxyTypeKey as String] as? String == kCFProxyTypeNone as String
        else { return nil }

        let response = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try runCurl(url, scheme: scheme, userAgent: userAgent) })
            }
        }
        try Task.checkCancellation()
        return response
    }

    private static func runCurl(_ url: URL, scheme: String, userAgent: String) throws -> (Data, HTTPURLResponse)? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let quotedURL = String(decoding: try encoder.encode(url.absoluteString), as: UTF8.self)
        // The URL may contain a private token. Pass it on stdin so it stays out of argv.
        let input = Pipe()
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.environment = [:]
        process.arguments = [
            "-q", "--silent", "--globoff", "--proto", "=\(scheme)", "--tlsv1.2",
            "--http1.1", "--compressed", "--max-time", "12", "--max-filesize", String(maxBodySize),
            "--user-agent", userAgent, "--write-out",
            ([footer + "%{http_code}"] + headers.map { "%header{\($0)}" }).joined(separator: "\n"),
            "--config", "-",
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        try input.fileHandleForWriting.write(contentsOf: Data("url = \(quotedURL)\n".utf8))
        try input.fileHandleForWriting.close()

        // Bound memory even when the response is compressed or has no Content-Length.
        let outputLimit = maxBodySize + 384 * 1024
        var result = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard result.count + chunk.count <= outputLimit else {
                throw ValidationError("The subscription is too large.")
            }
            result.append(chunk)
        }
        process.waitUntilExit()
        if process.terminationStatus == 63 { throw ValidationError("The subscription is too large.") }
        guard process.terminationStatus == 0,
              let boundary = result.range(of: Data(footer.utf8), options: .backwards)
        else { return nil }

        let fields = String(decoding: result[boundary.upperBound...], as: UTF8.self)
            .components(separatedBy: "\n")
        // Let URLSession handle redirects with the system proxy policy for each destination.
        guard fields.count == headers.count + 1, let status = Int(fields[0]),
              !(300..<400).contains(status),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: Dictionary(uniqueKeysWithValues: zip(headers, fields.dropFirst())))
        else { return nil }
        return (result[..<boundary.lowerBound], response)
    }
}
