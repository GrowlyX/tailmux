# Development

```sh
go test ./...          # unit + end-to-end, a few seconds
go test -race ./...    # what CI runs
```

## The lab

Tests run **three complete tailnets in-process** (`internal/lab`). Each one has
Tailscale's own test control server, a DERP relay, web servers and subnet
routers. The setup collides on purpose:

- every tailnet's `web` node gets the same IP;
- two tailnets route the same `192.0.2.0/24`;
- one tailnet serves `corp.internal` over split DNS.

To point the real binary, the menu bar app or `tailmux setup` at it:

```sh
TAILMUX_LAB=/tmp/lab.json go test ./internal/mux -run TestLab -timeout 0 &
go run ./cmd/tailmux up -config /tmp/lab.json
curl --socks5-hostname 127.0.0.1:21055 'http://web.bravo/?bytes=5000000' >/dev/null
TAILMUX_API=http://127.0.0.1:21056 macos/build/tailmux.app/Contents/MacOS/TailmuxBar
```

## What CI checks

- **lint**: golangci-lint on darwin and linux, `go mod tidy`, builds for every GOOS, govulncheck.
- **test**: race-enabled unit and end-to-end tests on Linux and macOS.
- **tun-e2e**: `TestSystem` as root on both OSes. It creates a real TUN device,
  sets up routes and the system resolver, then runs plain
  `http.Get("http://web.bravo/")`.
- **menubar**: builds the app and renders its panel against a live daemon.
  The PNGs are uploaded as artifacts.
- **service**: runs `tailmux service install` on each OS and checks TUN mode.
  On macOS it installs the app from a DMG first.
- **ios**: builds the Go core for iPhone and the simulator, then the app,
  its packet tunnel and the UI tests, all unsigned.
- **homebrew**: installs the formula from a tarball of the commit, then runs
  `brew test` and `brew audit --strict`.
- **linux-packages / linux-distros**: builds the `tailmux-cli` packages with
  GoReleaser and installs each on its distro (Debian, Fedora, Alpine, Arch).
  On Fedora and Arch it also runs `make && make install`.

## Releasing

Push a `v*` tag, which only the owner can. After step 2, approve the `release`
environment on the run's page. The release workflow:

1. runs the tests;
2. publishes binaries and the `tailmux-cli` Linux packages with GoReleaser;
3. attaches the macOS app as a signed and notarized DMG with its update feed
   (`appcast.xml`), and the desktop app (`.deb`, `.rpm`, AppImage, Windows
   installers);
4. pushes the formula to [GrowlyX/homebrew-tap](https://github.com/GrowlyX/homebrew-tap)
   using the `TAP_DEPLOY_KEY` deploy key;
5. installs from the tap on a clean macOS runner.

Renovate updates the `tailmux-app` cask in the tap after the DMG is attached.

### Signing the macOS app

The `macos-app` job needs these in **Settings > Environments > release**. It
fails without them. The `homebrew` job's `TAP_DEPLOY_KEY` is there too.

The environment has to exist, with these settings, before the workflow first
uses it. GitHub otherwise makes one without any protection.

- **Required reviewers**: the owner, who approves both jobs on the run's page.
- **Deployment branches and tags**: selected ones only, with the tag `v*`.

Don't keep them as repository secrets, and delete any that are there: a workflow
on any branch can read those. A ruleset for all tags lets only the owner make,
move or delete one.

| Name | Kind | Value |
| --- | --- | --- |
| `APPLE_CERTIFICATE` | secret | Developer ID Application certificate and private key, as a base64 `.p12` |
| `APPLE_CERTIFICATE_PASSWORD` | secret | password of that `.p12` |
| `APPLE_API_KEY` | secret | contents of the App Store Connect `.p8` key |
| `APPLE_API_KEY_ID` | secret | its key ID |
| `APPLE_API_ISSUER_ID` | secret | the issuer ID above the list of keys |
| `SPARKLE_PRIVATE_KEY` | secret | signs updates |
| `SPARKLE_PUBLIC_KEY` | variable | goes into the app, which verifies updates with it |

**Certificate.** Only the Account Holder of the Apple Developer team can make it.

1. In Keychain Access, choose **Certificate Assistant > Request a Certificate
   From a Certificate Authority**. Save the request to disk.
2. On [Certificates](https://developer.apple.com/account/resources/certificates/add),
   choose **Developer ID Application** and the **G2 Sub-CA**. Upload the request.
3. Download the certificate and open it, so it joins its private key in the
   login keychain.
4. In **My Certificates**, export it as a `.p12` with a password.
5. Run `base64 -i certificate.p12 | pbcopy` and paste the result into `APPLE_CERTIFICATE`.

**Notarization key.**

1. In App Store Connect, open [Users and Access > Integrations](https://appstoreconnect.apple.com/access/integrations/api).
2. Make a **Team Key** with the **Developer** role. The job doesn't accept individual keys.
3. Download the `.p8`. Apple lets you do that once.

**Update key.** Never replace it: installed apps accept only updates signed with it.

```sh
swift package --package-path macos/TailmuxBar resolve
bin=macos/TailmuxBar/.build/artifacts/sparkle/Sparkle/bin
"$bin/generate_keys"                    # prints the public key, SPARKLE_PUBLIC_KEY
"$bin/generate_keys" -x sparkle.key     # exports the private key, SPARKLE_PRIVATE_KEY
```

Keep a backup of `sparkle.key` in a password manager, then delete the
exported files.

If the job fails because a value is wrong, correct it and choose **Re-run
failed jobs**. The job replaces its own files on the release.

## Website and screenshots

The static site uses the README’s Docs list for navigation and renders the
Markdown in `docs/`. Build it with `(cd site && go run .)`. The output is in
`site/_site/` and uses the GitHub Pages base path `/tailmux/`. Set `-url` to
the site root for a different host or base path.

The README, product tour, and social preview use the actual dashboard with
sample data. Run `python3 scripts/demo-daemon.py 21099` in a separate
terminal, then run these commands from the repository root.

```sh
export TAILMUX_API=http://127.0.0.1:21099
cd desktop
pnpm install --frozen-lockfile
pnpm exec playwright install chromium
pnpm build
pnpm screenshot
node scripts/banner.mjs
cd ..
```

The banner script uses the site’s local Inter font and the two overview
captures. The light banner doubles as the 1200 × 630 Open Graph image.
Rebuild the site after updating the images.

On macOS, use the same demo service to refresh the panel and dashboard.

```sh
swift build -c release --disable-sandbox --package-path macos/TailmuxBar
export TAILMUX_API=http://127.0.0.1:21099
app=macos/TailmuxBar/.build/release/TailmuxBar
"$app" --snapshot docs/panel-dark.png --dark --scale 2
"$app" --snapshot docs/macos-light.png --page overview --scale 2
"$app" --snapshot docs/macos-dark.png --page overview --dark --scale 2
```
