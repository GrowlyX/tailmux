package mux

import (
	"context"
	"fmt"
	"testing"
	"time"

	"github.com/GrowlyX/tailmux/internal/lab"
	"tailscale.com/net/netns"
)

func (t *Tailnet) devicesRead() int {
	t.refreshMu.Lock()
	defer t.refreshMu.Unlock()
	return t.peerReads
}

// refresh reads the devices only when they may have changed, and relies on
// the IPN bus to say so. If a Tailscale update stops the bus from speaking
// up when a device joins or leaves, this fails.
func TestRefreshReadsDevicesOnChange(t *testing.T) {
	if testing.Short() {
		t.Skip("spins up a tailnet")
	}
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	n := lab.NewTailnet(t, "home")
	n.WebNode(t, ctx)
	cfg := &Config{StateDir: t.TempDir(), Hostname: "test", Tailnets: []TailnetConfig{{Name: "home", ControlURL: n.URL, Ephemeral: true}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := New(cfg, Options{MemStore: true})
	defer m.Close()
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}
	tn := m.Tailnet("home")
	device := func(name string) *Peer {
		s := tn.Snapshot()
		return s.peer(name)
	}
	has := func(name string) bool { return device(name) != nil }
	lab.Eventually(t, "the web device", 60*time.Second, func() error {
		if s := tn.Snapshot(); !s.Running || !has("web") {
			return fmt.Errorf("running=%v, %d devices", s.Running, len(s.Peers))
		}
		return nil
	})

	// Nothing is happening, so a refresh keeps the devices it has. The bus
	// may still be settling: try a few times.
	lab.Eventually(t, "a refresh that doesn't read the devices", 30*time.Second, func() error {
		before := tn.devicesRead()
		tn.update(ctx, false)
		if after := tn.devicesRead(); after != before {
			return fmt.Errorf("read the devices again (%d times so far)", after)
		}
		return nil
	})
	if !has("web") {
		t.Fatal("the refresh lost the devices")
	}

	// Each change has to show up well before peersEvery makes refresh read
	// the devices anyway, which the read here puts off as far as it goes.
	const soon = peersEvery / 2
	tn.refresh(ctx)
	late, _ := n.Node(t, ctx, "late")
	lab.Eventually(t, "a device that joined", soon, func() error {
		if !has("late") {
			return fmt.Errorf("not there")
		}
		return nil
	})

	tn.refresh(ctx)
	late.Close() // ephemeral: closing it logs it out, and control removes it
	lab.Eventually(t, "a device that left", soon, func() error {
		if p := device("late"); p != nil && p.Online {
			return fmt.Errorf("still there and online")
		}
		return nil
	})
}
