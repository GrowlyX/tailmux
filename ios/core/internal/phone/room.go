package phone

import "sync"

// MemoryRoom tells whether one more tailnet fits below iOS's limit, going by
// the most that connecting one has taken so far.
type MemoryRoom struct {
	Free func() // hands unused memory back to iOS

	mu   sync.Mutex
	last Memory // before the latest tailnet
	most uint64
}

// Start takes the first reading, before any tailnet.
func (r *MemoryRoom) Start() { r.last, _ = ReadMemory() }

func (r *MemoryRoom) More() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	m, ok := ReadMemory()
	if !ok || m.Left == 0 {
		return true // unknown
	}
	top := m.Used
	if m.Peak > r.last.Peak {
		top = m.Peak
	}
	if top > r.last.Used {
		r.most = max(r.most, top-r.last.Used)
	}
	r.Free()
	if m, ok = ReadMemory(); !ok {
		return true
	}
	r.last = m
	return m.Left >= r.most+memoryLast
}
