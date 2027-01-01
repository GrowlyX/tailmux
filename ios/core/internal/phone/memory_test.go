package phone

import (
	"encoding/json"
	"net/http"
	"testing"
	"time"
)

func TestMemoryRequest(t *testing.T) {
	msg := []byte(`{"method":"GET","path":"memory"}`)
	if got := Dispatch(t.Context(), nil, msg); got.Status != http.StatusNotImplemented {
		t.Errorf("without a reader: %d", got.Status)
	}
	ProcessMemory = func() (uint64, uint64, uint64, bool) { return 20 << 20, 30 << 20, 25 << 20, true }
	t.Cleanup(func() { ProcessMemory = nil })
	var m Memory
	got := Dispatch(t.Context(), nil, msg)
	if err := json.Unmarshal(got.Body, &m); err != nil || got.Status != http.StatusOK {
		t.Fatalf("%d %s: %v", got.Status, got.Body, err)
	}
	if m.Used != 20<<20 || m.Peak != 30<<20 || m.Left != 25<<20 || m.GoHeap == 0 || m.Goroutines == 0 {
		t.Errorf("%+v", m)
	}
}

func TestMemoryRecorder(t *testing.T) {
	const mb = 1 << 20
	var r MemoryRecorder
	now := time.Unix(0, 0)
	for i, c := range []struct {
		after      time.Duration
		used, peak uint64
		want       bool
	}{
		{0, 20 * mb, 20 * mb, true}, // the first one
		{5 * time.Second, 19 * mb, 20 * mb, false},
		{5 * time.Second, 21 * mb, 21 * mb, true},  // a new peak, however small
		{5 * time.Second, 19 * mb, 21 * mb, false}, // moved, but too soon
		{time.Minute, 19 * mb, 21 * mb, true},      // exactly 2 MB
		{time.Minute, 20 * mb, 21 * mb, false},
		{time.Minute, 21 * mb, 21 * mb, true},     // up again
		{5 * time.Second, 20 * mb, 31 * mb, true}, // a spike between readings
		{time.Minute, 20 * mb, 31 * mb, false},
		{5 * time.Minute, 20 * mb, 31 * mb, true},
	} {
		now = now.Add(c.after)
		if got := r.Worth(now, Memory{Used: c.used, Peak: c.peak}); got != c.want {
			t.Errorf("reading %d: %v, want %v", i, got, c.want)
		}
	}
}
