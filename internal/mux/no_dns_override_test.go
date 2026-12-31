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
