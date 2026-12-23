import Foundation

/// Traffic and expiry reported by a provider in the `subscription-userinfo` header.
public struct SubscriptionUsage: Codable, Hashable, Sendable {
    public var upload: Int64
    public var download: Int64
    public var total: Int64?
    public var expiresAt: Date?

    public var used: Int64 { upload + download }

    public init(upload: Int64, download: Int64, total: Int64?, expiresAt: Date?) {
        self.upload = upload
        self.download = download
        self.total = total
        self.expiresAt = expiresAt
    }

    /// Parses `upload=1; download=2; total=3; expire=1700000000`.
    public init?(header: String) {
        var values: [String: Int64] = [:]
        for pair in header.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, let number = Int64(parts[1]) ?? Double(parts[1]).map({ Int64($0) }) {
                values[parts[0].lowercased()] = number
            }
        }
        guard !values.isEmpty else { return nil }
        upload = values["upload"] ?? 0
        download = values["download"] ?? 0
        total = values["total"].flatMap { $0 > 0 ? $0 : nil }
        expiresAt = values["expire"].flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
    }
}

public struct DecodedSubscription: Sendable {
    public var profiles: [ServerProfile]
    public var skippedLines: Int
}

public enum SubscriptionDecoder {
    public static func subscriptionURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// Accepts a plain or base64 list of share links, one per line.
    public static func decode(_ body: Data) -> DecodedSubscription {
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let lines: [String]
        if containsLinks(text) {
            lines = text.components(separatedBy: .newlines)
        } else if let decoded = Base64.decode(text).map({ String(decoding: $0, as: UTF8.self) }), containsLinks(decoded) {
            lines = decoded.components(separatedBy: .newlines)
        } else {
            lines = text.components(separatedBy: .newlines)
        }
        return parseLines(lines)
    }

    /// Splits free text (for example clipboard contents) into share links and subscription URLs.
    public static func scan(_ text: String) -> (profiles: [ServerProfile], subscriptionURLs: [URL], failures: [String]) {
        var subscriptionURLs: [URL] = []
        var candidateLines: [String] = []

        var expanded = text
        if !containsLinks(text), let decoded = Base64.decode(text).map({ String(decoding: $0, as: UTF8.self) }), containsLinks(decoded) {
            expanded = decoded
        }

        for rawLine in expanded.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if let url = subscriptionURL(from: line) {
                subscriptionURLs.append(url)
            } else {
                candidateLines.append(line)
            }
        }

        var profiles: [ServerProfile] = []
        var failures: [String] = []
        for line in candidateLines {
            do {
                profiles.append(try ShareLinkParser.parse(line))
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        return (profiles, subscriptionURLs, failures)
    }

    /// Decodes the `profile-title` header, which may be plain or `base64:`-prefixed.
    public static func title(fromHeader header: String) -> String? {
        let value = header.trimmingCharacters(in: .whitespaces)
        if value.lowercased().hasPrefix("base64:") {
            return Base64.decode(String(value.dropFirst(7))).map { String(decoding: $0, as: UTF8.self) }?.nonEmpty
        }
        return value.nonEmpty
    }

    private static func parseLines(_ lines: [String]) -> DecodedSubscription {
        var profiles: [ServerProfile] = []
        var skipped = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let profile = try? ShareLinkParser.parse(trimmed) {
                profiles.append(profile)
            } else {
                skipped += 1
            }
        }
        return DecodedSubscription(profiles: profiles, skippedLines: skipped)
    }

    private static func containsLinks(_ text: String) -> Bool {
        text.components(separatedBy: .newlines).contains { ShareLinkParser.isShareLink($0.trimmingCharacters(in: .whitespaces)) }
    }
}
