import Foundation
import NetworkExtension

struct SocksConfig {
    var host: String = ""
    var port: Int = 1080
    var username: String = ""
    var password: String = ""
    /// "udp" = UDP associate relay, "tcp" = UDP-in-TCP fallback for servers without UDP support
    var udpMode: String = "udp"
    /// Kill switch: if on, iOS drops ALL traffic whenever the tunnel is not up.
    var killswitch: Bool = true
    /// Keep local-network traffic (AirDrop, printers) outside the tunnel.
    var allowLAN: Bool = false
    /// Auto-connect on demand and keep the tunnel up across reboots/network changes.
    var alwaysOn: Bool = false
}

final class VPNManager: ObservableObject {
    static let shared = VPNManager()

    @Published private(set) var status: NEVPNStatus = .invalid
    @Published var statsText: String = ""

    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?
    private var statsTimer: Timer?

    private init() {}

    func load(completion: (() -> Void)? = nil) {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.manager = managers?.first ?? NETunnelProviderManager()
                self.updateStatus()
                if self.statusObserver == nil {
                    self.statusObserver = NotificationCenter.default.addObserver(
                        forName: .NEVPNStatusDidChange,
                        object: self.manager?.connection,
                        queue: .main
                    ) { [weak self] _ in
                        self?.updateStatus()
                    }
                }
                completion?()
            }
        }
    }

    private func updateStatus() {
        status = manager?.connection.status ?? .invalid
        if status == .connected {
            startStatsPolling()
        } else {
            stopStatsPolling()
        }
    }

    func currentConfig() -> SocksConfig {
        var config = SocksConfig()
        guard let proto = manager?.protocolConfiguration as? NETunnelProviderProtocol,
              let dict = proto.providerConfiguration else { return config }
        config.host = dict["host"] as? String ?? ""
        config.port = dict["port"] as? Int ?? 1080
        config.username = dict["username"] as? String ?? ""
        config.password = dict["password"] as? String ?? ""
        config.udpMode = dict["udpMode"] as? String ?? "udp"
        config.killswitch = proto.includeAllNetworks && !proto.excludeLocalNetworks
        config.allowLAN = proto.excludeLocalNetworks
        config.alwaysOn = manager?.isOnDemandEnabled ?? false
        return config
    }

    /// Applies the config, saves the VPN profile, and starts the tunnel.
    /// Calls completion with nil on success, or an error message.
    func connect(with config: SocksConfig, completion: @escaping (String?) -> Void) {
        let apply: (NETunnelProviderManager) -> Void = { mgr in
            let proto = NETunnelProviderProtocol()
            proto.providerConfiguration = [
                "host": config.host,
                "port": config.port,
                "username": config.username,
                "password": config.password,
                "udpMode": config.udpMode,
            ]
            proto.serverAddress = "\(config.host):\(config.port)"
            // excludeLocalNetworks requires includeAllNetworks.
            proto.includeAllNetworks = config.killswitch || config.allowLAN
            proto.excludeLocalNetworks = config.allowLAN
            mgr.protocolConfiguration = proto
            mgr.localizedDescription = "SocksGuard"
            mgr.isEnabled = true
            if config.alwaysOn {
                let rule = NEOnDemandRuleConnect()
                rule.interfaceTypeMatch = .any
                mgr.onDemandRules = [rule]
            } else {
                mgr.onDemandRules = []
            }
            mgr.isOnDemandEnabled = config.alwaysOn
            mgr.saveToPreferences { error in
                if let error = error {
                    DispatchQueue.main.async { completion(error.localizedDescription) }
                    return
                }
                mgr.loadFromPreferences { error in
                    if let error = error {
                        DispatchQueue.main.async { completion(error.localizedDescription) }
                        return
                    }
                    do {
                        try mgr.connection.startVPNTunnel()
                        DispatchQueue.main.async { completion(nil) }
                    } catch {
                        DispatchQueue.main.async { completion(error.localizedDescription) }
                    }
                }
            }
        }
        if let manager = manager {
            apply(manager)
        } else {
            load { [weak self] in
                if let mgr = self?.manager {
                    apply(mgr)
                } else {
                    completion("Could not load VPN configuration")
                }
            }
        }
    }

    func disconnect() {
        manager?.connection.stopVPNTunnel()
    }

    /// Asks the running tunnel extension for its diagnostic log.
    func fetchTunnelLog(completion: @escaping (String) -> Void) {
        guard let session = manager?.connection as? NETunnelProviderSession,
              status != .disconnected, status != .invalid else {
            completion("The tunnel is not running, so its log cannot be fetched. Tap Connect first, wait ~10 seconds (even if it never shows Connected), then try again.")
            return
        }
        do {
            try session.sendProviderMessage("log".data(using: .utf8)!) { data in
                DispatchQueue.main.async {
                    completion(data.flatMap { String(data: $0, encoding: .utf8) } ?? "(empty log)")
                }
            }
        } catch {
            completion("Could not reach the tunnel extension: \(error.localizedDescription)")
        }
    }

    // MARK: - Live traffic stats (queried from the tunnel extension)

    private func startStatsPolling() {
        guard statsTimer == nil else { return }
        statsTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.pollStats()
        }
    }

    private func stopStatsPolling() {
        statsTimer?.invalidate()
        statsTimer = nil
        statsText = ""
    }

    private func pollStats() {
        guard let session = manager?.connection as? NETunnelProviderSession else { return }
        do {
            try session.sendProviderMessage(Data()) { [weak self] data in
                guard let self = self, let data = data,
                      let text = String(data: data, encoding: .utf8) else { return }
                let parts = text.split(separator: ",").compactMap { Int64($0) }
                guard parts.count == 2 else { return }
                let formatter = ByteCountFormatter()
                formatter.countStyle = .binary
                DispatchQueue.main.async {
                    self.statsText = "↑ \(formatter.string(fromByteCount: parts[0]))  ↓ \(formatter.string(fromByteCount: parts[1]))"
                }
            }
        } catch {
            // Extension not reachable yet; retry on next tick.
        }
    }
}
