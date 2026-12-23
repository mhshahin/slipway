import SlipwayKit
import SwiftUI

struct EditServerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ServerProfileDraft
    @State private var errorMessage: String?

    init(profile: ServerProfile) {
        _draft = State(initialValue: ServerProfileDraft(profile))
    }

    var body: some View {
        PanelSheet(title: "Edit server", symbol: "pencil") {
            VStack(spacing: 0) {
                Form {
                    Section("Server") {
                        TextField("Name", text: $draft.name)
                        TextField("Address", text: $draft.host)
                        TextField("Port", text: $draft.port)
                    }
                    Section("Protocol") { protocolFields }
                    if draft.proxyProtocol != .hysteria2 {
                        Section("Transport") { transportFields }
                    }
                    Section("Security") { securityFields }
                }
                .panelForm()
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
        } actions: {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Save", action: save)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 560, height: 570)
    }

    @ViewBuilder
    private var protocolFields: some View {
        Picker("Protocol", selection: $draft.proxyProtocol) {
            ForEach(ProxyProtocol.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        switch draft.proxyProtocol {
        case .vless:
            TextField("User ID", text: $draft.userID)
            TextField("Flow", text: $draft.flow)
            TextField("Encryption", text: $draft.encryption)
        case .vmess:
            TextField("User ID", text: $draft.userID)
            TextField("Cipher", text: $draft.cipher)
        case .trojan:
            SecureField("Password", text: $draft.password)
        case .shadowsocks:
            TextField("Method", text: $draft.method)
            SecureField("Password", text: $draft.password)
        case .hysteria2:
            SecureField("Authentication", text: $draft.hysteria.auth)
            TextField("Port hopping", text: $draft.hysteria.hoppingPorts.orEmpty, prompt: Text("443,5000-6000"))
            Picker("Obfuscation", selection: $draft.hysteria.obfuscation) {
                Text("None").tag(nil as Hysteria2Options.Obfuscation?)
                ForEach(Hysteria2Options.Obfuscation.allCases, id: \.self) { mode in
                    Text(mode.rawValue.capitalized).tag(Optional(mode))
                }
            }
            if draft.hysteria.obfuscation != nil {
                SecureField("Obfuscation password", text: $draft.hysteria.obfuscationPassword.orEmpty)
            }
        }
    }

    @ViewBuilder
    private var transportFields: some View {
        Picker("Network", selection: $draft.network) {
            ForEach(Transport.Network.allCases.filter { $0 != .hysteria }, id: \.self) { Text($0.displayName).tag($0) }
        }
        switch draft.transport.network {
        case .tcp:
            TextField("Header type", text: $draft.transport.headerType.orEmpty)
            pathAndHostFields
        case .ws, .httpupgrade:
            pathAndHostFields
        case .xhttp:
            pathAndHostFields
            TextField("Mode", text: $draft.transport.mode.orEmpty)
        case .grpc:
            TextField("Service name", text: $draft.transport.serviceName.orEmpty)
            TextField("Mode", text: $draft.transport.mode.orEmpty)
        case .kcp:
            TextField("Header type", text: $draft.transport.headerType.orEmpty)
            TextField("Seed", text: $draft.transport.seed.orEmpty)
        case .hysteria:
            EmptyView()
        }
    }

    private var pathAndHostFields: some View {
        Group {
            TextField("Path", text: $draft.transport.path.orEmpty)
            TextField("Host header", text: $draft.transport.host.orEmpty)
        }
    }

    @ViewBuilder
    private var securityFields: some View {
        if draft.proxyProtocol == .hysteria2 {
            LabeledContent("Security", value: "TLS")
            TextField("Server name (SNI)", text: $draft.tls.serverName.orEmpty)
            TextField("Certificate SHA-256 pin", text: $draft.tls.pinnedPeerCertSHA256.orEmpty)
            TextField("ECH config", text: $draft.tls.echConfigList.orEmpty)
        } else {
            Picker("Security", selection: $draft.security) {
                ForEach(ServerProfileDraft.Security.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            standardSecurityFields
        }
    }

    @ViewBuilder
    private var standardSecurityFields: some View {
        switch draft.security {
        case .none:
            EmptyView()
        case .tls:
            TextField("Server name (SNI)", text: $draft.tls.serverName.orEmpty)
            TextField("Fingerprint", text: $draft.tls.fingerprint.orEmpty)
            TextField("ALPN", text: $draft.alpn, prompt: Text("h2, http/1.1"))
            TextField("Certificate SHA-256 pin", text: $draft.tls.pinnedPeerCertSHA256.orEmpty)
            TextField("Verify certificate name", text: $draft.tls.verifyPeerCertByName.orEmpty)
        case .reality:
            TextField("Server name (SNI)", text: $draft.reality.serverName.orEmpty)
            TextField("Fingerprint", text: $draft.reality.fingerprint)
            TextField("Public key", text: $draft.reality.publicKey)
            TextField("Short ID", text: $draft.reality.shortID.orEmpty)
            TextField("SpiderX", text: $draft.reality.spiderX.orEmpty)
        }
    }

    private func save() {
        do {
            try model.updateProfile(draft.profile(), originalName: draft.original.name)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ServerProfileDraft {
    enum Security: String, CaseIterable {
        case none = "None", tls = "TLS", reality = "REALITY"
    }

    let original: ServerProfile
    var name: String
    var host: String
    var port: String
    var proxyProtocol: ProxyProtocol
    var userID = ""
    var flow = ""
    var encryption = "none"
    var cipher = "auto"
    var password = ""
    var method = ""
    var hysteria = Hysteria2Options()
    var transport: Transport
    var security: Security = .none
    var tls = TLSOptions()
    var alpn = ""
    var reality = RealityOptions(serverName: nil, publicKey: "")

    var network: Transport.Network {
        get { transport.network }
        set {
            guard newValue != transport.network else { return }
            transport = newValue == original.transport.network ? original.transport : Transport(network: newValue)
        }
    }

    init(_ profile: ServerProfile) {
        original = profile
        name = profile.name
        host = profile.host
        port = String(profile.port)
        proxyProtocol = profile.proxyProtocol
        transport = profile.proxyProtocol == .hysteria2 ? Transport() : profile.transport
        switch profile.credentials {
        case .vless(let id, let flow, let encryption):
            userID = id
            self.flow = flow ?? ""
            self.encryption = encryption
        case .vmess(let id, let cipher):
            userID = id
            self.cipher = cipher
        case .trojan(let password):
            self.password = password
        case .shadowsocks(let method, let password):
            self.method = method
            self.password = password
        case .hysteria2(let options):
            hysteria = options
        }
        switch profile.security {
        case .none:
            break
        case .tls(let options):
            security = .tls
            tls = options
            alpn = options.alpn.joined(separator: ", ")
        case .reality(let options):
            security = .reality
            reality = options
        }
    }

    func profile() throws -> ServerProfile {
        guard let port = Int(port.trimmingCharacters(in: .whitespaces)), (1...65535).contains(port) else {
            throw ValidationError("Enter a port from 1 to 65535.")
        }
        var profile = original
        profile.port = port
        let host = host.trimmingCharacters(in: .whitespaces)
        profile.host = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        if name != original.name {
            let name = name.trimmingCharacters(in: .whitespaces)
            profile.name = name.isEmpty ? "\(profile.host):\(port)" : name
        }
        profile.credentials = try credentials()
        profile.transport = proxyProtocol == .hysteria2 ? Transport(network: .hysteria) : transport
        switch proxyProtocol == .hysteria2 ? .tls : security {
        case .none:
            profile.security = .none
        case .tls:
            var options = tls
            if alpn != tls.alpn.joined(separator: ", ") {
                options.alpn = alpn.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
            profile.security = .tls(options)
        case .reality:
            profile.security = .reality(reality)
        }
        return profile
    }

    private func credentials() throws -> Credentials {
        switch proxyProtocol {
        case .vless:
            return .vless(id: userID, flow: flow.isEmpty ? nil : flow, encryption: encryption.isEmpty ? "none" : encryption)
        case .vmess:
            return .vmess(id: userID, cipher: cipher.isEmpty ? "auto" : cipher)
        case .trojan:
            return .trojan(password: password)
        case .shadowsocks:
            guard !method.isEmpty, !password.isEmpty else { throw ValidationError("Enter a Shadowsocks method and password.") }
            return .shadowsocks(method: method, password: password)
        case .hysteria2:
            var options = hysteria
            if options.obfuscation == nil { options.obfuscationPassword = nil }
            return .hysteria2(options)
        }
    }
}

private extension Binding where Value == String? {
    var orEmpty: Binding<String> {
        Binding<String>(get: { wrappedValue ?? "" }, set: { wrappedValue = $0.isEmpty ? nil : $0 })
    }
}
