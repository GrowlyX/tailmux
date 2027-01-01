package mux

import (
	"context"
	"fmt"
	"testing"
	"time"

	"github.com/GrowlyX/tailmux/internal/lab"
	"tailscale.com/net/netns"
)

func TestDemandSuffix(t *testing.T) {
	d := Demand{Domains: map[string]string{"work.ts.net": "work", "lab.work.ts.net": "lab"}}
	for q, want := range map[string]string{"host.WORK.ts.net.": "work", "a.lab.work.ts.net": "lab", "evilwork.ts.net": "", "work.ts.net.example": "", "ts.net": ""} {
		if got := d.owner(q); got != want {
			t.Errorf("%s: got %q, want %q", q, got, want)
		}
	}
}

func TestDemandWake(t *testing.T) {
	if testing.Short() {
		t.Skip("starts a lab tailnet")
	}
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	ctx := t.Context()
	n := lab.NewTailnet(t, "work")
	n.WebNode(t, ctx)
	cfg := &Config{StateDir: t.TempDir(), Hostname: "test", Tailnets: []TailnetConfig{{Name: "work", ControlURL: n.URL, Ephemeral: true}, {Name: "home", ControlURL: "http://127.0.0.1:1"}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := New(cfg, Options{MemStore: true})
	defer m.Close()
	policy := Demand{Selected: []string{}, Domains: map[string]string{n.Domain: "work"}}
	if err := m.ConfigureDemand(policy); err != nil {
		t.Fatal(err)
	}
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}
	if m.WakeName("unrelated.example") || m.get("work").started || m.get("home").started {
		t.Fatal("unexpected initial login")
	}
	m.used.Store(0)
	m.get("work").traffic.used.Store(0)
	m.WakeName("web." + n.Domain)
	if m.IdleFor() > time.Minute {
		t.Fatal("a lookup isn't use")
	}
	lab.Eventually(t, "wake work only", 40*time.Second, func() error {
		if m.WakeName("web."+n.Domain) || m.get("work").Status().Peers == 0 {
			return fmt.Errorf("waiting for work")
		}
		return nil
	})
	if m.get("home").started {
		t.Fatal("unrelated node started")
	}
	if err := m.SetEnabled(ctx, "work", false); err != nil {
		t.Fatal(err)
	}
	if m.WakeName("web."+n.Domain) || m.get("work").Enabled() {
		t.Fatal("manual disable ignored")
	}
}

func TestDemandAddAndEnable(t *testing.T) {
	if testing.Short() {
		t.Skip("starts a lab tailnet")
	}
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	ctx := t.Context()
	n := lab.NewTailnet(t, "home")
	cfg := &Config{StateDir: t.TempDir(), Hostname: "test", Tailnets: []TailnetConfig{{Name: "work", ControlURL: n.URL, Ephemeral: true}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := New(cfg, Options{MemStore: true})
	defer m.Close()
	if err := m.ConfigureDemand(Demand{Selected: []string{"work"}}); err != nil {
		t.Fatal(err)
	}
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}
	home, err := m.AddTailnet(TailnetConfig{Name: "home", Hostname: "phone", ControlURL: n.URL, Ephemeral: true})
	if err != nil {
		t.Fatal(err)
	}
	if home.started || home.Enabled() {
		t.Fatal("excluded addition started")
	}
	request, cancel := context.WithCancel(ctx)
	err = m.SetEnabled(request, "home", true)
	cancel()
	if err != nil {
		t.Fatal(err)
	}
	// This peer cannot be in the snapshot returned by the enable request.
	_, ip := n.Node(t, ctx, "late")
	lab.Eventually(t, "netmap after request cancellation", 30*time.Second, func() error {
		for _, peer := range home.Snapshot().Peers {
			if peer.Name == "late" {
				return nil
			}
		}
		return fmt.Errorf("waiting for late peer %s", ip)
	})

	// Removing a disabled login must not block a replacement with the
	// same name, or change the selection for other nodes.
	if err := m.SetEnabled(ctx, "work", false); err != nil {
		t.Fatal(err)
	}
	if err := m.RemoveTailnet("work"); err != nil {
		t.Fatal(err)
	}
	replacement, err := m.AddTailnet(TailnetConfig{Name: "work", Hostname: "replacement", ControlURL: n.URL, Ephemeral: true})
	if err != nil {
		t.Fatal(err)
	}
	if !replacement.Enabled() || !replacement.started {
		t.Fatal("replacement inherited the previous login's disable override")
	}
	if err := m.ConfigureDemand(Demand{Selected: []string{"work"}}); err != nil {
		t.Fatal(err)
	}
	if home.Enabled() {
		t.Fatal("temporary enable changed the saved selection")
	}
}
