package mux

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/GrowlyX/tailmux/internal/lab"
	"github.com/GrowlyX/tailmux/internal/tscli"
	"golang.org/x/net/dns/dnsmessage"
	"golang.org/x/net/proxy"
	"tailscale.com/client/local"
	"tailscale.com/cmd/tailscale/cli"
	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
)

func TestEndToEnd(t *testing.T) {
	log.SetOutput(io.MultiWriter(os.Stderr, Logs))
	defer log.SetOutput(os.Stderr)
	if testing.Short() {
		t.Skip("spins up three tailnets")
	}
	netns.SetEnabled(false)
	t.Cleanup(func() { netns.SetEnabled(true) })
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Minute)
	defer cancel()

	alpha, bravo, charlie, webIPs := lab.Start(t, ctx)

	// A local service for alpha's serve entry to forward to.
	served, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { served.Close() })
	go func() {
		for {
			c, err := served.Accept()
			if err != nil {
				return
			}
			fmt.Fprint(c, servedGreeting)
			c.Close()
		}
	}()

	cfg := &Config{
		StateDir: t.TempDir(),
		Hostname: "tailmux",
		SOCKS5:   "127.0.0.1:0",
		HTTP:     "127.0.0.1:0",
		Tailnets: []TailnetConfig{
			{Name: "alpha", ControlURL: alpha.URL, Ephemeral: true, Serve: []ServeEntry{{Port: e2eServePort, TCP: served.Addr().String()}}},
			{Name: "bravo", ControlURL: bravo.URL, Ephemeral: true, ShieldsUp: true},
			{Name: "charlie", ControlURL: charlie.URL, Ephemeral: true},
		},
		Pins: map[string]string{"192.0.2.128/25": "bravo"},
	}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := New(cfg, Options{MemStore: true})
	t.Cleanup(func() { m.Close() })
	// The config as a user would have written it, for the management API.
	m.ConfigPath = filepath.Join(t.TempDir(), "config.json")
	os.WriteFile(m.ConfigPath, []byte(fmt.Sprintf(`{"tailnets":[{"name":"alpha","control_url":%q},{"name":"bravo","control_url":%q,"shields_up":true},{"name":"charlie","control_url":%q}]}`, alpha.URL, bravo.URL, charlie.URL)), 0o600)
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}

	lab.Eventually(t, "all tailnets running with routes and split DNS", 90*time.Second, func() error {
		for _, s := range m.Router().Snapshots() {
			routes, peers := 0, 0
			for _, p := range s.Peers {
				routes += len(p.Routes)
				peers++
			}
			if !s.Running || routes == 0 || peers < 2 {
				return fmt.Errorf("%s: running=%v peers=%d routes=%d", s.Name, s.Running, peers, routes)
			}
			if s.Name == "charlie" && len(s.SplitDNS) == 0 {
				return fmt.Errorf("charlie: no split DNS yet")
			}
		}
		return nil
	})

	lab.WarmUp(t, func(ctx context.Context, network, addr string) (net.Conn, error) {
		c, _, err := m.DialTailnet(ctx, network, addr)
		return c, err
	})
	socksLn, _ := net.Listen("tcp", "127.0.0.1:0")
	httpLn, _ := net.Listen("tcp", "127.0.0.1:0")
	dnsPC, _ := net.ListenPacket("udp", "127.0.0.1:0")
	go m.ServeSOCKS5(socksLn)
	go http.Serve(httpLn, m.HTTPHandler(socksLn.Addr().String()))
	go m.ServeDNS(dnsPC)
	t.Cleanup(func() { socksLn.Close(); httpLn.Close(); dnsPC.Close() })

	socks, err := proxy.SOCKS5("tcp", socksLn.Addr().String(), nil, proxy.Direct)
	if err != nil {
		t.Fatal(err)
	}
	socksHTTP := &http.Client{Timeout: 20 * time.Second, Transport: &http.Transport{
		DialContext: socks.(proxy.ContextDialer).DialContext, DisableKeepAlives: true,
	}}
	getVia := func(c *http.Client, u string) (string, error) {
		resp, err := c.Get(u)
		if err != nil {
			return "", err
		}
		defer resp.Body.Close()
		b, err := io.ReadAll(resp.Body)
		return string(b), err
	}

	t.Run("web by name, all tailnets at once", func(t *testing.T) {
		cases := map[string]string{
			"http://web.alpha/":                   "alpha web", // host.<tailnet> alias
			"http://web.bravo/":                   "bravo web",
			"http://web.charlie/":                 "charlie web",
			"http://web.bravo.example.ts.net/":    "bravo web", // full MagicDNS name
			"http://web.charlie.example.ts.net./": "charlie web",
			"http://web/":                         "alpha web", // bare name: priority
		}
		for u, want := range cases {
			lab.Eventually(t, u, 30*time.Second, func() error {
				got, err := getVia(socksHTTP, u)
				if err != nil {
					return err
				}
				if got != want {
					return fmt.Errorf("got %q, want %q", got, want)
				}
				return nil
			})
		}
	})

	gw := func(addr string) (string, error) {
		c, err := socks.Dial("tcp", addr)
		if err != nil {
			return "", err
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(10 * time.Second))
		line, err := bufio.NewReader(c).ReadString('\n')
		return strings.TrimSpace(line), err
	}
	t.Run("subnets across tailnets", func(t *testing.T) {
		cases := map[string]string{
			"198.51.100.3:22":     "alpha gw 198.51.100.3:22",
			"198.51.100.137:5432": "bravo gw 198.51.100.137:5432",
			"203.0.113.10:443":    "charlie gw 203.0.113.10:443",
			"192.0.2.5:80":        "alpha gw 192.0.2.5:80",   // contested /24: priority
			"192.0.2.200:80":      "bravo gw 192.0.2.200:80", // pinned /25
		}
		for addr, want := range cases {
			lab.Eventually(t, addr, 30*time.Second, func() error {
				got, err := gw(addr)
				if err != nil {
					return err
				}
				if got != want {
					return fmt.Errorf("got %q, want %q", got, want)
				}
				return nil
			})
		}
	})

	t.Run("split DNS", func(t *testing.T) {
		lab.Eventually(t, "db.corp.internal", 30*time.Second, func() error {
			got, err := gw("db.corp.internal:5432")
			if err != nil {
				return err
			}
			if want := "charlie gw 203.0.113.200:5432"; got != want {
				return fmt.Errorf("got %q, want %q", got, want)
			}
			return nil
		})
	})

	t.Run("split DNS pointing outside the tailnet goes direct", func(t *testing.T) {
		for _, snap := range m.Router().Snapshots() {
			if slices.Contains(snap.SplitDNS, "ts.net") {
				t.Errorf("%s claims ts.net", snap.Name)
			}
		}
		tgt, err := m.Resolve(context.Background(), "public.corp.internal")
		if err != nil || tgt.Tailnet != "" || len(tgt.IPs) == 0 || tgt.IPs[0] != netip.MustParseAddr("127.0.0.1") {
			t.Fatalf("got %+v %v, want direct to 127.0.0.1", tgt, err)
		}
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "public") }))
		defer srv.Close()
		_, port, _ := net.SplitHostPort(srv.Listener.Addr().String())
		if got, err := getVia(socksHTTP, "http://public.corp.internal:"+port+"/"); err != nil || got != "public" {
			t.Fatalf("via proxy: %q %v", got, err)
		}
	})

	t.Run("http proxy", func(t *testing.T) {
		pu, _ := url.Parse("http://" + httpLn.Addr().String())
		c := &http.Client{Timeout: 20 * time.Second, Transport: &http.Transport{Proxy: http.ProxyURL(pu), DisableKeepAlives: true}}
		got, err := getVia(c, "http://web.charlie/")
		if err != nil || got != "charlie web" {
			t.Fatalf("forward proxy: %q, %v", got, err)
		}
		// CONNECT tunnel, raw.
		conn, err := net.Dial("tcp", httpLn.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		fmt.Fprintf(conn, "CONNECT 198.51.100.201:9000 HTTP/1.1\r\nHost: 198.51.100.201:9000\r\n\r\n")
		br := bufio.NewReader(conn)
		// After a CONNECT the "body" is the tunnel itself, read through br
		// below; closing it would consume the stream.
		resp, err := http.ReadResponse(br, nil) //nolint:bodyclose
		if err != nil || resp.StatusCode != 200 {
			t.Fatalf("CONNECT: %v %v", resp, err)
		}
		line, _ := br.ReadString('\n')
		if strings.TrimSpace(line) != "bravo gw 198.51.100.201:9000" {
			t.Fatalf("CONNECT payload %q", line)
		}
	})

	t.Run("direct fallback", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "local") }))
		defer srv.Close()
		got, err := getVia(socksHTTP, srv.URL)
		if err != nil || got != "local" {
			t.Fatalf("direct: %q %v", got, err)
		}
	})

	t.Run("dns server", func(t *testing.T) {
		for tn, want := range webIPs {
			got := queryA(t, dnsPC.LocalAddr().String(), "web."+tn+".")
			if got != want {
				t.Errorf("web.%s A = %v, want %v", tn, got, want)
			}
		}
		if got := queryA(t, dnsPC.LocalAddr().String(), "example.com."); got.IsValid() {
			t.Errorf("example.com should be NXDOMAIN, got %v", got)
		}
	})

	t.Run("disable, enable and stats", func(t *testing.T) {
		base := "http://" + httpLn.Addr().String()
		if code := toggle(t, base, "bravo", "disable", false); code != http.StatusForbidden {
			t.Fatalf("toggle without X-Tailmux header: %d, want 403", code)
		}
		if code := toggle(t, base, "bravo", "disable", true); code != 200 {
			t.Fatalf("disable: %d", code)
		}
		if d := m.Router().RouteIP(netip.MustParseAddr("198.51.100.137")); d.OK() {
			t.Errorf("bravo's subnet still routed while disabled: %+v", d)
		}
		if _, _, err := m.DialTailnet(context.Background(), "tcp", "web.bravo:80"); err == nil {
			t.Error("web.bravo reachable while bravo is disabled")
		}
		if d := m.Router().RouteIP(netip.MustParseAddr("192.0.2.200")); d.Tailnet != "alpha" {
			t.Errorf("pin to disabled bravo should fall back to alpha, got %+v", d)
		}
		if got, err := getVia(socksHTTP, "http://web/"); err != nil || got != "alpha web" {
			t.Errorf("web: %q %v", got, err)
		}
		if code := toggle(t, base, "bravo", "enable", true); code != 200 {
			t.Fatalf("enable: %d", code)
		}
		lab.Eventually(t, "bravo back", 30*time.Second, func() error {
			got, err := gw("198.51.100.137:22")
			if err != nil {
				return err
			}
			if got != "bravo gw 198.51.100.137:22" {
				return fmt.Errorf("got %q", got)
			}
			return nil
		})
		if code := toggle(t, base, "nope", "disable", true); code != 404 {
			t.Errorf("unknown tailnet: %d", code)
		}
		lab.Eventually(t, "stats", 5*time.Second, func() error {
			for _, ts := range m.Stats().Tailnets {
				if ts.Name == "bravo" && (ts.RxTotal == 0 || ts.TxTotal == 0 || len(ts.Rx) == 0) {
					return fmt.Errorf("bravo stats: %+v", ts)
				}
			}
			return nil
		})
	})

	t.Run("manage tailnets and settings over the API", func(t *testing.T) {
		base := "http://" + httpLn.Addr().String()
		call := func(method, path, body string, header bool) (int, string) {
			req, _ := http.NewRequest(method, base+path, strings.NewReader(body))
			if header {
				req.Header.Set("X-Tailmux", "1")
			}
			resp, err := http.DefaultClient.Do(req)
			if err != nil {
				t.Fatal(err)
			}
			defer resp.Body.Close()
			b, _ := io.ReadAll(resp.Body)
			return resp.StatusCode, string(b)
		}
		names := func() []string {
			c, _ := ReadConfig(m.ConfigPath)
			var n []string
			for _, tn := range c.Tailnets {
				n = append(n, tn.Name)
			}
			return n
		}

		// A fourth tailnet, joined while running.
		// Its own budget: under -race the shared test context is mostly
		// spent by the time this runs.
		dctx, dcancel := context.WithTimeout(context.Background(), 3*time.Minute)
		defer dcancel()
		delta := lab.NewTailnet(t, "delta")
		delta.WebNode(t, dctx)
		body := fmt.Sprintf(`{"name":"delta","control_url":%q,"ephemeral":true}`, delta.URL)
		if code, _ := call("POST", "/tailnets", body, false); code != 403 {
			t.Fatalf("add without header: %d", code)
		}
		if code, out := call("POST", "/tailnets", body, true); code != 201 {
			t.Fatalf("add: %d %s", code, out)
		}
		if code, _ := call("POST", "/tailnets", body, true); code != 400 {
			t.Errorf("duplicate add: %d", code)
		}
		if code, _ := call("POST", "/tailnets", `{"name":"no dots.here"}`, true); code != 400 {
			t.Errorf("bad name: %d", code)
		}
		if got := names(); !slices.Equal(got, []string{"alpha", "bravo", "charlie", "delta"}) {
			t.Fatalf("config after add: %v", got)
		}
		lab.Eventually(t, "web.delta reachable", 60*time.Second, func() error {
			got, err := getVia(socksHTTP, "http://web.delta/")
			if err != nil {
				return err
			}
			if got != "delta web" {
				return fmt.Errorf("got %q", got)
			}
			return nil
		})

		if code, _ := call("DELETE", "/tailnets/delta", "", true); code != 204 {
			t.Fatalf("remove: %d", code)
		}
		if code, _ := call("DELETE", "/tailnets/delta", "", true); code != 404 {
			t.Errorf("remove twice: %d", code)
		}
		if got := names(); !slices.Equal(got, []string{"alpha", "bravo", "charlie"}) {
			t.Fatalf("config after remove: %v", got)
		}
		if d := m.Router().RouteName("web.delta"); d.OK() {
			t.Errorf("removed tailnet still routes: %+v", d)
		}

		if code, out := call("PUT", "/settings", `{"tun":true,"auto_update":false,"hostname":"laptop"}`, true); code != 200 || !strings.Contains(out, "restart_required") {
			t.Fatalf("settings: %d %s", code, out)
		}
		c, _ := ReadConfig(m.ConfigPath)
		if !c.TUN.Enabled || c.Updates.AutoEnabled() || c.Hostname != "laptop" {
			t.Errorf("settings not saved: %+v", c)
		}
		if code, out := call("GET", "/config", "", false); code != 200 || !strings.Contains(out, `"laptop"`) {
			t.Errorf("config view: %d %s", code, out)
		}
		log.Printf("hello from the log ring")
		if code, out := call("GET", "/logs?n=50", "", false); code != 200 || !strings.Contains(out, "hello from the log ring") {
			t.Errorf("logs: %d %.200s", code, out)
		}
	})

	t.Run("tailscale CLI against each tailnet", func(t *testing.T) {
		api := httpLn.Addr().String()
		for _, name := range []string{"alpha", "bravo"} {
			var out strings.Builder
			cli.Stdout = &out
			err := tscli.Run(ctx, api, name, []string{"status", "--json", "--self", "--peers=false"})
			cli.Stdout = os.Stdout
			if err != nil {
				t.Fatalf("%s: %v", name, err)
			}
			if !strings.Contains(out.String(), name+".example.ts.net") {
				t.Errorf("%s: status is from another tailnet:\n%s", name, out.String())
			}
		}

		// Upgrades pass through too: this is the dial behind `tailscale nc`.
		b, err := tscli.NewBridge(api, "bravo")
		if err != nil {
			t.Fatal(err)
		}
		defer b.Close()
		lc := &local.Client{Socket: b.Path, UseSocketOnly: true}
		c, err := lc.UserDial(ctx, "tcp", "web", 80)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		fmt.Fprint(c, "GET / HTTP/1.0\r\nHost: web\r\n\r\n")
		body, _ := io.ReadAll(c)
		if !strings.Contains(string(body), "bravo web") {
			t.Errorf("dial through bravo got %q", body)
		}

		// A web page can't reach it.
		resp, err := http.Get("http://" + api + "/tailnets/alpha/localapi/v0/status")
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusForbidden {
			t.Errorf("without X-Tailmux: %s", resp.Status)
		}
	})

	t.Run("status, conflicts and PAC", func(t *testing.T) {
		st := m.Status()
		for _, tn := range st.Tailnets {
			t.Logf("%s: %s suffix=%s self=%v peers=%d routes=%v dns=%v", tn.Name, tn.State, tn.Suffix, tn.SelfIPs, tn.Peers, tn.Routes, tn.SplitDNS)
		}
		found := false
		for _, c := range st.Conflicts {
			t.Logf("conflict %s: %v -> %s", c.What, c.Tailnets, c.Winner)
			if c.What == "192.0.2.0/24" && c.Winner == "alpha" {
				found = true
			}
		}
		if !found {
			t.Error("expected 192.0.2.0/24 conflict won by alpha")
		}
		pac := m.PAC("127.0.0.1:1056", "127.0.0.1:1055")
		for _, want := range []string{`"alpha.example.ts.net"`, `"corp.internal"`, `isInNet(host, "198.51.100.128", "255.255.255.128")`} {
			if !strings.Contains(pac, want) {
				t.Errorf("PAC missing %s:\n%s", want, pac)
			}
		}
	})

	t.Run("serve from the config", func(t *testing.T) {
		tn := m.Tailnet("alpha")
		peer, _ := alpha.Node(t, ctx, "client")
		self := netip.MustParseAddr(tn.Status().SelfIPs[0])
		addr := netip.AddrPortFrom(self, e2eServePort).String()
		lab.Eventually(t, "a peer reaches the local service through serve", 30*time.Second, func() error {
			c, err := peer.Dial(ctx, "tcp", addr)
			if err != nil {
				return fmt.Errorf("%w (serve error %q)", err, tn.Status().ServeError)
			}
			defer c.Close()
			c.SetDeadline(time.Now().Add(5 * time.Second))
			b, err := io.ReadAll(c)
			if string(b) != servedGreeting {
				return fmt.Errorf("got %q, %v", b, err)
			}
			return nil
		})
		if _, err := os.Stat(filepath.Join(tn.srv.Dir, serveRecordFile)); err != nil {
			t.Errorf("serve record: %v", err)
		}
	})

	t.Run("inbound to local services", func(t *testing.T) {
		if _, err := lanAddrs(); err != nil {
			t.Skip(err)
		}
		public := greeter(t, "0.0.0.0:0")
		private := greeter(t, "127.0.0.1:0")
		peer, _ := alpha.Node(t, ctx, "inbound-client")
		self := netip.MustParseAddr(m.Tailnet("alpha").Status().SelfIPs[0])
		read := func(ln net.Listener) (string, error) {
			port := uint16(ln.Addr().(*net.TCPAddr).Port)
			c, err := peer.Dial(ctx, "tcp", netip.AddrPortFrom(self, port).String())
			if err != nil {
				return "", err
			}
			defer c.Close()
			c.SetDeadline(time.Now().Add(5 * time.Second))
			b, _ := io.ReadAll(c)
			return string(b), nil
		}
		lab.Eventually(t, "a peer reaches a service on 0.0.0.0", 30*time.Second, func() error {
			if got, err := read(public); got != servedGreeting {
				return fmt.Errorf("got %q, %v", got, err)
			}
			return nil
		})
		if got, _ := read(private); got != "" {
			t.Errorf("127.0.0.1-only service reached from the tailnet: %q", got)
		}
	})

	t.Run("taildrop both ways", func(t *testing.T) {
		if runtime.GOOS == "windows" {
			t.Skip("no Taildrop on Windows")
		}
		// Lab nodes each have their own user; these caps stand in for "same owner".
		alpha.Control.SetGlobalAppCaps(tailcfg.PeerCapMap{
			tailcfg.PeerCapabilityFileSharingTarget: nil,
			tailcfg.PeerCapabilityFileSharingSend:   nil,
		})
		sender, _ := alpha.Node(t, ctx, "taildrop-sender")
		slc, err := sender.LocalClient()
		if err != nil {
			t.Fatal(err)
		}
		self, err := m.Tailnet("alpha").srv.LocalClient()
		if err != nil {
			t.Fatal(err)
		}
		st, err := self.StatusWithoutPeers(ctx)
		if err != nil {
			t.Fatal(err)
		}
		var target tailcfg.StableNodeID
		lab.Eventually(t, "tailmux is a Taildrop target", 30*time.Second, func() error {
			targets, err := slc.FileTargets(ctx)
			if err != nil {
				return err
			}
			for _, ft := range targets {
				if ft.Node.StableID == st.Self.ID {
					target = ft.Node.StableID
					return nil
				}
			}
			return fmt.Errorf("not among %d targets", len(targets))
		})
		const content = "a screenshot"
		if err := slc.PushFile(ctx, target, int64(len(content)), "shot.png", strings.NewReader(content)); err != nil {
			t.Fatal(err)
		}

		// Fetched the way a user would, through the CLI.
		dir := t.TempDir()
		if err := tscli.Run(ctx, httpLn.Addr().String(), "alpha", []string{"file", "get", dir}); err != nil {
			t.Fatal(err)
		}
		if got, err := os.ReadFile(filepath.Join(dir, "shot.png")); string(got) != content {
			t.Errorf("received %q, %v", got, err)
		}

		// And the other way: `file cp` from this machine to the peer.
		out := filepath.Join(t.TempDir(), "reply.txt")
		os.WriteFile(out, []byte("thanks"), 0o600)
		if err := tscli.Run(ctx, httpLn.Addr().String(), "alpha", []string{"file", "cp", out, "taildrop-sender:"}); err != nil {
			t.Fatal(err)
		}
		lab.Eventually(t, "the peer got the reply", 10*time.Second, func() error {
			files, err := slc.WaitingFiles(ctx)
			if err != nil || len(files) != 1 || files[0].Name != "reply.txt" {
				return fmt.Errorf("waiting files %v, %v", files, err)
			}
			return nil
		})
	})

	// PeerAPI skips the packet filter and Taildrop ignores shields-up:
	// tailmux has to keep files from a shields-up tailnet out itself.
	t.Run("shields up refuses taildrop", func(t *testing.T) {
		bravo.Control.SetGlobalAppCaps(tailcfg.PeerCapMap{
			tailcfg.PeerCapabilityFileSharingTarget: nil,
			tailcfg.PeerCapabilityFileSharingSend:   nil,
		})
		sender, _ := bravo.Node(t, ctx, "shielded-sender")
		slc, err := sender.LocalClient()
		if err != nil {
			t.Fatal(err)
		}
		self, err := m.Tailnet("bravo").lc.StatusWithoutPeers(ctx)
		if err != nil {
			t.Fatal(err)
		}
		// Taildrop's target check doesn't look at shields-up either, so
		// tailmux still shows up as a target: only the transfer must fail.
		lab.Eventually(t, "the sender sees tailmux", 30*time.Second, func() error {
			targets, err := slc.FileTargets(ctx)
			if err != nil {
				return err
			}
			for _, ft := range targets {
				if ft.Node.StableID == self.Self.ID {
					return nil
				}
			}
			return fmt.Errorf("not among %d targets", len(targets))
		})
		pctx, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		const content = "should not arrive"
		if err := slc.PushFile(pctx, self.Self.ID, int64(len(content)), "blocked.txt", strings.NewReader(content)); err == nil {
			t.Error("a shields-up tailnet sent a file to this machine")
		}
	})

	// bravo has shields_up: tailmux still reaches its devices, but none
	// of them reach this machine, not even a service on 0.0.0.0.
	t.Run("shields up", func(t *testing.T) {
		if _, err := lanAddrs(); err != nil {
			t.Skip(err)
		}
		prefs, err := m.Tailnet("bravo").lc.GetPrefs(ctx)
		if err != nil {
			t.Fatal(err)
		}
		if !prefs.ShieldsUp {
			t.Fatal("bravo's node runs without shields up")
		}
		peer, _ := bravo.Node(t, ctx, "shielded-client")
		pln, err := peer.Listen("tcp", ":80")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { pln.Close() })
		go func() {
			for {
				c, err := pln.Accept()
				if err != nil {
					return
				}
				fmt.Fprint(c, servedGreeting)
				c.Close()
			}
		}()
		// Outgoing works, which also proves the path between the two is up.
		lab.Eventually(t, "tailmux reaches the bravo peer", 30*time.Second, func() error {
			c, _, err := m.DialTailnet(ctx, "tcp", "shielded-client.bravo:80")
			if err != nil {
				return err
			}
			defer c.Close()
			c.SetDeadline(time.Now().Add(5 * time.Second))
			if b, _ := io.ReadAll(c); string(b) != servedGreeting {
				return fmt.Errorf("got %q", b)
			}
			return nil
		})
		public := greeter(t, "0.0.0.0:0")
		self := netip.MustParseAddr(m.Tailnet("bravo").Status().SelfIPs[0])
		dctx, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		c, err := peer.Dial(dctx, "tcp", netip.AddrPortFrom(self, uint16(public.Addr().(*net.TCPAddr).Port)).String())
		if err != nil {
			return // dropped, as it should be
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(5 * time.Second))
		if b, _ := io.ReadAll(c); len(b) > 0 {
			t.Errorf("a bravo device reached a service on 0.0.0.0 despite shields up: %q", b)
		}
	})
}

// greeter listens on addr and writes servedGreeting to each connection.
func greeter(t *testing.T, addr string) net.Listener {
	t.Helper()
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			fmt.Fprint(c, servedGreeting)
			c.Close()
		}
	}()
	return ln
}

const (
	e2eServePort   = 3773
	servedGreeting = "served from tailmux"
)

func toggle(t *testing.T, base, name, action string, header bool) int {
	t.Helper()
	req, _ := http.NewRequest("POST", base+"/tailnets/"+name+"/"+action, nil)
	if header {
		req.Header.Set("X-Tailmux", "1")
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	return resp.StatusCode
}

func queryA(t *testing.T, server, name string) netip.Addr {
	t.Helper()
	b := dnsmessage.NewBuilder(nil, dnsmessage.Header{ID: 42, RecursionDesired: true})
	b.StartQuestions()
	b.Question(dnsmessage.Question{Name: dnsmessage.MustNewName(name), Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET})
	q, _ := b.Finish()
	c, err := net.Dial("udp", server)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(10 * time.Second))
	c.Write(q)
	buf := make([]byte, 1500)
	n, err := c.Read(buf)
	if err != nil {
		t.Fatal(err)
	}
	ips, _ := parseDNSAddrs(buf[:n])
	if len(ips) == 0 {
		return netip.Addr{}
	}
	return ips[0]
}
