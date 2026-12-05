import Foundation
import Iosbridge
import NetworkExtension
import SwiftUI

@MainActor
final class VpnModel: ObservableObject {
    @Published var subscription = ""
    @Published var socksURL = ""
    @Published var expectedIP = ""
    @Published private(set) var vpnStatus: NEVPNStatus = .invalid
    @Published private(set) var health: Health?
    @Published private(set) var busy = false
    @Published private(set) var hasProfile = false
    @Published var notice: String?
    private var manager: NETunnelProviderManager?

    struct Health: Decodable {
        var state: String
        var ip: String
        var node: String
    }

    var isActive: Bool {
        switch vpnStatus {
        case .connecting, .connected, .reasserting, .disconnecting: return true
        default: return false
        }
    }

    var statusText: LocalizedStringKey {
        switch vpnStatus {
        case .connecting: return "Connecting"
        case .disconnecting: return "Disconnecting"
        case .reasserting: return "Reconnecting"
        case .connected:
            switch health?.state {
            case "healthy": return "Connected"
            case "checking": return "Checking VPN nodes"
            case "down": return "Fixed exit unavailable"
            default: return "Checking the fixed exit"
            }
        default: return "Disconnected"
        }
    }

    func load() async {
        do {
            if let profile = try ProfileStore.load() {
                subscription = profile.subscription
                socksURL = profile.socksURL
                expectedIP = profile.expectedIP
                hasProfile = true
            }
            manager = try await existingManager()
            readStatus()
        } catch {
            notice = error.localizedDescription
        }
    }

    private var providerBundleID: String {
        (Bundle.main.bundleIdentifier ?? "com.milesradford99.flclash.isp.ios") + ".PacketTunnel"
    }

    private func existingManager() async throws -> NETunnelProviderManager? {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        return managers.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerBundleID }
    }

    func save() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        let enteredSubscription = subscription.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredSocks = socksURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredIP = expectedIP.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            guard let url = URL(string: enteredSubscription), SubscriptionDownload.accepts(url) else {
                throw ProfileError.invalidSubscription
            }
            let previous = try ProfileStore.load()?.configuration
            let data = try await SubscriptionDownload.fetch(url)
            let configuration = try await Task.detached(priority: .userInitiated) {
                var error: NSError?
                guard let config = IosbridgeBuildProfile(data, enteredSocks, enteredIP, previous, &error) else {
                    if let error { throw error }
                    throw ProfileError.invalidConfiguration
                }
                return config
            }.value
            try ProfileStore.save(FixedIspProfile(
                subscription: enteredSubscription, socksURL: enteredSocks,
                expectedIP: enteredIP, configuration: configuration
            ))
            hasProfile = true
            notice = isActive ? "Configuration saved. It will apply when you reconnect." : "Configuration saved."
        } catch {
            notice = error.localizedDescription
        }
    }

    func toggleVPN() async {
        guard !busy else { return }
        notice = nil
        if isActive {
            manager?.connection.stopVPNTunnel()
            readStatus()
            return
        }
        busy = true
        defer { busy = false }
        do {
            guard try ProfileStore.load() != nil else { throw ProfileError.missing }
            let manager = try await existingManager() ?? NETunnelProviderManager()
            let settings = NETunnelProviderProtocol()
            settings.providerBundleIdentifier = providerBundleID
            settings.serverAddress = "FlClash ISP"
            settings.includeAllNetworks = true
            manager.protocolConfiguration = settings
            manager.localizedDescription = "FlClash ISP"
            manager.isEnabled = true
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            self.manager = manager
            try manager.connection.startVPNTunnel()
            readStatus()
        } catch {
            notice = error.localizedDescription
        }
    }

    func readStatus() {
        vpnStatus = manager?.connection.status ?? .invalid
        guard vpnStatus == .connected, let session = manager?.connection as? NETunnelProviderSession else {
            health = nil
            return
        }
        try? session.sendProviderMessage(Data("status".utf8)) { [weak self, weak session] response in
            Task { @MainActor in
                guard let self, self.manager?.connection === session,
                      self.manager?.connection.status == .connected else { return }
                self.health = response.flatMap { try? JSONDecoder().decode(Health.self, from: $0) }
            }
        }
    }
}

private final class SubscriptionDownload: NSObject, URLSessionTaskDelegate {
    static func accepts(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil &&
            url.user == nil && url.password == nil && url.fragment == nil
    }

    static func fetch(_ url: URL) async throws -> Data {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 15
        settings.timeoutIntervalForResource = 30
        let session = URLSession(configuration: settings, delegate: SubscriptionDownload(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        let limit = 16 << 20
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.expectedContentLength <= Int64(limit) else {
            throw ProfileError.download
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw ProfileError.download }
            data.append(byte)
        }
        return data
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(Self.accepts) == true ? request : nil)
    }
}
