import Darwin
import Foundation
import SlipwayKit

/// Installed Xray versions live in `cores/<version>/xray`; `xray` next to them is a symlink
/// to the active one, so switching is a single atomic rename.
enum CoreStore {
    static func installedVersions() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: HelperPaths.cores.path)) ?? []
        let installed = names.filter { isVersion($0) && FileManager.default.isExecutableFile(atPath: binary(for: $0).path) }
        return CoreRelease.sortedDescending(installed)
    }

    static func activeVersion() -> String? {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: HelperPaths.core.path) else { return nil }
        let parts = target.split(separator: "/")
        guard parts.count >= 2, isVersion(String(parts[parts.count - 2])) else { return nil }
        return String(parts[parts.count - 2])
    }

    static func binary(for version: String) -> URL {
        HelperPaths.cores.appendingPathComponent(version, isDirectory: true).appendingPathComponent(HelperConstants.coreExecutableName)
    }

    static func activate(_ version: String) throws {
        guard isVersion(version), FileManager.default.isExecutableFile(atPath: binary(for: version).path) else {
            throw ValidationError("Xray \(version) is not installed.")
        }
        let temporary = HelperPaths.root.appendingPathComponent(".xray-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(atPath: temporary.path, withDestinationPath: "cores/\(version)/\(HelperConstants.coreExecutableName)")
        guard rename(temporary.path, HelperPaths.core.path) == 0 else {
            try? FileManager.default.removeItem(at: temporary)
            throw ValidationError("Could not switch to Xray \(version).")
        }
    }

    static func remove(_ version: String) throws {
        guard isVersion(version) else { throw ValidationError("Invalid version.") }
        guard version != activeVersion() else { throw ValidationError("Xray \(version) is in use. Switch to another version first.") }
        try FileManager.default.removeItem(at: HelperPaths.cores.appendingPathComponent(version, isDirectory: true))
    }

    /// Keeps the newest `CoreRelease.maximumInstalled` versions plus the active one.
    static func prune() {
        let active = activeVersion()
        let removable = installedVersions().filter { $0 != active }
        let keep = CoreRelease.maximumInstalled - (active == nil ? 0 : 1)
        for version in removable.dropFirst(max(keep, 0)) {
            try? FileManager.default.removeItem(at: HelperPaths.cores.appendingPathComponent(version, isDirectory: true))
        }
    }

    /// Earlier builds kept a single `xray` file; move it into the versioned layout.
    static func migrateLegacyBinary() async {
        let path = HelperPaths.core.path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let version = await CoreBinary.version(at: HelperPaths.core)
        else { return }
        let directory = HelperPaths.cores.appendingPathComponent(version, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            if FileManager.default.fileExists(atPath: binary(for: version).path) {
                try FileManager.default.removeItem(atPath: path)
            } else {
                try FileManager.default.moveItem(atPath: path, toPath: binary(for: version).path)
            }
            try activate(version)
        } catch {
            return
        }
    }

    static func isVersion(_ value: String) -> Bool {
        value.range(of: "^[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,4}$", options: .regularExpression) != nil
    }
}

/// Added geo files and where they come from, kept by root so downloads only ever use URLs
/// that were registered on purpose.
enum GeoRegistry {
    private static var file: URL { HelperPaths.state.appendingPathComponent("geo-sources.json") }

    static func load() -> [GeoFileSource] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([GeoFileSource].self, from: data)) ?? []
    }

    static func save(_ sources: [GeoFileSource]) throws {
        try FileManager.default.createDirectory(at: HelperPaths.state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(sources).write(to: file, options: .atomic)
    }

    /// Added files that are actually on disk, by name.
    static func availableKinds() -> [String: GeoFileSource.Kind] {
        var kinds: [String: GeoFileSource.Kind] = [:]
        for source in load() where FileManager.default.fileExists(atPath: HelperPaths.assets.appendingPathComponent(source.name).path) {
            kinds[source.name] = source.kind
        }
        return kinds
    }
}
