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
TAILMUX_API=http://127.0.0.1:21056 macos/build/TailmuxBar.app/Contents/MacOS/TailmuxBar
```

## What CI checks

- **lint**: golangci-lint on darwin and linux, `go mod tidy`, builds for every GOOS, govulncheck.
- **test**: race-enabled unit and end-to-end tests on Linux and macOS.
- **tun-e2e**: `TestSystem` as root on both OSes. It creates a real TUN device,
  sets up routes and the system resolver, then runs plain
  `http.Get("http://web.bravo/")`.
- **menubar**: builds the app and renders its panel against a live daemon.
  The PNGs are uploaded as artifacts.
- **ios**: builds the Go core for iPhone and the simulator, then the app,
  its packet tunnel and the UI tests, all unsigned.
- **homebrew**: installs the formula from a tarball of the commit, then runs
  `brew test` and `brew audit --strict`.
- **linux-packages / linux-distros**: builds the `tailmux-cli` packages with
  GoReleaser and installs each on its distro (Debian, Fedora, Alpine, Arch).
  On Fedora and Arch it also runs `make && make install`.

## Releasing

Push a `v*` tag. The release workflow then:

1. runs the tests;
2. publishes binaries and the `tailmux-cli` Linux packages with GoReleaser;
3. attaches the menu bar app as a zip, and the desktop app (`.deb`, `.rpm`,
   AppImage, Windows installers);
4. pushes the formula to [GrowlyX/homebrew-tap](https://github.com/GrowlyX/homebrew-tap)
   using the `TAP_DEPLOY_KEY` deploy key;
5. installs from the tap on a clean macOS runner.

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
