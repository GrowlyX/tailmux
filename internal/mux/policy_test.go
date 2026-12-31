package mux

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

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
	defer netns.SetEnabled(true)
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Minute)
	defer cancel()
	n := lab.NewTailnet(t, "home")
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

	set(Policy{ShieldsUp: &off, PeerOnly: &on})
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

func TestSetPolicyAPI(t *testing.T) {
	m := New(&Config{StateDir: t.TempDir(), Tailnets: []TailnetConfig{
		{Name: "home"}, {Name: "served", Serve: []ServeEntry{{Port: 3773, TCP: "3773"}}},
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
