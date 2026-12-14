package mux

import (
	"bufio"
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

	t.Run("explicit subnet pin", func(t *testing.T) {
		// Use a second node so the original no-pin client stays unchanged.
		const pin = "192.0.2.128/25"
		cfg := &Config{
			StateDir: t.TempDir(), Hostname: "pinned",
			Tailnets: []TailnetConfig{{Name: "work", PeerOnly: true, ControlURL: n.URL, Ephemeral: true}},
			Pins:     map[string]string{pin: "work"},
		}
		if err := cfg.Normalize(); err != nil {
			t.Fatal(err)
		}
		m := New(cfg, Options{MemStore: true})
		defer m.Close()
		if err := m.Start(ctx); err != nil {
			t.Fatal(err)
		}
		lab.Eventually(t, "pinned gateway greeting", 30*time.Second, func() error {
			attempt, cancel := context.WithTimeout(ctx, 5*time.Second)
			defer cancel()
			c, _, err := m.DialTailnet(attempt, "tcp", "192.0.2.200:80")
			if err != nil {
				return err
			}
			defer c.Close()
			c.SetReadDeadline(time.Now().Add(5 * time.Second))
			line, err := bufio.NewReader(c).ReadString('\n')
			if err != nil {
				return err
			}
			if line != "work gw 192.0.2.200:80\n" {
				return fmt.Errorf("unexpected gateway reply %q", line)
			}
			return nil
		})
		r := m.Router()
		if prefixes, _ := r.Claims(); len(prefixes) != 1 || prefixes[0] != netip.MustParsePrefix(pin) {
			t.Fatalf("expected only %s, got %v", pin, prefixes)
		}
		if d := r.RouteIP(netip.MustParseAddr("192.0.2.42")); d.OK() {
			t.Fatalf("unpinned half of gateway subnet claimed: %+v", d)
		}
	})
}
