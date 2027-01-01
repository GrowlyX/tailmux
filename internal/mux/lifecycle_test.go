package mux

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/GrowlyX/tailmux/internal/lab"
	"golang.org/x/net/dns/dnsmessage"
	"tailscale.com/net/netns"
)

func TestCloseWithoutSuccessfulStart(t *testing.T) {
	for _, start := range []bool{false, true} {
		name := "before start"
		if start {
			name = "failed start"
		}
		t.Run(name, func(t *testing.T) {
			blocked := filepath.Join(t.TempDir(), "not-a-directory")
			if err := os.WriteFile(blocked, nil, 0o600); err != nil {
				t.Fatal(err)
			}
			cfg := &Config{StateDir: blocked, Tailnets: []TailnetConfig{{Name: "alpha"}}}
			if err := cfg.Normalize(); err != nil {
				t.Fatal(err)
			}
			m := New(cfg, Options{})
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			err := func() error {
				// Match startup's deferred cleanup: it must preserve the
				// original filesystem error, not replace it with a panic.
				defer func() {
					if err := m.Close(); err != nil {
						t.Errorf("Close: %v", err)
					}
				}()
				if start {
					return m.Start(ctx)
				}
				return nil
			}()
			if start {
				var pathErr *os.PathError
				if !errors.As(err, &pathErr) {
					t.Fatalf("Start = %v, want the state directory error", err)
				}
			} else if err != nil {
				t.Fatal(err)
			}
		})
	}
}

// A tailnet's alias is routed to it before it has started, and after a
// start that failed: lookups and pings must fail then, not crash.
func TestNotStarted(t *testing.T) {
	cfg := &Config{StateDir: t.TempDir(), Tailnets: []TailnetConfig{{Name: "lab"}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := New(cfg, Options{MemStore: true})
	defer m.Close()
	ctx := t.Context()
	if _, err := m.Resolve(ctx, "db.lab"); err == nil || IsNotFound(err) {
		t.Errorf("Resolve = %v, want an error worth retrying", err)
	}
	tn := m.Tailnet("lab")
	if _, err := tn.QueryDNS(ctx, "db.lab", dnsmessage.TypeTXT); err == nil {
		t.Error("QueryDNS: no error")
	}
	if err := tn.Ping(ctx, netip.MustParseAddr("100.64.0.1")); err == nil {
		t.Error("Ping: no error")
	}
}

// A node starts once, whoever asks, and not after it was closed: then another
// node may have its login.
func TestStartOnce(t *testing.T) {
	m := New(&Config{StateDir: t.TempDir(), Tailnets: []TailnetConfig{{Name: "lab", ControlURL: "http://127.0.0.1:1", Ephemeral: true}}}, Options{MemStore: true})
	tn := m.Tailnet("lab")
	if err := tn.start(t.Context()); err != nil {
		t.Fatal(err)
	}
	stopped := false
	stop := tn.stopWatch
	tn.stopWatch = func() { stopped = true; stop() }
	if err := tn.start(t.Context()); err != nil {
		t.Errorf("starting it again: %v", err)
	}
	if err := tn.close(); err != nil || !stopped {
		t.Errorf("close: %v; ended the first watch: %v", err, stopped)
	}
	gone := newTailnet(tn.cfg, 0, tailnetOpts{stateDir: t.TempDir(), memStore: true}, nil)
	gone.close()
	if err := gone.start(t.Context()); !errors.Is(err, net.ErrClosed) || gone.srv.Sys() != nil {
		t.Errorf("a closed node started: %v", err)
	}
}

func (t *Tailnet) hasStarted() bool {
	t.startMu.Lock()
	defer t.startMu.Unlock()
	return t.started
}

// With StartInTurn a tailnet starts once the one before it has connected,
// and one that can't connect doesn't hold up the rest for good.
func TestStartInTurn(t *testing.T) {
	if testing.Short() {
		t.Skip("spins up two tailnets")
	}
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Minute)
	defer cancel()
	first, last := lab.NewTailnet(t, "first"), lab.NewTailnet(t, "last")
	first.WebNode(t, ctx)
	last.WebNode(t, ctx)
	cfg := &Config{StateDir: t.TempDir(), Hostname: "test", Tailnets: []TailnetConfig{
		{Name: "first", ControlURL: first.URL, Ephemeral: true},
		{Name: "down", ControlURL: "http://127.0.0.1:1", Ephemeral: true}, // nothing listens there
		{Name: "last", ControlURL: last.URL, Ephemeral: true},
		{Name: "late", ControlURL: last.URL, Ephemeral: true},
	}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	// Switches count while the tailnets before them still start.
	if err := os.WriteFile(filepath.Join(cfg.StateDir, "disabled.json"), []byte(`["last"]`), 0o600); err != nil {
		t.Fatal(err)
	}
	m := New(cfg, Options{MemStore: true, StartInTurn: true})
	defer m.Close()
	started := make(chan error, 1)
	begun := time.Now()
	go func() { started <- m.Start(ctx) }()

	running := func(name string) bool { return m.Tailnet(name).Snapshot().Running }
	for !m.Tailnet("down").hasStarted() {
		if m.Tailnet("last").hasStarted() {
			t.Fatal("the last tailnet started before the one before it")
		}
		time.Sleep(5 * time.Millisecond)
	}
	if !running("first") {
		t.Error("the second tailnet started before the first was running")
	}
	for name, on := range map[string]bool{"late": false, "last": true} {
		if err := m.SetEnabled(ctx, name, on); err != nil {
			t.Fatal(err)
		}
	}
	for !m.Tailnet("last").hasStarted() {
		time.Sleep(5 * time.Millisecond)
	}
	if waited := time.Since(begun); waited < startWait {
		t.Errorf("the last tailnet started after %v, sooner than the %v the one before may take", waited, startWait)
	}
	if err := <-started; err != nil {
		t.Fatal(err)
	}
	lab.Eventually(t, "the last tailnet", 60*time.Second, func() error {
		if !running("last") {
			return errors.New("not running")
		}
		return nil
	})
	if tn := m.Tailnet("late"); tn.Enabled() || running("late") {
		t.Error("a tailnet switched off before its turn is on")
	}
	if running("down") {
		t.Error("a tailnet without a control server is running")
	}
}
