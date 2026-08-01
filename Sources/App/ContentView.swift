import SwiftUI
import NetworkExtension

struct ContentView: View {
    @ObservedObject private var vpn = VPNManager.shared

    @State private var host = ""
    @State private var port = "1080"
    @State private var username = ""
    @State private var password = ""
    @State private var udpOverTCP = false
    @State private var killswitch = true
    @State private var allowLAN = false
    @State private var alwaysOn = false
    @State private var errorMessage: String?
    @State private var diagnosticLog = ""

    private var isConnected: Bool {
        vpn.status == .connected || vpn.status == .connecting || vpn.status == .reasserting
    }

    private var statusText: String {
        switch vpn.status {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .reasserting: return "Reconnecting…"
        case .disconnecting: return "Disconnecting…"
        case .disconnected: return "Disconnected"
        case .invalid: fallthrough
        @unknown default: return "Not configured"
        }
    }

    private var canConnect: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && Int(port) != nil
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("SOCKS5 Server")) {
                    TextField("Host (IP or domain)", text: $host)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("Port", text: $port)
                        .keyboardType(.numberPad)
                }

                Section(header: Text("Authentication (optional)")) {
                    TextField("Username", text: $username)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    SecureField("Password", text: $password)
                }

                Section(header: Text("Options"),
                        footer: Text("Kill switch blocks all internet traffic whenever the tunnel is down — nothing reaches the network except through your SOCKS5 server.")) {
                    Toggle("Kill switch", isOn: $killswitch)
                    Toggle("Allow local network", isOn: $allowLAN)
                    Toggle("Always-on VPN", isOn: $alwaysOn)
                    Toggle("UDP over TCP (fallback)", isOn: $udpOverTCP)
                }

                Section {
                    Button(action: toggleConnection) {
                        HStack {
                            Spacer()
                            Text(isConnected ? "Disconnect" : "Connect")
                                .font(.headline)
                                .foregroundColor(canConnect || isConnected ? .white : .gray)
                            Spacer()
                        }
                    }
                    .listRowBackground(isConnected ? Color.red : (canConnect ? Color.blue : Color(.systemGray4)))
                    .disabled(!isConnected && !canConnect)
                }

                Section(header: Text("Status")) {
                    HStack {
                        Circle()
                            .fill(isConnected ? Color.green : Color.gray)
                            .frame(width: 10, height: 10)
                        Text(statusText)
                        Spacer()
                        if !vpn.statsText.isEmpty {
                            Text(vpn.statsText)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                    if let errorMessage = errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                Section(header: Text("Diagnostics")) {
                    Button(diagnosticLog.isEmpty ? "Load tunnel log" : "Refresh tunnel log") {
                        vpn.fetchTunnelLog { text in
                            diagnosticLog = text
                        }
                    }
                    if !diagnosticLog.isEmpty {
                        ScrollView {
                            Text(diagnosticLog)
                                .font(.system(.caption2, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 220)
                        Button("Copy log") {
                            UIPasteboard.general.string = diagnosticLog
                        }
                    }
                }
            }
            .navigationTitle("SocksGuard")
            .onAppear {
                vpn.load {
                    let config = vpn.currentConfig()
                    if !config.host.isEmpty {
                        host = config.host
                        port = String(config.port)
                        username = config.username
                        password = config.password
                        udpOverTCP = config.udpMode == "tcp"
                        killswitch = config.killswitch
                        allowLAN = config.allowLAN
                        alwaysOn = config.alwaysOn
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func toggleConnection() {
        errorMessage = nil
        if isConnected {
            vpn.disconnect()
            return
        }
        var config = SocksConfig()
        // Accept pasted values like "socks5://user:pass@1.2.3.4:1080/" gracefully:
        // strip scheme, credentials and path, and adopt an embedded port.
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = cleanHost.range(of: "://") {
            cleanHost = String(cleanHost[range.upperBound...])
        }
        if let at = cleanHost.lastIndex(of: "@") {
            cleanHost = String(cleanHost[cleanHost.index(after: at)...])
        }
        if let slash = cleanHost.firstIndex(of: "/") {
            cleanHost = String(cleanHost[..<slash])
        }
        if !cleanHost.hasPrefix("["),
           let colon = cleanHost.lastIndex(of: ":"),
           let embeddedPort = Int(cleanHost[cleanHost.index(after: colon)...]) {
            cleanHost = String(cleanHost[..<colon])
            if port.isEmpty || port == "1080" {
                port = String(embeddedPort)
            }
        }
        config.host = cleanHost
        config.port = Int(port) ?? 1080
        config.username = username
        config.password = password
        config.udpMode = udpOverTCP ? "tcp" : "udp"
        config.killswitch = killswitch
        config.allowLAN = allowLAN
        config.alwaysOn = alwaysOn
        vpn.connect(with: config) { error in
            errorMessage = error
        }
    }
}
