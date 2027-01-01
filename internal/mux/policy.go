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
	// NoDNSOverride ignores the tailnet's "Override local DNS".
	NoDNSOverride *bool `json:"no_dns_override,omitempty"`
}

func (p Policy) apply(c *TailnetConfig) {
	if p.ShieldsUp != nil {
		c.ShieldsUp = *p.ShieldsUp
	}
	if p.PeerOnly != nil {
		c.PeerOnly = *p.PeerOnly
	}
	if p.NoDNSOverride != nil {
		c.NoDNSOverride = *p.NoDNSOverride
	}
}

// An ephemeral node signs out when it stops, so it can't be replaced on the
// same login.
var errEphemeral = errors.New("an ephemeral tailnet's policy can't change while tailmux runs: edit the config and restart")

// SetPolicy changes a tailnet's policy now and saves it to the config. The
// policy is built into the node, so this starts a new node on the same
// login: the tailnet's open connections drop and it reconnects.
func (m *Mux) SetPolicy(name string, p Policy) (*Tailnet, error) {
	m.policyMu.Lock()
	defer m.policyMu.Unlock()
	replaced := false
	done := m.takeTurn()
	defer func() {
		if t := m.get(name); replaced && t != nil && t.up.Load() {
			done(t)
		} else {
			done(nil)
		}
	}()
	defer m.lockNodes()()
	old := m.get(name)
	if old == nil {
		return nil, os.ErrNotExist
	}
	cfg := old.cfg
	p.apply(&cfg)
	if err := cfg.checkInbound(); err != nil {
		return nil, err
	}
	// Save even when the node has the policy already: an earlier save may
	// have failed.
	next := old
	if cfg.ShieldsUp != old.cfg.ShieldsUp || cfg.PeerOnly != old.cfg.PeerOnly || cfg.NoDNSOverride != old.cfg.NoDNSOverride {
		if cfg.Ephemeral {
			return nil, errEphemeral
		}
		replaced = true
		var err error
		if next, err = m.replaceNode(old, cfg); err != nil {
			if next != nil {
				if back, undo := m.replaceNode(next, old.cfg); undo != nil {
					err = errors.Join(err, fmt.Errorf("going back: %w", undo))
					if back != nil {
						back.dropClaims()
						m.rebuild()
					}
				}
			}
			return nil, err
		}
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
// even if that didn't start, or nil if old was removed in the meantime. A
// paused tailnet stays paused. Called under the nodes' lock.
func (m *Mux) replaceNode(old *Tailnet, cfg TailnetConfig) (*Tailnet, error) {
	next := newTailnet(cfg, old.priority, m.tailnetOpts(), m.rebuild)
	on := old.Enabled()
	if m.opts.Room != nil && !old.hasStarted() {
		on = on && m.selected(cfg.Name) // its turn to start hasn't come
	}
	next.disabled.Store(!on)
	next.paused.Store(old.paused.Load())
	old.mu.Lock()
	next.exitWant = old.exitWant
	next.carryClaims(old)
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
	m.stopped = time.Now()
	if e := m.ExitNode(); e != nil && e.Tailnet == cfg.Name {
		m.exitConns.closeAll()
	}
	// Starting a node connects it, so one that is off waits until it's
	// turned on.
	if ctx == nil || !next.Enabled() {
		return next, nil
	}
	if !m.makeRoom(next) && !m.fits(next) { // that pauses it
		next.mu.Lock()
		next.snap.OverrideDNS = false // as in stopNode
		next.mu.Unlock()
		m.rebuild()
		return next, nil
	}
	if err := next.start(ctx); err != nil {
		return next, err
	}
	m.rebuild()
	return next, nil
}

// carryClaims gives a new node the names and routes of the one it replaces,
// like a node that is reconnecting: until it runs, connections fail instead
// of going to another tailnet or the internet. A paused one keeps them too.
// old.mu is held.
func (t *Tailnet) carryClaims(old *Tailnet) {
	if !old.snap.active() || (!t.Enabled() && t.paused.Load() == nil) {
		return
	}
	t.snap = old.snap
	t.snap.Running, t.snap.Reconnecting, t.snap.PeerOnly = false, true, t.cfg.PeerOnly
	if t.cfg.NoDNSOverride {
		t.snap.OverrideDNS = false
	}
	if !t.cfg.PeerOnly {
		t.splitRes, t.extraRecs = old.splitRes, old.extraRecs
		return
	}
	t.snap.SplitDNS, t.snap.OverrideDNS = nil, false
	t.snap.Peers = slices.Clone(t.snap.Peers)
	for i := range t.snap.Peers {
		t.snap.Peers[i].Routes = nil
	}
}

// dropClaims is for a node that won't come up.
func (t *Tailnet) dropClaims() {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.snap, t.splitRes, t.extraRecs = Snapshot{}, nil, nil
}

// startIfOff starts a node that SetPolicy replaced while it was off.
// Demand rules and Options.Room start their nodes themselves.
func (m *Mux) startIfOff(t *Tailnet) error {
	ctx := m.lifetime()
	if ctx == nil || m.demand != nil || m.opts.Room != nil || t.up.Load() {
		return nil
	}
	return t.start(ctx)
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
		switch {
		case errors.Is(err, os.ErrNotExist):
			code = http.StatusNotFound
		case errors.Is(err, errEphemeral):
			code = http.StatusConflict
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
