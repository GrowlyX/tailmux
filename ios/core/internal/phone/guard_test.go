package phone

import (
	"testing"
	"time"
)

func TestMemoryGuard(t *testing.T) {
	const mb = 1 << 20
	var freed, paused int
	var after uint64 // left once memory is freed
	g := MemoryGuard{
		Free:  func() { freed++ },
		Pause: func() bool { paused++; return true },
		Left:  func() uint64 { return after },
	}
	now := time.Unix(1000, 0)
	for i, c := range []struct {
		wait          time.Duration
		left, after   uint64
		freed, paused int // so far
		next          time.Duration
	}{
		{0, 0, 0, 0, 0, 5 * time.Second}, // unknown
		{0, 30 * mb, 0, 0, 0, 5 * time.Second},
		{0, 16*mb - 1, 0, 0, 0, time.Second},
		{time.Second, 10*mb - 1, 9 * mb, 1, 0, time.Second},
		{time.Second, 6 * mb, 6 * mb, 1, 0, time.Second},      // freed a moment ago
		{time.Second, 6*mb - 1, 10 * mb, 2, 0, time.Second},   // low, but mostly garbage
		{time.Second, 2 * mb, 18 * mb, 3, 0, time.Second},     // the same, however low
		{time.Second, 6*mb - 1, 10*mb - 1, 5, 1, time.Second}, // really in use
		{10 * time.Second, 9 * mb, 9 * mb, 6, 1, time.Second},
		{time.Minute, 20 * mb, 0, 6, 1, 5 * time.Second},
	} {
		now = now.Add(c.wait)
		after = c.after
		next := g.Check(now, Memory{Left: c.left})
		if freed != c.freed || paused != c.paused || next != c.next {
			t.Errorf("reading %d: freed %d, paused %d, next %s; want %+v", i, freed, paused, next, c)
		}
	}
}
