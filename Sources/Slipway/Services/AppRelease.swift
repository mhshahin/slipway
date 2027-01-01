import Foundation

struct AppRelease: Decodable {
    let tag: String

    private enum CodingKeys: String, CodingKey {
        case tag = "tag_name"
    }

    var version: String { String(tag.dropFirst()) }
    var page: URL { URL(string: "https://github.com/mhshahin/slipway/releases/tag/")!.appendingPathComponent(tag) }

    static func latest() async throws -> AppRelease {
        let endpoint = URL(string: "https://api.github.com/repos/mhshahin/slipway/releases/latest")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Slipway", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let release = try JSONDecoder().decode(AppRelease.self, from: data)
        guard release.tag.wholeMatch(of: /v[0-9]+\.[0-9]+\.[0-9]+/) != nil else {
            throw URLError(.cannotParseResponse)
        }
        return release
    }

    static func isAppVersion(_ version: String) -> Bool {
        version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?/) != nil
    }

    func isNewer(than installedVersion: String) -> Bool {
        let installed = installedVersion.split(separator: "-", maxSplits: 1)
        guard let installedBase = installed.first else { return false }
        let comparison = version.compare(String(installedBase), options: .numeric)
        return comparison == .orderedDescending || (comparison == .orderedSame && installed.count == 2)
    }
}
