package phone

import "testing"

func TestMemoryRoom(t *testing.T) {
	const mb = 1 << 20
	t.Cleanup(func() { ProcessMemory = nil })
	var used, peak, spare uint64
	ProcessMemory = func() (uint64, uint64, uint64, bool) { return used, peak, 50*mb - used, true }
	r := MemoryRoom{Free: func() { used -= spare; spare = 0 }}

	used, peak = 10*mb, 10*mb
	if !r.More(false) {
		t.Error("no room for the first one")
	}
	used, peak = 25*mb, 30*mb // took 20 at most
	r.Connected()
	peak = 45 * mb // later, for something else
	for i, c := range []struct {
		used, spare uint64
		last, want  bool
	}{
		{30 * mb, 3 * mb, false, true}, // 23 left, just enough
		{27*mb + 1, 0, false, false},
		{27*mb + 1, 0, true, true},
		{30 * mb, 0, true, true},
		{30*mb + 1, 0, true, false},
	} {
		used, spare = c.used, c.spare
		if got := r.More(c.last); got != c.want {
			t.Errorf("reading %d: %v", i, got)
		}
	}
	used = 24 * mb
	r.More(false)
	used, peak = 31*mb, 47*mb // took 23
	r.Connected()
	used = 24*mb + 1
	if r.More(false) {
		t.Error("room for one more, though the last one took more")
	}
	ProcessMemory = func() (uint64, uint64, uint64, bool) { return 60 * mb, 60 * mb, 0, true }
	if !r.More(false) {
		t.Error("an unknown limit should not hold tailnets back")
	}
}
