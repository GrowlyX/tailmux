package phone

import (
	"testing"
	"time"
)

func TestMemoryGuard(t *testing.T) {
	const mb = 1 << 20
	var freed, paused int
	more := true
	g := MemoryGuard{Free: func() { freed++ }, Pause: func() bool { paused++; return more }}
	now := time.Unix(1000, 0)
	for i, c := range []struct {
		after         time.Duration
		left          uint64
		freed, paused int // so far
		next          time.Duration
	}{
		{0, 0, 0, 0, 5 * time.Second}, // unknown
		{0, 30 * mb, 0, 0, 5 * time.Second},
		{0, 16*mb - 1, 0, 0, time.Second},
		{time.Second, 10*mb - 1, 1, 0, time.Second},
		{time.Second, 9 * mb, 1, 0, time.Second},      // freed a moment ago
		{10 * time.Second, 5 * mb, 2, 0, time.Second}, // low: free first
		{time.Second, 6 * mb, 2, 0, time.Second},      // that was enough
		{time.Second, 6*mb - 1, 3, 1, time.Second},    // it wasn't
		{time.Second, 5 * mb, 3, 1, time.Second},      // give it time
		{5 * time.Second, 5 * mb, 4, 2, time.Second},  // still low
		{time.Minute, 3*mb - 1, 6, 3, time.Second},    // no time to lose
		{time.Minute, 20 * mb, 6, 3, 5 * time.Second},
	} {
		now = now.Add(c.after)
		next := g.Check(now, Memory{Left: c.left})
		if freed != c.freed || paused != c.paused || next != c.next {
			t.Errorf("reading %d: freed %d, paused %d, next %s; want %+v", i, freed, paused, next, c)
		}
	}

	// With nothing left to pause it keeps freeing, but not on every reading.
	more, freed, paused = false, 0, 0
	for range 30 {
		now = now.Add(time.Second)
		g.Check(now, Memory{Left: 4 * mb})
	}
	if freed != 3 || paused < 1 || paused > 6 {
		t.Errorf("freed %d times, asked %d times", freed, paused)
	}
}
