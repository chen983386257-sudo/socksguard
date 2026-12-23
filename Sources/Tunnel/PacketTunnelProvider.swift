import NetworkExtension
import Tun2SocksKit
import Tun2SocksKitC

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

    private var logURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tunnel.log")
    }

    private var hevLogURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("hev.log")
    }

    private func log(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        guard let data = "\(stamp) \(message)\n".data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: logURL)
        }
    }

    // MARK: - Lifecycle

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        try? FileManager.default.removeItem(at: logURL)
        try? FileManager.default.removeItem(at: hevLogURL)
        log("startTunnel — iOS \(ProcessInfo.processInfo.operatingSystemVersionString)")

        guard let proto = protocolConfiguration as? NETunnelProviderProtocol,
              let config = proto.providerConfiguration,
              let host = config["host"] as? String, !host.isEmpty,
              let port = config["port"] as? Int, port > 0 else {
            log("ERROR: missing or invalid provider configuration")
            completionHandler(Self.error("Missing or invalid SOCKS5 server configuration"))
            return
        }
        let username = config["username"] as? String ?? ""
        let password = config["password"] as? String ?? ""
        let udpMode = config["udpMode"] as? String ?? "udp"
        log("config: \(host):\(port) udp=\(udpMode) auth=\(username.isEmpty ? "off" : "on")")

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
        settings.dnsSettings = NEDNSSettings(servers: ["198.18.0.2"])
        settings.mtu = 9000

        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                self.log("ERROR setTunnelNetworkSettings: \(error.localizedDescription)")
                completionHandler(error)
                return
            }
            self.log("network settings applied")
            // The utun fd backing packetFlow appears in this process once the
            // settings are applied — wait for it and log the outcome so a
            // missing fd (the failure Tun2SocksKit would silently hit) is visible.
            DispatchQueue.global(qos: .userInitiated).async {
                var fd: Int32?
                for attempt in 1...10 {
                    fd = self.findUtunFd()
                    if fd != nil { break }
                    self.log("utun fd not present yet (attempt \(attempt)/10)")
                    Thread.sleep(forTimeInterval: 0.5)
                }
                if let fd = fd {
                    self.log("utun fd \(fd) acquired")
                } else {
                    self.log("ERROR: utun fd never appeared in this process")
                }
                let yaml = Self.makeConfig(host: host, port: port,
                                           username: username, password: password,
                                           udpMode: udpMode,
                                           logPath: self.hevLogURL.path)
                self.log("starting tunnel core")
                self.stopping = false
                // Blocks until quit() is called or the core fatally errors.
                let code = Socks5Tunnel.run(withConfig: .string(content: yaml))
                self.log("tunnel core exited with code \(code)")
                DispatchQueue.main.async {
                    if !self.stopping {
                        self.cancelTunnelWithError(Self.error("Tunnel core exited (code \(code))"))
                    }
                }
            }
            completionHandler(nil)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        log("stopTunnel, reason \(reason.rawValue)")
        stopping = true
        Socks5Tunnel.quit()
        completionHandler()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        let command = String(data: messageData, encoding: .utf8) ?? "stats"
        if command == "log" {
            completionHandler?(readLogs().data(using: .utf8))
            return
        }
        let stats = Socks5Tunnel.stats
        let reply = "\(stats.up.bytes),\(stats.down.bytes)"
        completionHandler?(reply.data(using: .utf8))
    }

    override func sleep(completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    override func wake() {}

    // MARK: - Diagnostics

    private func readLogs() -> String {
        var output = ""
        if let data = try? Data(contentsOf: logURL),
           var text = String(data: data, encoding: .utf8) {
            if text.count > 20000 { text = String(text.suffix(20000)) }
            output += text
        }
        output += "\n--- tunnel core ---\n"
        if let data = try? Data(contentsOf: hevLogURL),
           var text = String(data: data, encoding: .utf8) {
            if text.count > 20000 { text = String(text.suffix(20000)) }
            output += text
        }
        return output
    }

    /// Same utun-fd scan Tun2SocksKit performs internally, duplicated here so
    /// startup can verify (and log) that the interface exists in this process.
    private func findUtunFd() -> Int32? {
        var ctlInfo = ctl_info()
        withUnsafeMutablePointer(to: &ctlInfo.ctl_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: $0.pointee)) {
                _ = strcpy($0, "com.apple.net.utun_control")
            }
        }
        for fd: Int32 in 0...1024 {
            var addr = sockaddr_ctl()
            var ret: Int32 = -1
            var len = socklen_t(MemoryLayout.size(ofValue: addr))
            withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    ret = getpeername(fd, $0, &len)
                }
            }
            if ret != 0 || addr.sc_family != AF_SYSTEM {
                continue
            }
            if ctlInfo.ctl_id == 0 {
                ret = ioctl(fd, CTLIOCGINFO, &ctlInfo)
                if ret != 0 {
                    continue
                }
            }
            if addr.sc_id == ctlInfo.ctl_id {
                return fd
            }
        }
        return nil
    }

    // MARK: - hev-socks5-tunnel config

    /// Low-memory profile per hev-socks5-tunnel's iOS recommendations.
    private static func makeConfig(host: String, port: Int,
                                   username: String, password: String,
                                   udpMode: String, logPath: String) -> String {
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
        mapdns:
          address: 198.18.0.2
          port: 53
          network: 100.64.0.0
          netmask: 255.192.0.0
          cache-size: 10000

        misc:
          task-stack-size: 24576
          tcp-buffer-size: 4096
          max-session-count: 768
          connect-timeout: 5000
          tcp-read-write-timeout: 60000
          udp-read-write-timeout: 60000
          log-file: \(logPath)
          log-level: debug
          limit-nofile: 65535
        """
        return yaml
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "SocksGuard", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}
