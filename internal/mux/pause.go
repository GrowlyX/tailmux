package mux

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"log"
	"os"
	"slices"
	"time"
)

// PauseOne shuts one tailnet's node down to free its memory, and returns its
// name. Unlike a disabled one, a paused tailnet keeps its routes and names,
// so nothing meant for it goes out over the open network. Connections fail
// until the user enables it again or tailmux restarts. The exit node's
// tailnet and the last one running are never paused; ok is false when there
// is nothing else.
func (m *Mux) PauseOne(why string) (name string, ok bool) {
	defer m.lockNodes()()
	return m.pauseOne(why)
}

func (m *Mux) pauseOne(why string) (name string, ok bool) {
	old := m.leastNeeded()
	if old == nil {
		return "", false
	}
	if !old.Enabled() {
		why = "" // it's off already, and stays off
	}
	m.stopNode(old, why)
	return old.cfg.Name, true
}

// leastNeeded is the node to stop first, or nil.
func (m *Mux) leastNeeded() *Tailnet {
	var up []*Tailnet
	running := 0
	for _, t := range m.list() {
		if t.hasStarted() {
			if !t.Enabled() {
				return t
			}
			up = append(up, t)
			if t.Snapshot().Running {
				running++
			}
		}
	}
	exit := m.ExitNode()
	keep := len(up) == 1
	up = slices.DeleteFunc(up, func(t *Tailnet) bool {
		return keep || (exit != nil && exit.Tailnet == t.cfg.Name) || (running == 1 && t.Snapshot().Running)
	})
	if len(up) == 0 {
		return nil
	}
	m.tmu.RLock()
	defer m.tmu.RUnlock()
	// Last in the config goes first, but what the user turned on by hand
	// goes last.
	return slices.MinFunc(up, func(a, b *Tailnet) int {
		return cmp.Or(cmp.Compare(m.asked[a.cfg.Name], m.asked[b.cfg.Name]), cmp.Compare(b.priority, a.priority))
	})
}

// stopNode puts a node that hasn't started in the place of old, and closes
// that: paused if there is a reason why, else off. A disabled node would keep
// nearly all its memory. Called under the nodes' lock, so next can't start
// before the old node has let go of the login.
func (m *Mux) stopNode(old *Tailnet, why string) {
	next := newTailnet(old.cfg, old.priority, m.tailnetOpts(), m.rebuild)
	next.disabled.Store(true)
	snap := old.Snapshot()
	old.disabled.Store(true)
	old.mu.Lock()
	next.exitWant = old.exitWant
	old.mu.Unlock()
	if why != "" {
		next.paused.Store(&why)
		old.paused.Store(&why)
		snap.Reconnecting = snap.active()
		snap.Running = false
		snap.OverrideDNS = false // or no name on the device would resolve
		next.snap = snap
		old.logf("paused: %s", why)
	} else {
		old.logf("off")
	}
	m.tmu.Lock()
	if i := slices.Index(m.tailnets, old); i >= 0 {
		m.tailnets[i] = next
		m.byName[old.cfg.Name] = next
	}
	m.tmu.Unlock()
	m.rebuild()
	if err := old.close(); err != nil {
		old.logf("shutting down: %v", err)
	}
	m.stopped = time.Now()
}

// lockNodes serializes starting and stopping nodes, where that depends on
// the others: with a Demand or Options.Room.
func (m *Mux) lockNodes() (unlock func()) {
	if d := m.demand; d != nil {
		d.Lock()
		return d.Unlock
	}
	if m.opts.Room == nil {
		return func() {}
	}
	m.nodesMu.Lock()
	return m.nodesMu.Unlock
}

func (m *Mux) tailnetOpts() tailnetOpts {
	return tailnetOpts{stateDir: m.cfg.StateDir, verbose: m.opts.Verbose, memStore: m.opts.MemStore, pins: m.cfg.pins()}
}

// noteAsked remembers that the user turned a tailnet on.
func (m *Mux) noteAsked(name string) {
	m.tmu.Lock()
	defer m.tmu.Unlock()
	if m.asked == nil {
		m.asked = map[string]int{}
	}
	last := 0
	for _, n := range m.asked {
		last = max(last, n)
	}
	m.asked[name] = last + 1
}

func (t *Tailnet) hasStarted() bool {
	t.startMu.Lock()
	defer t.startMu.Unlock()
	return t.started
}

func (t *Tailnet) pausedErr() error {
	if why := t.paused.Load(); why != nil {
		return fmt.Errorf("tailnet %s is paused: %s", t.cfg.Name, *why)
	}
	return nil
}

// unpause turns a paused tailnet into a disabled one.
func (t *Tailnet) unpause() {
	if t.paused.Swap(nil) == nil {
		return
	}
	t.mu.Lock()
	t.snap = Snapshot{Name: t.cfg.Name, Priority: t.priority}
	t.mu.Unlock()
	if t.onChange != nil {
		t.onChange()
	}
}

// startInTurn is Start with Options.Room. A tailnet that doesn't connect
// holds up the ones after it for startWait at most.
func (m *Mux) startInTurn(ctx context.Context) error {
	list := m.list()
	if exit := m.ExitNode(); exit != nil { // the one that must run
		if i := slices.Index(list, m.get(exit.Tailnet)); i > 0 {
			t := list[i]
			list = slices.Insert(slices.Delete(list, i, i+1), 0, t)
		}
	}
	var errs []error
	for _, t := range list {
		if ctx.Err() != nil {
			break
		}
		m.turnMu.Lock()
		on, err := m.startNext(ctx, t)
		if err != nil {
			errs = append(errs, err)
		} else if on {
			m.settle(ctx, t)
		}
		m.turnMu.Unlock()
	}
	return errors.Join(errs...)
}

// takeTurn waits until no other node is connecting, since how much memory is
// left only shows after that. done passes the turn on once t has connected.
// Take it before the nodes' lock.
func (m *Mux) takeTurn() (done func(t *Tailnet)) {
	if m.opts.Room == nil {
		return func(*Tailnet) {}
	}
	m.turnMu.Lock()
	return m.passTurn
}

func (m *Mux) passTurn(t *Tailnet) {
	ctx := m.lifetime()
	if t == nil || ctx == nil || !t.Enabled() {
		m.turnMu.Unlock()
		return
	}
	go func() {
		defer m.turnMu.Unlock()
		m.settle(ctx, t)
	}()
}

func (m *Mux) settle(ctx context.Context, t *Tailnet) {
	t.settle(ctx)
	m.opts.Room.Connected()
}

// startNext holds the lock for one tailnet at a time, since DNS lookups need
// it too.
func (m *Mux) startNext(ctx context.Context, t *Tailnet) (on bool, err error) {
	defer m.lockNodes()()
	if m.get(t.cfg.Name) != t || t.hasStarted() {
		return false, nil // removed or started meanwhile
	}
	if m.demand != nil {
		on = m.selected(t.cfg.Name)
	} else {
		on = t.Enabled()
	}
	if on && !m.fits(t) {
		return false, nil
	}
	if err := m.switchNode(ctx, t, on); err != nil {
		if m.demand == nil {
			t.disabled.Store(false) // it failed, nobody turned it off
		}
		t.mu.Lock()
		t.err = err.Error()
		t.mu.Unlock()
		return false, err
	}
	return on, nil
}

// hasRoom reports whether there is memory to start t. The first one always
// may. Called under the nodes' lock, as are those below.
func (m *Mux) hasRoom(t *Tailnet, last bool) bool {
	if m.opts.Room == nil || t.hasStarted() {
		return true
	}
	more := m.opts.Room.More(last)
	return more || !slices.ContainsFunc(m.list(), (*Tailnet).hasStarted)
}

// stopWait is how long the memory of a closed node may take to come free:
// its last timers and goroutines hold on to it for about two seconds.
const stopWait = 4 * time.Second

// getsRoom is hasRoom, waiting for what stopped nodes still hold. Some
// memory only comes free the second time.
func (m *Mux) getsRoom(t *Tailnet) bool {
	for try := 1; !m.hasRoom(t, false); try++ {
		if try > 2 && time.Since(m.stopped) > stopWait {
			return false
		}
		time.Sleep(250 * time.Millisecond)
	}
	return true
}

// fits is hasRoom for a tailnet about to start by itself: if it doesn't fit,
// it is paused.
func (m *Mux) fits(t *Tailnet) bool {
	if t.paused.Load() != nil {
		return false // only the user starts it again
	}
	if m.hasRoom(t, false) {
		return true
	}
	why := "not enough memory for it"
	t.paused.Store(&why)
	t.disabled.Store(true)
	t.logf("paused: %s", why)
	return false
}

// makeRoom is hasRoom for a tailnet the user asked for: others are paused
// until it fits. If it never does, they run again.
func (m *Mux) makeRoom(t *Tailnet) bool {
	m.noteAsked(t.cfg.Name)
	var paused []string
	for !m.getsRoom(t) {
		name, ok := m.pauseOne("to make room for " + t.cfg.Name)
		if !ok {
			if m.hasRoom(t, true) {
				return true
			}
			for _, name := range paused {
				if err := m.switchNode(m.lifetime(), m.get(name), true); err != nil {
					log.Printf("[%s] start again: %v", name, err)
				}
			}
			return false
		}
		if m.get(name).paused.Load() != nil {
			paused = append(paused, name)
		}
	}
	return true
}

// setNode is SetEnabled with Options.Room: a tailnet that is off has no node.
func (m *Mux) setNode(ctx context.Context, name string, on bool) error {
	var started *Tailnet
	if on {
		done := m.takeTurn()
		defer func() { done(started) }()
	}
	defer m.lockNodes()()
	t := m.get(name)
	if t == nil {
		return os.ErrNotExist
	}
	if on && !m.makeRoom(t) {
		return fmt.Errorf("not enough memory for %s: turn another tailnet or the exit node off first", name)
	}
	if on || !t.hasStarted() {
		if err := m.switchNode(ctx, t, on); err != nil {
			return err
		}
		started = t
	} else {
		m.stopNode(t, "")
	}
	if e := m.ExitNode(); !on && e != nil && e.Tailnet == name {
		m.exitConns.closeAll()
	}
	if m.demand != nil {
		m.demand.blocked[name] = !on
		return nil
	}
	return m.saveDisabled()
}

// applyDemandInTurn is applyDemand with Options.Room. It returns once the
// tailnets that aren't selected any more are gone.
func (m *Mux) applyDemandInTurn(ctx context.Context) {
	for _, t := range m.list() {
		if t.hasStarted() && !m.selected(t.cfg.Name) {
			m.stopNode(t, "")
		}
	}
	go func() {
		if err := m.startInTurn(ctx); err != nil && ctx.Err() == nil {
			log.Printf("start: %v", err)
		}
	}()
}
