package mux

import (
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
