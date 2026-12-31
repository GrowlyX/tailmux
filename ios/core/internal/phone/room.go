package phone

import "sync"

// MemoryRoom tells whether one more tailnet fits below iOS's limit, going by
// the most that connecting one has taken so far. It is the mux's Room.
type MemoryRoom struct {
	Free func() // hands unused memory back to iOS

	mu     sync.Mutex
	before Memory // the latest tailnet
	most   uint64
}

func (r *MemoryRoom) More(last bool) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.Free()
	m, ok := ReadMemory()
	r.before = m
	if !ok || m.Left == 0 {
		return true // unknown
	}
	need := r.most
	if !last { // else use what there is: MemoryGuard still pauses it if that's too little
		need += memoryLast
	}
	return m.Left >= need
}

func (r *MemoryRoom) Connected() {
	r.mu.Lock()
	defer r.mu.Unlock()
	m, ok := ReadMemory()
	if !ok || r.before.Used == 0 {
		return
	}
	top := m.Used
	if m.Peak > r.before.Peak {
		top = m.Peak
	}
	if top > r.before.Used {
		r.most = max(r.most, top-r.before.Used)
	}
}
