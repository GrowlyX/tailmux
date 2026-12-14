package mux

import (
	"context"
	"fmt"
	"net/netip"
	"testing"
	"time"

	"github.com/GrowlyX/tailmux/internal/lab"
	"tailscale.com/net/netns"
)

func TestPeerOnly(t *testing.T) {
	if testing.Short() {
		t.Skip("spins up a tailnet")
	}
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	n := lab.NewTailnet(t, "work")
	n.SplitDNS(t, ctx, "corp.internal", netip.MustParseAddr("192.0.2.1"))
	n.WebNode(t, ctx)
	n.Gateway(t, ctx, "192.0.2.0/24")
	cfg := &Config{StateDir: t.TempDir(), Hostname: "test", Tailnets: []TailnetConfig{{Name: "work", PeerOnly: true, ControlURL: n.URL, Ephemeral: true}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := New(cfg, Options{MemStore: true})
	defer m.Close()
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}
	tn := m.Tailnet("work")
	lab.Eventually(t, "peer-only routing", 60*time.Second, func() error {
		if tn.Status().Peers < 3 {
			return fmt.Errorf("waiting for peers")
		}
		prefs, err := tn.lc.GetPrefs(ctx)
		if err != nil {
			return err
		}
		if prefs.RouteAll || prefs.ShieldsUp {
			return fmt.Errorf("unexpected route or shields preference")
		}
		prefixes, domains := m.Router().Claims()
		if len(domains) != 1 || domains[0] != tn.Status().Suffix || len(m.Router().SearchDomains()) != 0 {
			return fmt.Errorf("unexpected DNS claims %v", domains)
		}
		if len(prefixes) > 0 {
			return fmt.Errorf("unexpected routes")
		}
		c, _, err := m.DialTailnet(ctx, "tcp", "web."+n.Domain+":80")
		if err != nil {
			return err
		}
		return c.Close()
	})
}
