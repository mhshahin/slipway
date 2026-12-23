import Darwin
import Foundation
import SlipwayKit
import SystemConfiguration

enum TunInterfaces {
    /// Picks a `utunN` name no other software is using.
    static func unusedName() -> String {
        var used = Set<String>()
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0, let first = list {
            for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
                used.insert(String(cString: entry.pointee.ifa_name))
            }
            freeifaddrs(first)
        }
        let candidates = (100...999).map { "utun\($0)" }
        return candidates.shuffled().first { !used.contains($0) } ?? "utun\(Int.random(in: 1000...9999))"
    }
}

/// Watches the primary IPv4 service so the tunnel can be rebuilt after Wi-Fi changes or wake.
final class NetworkChangeMonitor: @unchecked Sendable {
    private var store: SCDynamicStore?
    private let queue = DispatchQueue(label: "app.slipway.helper.network")
    private let onChange: @Sendable (String) -> Void
    private var lastSignature = ""
    private var pendingChange: DispatchWorkItem?

    init(onChange: @escaping @Sendable (String) -> Void) {
        self.onChange = onChange
    }

    func start() {
        var context = SCDynamicStoreContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            Unmanaged<NetworkChangeMonitor>.fromOpaque(info).takeUnretainedValue().handleChange()
        }
        guard let store = SCDynamicStoreCreate(nil, "app.slipway.helper" as CFString, callback, &context) else { return }
        SCDynamicStoreSetNotificationKeys(store, ["State:/Network/Global/IPv4"] as CFArray,
                                         ["State:/Network/Interface/(en|eth|bridge)[0-9]+/IPv4"] as CFArray)
        SCDynamicStoreSetDispatchQueue(store, queue)
        self.store = store
        lastSignature = currentSignature()
    }

    private func handleChange() {
        let signature = currentSignature()
        guard signature != lastSignature else { return }
        lastSignature = signature
        pendingChange?.cancel()
        let callback = onChange
        let work = DispatchWorkItem { callback(signature) }
        pendingChange = work
        queue.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func currentSignature() -> String {
        guard let store,
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return "" }
        let interface = value["PrimaryInterface"] as? String ?? ""
        let router = value["Router"] as? String ?? ""
        let physical = PrimaryInterface.current() ?? ""
        let state = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(physical)/IPv4" as CFString) as? [String: Any]
        let addresses = state?["Addresses"] as? [String] ?? []
        return "\(interface)|\(router)|\(physical)|\(addresses.sorted().joined(separator: ","))"
    }
}
