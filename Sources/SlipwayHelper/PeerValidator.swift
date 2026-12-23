import Darwin
import Foundation
import Security

/// Checks that an XPC client is the exact app the installer recorded. Done by hand rather
/// than with `NSXPCConnection.setCodeSigningRequirement` so a failure can be logged with
/// its OSStatus and explained to the app instead of silently dropping the connection.
enum PeerValidator {
    struct Rejection: Error {
        let reason: String
    }

    static func validate(_ connection: NSXPCConnection, requirement requirementText: String) -> Result<Void, Rejection> {
        // `auditToken` is not public API, but it is the only race-free identity of the peer:
        // unlike a PID it can't be reused by another process.
        guard let value = connection.value(forKey: "auditToken") as? NSValue else {
            return .failure(Rejection(reason: "the client's audit token is unavailable"))
        }
        var token = audit_token_t()
        value.getValue(&token, size: MemoryLayout<audit_token_t>.size)
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }

        var code: SecCode?
        var status = SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: tokenData] as CFDictionary, [], &code)
        guard status == errSecSuccess, let code else {
            return .failure(Rejection(reason: "could not inspect the client (OSStatus \(status))"))
        }

        var requirement: SecRequirement?
        status = SecRequirementCreateWithString(requirementText as CFString, [], &requirement)
        guard status == errSecSuccess, let requirement else {
            return .failure(Rejection(reason: "the recorded code requirement is invalid (OSStatus \(status))"))
        }

        var error: Unmanaged<CFError>?
        status = SecCodeCheckValidityWithErrors(code, [], requirement, &error)
        guard status == errSecSuccess else {
            let detail = error?.takeRetainedValue().localizedDescription ?? ""
            return .failure(Rejection(reason: "code signature check failed (OSStatus \(status)) \(detail)"))
        }
        return .success(())
    }

    static func executablePath(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "pid \(pid)" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
