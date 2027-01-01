package mux

import (
	"context"
	"encoding/json"
	"os"
	"os/signal"
	"strconv"
	"testing"
	"time"

	"github.com/GrowlyX/tailmux/internal/lab"
	"tailscale.com/net/netns"
)

// TestLab keeps three fake tailnets running so the real binary can be
// exercised by hand:
//
//	TAILMUX_LAB=/tmp/lab.json go test ./internal/mux -run TestLab -timeout 0
//	tailmux up -config /tmp/lab.json
//
// TAILMUX_LAB_HOST=<LAN address> lets a phone join, and TAILMUX_LAB_PEERS=<n>
// adds that many idle devices to each tailnet (docs/ios-device-test.md). It
// runs for an hour, or for TAILMUX_LAB_FOR=<duration>.
func TestLab(t *testing.T) {
	out := os.Getenv("TAILMUX_LAB")
	if out == "" {
		t.Skip("set TAILMUX_LAB=<config path> to run")
	}
	netns.SetEnabled(false)
	if h := os.Getenv("TAILMUX_LAB_HOST"); h != "" {
		lab.Host = h
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	alpha, bravo, charlie, webIPs := lab.Start(t, ctx)

	alpha.ShareFiles(t, ctx, "iphone")

	if n, _ := strconv.Atoi(os.Getenv("TAILMUX_LAB_PEERS")); n > 0 {
		for _, f := range []*lab.Tailnet{alpha, bravo, charlie} {
			f.AddIdlePeers(n)
		}
	}
	for _, f := range []*lab.Tailnet{alpha, bravo, charlie} {
		t.Logf("%s: login server %s", f.Name, f.URL)
	}

	cfg := map[string]any{
		"state_dir": t.TempDir(),
		"hostname":  "tailmux",
		"socks5":    "127.0.0.1:21055",
		"http":      "127.0.0.1:21056",
		"dns":       "127.0.0.1:21053",
		"tailnets": []map[string]any{
			{"name": "alpha", "control_url": alpha.URL, "ephemeral": true},
			{"name": "bravo", "control_url": bravo.URL, "ephemeral": true},
			{"name": "charlie", "control_url": charlie.URL, "ephemeral": true},
		},
		"pins":    map[string]string{"192.0.2.128/25": "bravo"},
		"updates": map[string]bool{"check": false},
	}
	b, _ := json.MarshalIndent(cfg, "", "  ")
	if err := os.WriteFile(out, b, 0o644); err != nil {
		t.Fatal(err)
	}
	t.Logf("lab up; web IPs %v; config at %s", webIPs, out)
	os.WriteFile(out+".ready", nil, 0o644)
	up := time.Hour
	if d, err := time.ParseDuration(os.Getenv("TAILMUX_LAB_FOR")); err == nil {
		up = d
	}
	select {
	case <-ctx.Done():
	case <-time.After(up):
	}
}
