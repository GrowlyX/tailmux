package mux

import "time"

// touch records that someone used the tailnet.
func (tr *traffic) touch() { tr.used.Store(time.Now().Unix()) }

// Touch records use of tailmux that isn't a connection into a tailnet.
func (m *Mux) Touch() { m.used.Store(time.Now().Unix()) }

// IdleFor is how long nothing has used any tailnet: no open connection in
// either direction, ping or incoming Taildrop file, and no Touch. An exit
// node counts as use, since it stands for everything else the device does.
// This is wall time, which unlike Go's own clock goes on while the device
// sleeps.
func (m *Mux) IdleFor() time.Duration {
	if m.ExitNode() != nil {
		m.Touch()
	}
	last := m.used.Load()
	for _, t := range m.list() {
		if t.traffic.conns.Load()+t.traffic.inbound.Load() > 0 {
			t.traffic.touch()
		}
		last = max(last, t.traffic.used.Load())
	}
	return max(0, time.Since(time.Unix(last, 0)))
}
