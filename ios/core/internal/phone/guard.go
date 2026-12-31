package phone

import "time"

const (
	// Reading the memory costs a wakeup, so look often only when it matters.
	memoryRoomy = 16 << 20
	memoryTight = 10 << 20 // hand unused memory back
	memoryLow   = 6 << 20  // that didn't help: use less
	memoryLast  = 3 << 20  // don't wait to see whether it helps
)

// MemoryGuard keeps the process below the memory limit where iOS would end
// it, and the VPN with it.
type MemoryGuard struct {
	Free  func()      // hands unused memory back to iOS
	Pause func() bool // shuts a tailnet down, if one can be spared

	freed, paused time.Time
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
	justFreed := !g.freed.IsZero() && now.Sub(g.freed) < 10*time.Second
	if !justFreed {
		g.freed = now
		g.Free()
		if m.Left >= memoryLast {
			return time.Second
		}
	}
	// A paused tailnet's memory takes a moment to come back.
	if m.Left < memoryLow && (g.paused.IsZero() || now.Sub(g.paused) >= 5*time.Second) {
		if g.Pause() {
			g.freed = now
			g.Free()
		}
		g.paused = now
	}
	return time.Second
}
