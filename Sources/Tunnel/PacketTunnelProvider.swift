import NetworkExtension
import Tun2SocksKit

/// Packet tunnel that routes all device traffic through a single SOCKS5 server.
///
/// Fail-closed by design: every packet enters this tunnel and the tunnel's only
/// egress is the SOCKS5 server. If the server is unreachable, proxied connections
/// simply fail — nothing leaks. Combined with `includeAllNetworks` (set by the
/// app when the kill switch is on), iOS also drops all traffic while the tunnel
/// itself is down.
final class PacketTunnelProvider: NEPacketTunnelProvider {

    /// False once the user/system asked us to stop, so a `Socks5Tunnel.run`
    /// return is not mistaken for a crash.
    private var stopping = false

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        guard let proto = protocolConfiguration as? NETunnelProviderProtocol,
              let config = proto.providerConfiguration,
              let host = config["host"] as? String, !host.isEmpty,
              let port = config["port"] as? Int, port > 0 else {
            completionHandler(Self.error("Missing or invalid SOCKS5 server configuration"))
            return
        }
        let username = config["username"] as? String ?? ""
        let password = config["password"] as? String ?? ""
        let udpMode = config["udpMode"] as? String ?? "udp"

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: host)

        // Claim all IPv4 traffic.
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        ipv4.excludedRoutes = []
        settings.ipv4Settings = ipv4

        // Claim all IPv6 traffic too, so it cannot leak past the tunnel.
        let ipv6 = NEIPv6Settings(addresses: ["fc00::1"], networkPrefixLengths: [64])
        ipv6.includedRoutes = [NEIPv6Route.default()]
        ipv6.excludedRoutes = []
        settings.ipv6Settings = ipv6

        // DNS goes through the tunnel like everything else.
        settings.dnsSettings = NEDNSSettings(servers: ["1.1.1.1", "8.8.8.8"])
        settings.mtu = 9000

        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                completionHandler(error)
                return
            }
            let yaml = Self.makeConfig(host: host, port: port,
                                       username: username, password: password,
                                       udpMode: udpMode)
            self.stopping = false
            // The utun fd backing packetFlow now exists in this process;
            // Socks5Tunnel finds it and blocks until quit() is called.
            DispatchQueue.global(qos: .userInitiated).async {
                let code = Socks5Tunnel.run(withConfig: .string(content: yaml))
                DispatchQueue.main.async {
                    if !self.stopping {
                        self.cancelTunnelWithError(Self.error("Tunnel core exited (code \(code)) — check server address, port and credentials"))
                    }
                }
            }
            completionHandler(nil)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        stopping = true
        Socks5Tunnel.quit()
        completionHandler()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        let stats = Socks5Tunnel.stats
        let reply = "\(stats.up.bytes),\(stats.down.bytes)"
        completionHandler?(reply.data(using: .utf8))
    }

    override func sleep(completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    override func wake() {}

    // MARK: - hev-socks5-tunnel config

    /// Low-memory profile per hev-socks5-tunnel's iOS recommendations.
    private static func makeConfig(host: String, port: Int,
                                   username: String, password: String,
                                   udpMode: String) -> String {
        var yaml = """
        tunnel:
          mtu: 9000
          ipv4: 198.18.0.1
          ipv6: 'fc00::1'

        socks5:
          address: \(host)
          port: \(port)
          udp: '\(udpMode)'

        """
        if !username.isEmpty {
            yaml += "  username: '\(username.replacingOccurrences(of: "'", with: "''"))'\n"
            yaml += "  password: '\(password.replacingOccurrences(of: "'", with: "''"))'\n"
        }
        yaml += """
        misc:
          task-stack-size: 24576
          tcp-buffer-size: 4096
          max-session-count: 768
          connect-timeout: 5000
          tcp-read-write-timeout: 60000
          udp-read-write-timeout: 60000
          log-file: stderr
          log-level: error
          limit-nofile: 65535
        """
        return yaml
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "SocksGuard", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}
