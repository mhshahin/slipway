import CryptoKit
import Foundation
import SlipwayKit

/// Downloads geo files and Xray releases from fixed GitHub sources and verifies their
/// published SHA-256 before anything is replaced. The app can only ask for an update;
/// it never supplies URLs or files to the privileged side.
struct Updater {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        configuration.httpAdditionalHeaders = ["User-Agent": "Slipway-Helper"]
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration: configuration)
    }()

    func updateBuiltInGeoAssets() async throws {
        for name in GeoAssets.names {
            try await download(
                GeoFileSource(
                    name: name,
                    url: GeoAssets.releaseBaseURL.appendingPathComponent(name),
                    checksumURL: GeoAssets.releaseBaseURL.appendingPathComponent("\(name).sha256sum"),
                    kind: name == "geoip.dat" ? .ips : .domains
                ),
                allowBuiltInName: true
            )
        }
    }

    func download(_ source: GeoFileSource, allowBuiltInName: Bool = false) async throws {
        if !allowBuiltInName { try source.validate() }
        try FileManager.default.createDirectory(at: HelperPaths.assets, withIntermediateDirectories: true)
        let data = try await fetch(source.url, limit: GeoAssets.maximumSize)
        if let checksumURL = source.checksumURL {
            let text = String(decoding: try await fetch(checksumURL, limit: 4096), as: UTF8.self)
            guard let expected = GeoAssets.sha256(fromChecksumFile: text) else {
                throw ValidationError("The checksum for \(source.name) could not be read.")
            }
            try verify(data, sha256: expected, name: source.name)
        }
        guard data.count > 16 else { throw ValidationError("\(source.name) is empty.") }
        try data.write(to: HelperPaths.assets.appendingPathComponent(source.name), options: [.atomic])
    }

    /// Downloads one release into `cores/<version>/xray` and returns the version.
    func downloadCore(tag: String) async throws -> String {
        guard let zipURL = CoreRelease.downloadURL(tag: tag, file: CoreRelease.assetName),
              let digestURL = CoreRelease.downloadURL(tag: tag, file: CoreRelease.assetName + ".dgst")
        else { throw ValidationError("Invalid Xray version \(tag).") }

        let digest = String(decoding: try await fetch(digestURL, limit: 16 * 1024), as: UTF8.self)
        guard let expected = CoreRelease.sha256(fromDigestFile: digest) else { throw ValidationError("The Xray digest could not be read.") }
        let archive = try await fetch(zipURL, limit: 128 * 1024 * 1024)
        try verify(archive, sha256: expected, name: CoreRelease.assetName)

        let fileManager = FileManager.default
        let workspace = HelperPaths.downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: workspace) }

        let archiveURL = workspace.appendingPathComponent("xray.zip")
        try archive.write(to: archiveURL)
        let extracted = workspace.appendingPathComponent("extracted", isDirectory: true)
        try await Command.run("/usr/bin/ditto", ["-x", "-k", archiveURL.path, extracted.path])

        let binary = extracted.appendingPathComponent(HelperConstants.coreExecutableName)
        let attributes = try fileManager.attributesOfItem(atPath: binary.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw ValidationError("The Xray archive has no binary.") }
        try fileManager.setAttributes([.posixPermissions: 0o755, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: binary.path)

        guard let version = await CoreBinary.version(at: binary) else { throw ValidationError("The downloaded Xray does not run on this Mac.") }
        guard "v\(version)" == tag else { throw ValidationError("The download reports version \(version), not \(tag).") }

        let directory = HelperPaths.cores.appendingPathComponent(version, isDirectory: true)
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        guard rename(binary.path, CoreStore.binary(for: version).path) == 0 else { throw ValidationError("Could not install Xray \(version).") }
        return version
    }

    private func fetch(_ url: URL, limit: Int64) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ValidationError("Download failed for \(url.lastPathComponent).")
        }
        guard Int64(data.count) <= limit else { throw ValidationError("\(url.lastPathComponent) is larger than expected.") }
        return data
    }

    private func verify(_ data: Data, sha256 expected: String, name: String) throws {
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw ValidationError("Checksum mismatch for \(name); the download was discarded.") }
    }
}
