package mux

import (
	"errors"
	"fmt"
	"os"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"tailscale.com/net/netns"

	"github.com/GrowlyX/tailmux/internal/lab"
)

func TestPauseOne(t *testing.T) {
	if testing.Short() {
		t.Skip("starts lab tailnets")
	}
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	for _, demand := range []bool{false, true} {
		t.Run(fmt.Sprintf("demand=%v", demand), func(t *testing.T) {
			ctx := t.Context()
			cfg := &Config{StateDir: t.TempDir(), Hostname: "test"}
			nets := map[string]*lab.Tailnet{}
			for _, name := range []string{"one", "two", "three"} {
				n := lab.NewTailnet(t, name)
				n.WebNode(t, ctx)
				nets[name] = n
				cfg.Tailnets = append(cfg.Tailnets, TailnetConfig{Name: name, ControlURL: n.URL})
			}
			if err := cfg.Normalize(); err != nil {
				t.Fatal(err)
			}
			m := New(cfg, Options{Room: roomFunc(func(bool) bool { return true })})
			defer m.Close()
			if demand {
				if err := m.ConfigureDemand(Demand{Domains: map[string]string{nets["three"].Domain: "three"}}); err != nil {
					t.Fatal(err)
				}
			}
			if err := m.Start(ctx); err != nil {
				t.Fatal(err)
			}
			running := func(name string) {
				t.Helper()
				lab.Eventually(t, name+" runs", 40*time.Second, func() error {
					if s := m.get(name).Snapshot(); !s.Running || len(s.Peers) == 0 {
						return fmt.Errorf("%+v", m.get(name).Status())
					}
					return nil
				})
			}
			for name := range nets {
				running(name)
			}
			web := "web." + nets["three"].Domain
			before, err := m.Resolve(ctx, web)
			if err != nil || before.Tailnet != "three" {
				t.Fatalf("%v %v", before, err)
			}

			pause := func(want string) {
				t.Helper()
				if got, ok := m.PauseOne("low memory"); got != want || ok != (want != "") {
					t.Fatalf("paused %q, want %q", got, want)
				}
			}
			old := m.get("three")
			pause("three")
			st := m.get("three").Status()
			if st.Enabled || st.Paused != "low memory" || st.Peers == 0 {
				t.Errorf("status: %+v", st)
			}
			// Still claimed, and nothing brings it back but the user.
			if d := m.Router().RouteName(web); d.Tailnet != "three" {
				t.Errorf("%s goes to %q", web, d.Tailnet)
			}
			p := m.get("three")
			_, dialErr := p.Dial(ctx, "tcp", web+":80")
			_, resolveErr := p.Resolve(ctx, web)
			for _, err := range []error{dialErr, resolveErr, p.Ping(ctx, before.IPs[0]), old.pausedErr()} {
				if err == nil || !strings.Contains(err.Error(), "paused") {
					t.Errorf("used while paused: %v", err)
				}
			}
			if demand {
				if !m.WakeName(web) {
					t.Error("a paused name should fail, not look absent")
				}
				if err := m.ConfigureDemand(Demand{}); err != nil {
					t.Fatal(err)
				}
			}
			if p.hasStarted() {
				t.Fatal("started without being asked")
			}

			// Off is off: no node, no routes. It can come back.
			if err := m.SetEnabled(ctx, "one", false); err != nil {
				t.Fatal(err)
			}
			if one := m.get("one"); one.hasStarted() || one.Enabled() || one.Status().Paused != "" || one.Snapshot().Reconnecting {
				t.Errorf("one after turning it off: %+v", one.Status())
			}
			if err := m.SetEnabled(ctx, "one", true); err != nil {
				t.Fatal(err)
			}
			running("one")

			// The user turns it on: it runs again and is the last to go.
			if err := m.SetEnabled(ctx, "three", true); err != nil {
				t.Fatal(err)
			}
			running("three")
			lab.Eventually(t, "three carries traffic", 20*time.Second, func() error {
				c, _, err := m.Dial(ctx, "tcp", web+":80")
				if err == nil {
					c.Close()
				}
				return err
			})
			m.exitCfg.Store(&ExitNodeConfig{Tailnet: "two", Node: "web"})
			pause("one")
			pause("three")
			pause("") // only the exit node's tailnet is left

			// Turning a paused one off gives up its routes.
			if err := m.SetEnabled(ctx, "three", false); err != nil {
				t.Fatal(err)
			}
			if st := m.get("three").Status(); st.Paused != "" || st.Enabled {
				t.Errorf("status: %+v", st)
			}
			if d := m.Router().RouteName(web); d.OK() {
				t.Error("still claimed after turning it off")
			}
			b, err := os.ReadFile(m.disabledPath())
			defer func() {
				// Both take a node, though it's off.
				if err := m.Logout(ctx, "one"); err != nil {
					t.Errorf("log out of a paused tailnet: %v", err)
				}
				running("one")
				if err := m.RemoveTailnet("three"); err != nil {
					t.Errorf("remove a tailnet that is off: %v", err)
				}
			}()
			if demand {
				if !os.IsNotExist(err) {
					t.Errorf("disabled.json: %s %v", b, err)
				}
			} else if string(b) != `["three"]` {
				t.Errorf("disabled.json: %s %v", b, err)
			}
		})
	}
}

type roomFunc func(last bool) bool

func (f roomFunc) More(last bool) bool { return f(last) }
func (f roomFunc) Connected()          {}

func TestPauseWithoutRoom(t *testing.T) {
	if testing.Short() {
		t.Skip("starts lab tailnets")
	}
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	ctx := t.Context()
	cfg := &Config{StateDir: t.TempDir(), Hostname: "test", ExitNode: &ExitNodeConfig{Tailnet: "three", Node: "web"}}
	for _, name := range []string{"one", "two", "off", "three"} {
		cfg.Tailnets = append(cfg.Tailnets, TailnetConfig{Name: name, ControlURL: lab.NewTailnet(t, name).URL, Ephemeral: true})
	}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	var m *Mux
	var asked []string // what ran each time
	full, tight := false, false
	m = New(cfg, Options{MemStore: true, Room: roomFunc(func(last bool) bool {
		var up []string
		for _, t := range m.list() {
			if t.Snapshot().Running {
				up = append(up, t.cfg.Name)
			}
		}
		asked = append(asked, strings.Join(up, " "))
		return len(up) < 2 && (!full || last && tight)
	})})
	defer m.Close()
	if err := m.ConfigureDemand(Demand{Selected: []string{"one", "two"}}); err != nil {
		t.Fatal(err)
	}
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}
	// The exit node's tailnet goes first, and each waits for the last.
	if got := strings.Join(asked, ", "); got != ", three, one three" {
		t.Errorf("asked with these running: %s", got)
	}
	check := func(want map[string]string) {
		t.Helper()
		for name, state := range want {
			got := "off"
			if s := m.get(name).Status(); s.Paused != "" {
				got = "paused"
			} else if s.Enabled {
				got = "on"
			}
			if got != state {
				t.Errorf("%s is %s, want %s", name, got, state)
			}
		}
	}
	check(map[string]string{"one": "on", "two": "paused", "three": "on", "off": "off"})

	if err := m.SetEnabled(ctx, "two", true); err != nil {
		t.Fatal(err)
	}
	check(map[string]string{"one": "paused", "two": "on", "three": "on", "off": "off"})

	// Another network, another choice: what isn't in it has no node left,
	// and that makes room.
	if err := m.ConfigureDemand(Demand{Selected: []string{"off"}}); err != nil {
		t.Fatal(err)
	}
	if m.get("two").hasStarted() {
		t.Error("two still has a node")
	}
	lab.Eventually(t, "off runs", 40*time.Second, func() error {
		if s := m.get("off").Status(); s.State != "Running" {
			return fmt.Errorf("%+v", s)
		}
		return nil
	})
	check(map[string]string{"one": "off", "two": "off", "three": "on", "off": "on"})

	// With only the exit node's left there is nothing to pause.
	if err := m.SetEnabled(ctx, "off", false); err != nil {
		t.Fatal(err)
	}
	full = true
	if err := m.SetEnabled(ctx, "two", true); err == nil || !strings.Contains(err.Error(), "not enough memory") {
		t.Errorf("turned on without room: %v", err)
	}
	check(map[string]string{"two": "off", "three": "on"})
	tight = true // little is left, but nothing else can make way
	if err := m.SetEnabled(ctx, "two", true); err != nil {
		t.Error(err)
	}
	check(map[string]string{"two": "on", "three": "on"})
	full, tight = false, false
	if err := m.SetEnabled(ctx, "two", false); err != nil {
		t.Fatal(err)
	}

	// Two turned on at once: the second waits for the first, so it is
	// counted.
	asked = nil
	var both sync.WaitGroup
	for _, name := range []string{"one", "two"} {
		both.Go(func() {
			if err := m.SetEnabled(ctx, name, true); err != nil {
				t.Errorf("%s: %v", name, err)
			}
		})
	}
	both.Wait()
	if len(asked) < 2 || asked[0] != "three" || !strings.Contains(asked[1], " ") {
		t.Errorf("asked with these running: %q", asked)
	}

	// None of the others is enough: they stay on, and it stays off.
	full = true
	lab.Eventually(t, "the second one runs", 40*time.Second, func() error {
		for _, tn := range m.list() {
			if tn.Enabled() && !tn.Snapshot().Running {
				return errors.New(tn.cfg.Name)
			}
		}
		return nil
	})
	var before []string
	for _, tn := range m.list() {
		if tn.Enabled() {
			before = append(before, tn.cfg.Name)
		}
	}
	if len(before) != 2 {
		t.Fatalf("on: %v", before)
	}
	if err := m.SetEnabled(ctx, "off", true); err == nil {
		t.Error("turned on without room")
	}
	for _, name := range before {
		check(map[string]string{name: "on"})
	}
	check(map[string]string{"off": "off"})
}

func TestLeastNeeded(t *testing.T) {
	cfg := &Config{StateDir: t.TempDir(), Tailnets: []TailnetConfig{{Name: "one"}, {Name: "two"}, {Name: "three"}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		started, running, off, exit, asked, want string
	}{
		{"one two three", "one two three", "", "", "", "three"},
		{"one two three", "one two three", "", "three", "", "two"},
		{"one two three", "one two three", "", "", "three", "two"},
		{"one two", "one two", "", "one", "two", "two"},    // the only choice
		{"one two three", "one two", "one", "", "", "one"}, // it's off anyway
		{"one two", "two", "", "", "", "one"},              // one waits for a login
		{"one", "one", "", "", "", ""},
		{"one", "", "", "", "", ""},
		{"one two", "one two", "", "", "one two", "one"}, // asked for earlier
		{"", "", "", "", "", ""},
	} {
		m := New(cfg, Options{MemStore: true})
		if c.exit != "" {
			m.exitCfg.Store(&ExitNodeConfig{Tailnet: c.exit})
		}
		for _, name := range strings.Fields(c.asked) {
			m.noteAsked(name)
		}
		for _, tn := range m.list() {
			has := func(list string) bool { return slices.Contains(strings.Fields(list), tn.cfg.Name) }
			tn.started, tn.snap.Running = has(c.started), has(c.running)
			tn.disabled.Store(has(c.off))
		}
		got := ""
		if tn := m.leastNeeded(); tn != nil {
			got = tn.cfg.Name
		}
		if got != c.want {
			t.Errorf("%+v: got %q", c, got)
		}
	}
}
