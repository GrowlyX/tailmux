<p align="center">
  <img src="docs/banner.svg" alt="tailmux: be on all your tailnets at once, next to its menu bar panel showing four tailnets with switches, live throughput and a Mullvad exit node" width="100%">
</p>

<p align="center">
  <a href="https://github.com/GrowlyX/tailmux/actions/workflows/ci.yml"><img src="https://github.com/GrowlyX/tailmux/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/GrowlyX/tailmux/releases/latest"><img src="https://img.shields.io/github/v/release/GrowlyX/tailmux" alt="latest release"></a>
</p>

**tailmux connects one computer to multiple Tailscale tailnets at the same time.**
This is GrowlyX/tailmux, the open-source multi-tailnet client.

Tailscale's client joins one tailnet at a time; fast user switching swaps
between them. tailmux joins them all and sends each connection to the tailnet
that owns it, so your work, home and client tailnets are all reachable at once,
with no switching. It's free and open source (BSD-3), for macOS, Windows and Linux.

```sh
brew install growlyx/tap/tailmux
tailmux setup                        # add tailnets, log in
sudo brew services start tailmux     # every app can now reach every tailnet
```

`ssh db.home`, `curl http://grafana.work`, `psql -h db.corp.internal`: names
and subnets from every tailnet work side by side, even when two tailnets use the same IPs.

## What it does

- **Every tailnet at once.** Each tailnet gets its own Tailscale node inside one
  daemon, with its own login. Tailscale and [Headscale](docs/setup.md#the-config-file)
  tailnets can be mixed.
- **Every app, no proxy settings.** [TUN mode](docs/tun.md) routes tailnet
  names, MagicDNS, split DNS and subnet routes for the whole machine.
  [Proxy mode](docs/proxy.md) (SOCKS5, HTTP, PAC) works without root.
- **Overlapping IPs.** Every tailnet numbers its devices from `100.64.0.0/10`.
  When two tailnets use the same address, each name still reaches the right
  device ([how](docs/routing.md#collisions)).
- **Exit nodes**, your own or [Mullvad's](docs/exit-nodes.md), for traffic
  outside your tailnets: every app in TUN mode, proxied apps in proxy mode.
- **A menu bar app** on [macOS](docs/menubar.md) and a [tray app](docs/desktop.md)
  on Windows and Linux, with a switch per tailnet.
- **The `tailscale` CLI per tailnet**: `tailmux cli -profile work status` ([more](docs/cli.md)).

How it compares with fast user switching, running several `tailscaled`
instances, device sharing and Headscale: [docs/comparison.md](docs/comparison.md).

## Docs

- [Install](docs/install.md): macOS (Homebrew), Windows, Linux (`.deb`, `.rpm`, AppImage, Alpine, Arch, or from source), service modes
- [Setup and config](docs/setup.md): the `tailmux setup` TUI and every config key
- [Routing](docs/routing.md): how tailmux picks a tailnet, and what happens on conflicts
- [TUN mode](docs/tun.md): proxy-free, for every app
- [Proxy mode](docs/proxy.md): SOCKS5, HTTP, PAC, ssh, kubectl
- [Exit nodes](docs/exit-nodes.md): your own or Mullvad's, for everything else
- [The tailscale CLI](docs/cli.md): `tailmux cli -profile work configure kubeconfig ...`, or `-profile '*'` for every tailnet
- [Menu bar app](docs/menubar.md): macOS panel and window, local API
- [Desktop app](docs/desktop.md): the same for Windows and Linux
- [Updates](docs/updates.md): automatic, and how to turn that off
- [Development](docs/development.md): the in-process test lab, CI, releases
- [Compared with other options, and FAQ](docs/comparison.md): fast user switching, a second `tailscaled`, device sharing, Headscale
