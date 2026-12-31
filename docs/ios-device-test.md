# Testing on an iPhone

What the simulator can't show: whether tailmux fits in the memory iOS allows a
VPN extension (about 50 MB), and whether the VPN survives a normal day.
**No results from a real iPhone are recorded yet.** Add them at the end.

Use the lab's throwaway tailnets, not real ones. The build signs in to
whatever you add, and a test that goes wrong should cost nothing.

## Before you start

- A signed build. See [Building](ios.md#building).
- The phone and the Mac on the same Wi-Fi, one that lets devices reach each
  other.
- Any other VPN switched off. iOS runs one at a time. The other app can stay
  installed and signed in: do not delete or reset it.
- Battery above 50 % and Low Power Mode off, so runs can be compared.

Start the lab on the Mac's LAN address. It prints a login server per tailnet:

```sh
export TAILMUX_LAB_HOST=$(ipconfig getifaddr en0) TAILMUX_LAB_FOR=24h
TAILMUX_LAB=/tmp/lab.json caffeinate -is go test ./internal/mux -run 'TestLab$' -count=1 -v -timeout 0
```

The lab has no login or password, so run it only on a network you trust, and
stop it afterwards. If it hangs before printing the login servers, or the phone
can't open one in Safari, something on the Mac blocks incoming connections: allow
the test binary in the macOS firewall or in an app like Little Snitch.
`caffeinate` keeps the Mac awake, since a sleeping Mac stops the lab. The lab
stops by itself after `TAILMUX_LAB_FOR`, which is an hour when it isn't set.

In tailmux, add each tailnet with the **Custom** login server the lab printed.
They sign in by themselves. Each has a `web` device: `http://web.alpha` in
Safari answers `alpha web`.

`TAILMUX_LAB_PEERS=300` adds 300 idle devices to each tailnet. Start the lab
again for a different number, then remove and add the tailnets on the phone.

## 1. Memory

Settings > Diagnostics > Memory shows what iOS counts for the VPN, its peak, and
what is left before iOS ends it. The log keeps the history. Clear it before
each run and share it afterwards.

For each row, turn the VPN off and on first, since the peak counts from when the
VPN started. Wait 5 minutes, open `http://web.<name>` for each tailnet in the
row, then load `http://web.alpha/?bytes=50000000` three times. Note the memory
after the 5 minutes and the peak after the downloads.

"Left" is what remains at that moment, not at the peak. Work out the last column
from one log line: **used + left - peak**. Readings are 5 seconds apart, but iOS
keeps the peak itself, so a short spike shows up in the next line.

| Tailnets | Idle devices in each | After 5 min | Peak | Left at the peak |
|---|---|---|---|---|
| 1 | 0 | | | |
| 2 | 0 | | | |
| 3 | 0 | | | |
| 2 | 300 | | | |
| 3 | 300 | | | |
| 3 | 1000 | | | |

Then browse normally for 10 minutes with an exit node on. The lab has no exit
node, because on a network without logins it would be open to everyone. Use a
separate throwaway tailnet with a real one, next to as many lab tailnets as
survived.

**Good enough:** three tailnets with 300 devices each keep at least 10 MB free
at the peak, and the numbers don't climb over an hour of idling.

**iOS ended it** when the VPN goes off by itself and the log stops without a
`tunnel: stopping` line. Settings > Privacy & Security > Analytics &
Improvements > Analytics Data then has a `JetsamEvent` file that names
`TailmuxTunnel` with the reason `per-process-limit`. Keep that file.

## 2. Reliability

Use two tailnets. After each of steps 1 to 6, `http://web.alpha`,
`http://web.bravo` and a public site must load within 10 seconds.

1. Wi-Fi off, wait a minute, on again. The lab is only reachable on Wi-Fi: on
   cellular, only the public site should load.
2. Airplane mode for a minute.
3. Lock the phone for 10 minutes, then for an hour.
4. Close the app from the app switcher.
5. Restart the phone, unlock it and turn the VPN on.
6. Turn one tailnet off and on.
7. Remove both tailnets, then add one. Its `web` device and the public site
   load, the removed one doesn't.
8. Turn the VPN off. Only the public site loads.

Leave it on overnight. In the morning note tailmux's share in Settings >
Battery, and read the log for `ending`, `failed` and memory lines.

## Results

Add the date, iPhone model, iOS version, tailmux version, the table and
anything that failed.
