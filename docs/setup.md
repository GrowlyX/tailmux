# Setup and config

## `tailmux setup`

A terminal UI for everything in the config:

```
 tailmux setup   /opt/homebrew/etc/tailmux/config.json

▸ 1  work               tailscale              browser   ● connected (12/15 online)
  2  home               tailscale              browser   ! needs login
  3  lab                headscale.example.com  auth key  · not joined

  TUN mode  on (runs as root)     proxies 127.0.0.1:1055  127.0.0.1:1056
  daemon    running

  a add · e edit · d delete · J/K reorder · t TUN · p pins · o options · l log in · s save · q quit
```

- **l** logs in. Each tailnet that needs it shows a login URL; press enter to
  open it. Sign in with the account that owns *that* tailnet. The screen goes
  green as each one connects. If the daemon is running, the login goes through
  it. Otherwise setup brings the tailnets up itself just long enough to log in.
  On that screen **x** logs the selected tailnet out and starts a new login,
  to switch accounts or fix a login that went to the wrong tailnet.
- **e** renames a tailnet without losing its login: the login stays with the
  tailnet, not the name. To swap two names, rename through a spare one.
- **d** removes a tailnet. Adding it back later needs a new login.
- **J/K** reorders. Earlier tailnets win ties (see [routing](routing.md)).
- **p** edits pins, one per line: `10.0.0.0/24 = home`.
- **o** sets the device name, the proxy ports, whether TUN mode takes
  `100.64.0.0/10`, and whether updates install themselves.

Each tailnet sees this machine as a new device, `tailmux-<hostname>`.
Consider turning off key expiry for it in the admin console.

## Tailnet Lock

On a tailnet with [Tailnet Lock](https://tailscale.com/kb/1226/tailnet-lock),
a new device only becomes reachable once a trusted ("signing") device signs
it. tailmux's device is no exception. Until it's signed, it's logged in but
the tailnet's other devices ignore it, so tailmux claims none of that
tailnet's names or routes, and shows it as **Needs signing**:

```sh
tailmux lock          # every tailnet: off, signed, or the command that signs this device
tailmux status        # also prints the command for any tailnet that needs it
```

On a signing device, run the command it prints:

```sh
tailscale lock sign nodekey:… tlpub:…
```

The tailnet comes up within a few seconds. The menu bar and desktop apps
show the same command with a **Copy** button; clicking the tailnet in the
panel copies it too.

To skip the signing step, give the tailnet a pre-signed auth key. Create an
auth key in the admin console, run `tailscale lock sign tskey-auth-…` on a
signing device, and use what it prints as that tailnet's `auth_key`.

## The config file

`tailmux setup` writes this for you, in `~/.config/tailmux/config.json` or the
path from Homebrew's formula. `tailmux service install` copies it once. From
then on setup edits the service's config, which on Linux and Windows needs
`sudo` or an Administrator terminal.

It's plain JSON if you'd rather edit it by hand:

```json
{
  "tailnets": [
    { "name": "work" },
    { "name": "home", "auth_key": "env:TS_HOME_AUTHKEY" },
    { "name": "lab", "control_url": "https://headscale.example.com" }
  ],
  "pins": { "10.0.0.0/24": "home", "corp.internal": "work" },
  "tun": { "enabled": true }
}
```

| Key | Default | |
| --- | --- | --- |
| `tailnets[].name` | required | Short label. Also a DNS suffix: `web.home` |
| `tailnets[].auth_key` | empty: browser login | Literal key, or `env:VAR` |
| `tailnets[].control_url` | Tailscale | Headscale or another control server |
| `tailnets[].hostname` | top-level `hostname` | Per-tailnet device name |
| `tailnets[].ephemeral` | `false` | Device disappears when tailmux stops |
| `tailnets[].state` | set when added | Folder in `state_dir` holding the login. Keeps the login through a rename; don't copy it between tailnets |
| `tailnets[].serve` | none | Services on this machine to share with the tailnet ([below](#sharing-services-from-this-machine)) |
| `tailnets[].peer_only` | `false` | Ignore advertised subnets, split DNS and global nameservers. Install only the MagicDNS suffix for this tailnet in the OS. |
| `tailnets[].no_dns_override` | `false` | Ignore this tailnet's "Override local DNS", so names no tailnet claims keep using your own DNS. MagicDNS, split DNS and subnets still work |
| `tailnets[].shields_up` | `false` | Block every incoming connection from this tailnet, whatever its ACLs say ([below](#incoming-connections)) |
| `hostname` | `tailmux-<host>` | Device name in every tailnet |
| `pins` | none | CIDR or domain → tailnet, for contested routes |
| `socks5` | `127.0.0.1:1055` | [Proxy mode](proxy.md) |
| `http` | `127.0.0.1:1056` | HTTP proxy, PAC file and the [local API](menubar.md#api) |
| `dns` | off | Extra DNS server, e.g. `127.0.0.1:1053`, for [proxy-mode setups](proxy.md#an-extra-dns-server-optional); not needed in TUN mode |
| `direct` | `true` | Proxy traffic no tailnet claims goes out normally |
| `exit_node` | none | `{"tailnet": "home", "node": "nas"}`: send that traffic through an [exit node](exit-nodes.md) instead |
| `state_dir` | see [install](install.md) | Logins and fake-IP table |
| `tun.enabled` | `false` | [TUN mode](tun.md) |
| `tun.only` | `false` | Skip the SOCKS5 and HTTP listeners, including PAC and the local API. Requires TUN mode. [Tradeoffs](tun.md#running-without-proxies) |
| `tun.peer_routes` | `true` | Route each tailnet device's address, for DNS names that point at one |
| `tun.cgnat` | `false` | Route all of `100.64.0.0/10` in TUN mode |
| `tun.resolver_port` | `0` | macOS only. Set a different DNS port in per-domain resolver files if another DNS client intercepts port 53. Zero keeps the system default. |
| `tun.real_ips` | `true` | Answer names with real `100.x` addresses unless another tailnet uses the same one ([why](tun.md#why-does-a-name-resolve-to-19818xx)) |
| `tun.fake_range` | `198.18.0.0/15` | Where fake IPs come from, for addresses several tailnets use |
| `tun.name` / `tun.mtu` / `tun.no_dns` | auto / 1500 / false | |
| `tun.resolv_conf` | `false` | macOS, and Linux without systemd-resolved: point `/etc/resolv.conf` at tailmux ([TUN mode](tun.md#etcresolvconf)) |
| `updates.check` | `true` | Check GitHub for releases ([updates](updates.md)) |
| `updates.auto` | `true` | Install them and restart; `false` only notifies |

## Incoming connections

Other devices can reach this machine at its `100.x` address in each tailnet,
like with Tailscale. Your tailnet's ACLs decide who's allowed. A connection
to any port goes to the service listening on that port here, as long as the
service listens on `0.0.0.0` or one of its LAN addresses. Services bound only to
`127.0.0.1` stay private; use `serve` below to share them.

- The service sees the connection coming from this machine's LAN address,
  not from the device that opened it.
- A port with no service on it accepts the connection and then closes it,
  instead of refusing it.
- With no LAN connection, incoming connections are closed.

To block a tailnet from reaching this machine at all, whatever its ACLs
allow, set `"shields_up": true` on it, like `tailscale set --shields-up`.
Use it for a tailnet you only connect out to, such as an employer's or a
client's: outgoing connections work as usual, nothing comes in. It can't
be combined with `serve`.

## Sharing services from this machine

To share a service that only listens on localhost, or to add TLS or a path,
list it under the tailnet's `serve`. Ports listed there take precedence over
incoming connections. It works like `tailscale serve`:

```json
{ "name": "home", "serve": [
  { "port": 3773, "tcp": "3773" },
  { "port": 5432, "tls_tcp": "127.0.0.1:5432" },
  { "port": 443,  "https": "3000" },
  { "port": 443,  "https": "http://127.0.0.1:9000", "path": "/api" },
  { "port": 80,   "http": "127.0.0.1:8080" }
]}
```

- `port` is the port other devices connect to, at this device's MagicDNS name.
- Set one of `tcp`, `tls_tcp` (tailmux handles TLS), `http` or `https`.
- Targets: a port (`3000` means `127.0.0.1:3000`), `host:port`, or a URL.
  A host other than localhost needs a scheme: `tcp://db:5432`,
  `http://nas:8080`.
- `path` mounts a web target under a path. Default `/`.

tailmux applies the list when the tailnet comes up. To apply edits,
restart tailmux.

Ports in the list belong to tailmux: anything set on them with
`tailmux cli serve` is replaced. Serves on other ports are left alone.
Drop an entry and tailmux removes it at the next start.
`tailmux cli -profile home serve status` shows what's being served.
