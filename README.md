# SocksGuard

A minimal iOS VPN app for jailbroken / TrollStore devices: **SOCKS5 only, with a
kill switch**. No accounts, no trackers, no other protocols — every byte of
device traffic goes through your SOCKS5 server or nowhere at all.

## Build without a Mac (GitHub Actions)

This repo builds itself: every push triggers a workflow that produces
`SocksGuard.tipa` as a downloadable artifact.

1. Push this folder to a GitHub repo (private is fine — free accounts get
   plenty of Actions minutes).
2. Open the repo → **Actions** tab → wait for the green checkmark (~5 min).
3. Click the run → download the **SocksGuard-tipa** artifact (a zip).
4. Unzip it, copy `SocksGuard.tipa` to your phone, install with TrollStore.

You can also download the artifact directly in Safari on the phone if you're
logged into GitHub there, and open it straight into TrollStore.

## Build on a Mac (alternative)

- Tunnel core: [hev-socks5-tunnel](https://github.com/heiher/hev-socks5-tunnel)
  via the [Tun2SocksKit](https://github.com/EbrahimTahernejad/Tun2SocksKit)
  Swift wrapper (fetched automatically by Swift Package Manager)
- UI: one screen — server, port, optional username/password, connect
- Kill switch: Apple's `includeAllNetworks` — iOS drops all traffic whenever the
  tunnel is down. The design is also fail-closed: the tunnel's only egress is
  the SOCKS5 server, so a dead proxy means dead internet, never leaked traffic.

## Requirements

- A Mac with Xcode installed
- Homebrew packages: `brew install xcodegen ldid`
- A jailbroken device with **TrollStore** (any iOS 15.0+ device TrollStore
  supports), or a paid Apple developer account if you want to sign it normally
- A SOCKS5 server (host + port; username/password optional). UDP associate
  support on the server is recommended but optional.

## Build

```bash
cd SocksGuard
chmod +x build.sh
./build.sh
```

This produces `SocksGuard.tipa` in the project folder. AirDrop (or otherwise
copy) it to the phone and open it with **TrollStore** to install.

If Swift Package Manager fails to resolve Tun2SocksKit (e.g. the pinned
version tag disappeared upstream), edit `project.yml` and replace

```yaml
    from: 5.16.0
```

with

```yaml
    branch: main
```

then re-run `./build.sh`.

## First run

1. Open SocksGuard, enter your server host and port (auth if needed).
2. Tap **Connect**. iOS will ask *"SocksGuard Would Like to Add VPN
   Configurations"* — tap **Allow**.
3. The status dot turns green and live ↑/↓ traffic counters appear.

## Options

- **Kill switch** (on by default) — all traffic is blocked whenever the tunnel
  is not running. Test it: connect, then stop your SOCKS5 server (or point the
  app at a wrong port). All internet access should die, including DNS.
- **Allow local network** — keeps LAN traffic (AirDrop, printers, local
  devices) outside the tunnel. Implies the kill switch stays on for everything
  else.
- **Always-on VPN** — iOS auto-connects the tunnel on every network change and
  after reboot, and keeps trying to bring it back if it drops.
- **UDP over TCP (fallback)** — use this if your SOCKS5 server does not support
  UDP associate (symptom: TCP works, DNS/QUIC times out). Slower, but works
  with any server.

## Notes / limits

- IPv6 is routed into the tunnel as well, so it can't leak around the proxy.
  If your SOCKS5 server has no IPv6 egress, IPv6-only destinations will simply
  fail (closed), never bypass.
- DNS servers are fixed to 1.1.1.1 / 8.8.8.8 and travel through the tunnel.
- The VPN profile can also be toggled from Settings → VPN once added.
- To remove the VPN profile: delete the app, or Settings → VPN → (i) → Delete.
