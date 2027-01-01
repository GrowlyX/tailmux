package phone

import (
	"fmt"
	"runtime"
	"runtime/metrics"
	"time"
)

// ProcessMemory reads what iOS counts for this process. Set by the core;
// nil elsewhere.
var ProcessMemory func() (used, peak, left uint64, ok bool)

// Memory is GET memory: the process that runs tailmux, in bytes.
type Memory struct {
	Used       uint64 `json:"used"`
	Peak       uint64 `json:"peak"`
	Left       uint64 `json:"left"` // until iOS ends the process; 0 if unknown
	GoHeap     uint64 `json:"go_heap"`
	Goroutines int    `json:"goroutines"`
}

func ReadMemory() (m Memory, ok bool) {
	if ProcessMemory == nil {
		return m, false
	}
	if m.Used, m.Peak, m.Left, ok = ProcessMemory(); !ok {
		return m, false
	}
	// runtime.ReadMemStats would stop the world on every reading.
	s := []metrics.Sample{{Name: "/memory/classes/heap/objects:bytes"}}
	metrics.Read(s)
	if s[0].Value.Kind() == metrics.KindUint64 {
		m.GoHeap = s[0].Value.Uint64()
	}
	m.Goroutines = runtime.NumGoroutine()
	return m, true
}

func (m Memory) String() string {
	mb := func(b uint64) float64 { return float64(b) / (1 << 20) }
	return fmt.Sprintf("memory: %.1f MB used, %.1f peak, %.1f left, %.1f Go heap, %d goroutines",
		mb(m.Used), mb(m.Peak), mb(m.Left), mb(m.GoHeap), m.Goroutines)
}

// MemoryRecorder picks the readings worth a line in the log.
type MemoryRecorder struct {
	at   time.Time
	last Memory
}

// Worth reports whether m says something new: there is a new peak, use moved
// by 2 MB, at most once a minute since it goes up and down with each garbage
// collection, or five minutes passed.
func (r *MemoryRecorder) Worth(now time.Time, m Memory) bool {
	const step = 2 << 20
	moved := m.Used >= r.last.Used+step || r.last.Used >= m.Used+step
	since := now.Sub(r.at)
	if !r.at.IsZero() && m.Peak <= r.last.Peak && since < 5*time.Minute && (!moved || since < time.Minute) {
		return false
	}
	r.at, r.last = now, m
	return true
}
