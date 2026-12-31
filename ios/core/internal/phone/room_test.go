package phone

import "testing"

func TestMemoryRoom(t *testing.T) {
	const mb = 1 << 20
	t.Cleanup(func() { ProcessMemory = nil })
	var used, peak, spare uint64
	ProcessMemory = func() (uint64, uint64, uint64, bool) { return used, peak, 50*mb - used, true }
	r := MemoryRoom{Free: func() { used -= spare }}

	used, peak = 10*mb, 10*mb
	r.Start()
	for i, c := range []struct {
		used, peak, spare uint64
		want              bool
	}{
		{25 * mb, 30 * mb, 3 * mb, true},  // took 20 at most, 28 left
		{36 * mb, 41 * mb, 5 * mb, false}, // 19 left
		{27 * mb, 41 * mb, 0, true},       // 23 left, just enough
		{27*mb + 1, 41 * mb, 0, false},
	} {
		used, peak, spare = c.used, c.peak, c.spare
		if got := r.More(); got != c.want {
			t.Errorf("reading %d: %v", i, got)
		}
	}
	ProcessMemory = func() (uint64, uint64, uint64, bool) { return 60 * mb, 60 * mb, 0, true }
	if !r.More() {
		t.Error("an unknown limit should not hold tailnets back")
	}
}
