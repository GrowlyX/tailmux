package mux

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"
	"tailscale.com/net/netns"

	"github.com/GrowlyX/tailmux/internal/lab"
)

// Changing a policy keeps the login (same device, same address), takes
// effect on incoming connections and is saved.
func TestSetPolicy(t *testing.T) {
	if testing.Short() {
		t.Skip("starts a lab tailnet")
	}
	netns.SetEnabled(false)
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Minute)
	defer cancel()
	n := lab.NewTailnet(t, "home")
	n.SplitDNS(t, ctx, "corp.internal", netip.MustParseAddr("203.0.113.200"))
	other, _ := n.Node(t, ctx, "other")
	n.Gateway(t, ctx, "198.51.100.0/24")

	dir := t.TempDir()
	path := filepath.Join(dir, "config.json")
	os.WriteFile(path, []byte(fmt.Sprintf(`{"tailnets":[{"name":"home","control_url":%q,"shields_up":true}]}`, n.URL)), 0o600)
	cfg, err := LoadConfig(path)
	if err != nil {
		t.Fatal(err)
	}
	cfg.StateDir, cfg.Tailnets[0].Hostname = filepath.Join(dir, "state"), "phone"
	m := New(cfg, Options{}) // a real state directory: the login has to survive
	defer func() { m.Close() }()
	m.ConfigPath = path
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}

	running := func() string {
		t.Helper()
		var ip string
		lab.Eventually(t, "home runs", 60*time.Second, func() error {
			st := m.get("home").Status()
			if st.State != "Running" || len(st.SelfIPs) == 0 || st.Peers < 2 {
				return fmt.Errorf("%+v", st)
			}
			ip = st.SelfIPs[0]
			return nil
		})
		return ip
	}
	// With shields down tailmux takes every connection, then looks for a
	// local service; with shields up nothing answers.
	reach := func(ip string) error {
		ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
		defer cancel()
		c, err := other.Dial(ctx, "tcp", net.JoinHostPort(ip, "3773"))
		if err == nil {
			c.Close()
		}
		return err
	}
	routes := func() int { return len(m.get("home").Status().Routes) }
	set := func(p Policy) {
		t.Helper()
		if _, err := m.SetPolicy("home", p); err != nil {
			t.Fatal(err)
		}
	}
	on, off := true, false

	ip := running()
	if reach(ip) == nil {
		t.Fatal("reached this device with shields up")
	}
	lab.Eventually(t, "subnet routes", 30*time.Second, func() error {
		if routes() == 0 {
			return errors.New("none")
		}
		return nil
	})

	// While the node is replaced its names and routes stay claimed, so
	// nothing meant for this tailnet goes elsewhere.
	inside := netip.MustParseAddr("198.51.100.3")
	lab.Eventually(t, "split DNS", 30*time.Second, func() error {
		if !m.Router().RouteName("db.corp.internal").OK() {
			return errors.New("not claimed")
		}
		return nil
	})
	done := make(chan struct{})
	var watch sync.WaitGroup
	watch.Go(func() {
		for {
			select {
			case <-done:
				return
			case <-time.After(time.Millisecond):
			}
			r := m.Router()
			if !r.RouteName("db.corp.internal").OK() || !r.RouteName("other.home.example.ts.net").OK() || !r.RouteIP(inside).OK() {
				t.Error("claims dropped while the node was replaced")
				return
			}
		}
	})
	set(Policy{ShieldsUp: &off})
	running()
	close(done)
	watch.Wait()

	set(Policy{PeerOnly: &on})
	if got := running(); got != ip {
		t.Errorf("address changed from %s to %s: the login was lost", ip, got)
	}
	lab.Eventually(t, "incoming connections with shields down", 30*time.Second, func() error { return reach(ip) })
	if routes() != 0 {
		t.Error("peers only still takes subnet routes")
	}

	set(Policy{ShieldsUp: &on})
	running()
	if reach(ip) == nil {
		t.Error("reached this device after raising shields again")
	}
	if !m.get("home").cfg.PeerOnly {
		t.Error("an absent field changed")
	}

	// While it's off, a change doesn't connect it. Turning it on does, with
	// the same login and the new policy.
	if err := m.SetEnabled(ctx, "home", false); err != nil {
		t.Fatal(err)
	}
	set(Policy{ShieldsUp: &off})
	if tn := m.get("home"); tn.up.Load() || tn.Enabled() {
		t.Error("changing its policy started a tailnet that is off")
	}
	if err := m.SetEnabled(ctx, "home", true); err != nil {
		t.Fatal(err)
	}
	if got := running(); got != ip {
		t.Errorf("address changed from %s to %s after turning it on", ip, got)
	}
	lab.Eventually(t, "incoming connections after turning it on", 30*time.Second, func() error { return reach(ip) })
	set(Policy{ShieldsUp: &on})

	saved, err := ReadConfig(path)
	if err != nil {
		t.Fatal(err)
	}
	if s := saved.Tailnets[0]; !s.ShieldsUp || !s.PeerOnly || s.Hostname != "" {
		t.Errorf("saved %+v", s)
	}
}

// A policy change must not turn a tailnet on.
func TestSetPolicyKeepsTailnetOff(t *testing.T) {
	m := New(&Config{StateDir: t.TempDir(), Tailnets: []TailnetConfig{{Name: "home"}, {Name: "work"}}}, Options{MemStore: true})
	if err := m.ConfigureDemand(Demand{Selected: []string{}}); err != nil {
		t.Fatal(err)
	}
	m.get("home").disabled.Store(true)
	on := true
	next, err := m.SetPolicy("home", Policy{ShieldsUp: &on})
	if err != nil {
		t.Fatal(err)
	}
	if next.Enabled() || next.started || !next.cfg.ShieldsUp || m.get("home") != next || m.list()[0] != next {
		t.Errorf("enabled %v, started %v, cfg %+v", next.Enabled(), next.started, next.cfg)
	}
}

// A change that couldn't be saved is saved by asking again.
func TestSetPolicySavesOnRetry(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.json")
	m := New(&Config{StateDir: t.TempDir(), Tailnets: []TailnetConfig{{Name: "home", State: "home"}}}, Options{MemStore: true})
	m.ConfigPath = path
	os.Mkdir(path, 0o700) // a config that can't be read or replaced
	on := true
	if _, err := m.SetPolicy("home", Policy{ShieldsUp: &on}); err == nil {
		t.Fatal("saved to a directory")
	}
	os.Remove(path)
	os.WriteFile(path, []byte(`{"tailnets":[{"name":"home","state":"home"}]}`), 0o600)
	if _, err := m.SetPolicy("home", Policy{ShieldsUp: &on}); err != nil {
		t.Fatal(err)
	}
	if saved, err := ReadConfig(path); err != nil || !saved.Tailnets[0].ShieldsUp {
		t.Errorf("not saved on retry: %+v, %v", saved, err)
	}
}

// Names can reach a tailnet whose node hasn't started yet.
func TestUseBeforeStart(t *testing.T) {
	m := New(&Config{StateDir: t.TempDir(), Tailnets: []TailnetConfig{{Name: "home"}}}, Options{MemStore: true})
	tn := m.get("home")
	if _, err := m.Resolve(t.Context(), "db.home"); err == nil {
		t.Error("resolved a name")
	}
	if _, err := tn.Dial(t.Context(), "tcp", "100.64.0.1:80"); err == nil || tn.srv.Sys() != nil {
		t.Errorf("Dial started the node: %v", err)
	}
	if _, err := tn.QueryDNS(t.Context(), "db.home", dnsmessage.TypeTXT); err == nil {
		t.Error("answered a query")
	}
	if err := tn.Ping(t.Context(), netip.MustParseAddr("100.64.0.1")); err == nil {
		t.Error("pinged")
	}
}

func TestSetPolicyAPI(t *testing.T) {
	m := New(&Config{StateDir: t.TempDir(), Tailnets: []TailnetConfig{
		{Name: "home"}, {Name: "served", Serve: []ServeEntry{{Port: 3773, TCP: "3773"}}},
		{Name: "passing", Ephemeral: true},
	}}, Options{MemStore: true})
	for _, tn := range m.list() {
		tn.disabled.Store(true)
	}
	for _, c := range []struct {
		name, body, header string
		want               int
	}{
		{"home", `{"shields_up":true}`, "", 403},
		{"home", `{"shields_up":true}`, "1", 200},
		{"home", `{"auth_key":"x"}`, "1", 400},
		{"gone", `{"shields_up":true}`, "1", 404},
		{"served", `{"shields_up":true}`, "1", 500},
		{"passing", `{"shields_up":true}`, "1", 409},
	} {
		r := httptest.NewRequest("PATCH", "/tailnets/"+c.name, strings.NewReader(c.body))
		if c.header != "" {
			r.Header.Set("X-Tailmux", c.header)
		}
		w := httptest.NewRecorder()
		m.HTTPHandler("").ServeHTTP(w, r)
		if w.Code != c.want {
			t.Errorf("%s %s: %d %s, want %d", c.name, c.body, w.Code, w.Body, c.want)
		}
		if c.want == 200 && !json.Valid(w.Body.Bytes()) {
			t.Errorf("reply: %s", w.Body)
		}
	}
	if !m.get("home").cfg.ShieldsUp || m.get("served").cfg.ShieldsUp {
		t.Error("wrong tailnets changed")
	}
}
