# App Review for the iOS app

What to prepare so that Apple's reviewers can use tailmux, and what to write in
the review notes. **None of this is set up yet.** The accounts, the final names
and the submission are the maintainer's.

Reviewers have no tailnet, and Apple rejects apps it can't sign in to
([2.1](https://developer.apple.com/app-store/review/guidelines/#performance)).
A built-in demo mode isn't an alternative: it needs Apple's approval first, and
only counts when a demo account is legally impossible.

## The demo tailnets

Make two new tailnets used for nothing else, so the review shows what tailmux
is for: two at once. Never use a real tailnet. The keys are typed into App Store
Connect and used from devices you don't control.

In each one:

1. Run a small web server on a machine named `web`, port 80, with a page that
   names its tailnet, for example "Demo one". Give the machine `tag:demo`.
2. Replace the access rules, so that reviewers can open that page and nothing
   else:

   ```json
   {
     "tagOwners": {"tag:demo": ["autogroup:admin"], "tag:review": ["autogroup:admin"]},
     "grants": [{"src": ["tag:review"], "dst": ["tag:demo"], "ip": ["tcp:80"]}],
     "tests": [{"src": "tag:review", "accept": ["tag:demo:80"], "deny": ["tag:demo:22"]}]
   }
   ```

3. Leave Tailnet Lock off, since nobody would sign the reviewer's device.
4. Create an auth key for `tag:review`: **reusable**, because a review can use
   several devices, and **pre-approved** if the tailnet has device approval on.
   Not ephemeral: a reviewer who comes back after a break would find the device
   signed out. Remove the reviewers' devices by hand afterwards.

Tailscale's auth keys last at most 90 days, and Apple wants demo access that
doesn't expire. Put a reminder in a calendar, and replace both keys in App Store
Connect before every submission and before they run out. A Headscale server can
issue keys that last longer, but then it has to stay up too.

Keep both `web` machines running until the review is over, and check them again
before each update. Revoke the keys if they get out.

## Before each submission

- [ ] On a real iPhone that never had tailmux, follow the notes below word by
      word with the keys that are in App Store Connect.
- [ ] Repeat it on a network with IPv6 only
      ([2.5.5](https://developer.apple.com/app-store/review/guidelines/#software-requirements)).
- [ ] The memory and reliability runs on a real iPhone pass.
- [ ] The account is an organization's. Apple doesn't accept VPN apps from
      individuals
      ([5.4](https://developer.apple.com/app-store/review/guidelines/#vpn-apps)).
- [ ] The final team, bundle IDs and app group are set, and both identifiers
      have the Network Extension and App Groups capabilities.
- [ ] The app shows what data it uses before anything else, and the privacy
      policy has a public address that is in App Store Connect and in the app.
      It has to say that no data is sold, used or disclosed to third parties.
- [ ] The App Privacy answers match the policy.
- [ ] The export compliance questions are answered. tailmux contains its own
      encryption (WireGuard and TLS in Go), so "only what iOS provides" is not
      the answer.
- [ ] Countries that need a VPN license are switched off, or the license is in
      the notes.

## Review notes

Put the first tailnet's name and key in the sign-in fields, or turn "Sign-in
required" off and keep both keys in the notes. The field holds 4000 bytes.
Replace everything in brackets.

```text
ABOUT
tailmux connects an iPhone or iPad to several Tailscale networks ("tailnets")
at the same time. The official Tailscale app connects to one at a time. It is
for people who have, for example, a work and a home tailnet. It is free and open
source, has no ads, purchases or account of its own, and is an independent
project, not made by Tailscale.

HOW TO TEST
There is no user name or password. Each demo network is joined with a key.
1. Open the app, tap Get started, and read what data leaves the device.
2. Choose "On this iPhone".
3. Add a tailnet. Name: one. Server: Tailscale. Auth key: [KEY ONE]
4. Tap Install VPN and allow the VPN configuration.
5. On the Sign in page, wait for "one" to connect, then tap "Add another
   tailnet". Name: two. Server: Tailscale. Auth key: [KEY TWO]
6. When both are connected, tap Done.
7. In Safari open http://web.one and then http://web.two. They answer
   "Demo one" and "Demo two": two private networks at the same time.
8. The same works inside the app, on the Reach tab.
To disconnect, turn the VPN off on the Settings tab.

If another VPN is on, iOS turns it off. It allows one at a time.

VPN AND DATA
The VPN is built with NetworkExtension (NETunnelProviderManager and a packet
tunnel extension). Only traffic for the user's own tailnets goes through it,
unless the user picks one of their own devices as an exit node. The demo
networks have no exit nodes, so that list is empty.
We run no servers and collect no data. Privacy policy: [URL]

SERVICES
Tailscale (login server and relays) for these demo networks. Users can choose
their own Headscale server instead.

The app works the same in every region.
Tested on: [MODELS AND VERSIONS]
Contact during review: [NAME, EMAIL, PHONE]
```
