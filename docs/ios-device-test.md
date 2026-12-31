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
export TAILMUX_LAB_HOST=$(ipconfig getifaddr en0)
TAILMUX_LAB=/tmp/lab.json go test ./internal/mux -run 'TestLab$' -count=1 -v -timeout 0
```

The lab has no login or password, so run it only on a network you trust, and
stop it afterwards. If it hangs before printing the login servers, or the phone
can't open one in Safari, something on the Mac blocks incoming connections: allow
the test binary in the macOS firewall or in an app like Little Snitch. The lab
stops by itself after an hour, or after `TAILMUX_LAB_FOR=12h`.

In tailmux, add each tailnet with the **Custom** login server the lab printed.
They sign in by themselves. Each has a `web` device: `http://web.alpha` in
Safari answers `alpha web`.

`TAILMUX_LAB_PEERS=300` adds 300 idle devices to each tailnet. Start the lab
again for a different number, then remove and add the tailnets on the phone.

## 1. Memory

Settings > Diagnostics > Memory shows what iOS counts for the VPN, its peak, and
what is left before iOS ends it. The log keeps the history. Clear it before
each run and share it afterwards.

For each row: connect, wait 5 minutes, open `http://web.alpha` and
`http://web.bravo`, then load `http://web.alpha/?bytes=50000000` three times.
Note the memory after the 5 minutes and the peak after the downloads.

| Tailnets | Idle devices in each | After 5 min | Peak | Left at the peak |
|---|---|---|---|---|
| 1 | 0 | | | |
| 2 | 0 | | | |
| 3 | 0 | | | |
| 2 | 300 | | | |
| 3 | 300 | | | |
| 3 | 1000 | | | |

Then run the heaviest setup that survived with an exit node on, browsing
normally for 10 minutes.

**Good enough:** three tailnets with 300 devices each keep at least 10 MB free
at the peak, and the numbers don't climb over an hour of idling.

**iOS ended it** when the VPN goes off by itself and the log stops without a
`tunnel: stopping` line. Settings > Privacy & Security > Analytics &
Improvements > Analytics Data then has a `JetsamEvent` file that names
`TailmuxTunnel` with the reason `per-process-limit`. Keep that file.

## 2. Reliability

Use two tailnets. After each step, `http://web.alpha`, `http://web.bravo` and a
public site must load within 10 seconds.

1. Wi-Fi off, wait a minute, on again. The lab is only reachable on Wi-Fi: on
   cellular, only the public site should load.
2. Airplane mode for a minute.
3. Lock the phone for 10 minutes, then for an hour.
4. Close the app from the app switcher.
5. Restart the phone, unlock it and turn the VPN on.
6. Turn one tailnet off and on.
7. Remove both tailnets, then add one.
8. Turn the VPN off. Everything outside the tailnets works, and nothing stays
   routed.

Leave it on overnight. In the morning note tailmux's share in Settings >
Battery, and read the log for `ending`, `failed` and memory lines.

## Results

Add the date, iPhone model, iOS version, tailmux version, the table and
anything that failed.
