package mux

import (
	"net"
	"testing"
	"time"
)

func TestIdleFor(t *testing.T) {
	m := New(&Config{StateDir: t.TempDir(), Tailnets: []TailnetConfig{{Name: "home"}}}, Options{})
	home := m.get("home")
	ago := func(d time.Duration) int64 { return time.Now().Add(-d).Unix() }
	idle := func(want time.Duration) {
		t.Helper()
		if got := m.IdleFor(); got < want || got > want+5*time.Second {
			t.Errorf("idle for %v, want %v", got, want)
		}
	}
	rest := func() {
		m.used.Store(ago(time.Hour))
		home.traffic.used.Store(ago(time.Hour))
	}

	idle(0) // it just started
	rest()
	idle(time.Hour)
	m.Touch()
	idle(0)

	rest()
	a, b := net.Pipe()
	defer b.Close()
	home.traffic.conns.Add(1)
	c := &countingConn{Conn: a, tr: &home.traffic}
	idle(0) // open, however quiet
	rest()
	c.Close()
	idle(0) // counts from when it closed
	rest()
	idle(time.Hour)

	home.traffic.inbound.Add(1)
	idle(0) // a device uses a service here
	home.traffic.inbound.Add(-1)

	rest()
	m.exitCfg.Store(&ExitNodeConfig{Tailnet: "home", Node: "exit"})
	idle(0)
	m.exitCfg.Store(nil)
	idle(0) // and from when the exit node was turned off

	m.used.Store(ago(-time.Hour)) // the clock was set back
	idle(0)
}
