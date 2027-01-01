package tun

import (
	"context"
	"errors"
	"net/netip"
	"slices"
	"sync"
	"time"

	wgtun "github.com/tailscale/wireguard-go/tun"

	"github.com/GrowlyX/tailmux/internal/mux"
)

// Settings is everything the OS needs to send tailnet traffic into a
// TUN that tailmux doesn't configure itself.
type Settings struct {
	Routes        []netip.Prefix `json:"routes"`
	Domains       []string       `json:"domains"`        // send these names (and subdomains) to DNS; "." means all
	SearchDomains []string       `json:"search_domains"` // suffixes for bare names, in order
	DNS           netip.Addr     `json:"dns"`
	Gateway       netip.Addr     `json:"gateway"`    // the device's own address
	FakeRange     netip.Prefix   `json:"fake_range"` // where names resolve to
	Exit          bool           `json:"exit"`       // route everything, IPv6 included (an exit node is in use)
	MTU           int            `json:"mtu"`
}

// StartOn runs tailmux on a device that already exists and that someone
// else configures, such as an iOS packet tunnel. Instead of changing
// routes and resolvers, it calls apply with the complete settings each
// time they change. apply must route IPv6 as well as IPv4 when Exit is
// set: DNS answers keep their IPv6 addresses, which would otherwise
// leave directly. If the device dies, it isn't replaced.
func StartOn(ctx context.Context, m *mux.Mux, cfg *mux.Config, dev wgtun.Device, apply func(Settings)) (*System, error) {
	ext := &externalOS{apply: apply, routes: map[netip.Prefix]bool{}, mtu: cfg.TUN.MTU}
	given := dev
	return start(ctx, m, cfg, ext, func() (wgtun.Device, error) {
		if given == nil {
			return nil, errors.New("tun: the device is gone")
		}
		d := given
		given = nil
		return d, nil
	})
}

// externalOS collects what System would apply to the OS and reports it
// as one Settings, after changes settle.
type externalOS struct {
	apply func(Settings)
	mtu   int

	mu        sync.Mutex
	routes    map[netip.Prefix]bool
	domains   []string
	search    []string
	dns       netip.Addr
	gw        netip.Addr
	fake      netip.Prefix
	exit      bool
	timer     *time.Timer
	lastSent  *Settings
	closed    bool
	callbacks sync.WaitGroup
}

func (e *externalOS) changed() {
	e.mu.Lock()
	defer e.mu.Unlock()
	// reconcile adds routes one at a time; send them as one update.
	if !e.closed && e.timer == nil {
		e.timer = time.AfterFunc(100*time.Millisecond, e.flush)
	}
}

func (e *externalOS) flush() {
	e.mu.Lock()
	e.timer = nil
	if e.closed || !e.dns.IsValid() {
		e.mu.Unlock()
		return
	}
	s := Settings{
		Domains: slices.Clone(e.domains), SearchDomains: slices.Clone(e.search),
		DNS: e.dns, Gateway: e.gw, FakeRange: e.fake, Exit: e.exit, MTU: e.mtu,
	}
	for p := range e.routes {
		s.Routes = append(s.Routes, p)
	}
	slices.SortFunc(s.Routes, func(a, b netip.Prefix) int {
		if c := a.Addr().Compare(b.Addr()); c != 0 {
			return c
		}
		return a.Bits() - b.Bits()
	})
	if e.lastSent != nil && settingsEqual(*e.lastSent, s) {
		e.mu.Unlock()
		return
	}
	e.lastSent = &s
	e.callbacks.Add(1)
	defer e.callbacks.Done()
	e.mu.Unlock()
	e.apply(s)
}

func settingsEqual(a, b Settings) bool {
	return slices.Equal(a.Routes, b.Routes) && slices.Equal(a.Domains, b.Domains) &&
		slices.Equal(a.SearchDomains, b.SearchDomains) && a.DNS == b.DNS && a.Gateway == b.Gateway &&
		a.FakeRange == b.FakeRange && a.Exit == b.Exit && a.MTU == b.MTU
}

func (e *externalOS) up(_ string, gw netip.Addr, fake netip.Prefix, _ int) error {
	e.mu.Lock()
	e.gw, e.fake = gw, fake
	e.routes[fake] = true
	e.mu.Unlock()
	e.changed()
	return nil
}

func (e *externalOS) addRoute(_ string, p netip.Prefix) error {
	e.mu.Lock()
	e.routes[p] = true
	e.mu.Unlock()
	e.changed()
	return nil
}

func (e *externalOS) delRoute(_ string, p netip.Prefix) error {
	e.mu.Lock()
	delete(e.routes, p)
	e.mu.Unlock()
	e.changed()
	return nil
}

func (e *externalOS) setDNS(_ string, domains, search []string, server netip.Addr) (bool, error) {
	e.mu.Lock()
	e.domains, e.search, e.dns = slices.Clone(domains), slices.Clone(search), server
	e.mu.Unlock()
	e.changed()
	return true, nil
}

func (e *externalOS) dnsIntact(string, []string, []string) bool { return true }
func (e *externalOS) flushDNS()                                 {}

// setExit reports IPv6 as carried whenever the exit node is on: apply
// installs both default routes or, if it can't, ends the tunnel. There
// is no state where only IPv4 goes in.
func (e *externalOS) setExit(_ string, on bool) (bool, error) {
	e.mu.Lock()
	e.exit = on
	e.mu.Unlock()
	e.changed()
	return on, nil
}

func (e *externalOS) close(string) error {
	e.mu.Lock()
	e.closed = true
	if e.timer != nil {
		e.timer.Stop()
		e.timer = nil
	}
	e.mu.Unlock()
	return nil
}
