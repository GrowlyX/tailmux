<p align="center">
  <a href="https://growlyx.github.io/tailmux/">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/banner-dark.png">
      <img src="docs/banner-light.png" alt="tailmux — All your tailnets, all at once. The dashboard shows four Tailscale networks on one computer." width="100%">
    </picture>
  </a>
</p>

<p align="center">
  <a href="https://growlyx.github.io/tailmux/">Website</a> ·
  <a href="docs/install.md">Install</a> ·
  <a href="docs/setup.md">Setup guide</a> ·
  <a href="https://github.com/GrowlyX/tailmux/releases/latest">Downloads</a>
</p>

<p align="center">
  <a href="https://github.com/GrowlyX/tailmux/actions/workflows/ci.yml"><img src="https://github.com/GrowlyX/tailmux/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/GrowlyX/tailmux/releases/latest"><img src="https://img.shields.io/github/v/release/GrowlyX/tailmux" alt="latest release"></a>
</p>

**tailmux connects one computer to multiple Tailscale tailnets at once.**
SSH into `db.home` while watching `grafana.work` in your browser. Each
tailnet keeps its own login, and each name reaches the right device even
when two networks use the same IP address.

Free and open source under the [BSD 3-Clause license](LICENSE) for macOS,
Windows, and Linux. You can mix Tailscale and Headscale networks.

## Quick start

On macOS, install the app with Homebrew, or download the `.dmg` from
[Releases](https://github.com/GrowlyX/tailmux/releases/latest). Open tailmux,
click **Start tailmux**, and add your tailnets.

```sh
brew install --cask growlyx/tap/tailmux-app
```

For [Windows](docs/install.md#windows) and [Linux](docs/install.md#linux),
download a desktop installer from [Releases](https://github.com/GrowlyX/tailmux/releases/latest)
and choose **Install service** in the app.

## Using tailmux

- **Find a device.** Press **⌘K** on Mac or **Ctrl+K** on Windows and Linux.
  Search by name or IP, then click the address to copy it.
- **Choose which apps connect.** Use [TUN mode](docs/tun.md) for the whole
  computer or [SOCKS5 and HTTP proxies](docs/proxy.md) for individual apps.
- **Pause a tailnet.** Its routes and names drop out until you turn it back
  on. You keep your login.
- **Route internet traffic.** Choose an [exit node](docs/exit-nodes.md)
  from your devices or Mullvad locations.
- **Check a single tailnet.** Run `tailmux cli -profile work status` to use the
  [Tailscale CLI](docs/cli.md) with your work account.

## Docs

- [Install](docs/install.md): macOS (`.dmg`, Homebrew), Windows, Linux (`.deb`, `.rpm`, AppImage, Alpine, Arch, or from source), service modes
- [Setup and config](docs/setup.md): the `tailmux setup` TUI and every config key
- [Routing](docs/routing.md): how tailmux picks a tailnet, and what happens on conflicts
- [TUN mode](docs/tun.md): proxy-free, for every app
- [Proxy mode](docs/proxy.md): SOCKS5, HTTP, PAC, ssh, kubectl
- [Exit nodes](docs/exit-nodes.md): your own or Mullvad's, for everything else
- [The tailscale CLI](docs/cli.md): `tailmux cli -profile work configure kubeconfig ...`, or `-profile '*'` for every tailnet
- [Menu bar app](docs/menubar.md): macOS panel and window, local API
- [Desktop app](docs/desktop.md): the same for Windows and Linux
- [iOS app](docs/ios.md): tailmux on iPhone and iPad, as a VPN or as a remote for your Mac
- [iOS privacy policy](docs/privacy.md): what the iPhone app sends, and to whom
- [Testing on an iPhone](docs/ios-device-test.md): memory and reliability on a real device
- [App Review](docs/app-review.md): what Apple's reviewers need to test the iOS app
- [Updates](docs/updates.md): automatic, and how to turn that off
- [Development](docs/development.md): the in-process test lab, CI, releases
- [Compared with other options, and FAQ](docs/comparison.md): fast user switching, a second `tailscaled`, device sharing, Headscale
