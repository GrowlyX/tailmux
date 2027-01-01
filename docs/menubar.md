# Menu bar app

<img src="panel-dark.png" width="340" alt="menu bar panel">

```sh
tailmux bar
```

tailmux.app has the menu bar app, the daemon and the CLI inside
([install](install.md#macos)). **Start tailmux** installs the daemon as a
service that starts with the Mac. Enable **Open at login** in the settings to
start the menu bar app too.

- **Icon**: Tailscale's 3×3 dot grid, with one dot lit per connected tailnet.
  Dots fill in the order that draws Tailscale's "T", so five tailnets spell the
  logo. The grid dims when the daemon isn't running.
- **Switches**: turning a tailnet off works like `tailscale down` for that one
  tailnet. Its routes and names drop out immediately, it keeps its login, and
  tailmux remembers the choice.
- **Updates**: the app [updates itself](updates.md), and the daemon restarts
  on the new version. **Check now** in the settings looks for one right away.
- **Exit node**: the row under the tailnets shows the chosen exit node and
  opens a menu like the official app's: **None**, your own exit nodes per
  tailnet, then Mullvad by country and city, each with **Best available**
  (the highest-priority node online, or the highest priority if none report
  presence). The choice applies right away. Everything no tailnet claims then
  leaves through it; the local network stays direct. In TUN mode that covers
  every app, in proxy mode only apps using the proxy. If the exit node can't
  be used, the row turns orange with the reason, and that traffic is blocked
  rather than sent direct. The main window's **Exit node** page draws the
  path traffic takes, and picks a device, a country, or one of its cities or
  servers.
- **Charts**: two minutes of per-tailnet throughput, plus a sparkline and the
  current rate on each row. Hover a row for its routes and byte totals.

## Dashboard

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="macos-dark.png">
  <img src="macos-light.png" width="980" alt="The macOS dashboard showing four connected tailnets and a Stockholm exit node">
</picture>

Click the gear in the panel to open the dashboard. The overview shows the
last two minutes of traffic, one color per tailnet. Click a gauge to manage
tailnets or browse devices. **All logs** opens the searchable service log.

**Tailnets** shows one card per tailnet: a dot per device, lit when it's
online, and its live traffic. A tailnet that needs a login or a signature says
so on its card. Click the dots to see its devices.

Press **⌘K** to find a page or device. Click a device in Devices to copy its
name, or its IP to copy that; the context menu has the full DNS name. The tiles
narrow the list to one tailnet, and offline devices fold away under each.

To build it by hand, run `macos/build-app.sh`. It needs Go and the Command Line Tools.

## API

The app uses the daemon's local HTTP API (the `http` address, default `127.0.0.1:1056`):

| Endpoint | |
| --- | --- |
| `GET /status` | Tailnets, routes, conflicts, TUN state, the exit node (`exit_node`) |
| `GET /stats` | Per-tailnet byte counters and 120 one-second rate samples |
| `GET /resolve?host=` | Routing decision for one destination |
| `GET /proxy.pac` | The PAC file |
| `GET /peers` | Every device in every tailnet |
| `GET /lock` | `[{"tailnet", "lock"}]`: Tailnet Lock per tailnet (`enabled`, `signed`, `node_key`, `public_key`, `sign_command`); `lock` is null when it's off. `/status` carries the same per tailnet |
| `GET /exit-nodes` | `{"current", "nodes"}`: the exit node in use, and every device offering itself as one (own first, then by country, city and priority) |
| `PUT /exit-node` | Body `{"tailnet": "home", "node": "<fqdn or id>"}` picks one, `{}` turns it off; applies live. Requires `X-Tailmux` |
| `POST /update` | Install the latest release now; progress shows in `/status` |
| `POST /tailnets/{name}/enable`, `/disable` | Requires an `X-Tailmux` header, which blocks cross-site requests |
| `/tailnets/{name}/localapi/...` | That tailnet's own LocalAPI, for [`tailmux cli`](cli.md). Requires `X-Tailmux` |
| `PATCH /tailnets/{name}` | `{"shields_up":true,"peer_only":false,"no_dns_override":true}`, all optional: changes those policies now and saves them; the tailnet reconnects on the same login. An `ephemeral` tailnet answers 409: stopping it signs it out. Requires `X-Tailmux` |
| `POST /tailnets/{name}/logout` | Signs this device out of the tailnet and starts a new login; the reply carries `auth_url` when there is one. Requires `X-Tailmux` |
