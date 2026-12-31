# tailmux compared with other ways to reach several tailnets

The official Tailscale client is in one tailnet at a time. If you need your
work tailnet, your home tailnet and a client's tailnet from the same laptop,
these are the usual options, and how they differ from tailmux.

| | Tailnets in use at once | Reaches subnet routes | Setup |
| --- | --- | --- | --- |
| **tailmux** | all of them | yes, from every tailnet | one daemon, `tailmux setup` |
| Fast user switching | one | the active tailnet's only | built into the client |
| Several `tailscaled` instances | several | depends on the setup | separate state, sockets and proxies or namespaces, by hand |
| Device sharing | your tailnet, plus single shared devices | no | an admin of the other tailnet shares each device |
| Tailscale's "multiple tailnets" | one per device | the active tailnet's only | an organization feature, in alpha |
| Headscale | one per client | the active tailnet's only | a control server you run |

## tailmux vs Tailscale fast user switching

[Fast user switching](https://tailscale.com/kb/1225/fast-user-switching)
keeps several logins on one device and lets you switch between them
(`tailscale switch work`). Only one is active: Tailscale's docs say a device
can't send packets on several tailnets at once. Connections to the previous
tailnet stop when you switch.

tailmux keeps every tailnet up at the same time. `ssh db.home` and
`psql -h db.corp.internal` work side by side, and so do long-lived sessions on
both. Each tailnet has its own [switch](menubar.md) if you want one off.

The official app [can stay installed](tun.md#safety) next to tailmux.

## tailmux vs running several `tailscaled` instances

You can run a second `tailscaled` with its own `--statedir` and `--socket`,
usually in userspace networking mode with a SOCKS5 proxy, or inside a Linux
network namespace, a container or a VM. It works, but you wire each part
yourself:

- **Which tailnet gets a connection.** Two daemons don't know about each
  other. You choose the right proxy or namespace per app, or per command.
- **DNS.** Each daemon only answers its own tailnet's names, so you point
  the OS or each app at the right one. tailmux answers names for every
  tailnet from one resolver, including split DNS domains from each admin
  console, and `host.<tailnet>` names like `db.home` ([routing](routing.md)).
- **Overlapping addresses.** Every tailnet numbers its devices from
  `100.64.0.0/10`, so two tailnets often have a device at the same address.
  tailmux keeps them apart by name ([why a name can resolve to
  198.18.x.x](tun.md#why-does-a-name-resolve-to-19818xx)).
- **Every app.** A SOCKS5 proxy only covers apps you configure. tailmux's
  [TUN mode](tun.md) covers every app; its [proxy mode](proxy.md) is there
  too, for setups without root.

Under the hood tailmux is close to the same idea: one Tailscale node per
tailnet, in one process, with routing, DNS and conflicts handled for you.

## tailmux vs device sharing

[Sharing](https://tailscale.com/kb/1084/sharing) puts single devices from
another tailnet into yours. Someone with admin rights on that tailnet has to
share each one, and subnet routes don't come with them. It suits a handful of
machines. tailmux joins the whole tailnet with your own login, so you get
everything your account can reach there, subnets included.

## tailmux vs Tailscale's "multiple tailnets"

Tailscale's [multiple tailnets](https://tailscale.com/docs/features/multiple-tailnets)
feature, in alpha, lets one organization create and manage several tailnets
under one identity provider. A device still signs in to one of them at a
time. It solves a different problem: the admin side of running many tailnets.
tailmux is about one device being in several tailnets, including ones that
belong to different organizations.

## tailmux vs Headscale

[Headscale](https://github.com/juanfont/headscale) is an open-source control
server: it replaces Tailscale's coordination server for a tailnet you run
yourself. It doesn't let a client be in more than one tailnet.

The two work together. A tailnet in tailmux can point at Headscale with
`control_url` ([config](setup.md#the-config-file)), so a self-hosted tailnet
and a Tailscale tailnet can be up at the same time.

## FAQ

### Can I be on two Tailscale networks at the same time?

Not with the official client alone, which is in one tailnet at a time.
With tailmux, yes: add each tailnet with `tailmux setup`, log in to each, and
start the service. Every tailnet is reachable at once.

### Can I use multiple Tailscale accounts at once?

Yes. Each tailnet in tailmux has its own login, so they can belong to
different accounts, organizations or identity providers. Sign in with the
account that owns each tailnet ([setup](setup.md)).

### Does it work with the official Tailscale app running?

Yes. In TUN mode tailmux only routes the addresses of devices in its own
tailnets, not all of `100.64.0.0/10`, unless you turn that on
([TUN mode](tun.md#safety)).

### What happens when two tailnets use the same IP or subnet?

Names never collide, so prefer them: `web.work` and `web.home` reach different
devices even when both are `100.64.0.1`. For contested subnets the most
specific route wins, then the tailnet whose router is online, then config
order; pins override all of that ([routing](routing.md)).

### How do I pick which tailnet a name or subnet goes to?

Use `host.<tailnet>` (`db.home`), or pin a domain or CIDR to a tailnet:
`"pins": {"10.0.0.0/24": "home", "corp.internal": "work"}`.
`tailmux resolve db` shows which tailnet a destination goes to, and why.

### How do I switch tailnets without disconnecting?

There's nothing to switch: every tailnet stays connected. To take one offline
for a while, turn it off in the menu bar or tray app; it keeps its login.

### Does it need root?

TUN mode, which works for every app, does. Proxy mode (SOCKS5, HTTP and a PAC
file) doesn't ([install](install.md#running-it)).

### Does it work with Headscale?

Yes, through `control_url` per tailnet, alongside Tailscale tailnets.

### Can I use an exit node or Mullvad?

Yes, one exit node at a time: any device offering itself as one in any of
your tailnets, or Mullvad's if a tailnet has the add-on. In TUN mode it
covers every app. In proxy mode it covers only apps that send all their
traffic to the SOCKS5 or HTTP proxy; the PAC file sends non-tailnet
destinations direct. Tailnet
traffic still goes to its own tailnet ([exit nodes](exit-nodes.md)).

### Does it work with Tailnet Lock?

Yes. A tailnet with Tailnet Lock needs this device signed once; tailmux
prints the `tailscale lock sign` command ([setup](setup.md#tailnet-lock)).

### Which platforms?

macOS (`.dmg` or Homebrew, with a menu bar app), Windows (installer with a tray app)
and Linux (`.deb`, `.rpm`, AppImage, Alpine, Arch, or from source). See
[install](install.md).

### How does each tailnet see this machine?

As a new device, `tailmux-<hostname>` by default. Consider turning off key
expiry for it in each admin console.

### Is it made by Tailscale?

No. tailmux is an independent open-source project built on Tailscale's Go
libraries. It's BSD-3 licensed.
