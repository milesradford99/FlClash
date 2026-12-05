import Foundation
import Iosbridge
import Network
import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let lifecycle = DispatchQueue(label: "flclash.isp.lifecycle")
    private let output = DispatchQueue(label: "flclash.isp.output", qos: .userInitiated)
    private var tunnel: IosbridgeTunnel?
    private var pathMonitor: NWPathMonitor?
    private var pendingStart: UUID?

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        lifecycle.async {
            do {
                guard self.tunnel == nil, self.pendingStart == nil else {
                    throw ProfileError.unavailable
                }
                guard let profile = try ProfileStore.load() else { throw ProfileError.missing }
                let home = try FileManager.default.url(
                    for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
                ).appendingPathComponent("FixedISP", isDirectory: true)
                try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
                let start = UUID()
                self.pendingStart = start
                self.setTunnelNetworkSettings(self.settings()) { error in
                    self.lifecycle.async {
                        guard self.pendingStart == start else {
                            completionHandler(CancellationError())
                            return
                        }
                        self.pendingStart = nil
                        do {
                            if let error { throw error }
                            var startError: NSError?
                            guard let tunnel = IosbridgeStartTunnel(home.path, profile.configuration, &startError) else {
                                if let startError { throw startError }
                                throw ProfileError.unavailable
                            }
                            self.tunnel = tunnel
                            self.receive(tunnel)
                            self.writePackets(from: tunnel)
                            self.watchNetwork(for: tunnel)
                            completionHandler(nil)
                        } catch {
                            completionHandler(error)
                        }
                    }
                }
            } catch {
                completionHandler(error)
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        lifecycle.async {
            self.pendingStart = nil
            self.pathMonitor?.cancel()
            self.pathMonitor = nil
            let stopped = self.tunnel
            self.tunnel = nil
            stopped?.stop()
            completionHandler()
        }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        lifecycle.async {
            guard messageData == Data("status".utf8) else {
                completionHandler?(nil)
                return
            }
            completionHandler?(self.tunnel?.status())
        }
    }

    private func settings() -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [.default()]
        settings.ipv4Settings = ipv4
        let ipv6 = NEIPv6Settings(addresses: ["fd18:18::1"], networkPrefixLengths: [64])
        ipv6.includedRoutes = [.default()]
        settings.ipv6Settings = ipv6
        let dns = NEDNSSettings(servers: ["198.18.0.2", "fd18:18::2"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        settings.mtu = 1500
        return settings
    }

    private func receive(_ tunnel: IosbridgeTunnel) {
        packetFlow.readPackets { [weak self] packets, _ in
            guard let self else { return }
            self.lifecycle.async {
                guard self.tunnel === tunnel else { return }
                packets.forEach { tunnel.input($0) }
                self.receive(tunnel)
            }
        }
    }

    private func writePackets(from tunnel: IosbridgeTunnel) {
        output.async { [weak self] in
            while let packet = tunnel.readPacket(), let first = packet.first {
                guard let self else { return }
                let family = first >> 4
                guard family == 4 || family == 6 else { continue }
                let number = NSNumber(value: family == 4 ? AF_INET : AF_INET6)
                self.packetFlow.writePackets([packet], withProtocols: [number])
            }
        }
    }

    private func watchNetwork(for tunnel: IosbridgeTunnel) {
        let monitor = NWPathMonitor()
        var previous: Network.NWPath?
        monitor.pathUpdateHandler = { [weak self, weak tunnel] path in
            guard let self, let tunnel, self.tunnel === tunnel else { return }
            if let previous, previous != path, path.status == .satisfied {
                tunnel.networkChanged()
            }
            previous = path
        }
        pathMonitor = monitor
        monitor.start(queue: lifecycle)
    }
}
