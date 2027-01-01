# iOS app

tailmux for iPhone and iPad. Choose how to run tailmux during onboarding.

- **On this iPhone.** The phone runs tailmux itself and joins each tailnet
  with its own login. tailmux runs as a VPN, so every app can reach every
  tailnet: `web.home`, MagicDNS names, subnet routes, and overlapping IPs kept
  apart, the same as on a Mac in [TUN mode](tun.md).
- **On my Mac (simulator only).** A remote for a tailmux daemon on another machine.

The app has four tabs:

- **Tailnets**: how many tailnets are connected and where tailmux is running.
  Below that, a card per tailnet with its switch, devices and traffic, then the
  exit node and the totals. On the iPhone, **Add** joins another tailnet. A
  tailnet's page has its IPs, subnet routes, policies, the Tailnet Lock signing
  command, [managing it](#managing-a-tailnet), and logging out or removing it.
- **Devices**: every device in every tailnet, with what it runs and when an
  offline one was last seen. Search by name, IP or system. Tap one to copy its
  name; hold it to copy an address or a route, or open it in Reach.
  **Files**, at the top, sends and receives files with [Taildrop](#files).
- **Reach**: type `web.home` or `10.0.0.5:8080`. The app shows which tailnet
  tailmux picks and why, then fetches the address through tailmux.
- **Settings**: the VPN, diagnostics, and starting over.

## Onboarding

1. **Welcome.**
2. **Your data**: what leaves the phone and where it goes. It stays available
   in **Settings > Data use**, next to the switch for sending logs to
   Tailscale, which is off. The full text is the [privacy policy](privacy.md).
3. **Setup.** Pick "On this iPhone". The simulator also offers "On my Mac".
4. On this iPhone:
   - **Add a tailnet**: a name (it becomes `host.<name>`), a login server
     (Tailscale, or the address of a Headscale server), and an optional auth key.
   - **Install the VPN**: iOS asks you to allow adding a VPN configuration.
   - **Log in**: each tailnet without an auth key shows a **Log in** button
     that opens its login page. You can add more tailnets here.
5. On my Mac: enter the daemon's address. See [below](#reaching-a-mac).

## How the VPN works

`ios/core` builds tailmux's Go daemon as a C library (`TailmuxCore.xcframework`).
The packet tunnel extension (`ios/TailmuxTunnel`) starts it on the tunnel's
file descriptor, using the same TUN engine as macOS and Linux (`tun.StartOn`).
iOS doesn't let it run `route` or write resolver files. Instead, tailmux sends
the routes and DNS domains it wants, and the extension applies them with
`NEPacketTunnelNetworkSettings`. Only tailnet traffic enters the tunnel:

- the fake-IP range,
- each device's address,
- subnet routes,
- `100.64.0.0/10`,
- the DNS domains tailmux answers.

Everything else stays on the normal network, unless an exit node is picked.

With an exit node, tailmux sends nothing around it: if the node goes away,
requests fail. That holds only while the tunnel runs. The **Kill switch** on the
exit node page covers most of the rest, by setting `includeAllNetworks` on the
VPN. iOS then blocks the internet while the VPN connects. After the tunnel
crashed it usually blocks too, even though it shows the VPN as off. Turn the VPN
on again, or on and then off to go without it.

That part isn't a guarantee. iOS lifts the block for a fraction of a second when
the crashed session ends, and in one test crash it stayed open for at least two
minutes. So with the kill switch the app also adds an On Demand rule that starts
the VPN again at the next connection, unless you turned the VPN off in Tailmux.
Rules of your own that turn the VPN off on a network still do.

The local network stays reachable. The app sets this only while an exit node is
on, since without one everything would be blocked, and each change reconnects
the VPN. Turn it or the VPN off before you update the app.
iOS can otherwise stay without any network until you restart the phone, a bug
that [Mullvad describes](https://mullvad.net/en/blog/force-all-app-traffic-into-the-tunnel).

The app sends private messages to its packet tunnel. If you skip VPN
installation, it calls the same Go code in process. Neither mode opens
a management or proxy listener. Reach limits previews to 4 KiB and dials
through the tailnets, without a direct fallback.

New tailnets default to Shields Up. Peers only ignores advertised subnets
and remote DNS settings. Change both later on the tailnet's page, which
reconnects it without signing out. **Keep own DNS**, on the same page, ignores
only the tailnet's "Override local DNS", so names no tailnet claims keep using
the iPhone's own DNS. Existing tailnets keep their policies. Enrollment keys move to the shared Keychain
on startup. Authorize the same App Group on both targets. Test adding a
second network, restarting the VPN after unlock and deleting a network.
Check that the config holds only Keychain references and that the old
ports 41055 and 41056 are closed.

iOS runs one VPN at a time. Turning on tailmux's stops the official Tailscale
app's, and the other way round. An app's On Demand rules rest until you turn
its VPN on again. iOS also stops a VPN extension that uses more than about
50 MB. The tunnel limits Go to two processors and collects garbage earlier
to keep memory use down. Go's 42 MiB soft limit includes stacks and runtime
metadata. Large tailnets can still push the extension over the iOS limit.

A tailnet needs the most memory while it connects, so on iOS the tailnets
connect one after another: the exit node's first, then in the order of the
list. One that can't connect holds up the next for five seconds at most. One
that won't fit starts out paused.

When the VPN gets close to the limit, tailmux first hands unused memory back
to iOS. If that isn't enough, it pauses a tailnet: the last one in
the list, except the exit node's, the last one running, and those you turned
on by hand while others remain. The app shows it as **Paused to save memory**.
If it was running, its names and routes stay reserved, so nothing meant for it
leaves over the open network. It runs again when you turn it on, which pauses
another one if needed, when an On Demand rule picks it again and it fits, or when
you restart the VPN. Changing a policy restarts a running tailnet, so that can
pause another one too. A paused tailnet stays paused. Turning a tailnet off
shuts it down completely, and its memory comes free within a few seconds.

## Files

**Devices > Files** sends photos, videos and files to your own devices and to
those a tailnet's policy lets you send to. Received files appear there and in
the iOS Files app, in the tailmux folder. Files whose name starts with a dot
show only in tailmux, because the Files app hides them.

Other devices can't send to this iPhone through a tailnet with Shields Up, which
is on for new tailnets. Sending from the iPhone works either way.

A file that arrives while the app is closed waits in the tunnel, and the Devices
tab shows a badge once you open the app. There is no notification. Transfers run
one at a time and stop when the VPN does. Files pass from disk to disk, so their
size doesn't count towards the tunnel's memory limit.

## Managing a tailnet

If you are an admin of a tailnet, **Manage** on its page does what the server's
admin console does, through its API. It asks for a key the first time:

- **Tailscale**: an API access token, which can do all you can for up to 90
  days, or an OAuth client, which does what its scopes allow and doesn't expire.
  Make one under **Settings > Keys** or **Trust credentials** in the admin
  console.
- **Headscale**: an API key, or from 0.30 on an OAuth client.

| | Tailscale | Headscale 0.30 | Headscale 0.29 |
|---|---|---|---|
| Devices: names, tags, routes, exit nodes, key expiry | yes | yes | yes |
| Approving devices, device attributes | yes | yes, attributes read only | no |
| Sharing devices | yes | no | no |
| Users, auth keys, API keys | yes | yes | yes |
| OAuth clients | yes, and federated identities | yes | no |
| Logging in a device by its link | no | yes | yes |
| Access controls: forms, tests, JSON editor | yes | yes | yes |
| Preview of the rules for someone | yes | no | no |
| Apps (app connectors), Services, DNS, logs, webhooks, posture, settings | yes | no | no |
| Server health and version | no | yes, and its config | yes |

Billing, and creating an access token, are only in Tailscale's console: its API
doesn't have them.

**Access controls** edits the one policy file of the tailnet. Policies, Tests
and Definitions are forms for parts of it, and **JSON editor** is the whole
file, with what changed before you save. The forms change only the lines they
are about, so comments and layout stay, except inside an app capability you edit. A comment right above a rule shows as
its note. If someone else saved the file in the meantime, the app says so
and doesn't overwrite it. **Tests > Can it connect?** asks the server whether the
policy lets a source reach a destination, without saving anything.

**API** sends any other request and shows the answer.

The key is in the Keychain for the app alone: the VPN extension and the widget
can't read it, and it isn't in backups. It goes only to the server it was entered
for, and redirects are not followed. The app asks before it uses a server without
HTTPS. A tailnet that has logged in to another network since needs a new key. **Forget key** removes it from the phone. Revoke
it on the server as well if you don't need it anymore.

The forms edit the file in Go (`ios/core/internal/phone/policy.go`), which has
a parser that keeps comments. `ios/scripts/test-admin.swift` checks the API client
on a Mac with canned answers.

## Widget, Control Center and Shortcuts

These switch the VPN without opening the app. Install the VPN in the app first.

- **Home screen widget**: lists your tailnets and turns the VPN on or off.
- **Control Center** (iOS 18 and later): a tailmux toggle, also for the Lock
  Screen and the Action button.
- **Shortcuts and Siri**: turn tailmux on or off, turn one tailnet on or off
  while the VPN is on, and ask whether it is on. Use them in automations, for
  example to turn tailmux on when you leave home.

Turning the VPN off this way pauses VPN On Demand until you turn the VPN on
again, as in the app. iOS limits how often it updates a widget or control in the
background, so after you use one of them the other can be behind for a while.
Tapping it then only corrects what it shows. A change made in iOS Settings shows
in the widget the next time you open the app, or within about half an hour: the
tunnel doesn't update it, to save memory.

The widget extension (`ios/TailmuxWidgets`) needs its own bundle ID, with the
same Network Extension and App Groups capabilities as the app and the tunnel.

## Diagnostics log

**Settings > Diagnostics > Log** shows what tailmux and the VPN did: starts
and stops with the reason iOS gave, network changes, failed settings,
connections and errors. It is still there after iOS ended the VPN, and you
can share it as a text file or clear it.

While tailmux runs, the log also records its memory use: on a new peak, after a
change of 2 MB (at most once a minute), and every five minutes. Settings >
Diagnostics shows the current numbers.

The log is two files of at most 256 KB in the app group, and leaves the
phone only when you share it. The core takes out login links, auth keys
and credentials before it writes a line. What remains names tailnets,
devices and the addresses you connected to, so read it before sharing.

## Reaching a Mac

The simulator can reach the development daemon at `127.0.0.1:1056`.
The API has no login, so remote mode is limited to simulator builds.

## Building

You need Xcode, Go, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
cd ios
scripts/build-core.sh       # the Go core, for iPhone and the simulator
xcodegen generate
open Tailmux.xcodeproj
```

To install on a device with your own Apple account, create
`ios/Signing.local.xcconfig` (git ignores it) and run `xcodegen generate`
again:

```
DEVELOPMENT_TEAM = ABCDE12345
TAILMUX_BUNDLE_ID = com.example.tailmux
TAILMUX_APP_GROUP = group.com.example.tailmux
```

Bundle IDs and app groups belong to one team, so use names of your own. The
team needs a paid membership with two capabilities:

- **Network Extensions**, with packet tunnel;
- **App Groups**, with the group above.

Automatic signing registers both on your account at the first build.
[`ios/Signing.xcconfig`](../ios/Signing.xcconfig) has the defaults.

The simulator builds without a team, but it can't run the VPN.

The app shares `macos/TailmuxBar/Sources/TailmuxBar/API.swift` with the menu
bar app. `scripts/render-icon.swift` draws the app icon.

What Apple's reviewers need is in [App Review](app-review.md).

### Uploading to TestFlight and the App Store

`ios/scripts/archive.sh` builds the core and the Release app, and checks the
archive before anything leaves the Mac:

```sh
ios/scripts/archive.sh --check                  # unsigned, needs no team
VERSION=0.1.0 ios/scripts/archive.sh            # signed, to ios/build/export
VERSION=0.1.0 ios/scripts/archive.sh --upload   # signed, to App Store Connect
```

The last two need the team in `Signing.local.xcconfig` and an account in Xcode,
or an App Store Connect API key in `ASC_KEY_PATH`, `ASC_KEY_ID` and
`ASC_ISSUER_ID`. The app's record has to exist in App Store Connect first.

App Store Connect refuses a build number it has seen for the same version, so
each archive is numbered with the time in UTC. `BUILD_NUMBER` sets another.

Apple only takes VPN apps from a team enrolled as an organization. A bundle ID
can't change after the first upload, so settle it before then.

## End-to-end tests

`ios/scripts/e2e.sh` runs the UI tests on a simulator against the
[lab](development.md#the-lab), and records each one to `ios/build/e2e/<test>.mp4`:

```sh
TAILMUX_LAB=/tmp/lab.json go test ./internal/mux -run 'TestLab$' -timeout 0 &
go run ./cmd/tailmux up -config /tmp/lab.json &
LAB_CONFIG=/tmp/lab.json ios/scripts/e2e.sh
```

- `testOnThisIPhone` onboards from a fresh install. It joins alpha and bravo
  from the simulator's own tailmux, checks that the VPN step explains why the
  simulator can't install a VPN, and that both tailnets' devices are listed.
  Then it fetches `web.alpha` and `web.bravo`, which have the same IP, and gets
  each tailnet's own answer.
- `testRemoveEveryTailnet` removes the only tailnet, checks its devices are
  gone, restarts the app and adds another tailnet.
- `testOnMyMac` onboards against the lab daemon, fetches both `web` devices,
  turns bravo off and checks the fetch fails, then turns bravo back on and
  checks it works again.

`E2E_PAUSE=0` skips the pauses that make the recordings easy to follow.
`SIM_DEVICE` picks the simulator.

`go test ./internal/tun -run TestStartOn` checks the VPN path without a phone.
It runs tailmux on a stand-in device and checks the routes and DNS it asks for,
then resolves and fetches `web.bravo` through that device.

[Testing on an iPhone](ios-device-test.md) is the plan for memory and
reliability on a real device, with a lab the phone can join.

## Testing VPN recovery on a device

With two networks connected, open a peer by name, move between Wi-Fi
and cellular, then lock and unlock the phone. Check split DNS and a
public site after each change. Repeat with an exit node selected.
The provider retries failed settings after 1, 2 and 4 seconds. A lost
utun or a settings timeout ends the session so iOS can start a fresh one.

Connect On Demand is opt-in. Test a reconnect with the app closed.
Turning off the VPN in the app should pause rules that connect it and
stay off after reopening, and turning it on should bring them back.
Compare physical footprint and idle energy in Instruments with one and
two networks. The Go memory target is soft and excludes native
allocations.

### Selecting tailnets

In Settings > VPN > On Demand choose Always, Never or Do Nothing separately
for Wi-Fi and cellular. Only On and Except On match Wi-Fi names exactly,
one per line. Choose all tailnets or a subset per interface. Save and
reconnect to use the new rules. A configured exit node also needs its
own tailnet. Manual switches during an automatic session are temporary.

**Disconnect when unused**, next to hostname detection, turns the VPN off
once nothing has used a tailnet for 5, 15 or 30 minutes or an hour. Looking up
a MagicDNS hostname turns it on again. It only applies on networks set to Do
Nothing, since the other rules would reconnect at once. Open connections, file
transfers, an exit node and the open app all count as use. While the VPN is
off, other devices can't reach the phone, and addresses and tailmux's own
`host.<tailnet>` names don't bring it back.

If a rule excludes a newly added tailnet, the app saves it offline.
Choose **Enable and sign in** to connect it for setup without editing the
rule, or **Done** to leave it off. After sign-in, save the On Demand
rules again to include the new suffix.

Sign in to both tailnets before setting up MagicDNS. On a Do Nothing
interface, enable detection and save the learned suffixes. iOS evaluates
those domains when disconnected. Once the tunnel starts, the first DNS
query through it wakes just the matching node. A second suffix can wake
another node. Shared or unknown suffixes are skipped. Cached answers,
apps using their own DNS and literal IPs can bypass this trigger.
A cold lookup may need a retry while the node connects.

On a device, try two distinct suffixes from Safari with the VPN initially
off. Check the node list after each lookup, then test a manual disable.
Repeat across Wi-Fi and cellular, including a listed and unlisted SSID.
