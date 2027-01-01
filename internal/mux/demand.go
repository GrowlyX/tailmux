package mux

import (
	"context"
	"errors"
	"os"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
)

// Demand selects the nodes to start and the MagicDNS suffixes that may
// wake another node. A nil selection means all, an empty list means none.
type Demand struct {
	Selected []string          `json:"selected"`
	Domains  map[string]string `json:"domains"`
}

type demandState struct {
	sync.Mutex
	domains atomic.Pointer[[]string]
	policy  Demand
	blocked map[string]bool
}

func (d Demand) owner(query string) string {
	name := strings.TrimSuffix(strings.ToLower(query), ".")
	best, owner := "", ""
	for suffix, net := range d.Domains {
		if suffix != "" && len(suffix) > len(best) && (name == suffix || strings.HasSuffix(name, "."+suffix)) {
			best, owner = suffix, net
		}
	}
	return owner
}

// ConfigureDemand is called once before Start, and on interface changes.
// These choices must never overwrite the user's disabled.json.
func (m *Mux) ConfigureDemand(policy Demand) error {
	if m.demand == nil {
		m.demand = &demandState{blocked: map[string]bool{}}
		disabled := m.loadDisabled()
		for _, t := range m.list() {
			if disabled[t.cfg.State] {
				m.demand.blocked[t.cfg.Name] = true
			}
		}
	}
	d := m.demand
	d.Lock()
	defer d.Unlock()
	d.policy = policy
	var domains []string
	for suffix := range policy.Domains {
		domains = append(domains, suffix)
	}
	slices.Sort(domains)
	d.domains.Store(&domains)
	return m.applyDemand()
}

// Called under the demand lock for both existing and newly added nodes.
func (m *Mux) selected(name string) bool {
	d := m.demand
	if d == nil {
		return true
	}
	if d.blocked[name] {
		return false
	}
	exit := m.ExitNode()
	return d.policy.Selected == nil || slices.Contains(d.policy.Selected, name) || (exit != nil && exit.Tailnet == name)
}

func (m *Mux) lifetime() context.Context {
	m.tmu.RLock()
	defer m.tmu.RUnlock()
	return m.ctx
}

func (m *Mux) applyDemand() error {
	ctx := m.lifetime()
	if ctx == nil {
		return nil
	}
	if m.opts.Room != nil {
		m.applyDemandInTurn(ctx)
		return nil
	}
	var errs []error
	for _, t := range m.list() {
		if err := m.switchNode(ctx, t, m.selected(t.cfg.Name)); err != nil {
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}

func (m *Mux) switchNode(ctx context.Context, t *Tailnet, on bool) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if t.lc == nil {
		t.disabled.Store(!on)
		if !on {
			t.unpause()
			return nil
		}
		// The IPN watcher must outlive the enable request. Only the
		// immediate preference change below belongs to the caller.
		lifetime := m.lifetime()
		if lifetime == nil {
			t.disabled.Store(true)
			return errors.New("mux has not started")
		}
		if err := t.start(lifetime); err != nil {
			t.disabled.Store(true)
			return err
		}
		t.paused.Store(nil) // only now: what checks it uses the node next
	} else if t.Enabled() == on {
		return nil
	}
	return t.setEnabled(ctx, on)
}

func (m *Mux) toggleDemand(ctx context.Context, name string, on bool) error {
	d := m.demand
	d.Lock()
	defer d.Unlock()
	t := m.get(name)
	if t == nil {
		return os.ErrNotExist
	}
	if err := m.switchNode(ctx, t, on); err != nil {
		return err
	}
	if exit := m.ExitNode(); !on && exit != nil && exit.Tailnet == name {
		m.exitConns.closeAll()
	}
	d.blocked[name] = !on
	return nil
}

func (m *Mux) DemandDomains() []string {
	d := m.demand
	if d == nil {
		return nil
	}
	if names := d.domains.Load(); names != nil {
		return *names
	}
	return nil
}

// WakeName reports whether the caller should return a retryable DNS
// error while the matching node's initial network map is still loading.
func (m *Mux) WakeName(query string) bool {
	d := m.demand
	if d == nil {
		return false
	}
	d.Lock()
	defer d.Unlock()
	name := d.policy.owner(query)
	if name == "" || d.blocked[name] {
		return false
	}
	m.Touch() // the connection comes next
	t := m.get(name)
	if t == nil {
		return false
	}
	ctx := m.lifetime()
	if ctx == nil {
		return true
	}
	if m.opts.Room != nil && !t.hasStarted() {
		// The resolver asks again, so don't wait for the turn.
		if !m.turnMu.TryLock() {
			return true
		}
		defer m.passTurn(t)
	}
	if !m.fits(t) || m.switchNode(ctx, t, true) != nil {
		return true
	}
	return !t.Snapshot().Running
}
