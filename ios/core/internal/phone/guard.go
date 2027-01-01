package phone

import "time"

const (
	// Reading the memory costs a wakeup, so look often only when it matters.
	memoryRoomy = 16 << 20
	memoryTight = 10 << 20 // hand unused memory back
	memoryLow   = 6 << 20  // and pause a tailnet if that doesn't help
	memoryLast  = 3 << 20  // what must stay free while a tailnet connects
)

// MemoryGuard keeps the process below the memory limit where iOS would end
// it, and the VPN with it.
type MemoryGuard struct {
	Free  func()      // hands unused memory back to iOS
	Pause func() bool // shuts a tailnet down, if one can be spared
	Left  func() uint64

	freed time.Time
}

// Check acts on a reading and says when to take the next one.
func (g *MemoryGuard) Check(now time.Time, m Memory) time.Duration {
	switch {
	case m.Left == 0 || m.Left >= memoryRoomy: // 0: unknown
		return 5 * time.Second
	case m.Left >= memoryTight:
		return time.Second
	}
	// What it frees is soon in use again, so don't do it all the time.
	if m.Left >= memoryLow && !g.freed.IsZero() && now.Sub(g.freed) < 10*time.Second {
		return time.Second
	}
	g.freed = now
	g.Free()
	// Much of what is in use may be garbage: two tailnets of 1000 devices
	// go up and down by 10 MB. Only what is left after freeing counts.
	if m.Left < memoryLow && g.Left() < memoryTight && g.Pause() {
		g.Free()
	}
	return time.Second
}
