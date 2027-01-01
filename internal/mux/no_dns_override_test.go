package mux

import (
	"context"
	"errors"
	"net/netip"
	"testing"
	"time"

	"tailscale.com/net/netns"

	"github.com/GrowlyX/tailmux/internal/lab"
)

// TestNoDNSOverride: no_dns_override leaves names no tailnet claims to the
// system's DNS, though the tailnet hands out global nameservers.
func TestNoDNSOverride(t *testing.T) {
	if testing.Short() {
		t.Skip("spins up a tailnet")
	}
	netns.SetEnabled(false)
	t.Cleanup(func() { netns.SetEnabled(true) })
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()

	const name = "db.corp.internal"
	f := lab.NewTailnet(t, "override")
	f.GlobalDNS(t, ctx, "corp.internal", netip.MustParseAddr("203.0.113.53"))
	start := func(ignore bool) *Mux {
		cfg := &Config{StateDir: t.TempDir(), Hostname: "tailmux", Tailnets: []TailnetConfig{{Name: "override", ControlURL: f.URL, Ephemeral: true, NoDNSOverride: ignore}}}
		if err := cfg.Normalize(); err != nil {
			t.Fatal(err)
		}
		m := New(cfg, Options{MemStore: true})
		t.Cleanup(func() { m.Close() })
		if err := m.Start(ctx); err != nil {
			t.Fatal(err)
		}
		// The nameservers show up with the DNS config, so once they're
		// here the override has been seen too.
		lab.Eventually(t, "the tailnet's global nameservers", 90*time.Second, func() error {
			if tn := m.get("override"); tn == nil || !tn.Snapshot().Running || len(tn.Resolvers(name)) == 0 {
				return errors.New("not there yet")
			}
			return nil
		})
		return m
	}

	for _, ignore := range []bool{false, true} {
		m := start(ignore)
		if got := m.TakesAllDNS(); got == ignore {
			t.Errorf("no_dns_override %v: TakesAllDNS %v, want %v", ignore, got, !ignore)
		}
		if tn, err := m.UnclaimedTailnet(); err != nil || (tn == nil) != ignore {
			t.Errorf("no_dns_override %v: unclaimed names go to %v, %v", ignore, tn, err)
		}
		if s := m.get("override").Snapshot().Suffix; s == "" {
			t.Errorf("no_dns_override %v: MagicDNS suffix is gone", ignore)
		}
	}
}

// The same through SetPolicy, both ways, while the tailnet runs.
func TestSetNoDNSOverride(t *testing.T) {
	if testing.Short() {
		t.Skip("spins up a tailnet")
	}
	netns.SetEnabled(false)
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Minute)
	defer cancel()
	f := lab.NewTailnet(t, "override")
	f.GlobalDNS(t, ctx, "corp.internal", netip.MustParseAddr("203.0.113.53"))
	cfg := &Config{StateDir: t.TempDir(), Hostname: "tailmux", Tailnets: []TailnetConfig{{Name: "override", ControlURL: f.URL}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := New(cfg, Options{})
	t.Cleanup(func() { m.Close() })
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}
	takes := func(want bool) {
		t.Helper()
		lab.Eventually(t, "the tailnet's DNS config", 60*time.Second, func() error {
			tn := m.get("override")
			if !tn.Snapshot().Running || len(tn.Resolvers("db.corp.internal")) == 0 || m.TakesAllDNS() != want {
				return errors.New("not there yet")
			}
			return nil
		})
	}
	takes(true)
	for _, ignore := range []bool{true, false} {
		if _, err := m.SetPolicy("override", Policy{NoDNSOverride: &ignore}); err != nil {
			t.Fatal(err)
		}
		// Not even while the new node connects.
		if ignore && m.TakesAllDNS() {
			t.Error("still takes every name right after the change")
		}
		takes(!ignore)
	}
}
