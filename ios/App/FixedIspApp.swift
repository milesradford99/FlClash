import NetworkExtension
import SwiftUI

@main
struct FixedIspApp: App {
    var body: some Scene {
        WindowGroup { FixedIspView() }
    }
}

private struct FixedIspView: View {
    @StateObject private var model = VpnModel()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Status") { Text(model.statusText) }
                    if let health = model.health, !health.node.isEmpty {
                        LabeledContent("VPN node", value: health.node.hasPrefix("VPN / ") ? String(health.node.dropFirst(6)) : health.node)
                    }
                    if let health = model.health, health.state == "healthy", !health.ip.isEmpty {
                        LabeledContent("Exit IP", value: health.ip)
                    }
                    Button(model.isActive ? "Disconnect" : "Connect") {
                        Task { await model.toggleVPN() }
                    }
                    .disabled(model.busy || model.vpnStatus == .disconnecting || !model.hasProfile)
                }
                Section("Configuration") {
                    SecureField("HTTPS subscription", text: $model.subscription)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    SecureField("SOCKS5 connection URL", text: $model.socksURL)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    TextField("Expected exit IP (optional)", text: $model.expectedIP)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(model.hasProfile ? "Save and refresh subscription" : "Save configuration") {
                        Task { await model.save() }
                    }
                    .disabled(model.busy || model.subscription.isEmpty || model.socksURL.isEmpty)
                }
                if let notice = model.notice {
                    Section {
                        Text(notice).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("FlClash ISP")
        }
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
            model.readStatus()
        }
        .task {
            await model.load()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { model.readStatus() }
            }
        }
    }
}
