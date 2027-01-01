# Privacy policy for the iOS app

This policy covers tailmux for iPhone and iPad.

**The developers of tailmux do not collect any data through the app, and do
not sell, use or disclose to third parties any data about you for any
purpose.** The app has no account, no analytics, no ads and no tracking, and
it does not contact any server run by the tailmux project.

To do its job, the app does talk to the services you connect it to. This is
all of it.

## What leaves your device

- **Each tailnet's login server.** That is Tailscale's, or your own such as
  Headscale. It gets this device's name, its operating system and hardware
  type, its public keys and its network addresses, so that your devices can
  find each other. You sign in on that server's own page. What it keeps is
  covered by its operator's policy
  ([Tailscale's](https://tailscale.com/privacy-policy)).
- **Devices in your tailnets.** The traffic you send to them, encrypted from
  device to device with WireGuard. Their owners see your device's name and
  tailnet address.
- **The API of a login server, if you manage a tailnet.** When you add an API
  key or an OAuth client to a tailnet, the app sends it with each request to
  that tailnet's server, and to no other. The requests load and change what you
  open: devices, users, keys, the policy file, DNS, logs and settings.
- **Relays.** When two devices can't connect directly, a relay picked by the
  login server passes the encrypted traffic on. It sees both network addresses
  and how much is sent, but can't read it. The app also asks relays for its
  public address and to check that the network works. Before a login server
  has named its relays, or if its name can't be looked up, these can be
  Tailscale's.
- **DNS.** Names in a tailnet are looked up through that tailnet. While the VPN
  is on and a tailnet overrides local DNS, or an exit node is on, all lookups go
  through it.
- **Exit nodes.** With the VPN and an exit node on, all your internet traffic
  leaves through that device, and its operator can see where it goes. Otherwise
  only traffic for your tailnets enters the VPN. Without the VPN installed, only
  requests you make inside the app use the tailnets or the exit node.

## Logs

The Tailscale libraries inside the app can send technical logs to Tailscale,
whichever login server a tailnet uses. tailmux keeps this **off**. You can
turn it on in **Settings > Data use** for a tailnet that requires it. The logs
are then sent to Tailscale under its policy until you turn it off.

## What stays on your device

The app stores the list of your tailnets, their settings and their logins in
its own storage, and auth keys in the system keychain. Keys that manage a
tailnet are there too, where only the app can read them, and aren't in backups.
**Settings > Set up again** signs out and deletes all of it. Removing a tailnet
deletes its login and its key. Neither revokes a key on the server.

## Changes and questions

Changes to this policy appear in this file, with its history. For questions,
open an issue at <https://github.com/GrowlyX/tailmux/issues>.
