package mux

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"slices"
	"strings"
	"time"
)

// Policy changes what a tailnet may do on this device. Nil fields stay as
// they are.
type Policy struct {
	ShieldsUp *bool `json:"shields_up,omitempty"`
	PeerOnly  *bool `json:"peer_only,omitempty"`
}

func (p Policy) apply(c *TailnetConfig) {
	if p.ShieldsUp != nil {
		c.ShieldsUp = *p.ShieldsUp
	}
	if p.PeerOnly != nil {
		c.PeerOnly = *p.PeerOnly
	}
}

// SetPolicy changes a tailnet's policy now and saves it to the config. The
// policy is built into the node, so this starts a new node on the same
// login: the tailnet's open connections drop and it reconnects.
func (m *Mux) SetPolicy(name string, p Policy) (*Tailnet, error) {
	m.policyMu.Lock()
	defer m.policyMu.Unlock()
	if d := m.demand; d != nil {
		d.Lock()
		defer d.Unlock()
	}
	old := m.get(name)
	if old == nil {
		return nil, os.ErrNotExist
	}
	cfg := old.cfg
	p.apply(&cfg)
	if cfg.ShieldsUp == old.cfg.ShieldsUp && cfg.PeerOnly == old.cfg.PeerOnly {
		return old, nil
	}
	if err := cfg.checkInbound(); err != nil {
		return nil, err
	}
	next, err := m.replaceNode(old, cfg)
	if err != nil {
		if next != nil {
			if _, undo := m.replaceNode(next, old.cfg); undo != nil {
				err = errors.Join(err, fmt.Errorf("going back: %w", undo))
			}
		}
		return nil, err
	}
	if err := m.editConfig(func(c *Config) {
		for i := range c.Tailnets {
			if strings.EqualFold(c.Tailnets[i].State, cfg.State) {
				p.apply(&c.Tailnets[i])
			}
		}
	}); err != nil {
		return next, fmt.Errorf("changed, but saving the config failed: %w", err)
	}
	return next, nil
}

// replaceNode puts a node with cfg in old's place. It returns the new node
// even if that didn't start, or nil if old was removed in the meantime.
func (m *Mux) replaceNode(old *Tailnet, cfg TailnetConfig) (*Tailnet, error) {
	next := newTailnet(cfg, old.priority, tailnetOpts{stateDir: m.cfg.StateDir, verbose: m.opts.Verbose, memStore: m.opts.MemStore, pins: m.cfg.pins()}, m.rebuild)
	next.disabled.Store(!old.Enabled())
	old.mu.Lock()
	next.exitWant = old.exitWant
	old.mu.Unlock()

	m.tmu.Lock()
	i := slices.Index(m.tailnets, old)
	if i < 0 {
		m.tmu.Unlock()
		return nil, os.ErrNotExist
	}
	m.tailnets[i] = next
	m.byName[cfg.Name] = next
	ctx := m.ctx
	m.tmu.Unlock()

	// Two nodes must not use one login, so the old one goes first.
	m.rebuild()
	if err := old.close(); err != nil {
		old.logf("stopping it to change its policy: %v", err)
	}
	if e := m.ExitNode(); e != nil && e.Tailnet == cfg.Name {
		m.exitConns.closeAll()
	}
	// With demand rules a node that is off isn't started until it's needed.
	if ctx == nil || (m.demand != nil && !next.Enabled()) {
		return next, nil
	}
	if err := next.start(ctx); err != nil {
		return next, err
	}
	if !next.Enabled() {
		return next, next.setEnabled(ctx, false)
	}
	m.rebuild()
	return next, nil
}

func (m *Mux) serveSetPolicy(w http.ResponseWriter, r *http.Request) {
	if !guard(w, r) {
		return
	}
	var p Policy
	d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<16))
	d.DisallowUnknownFields()
	if err := d.Decode(&p); err != nil {
		http.Error(w, "bad JSON: "+err.Error(), http.StatusBadRequest)
		return
	}
	t, err := m.SetPolicy(r.PathValue("name"), p)
	if err != nil {
		code := http.StatusInternalServerError
		if errors.Is(err, os.ErrNotExist) {
			code = http.StatusNotFound
		}
		http.Error(w, err.Error(), code)
		return
	}
	// Reconnecting takes a moment; let the reply show the result.
	ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
	defer cancel()
	for t.Enabled() && t.Status().State != "Running" && ctx.Err() == nil {
		time.Sleep(200 * time.Millisecond)
	}
	writeJSON(w, t.Status())
}
