package tun

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/netip"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	wgtun "github.com/tailscale/wireguard-go/tun"
	"tailscale.com/net/netmon"

	"github.com/GrowlyX/tailmux/internal/mux"
)

// osConfig is the per-OS part: addressing the interface, routes, and
// pointing the resolver at tailmux for tailnet domains only.
type osConfig interface {
	up(ifname string, gw netip.Addr, fakeRange netip.Prefix, mtu int) error
	addRoute(ifname string, p netip.Prefix) error
	delRoute(ifname string, p netip.Prefix) error
	// setDNS routes queries for domains (and their subdomains) to server.
	// searchDomains supplies ordered suffixes for bare names where supported.
	// It reports false if the OS offers no way to do that.
	setDNS(ifname string, domains, searchDomains []string, server netip.Addr) (bool, error)
	// dnsIntact reports whether the OS still has what setDNS configured.
	dnsIntact(ifname string, domains, searchDomains []string) bool
	// flushDNS drops cached answers (including cached failures).
	flushDNS()
	// setExit sends (or stops sending) everything into the TUN, for an
	// exit node. tsnet's own traffic must keep using the real network.
	// It reports whether IPv6 goes into the TUN too.
	setExit(ifname string, on bool) (v6 bool, err error)
	close(ifname string) error
}

// System is a running TUN: device, engine and OS configuration, kept in
// sync with the routing table. If the device dies, System creates a new
// one (the name may change: utun5 -> utun6) and re-applies everything.
type System struct {
	m    *mux.Mux
	cfg  *mux.Config
	os   osConfig
	fake *FakeIPs
	// create makes the device; nil creates a system TUN. StartOn sets it
	// for a device someone else owns.
	create func() (wgtun.Device, error)

	// mu keeps OS configuration and device closure in the same lifetime.
	mu     sync.Mutex
	dev    wgtun.Device
	ifname string

	closeErr      error
	routes        map[netip.Prefix]bool
	routedNow     atomic.Pointer[[]netip.Prefix] // routes, for DNS answers without s.mu
	stateNow      atomic.Pointer[systemState]    // for status reads while s.mu is busy with route work
	domains       []string
	searchDomains []string
	dnsActive     bool
	exit          bool
	exitV6        bool // the exit node's IPv6 goes into the TUN
	skipped       map[netip.Prefix]bool
	cancel        context.CancelFunc
	done          chan struct{}
	pruneReq      chan struct{} // asks pruneLoop for a pass; holds at most one
}

type systemState struct {
	ifname    string
	dnsActive bool
	exit      bool
	exitV6    bool
}

// Start creates the TUN device and starts routing tailnet traffic
// through it. It needs root.
func Start(ctx context.Context, m *mux.Mux, cfg *mux.Config) (*System, error) {
	osc, err := newOSConfig(cfg.TUN)
	if err != nil {
		return nil, err
	}
	s, err := start(ctx, m, cfg, osc, nil)
	if err != nil {
		return nil, err
	}
	go s.watchNetwork(ctx)
	log.Printf("tun      %s  (fake IPs %s, DNS %s)", s.Interface(), s.fake.Prefix(), s.fake.DNS())
	return s, nil
}

func start(ctx context.Context, m *mux.Mux, cfg *mux.Config, osc osConfig, create func() (wgtun.Device, error)) (*System, error) {
	fake := NewFakeIPs(netip.MustParsePrefix(cfg.TUN.Range), filepath.Join(cfg.StateDir, "fakeip.json"))
	s := &System{m: m, cfg: cfg, os: osc, fake: fake, create: create,
		routes: map[netip.Prefix]bool{}, skipped: map[netip.Prefix]bool{}, done: make(chan struct{}),
		pruneReq: make(chan struct{}, 1)}
	eng, err := s.newDevice()
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithCancel(ctx)
	s.cancel = cancel
	go s.run(ctx, eng)
	m.OnChange(func() {
		s.requestPrune()
		s.reconcile(false, false)
	})
	s.reconcile(false, false)
	// The tailnets may have connected before the listener above was
	// registered: check what fakeip.json brought back now, too.
	s.requestPrune()
	go s.pruneLoop(ctx)
	return s, nil
}

// newDevice creates the TUN device and its engine, makes it current and
// addresses it. Routes and DNS are up to the caller.
func (s *System) newDevice() (*Engine, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	name := s.cfg.TUN.Name
	if name == "" {
		name = defaultTUNName
	}
	var dev wgtun.Device
	var err error
	if s.create != nil {
		dev, err = s.create()
	} else if dev, err = wgtun.CreateTUN(name, s.cfg.TUN.MTU); err != nil {
		err = fmt.Errorf("create tun %q (are you root?): %w", name, err)
	}
	if err != nil {
		return nil, err
	}
	ifname, err := dev.Name()
	if err != nil {
		dev.Close()
		return nil, err
	}
	eng, err := NewEngine(s.m, dev, s.fake, s.cfg.TUN.MTU)
	if err != nil {
		dev.Close()
		return nil, err
	}
	eng.resolverPort = s.cfg.TUN.ResolverPort
	if s.cfg.TUN.RealIPs == nil || *s.cfg.TUN.RealIPs {
		eng.routed = s.routed
	}
	eng.noIPv6 = s.exitLeaksIPv6
	if f, ok := s.os.(interface{ dnsUpstreams() []netip.AddrPort }); ok {
		eng.upstreams = f.dnsUpstreams
	}
	_, eng.retryUnclaimed = s.os.(*externalOS)
	if err := s.os.up(ifname, s.fake.Gateway(), s.fake.Prefix(), s.cfg.TUN.MTU); err != nil {
		s.os.close(ifname) // policy rules outlive the link
		eng.close()
		return nil, fmt.Errorf("configure %s: %w", ifname, err)
	}
	// Publish only a configured device. Every close (including the engine's
	// fatal-error path) must retire it before the OS can reuse its name.
	owned := &systemDevice{Device: dev, system: s}
	eng.dev = owned
	s.dev, s.ifname = owned, ifname
	s.publishState()
	return eng, nil
}

type systemDevice struct {
	wgtun.Device
	system *System
}

func (d *systemDevice) Close() error {
	s := d.system
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.dev != d {
		return nil // already retired; a replacement may have the same name
	}
	s.dev = nil
	s.dnsActive = false
	s.exit, s.exitV6 = false, false
	s.useLocalDNS(false)
	s.publishState()
	s.domains = nil
	s.routedNow.Store(nil)
	s.searchDomains = nil
	clear(s.routes)
	// Per-interface cleanup must run while we still own the interface.
	s.closeErr = errors.Join(s.os.close(s.ifname), d.Device.Close())
	return s.closeErr
}

// Done closes after the engine stops. The owner of a supplied device
// must arrange a new tunnel if the engine exits unexpectedly.
func (s *System) Done() <-chan struct{} { return s.done }

// run keeps a device running until ctx ends. When the engine stops on
// its own (the device failed or was destroyed), it builds a new device
// and puts routes and DNS back on it.
func (s *System) run(ctx context.Context, eng *Engine) {
	defer close(s.done)
	const minBackoff, maxBackoff = time.Second, 30 * time.Second
	backoff := minBackoff
	for {
		started := time.Now()
		err := eng.Run(ctx)
		if ctx.Err() != nil {
			return
		}
		if _, external := s.os.(*externalOS); external {
			log.Printf("tun: supplied device stopped: %v", err)
			s.cancel()
			return
		}
		old := s.Interface()
		log.Printf("tun: %s stopped: %v; recreating it", old, err)
		if time.Since(started) > time.Minute {
			backoff = minBackoff
		}
		for {
			// Wait before every attempt so a device that dies right away
			// can't spin this loop.
			select {
			case <-ctx.Done():
				return
			case <-time.After(backoff):
			}
			backoff = min(2*backoff, maxBackoff)
			if eng, err = s.newDevice(); err == nil {
				break
			}
			log.Printf("tun: recreate: %v", err)
		}
		s.reconcile(true, true)
		s.os.flushDNS()
		log.Printf("tun      %s  (replaces %s)", s.Interface(), old)
	}
}

// interfaceGone reports whether the OS no longer has the interface. Any
// error listing interfaces counts as "still there": under heavy network
// churn the listing itself can fail with ENOBUFS.
func interfaceGone(name string) bool {
	ifs, err := net.Interfaces()
	if err != nil {
		return false
	}
	for _, ifc := range ifs {
		if ifc.Name == name {
			return false
		}
	}
	return true
}

// Repair re-applies everything tailmux set up in the OS (interface
// address, every route, the DNS configuration) and flushes the OS DNS
// cache. `tailmux repair` and the lost-DNS check call it.
func (s *System) Repair(reason string) { s.repair(reason, true) }

// repair is Repair with the flush optional: a flush drops every cached
// name on the machine, so the network watcher only flushes once per wake.
func (s *System) repair(reason string, flush bool) {
	s.mu.Lock()
	dev, ifname := s.dev, s.ifname
	if dev == nil {
		s.mu.Unlock()
		return
	}
	if interfaceGone(ifname) {
		// Nothing to re-apply to; run re-applies on the new device.
		s.mu.Unlock()
		log.Printf("tun: interface %s is gone", ifname)
		dev.Close()
		return
	}
	if reason != "" {
		log.Printf("tun: re-applying routes and DNS (%s)", reason)
	}
	if err := s.os.up(ifname, s.fake.Gateway(), s.fake.Prefix(), s.cfg.TUN.MTU); err != nil {
		log.Printf("tun: re-configure %s: %v", ifname, err)
	}
	s.reconcileLocked(true, true)
	s.mu.Unlock()
	if flush {
		s.os.flushDNS()
	}
}

// watchNetwork notices the two events that leave the OS side stale: the
// machine sleeping (the wall clock jumps; Go's monotonic clock doesn't
// advance during sleep on macOS) and the network changing under us (new
// Wi-Fi, new address). It also checks every few minutes that routes and
// DNS are still in place.
func (s *System) watchNetwork(ctx context.Context) {
	const tick = 5 * time.Second
	t := time.NewTicker(tick)
	defer t.Stop()
	last := time.Now().Round(0)
	fp := netFingerprint(s.Interface())
	lastCheck := time.Now()
	var again <-chan time.Time
	for {
		select {
		case <-ctx.Done():
			return
		case <-again:
			// Once tailnets have reconnected after sleep, flush so no
			// failure cached in the meantime survives.
			again = nil
			s.repair("", true)
		case <-t.C:
			now := time.Now().Round(0)
			slept := now.Sub(last) > 6*tick
			last = now
			ifname := s.Interface()
			nfp := netFingerprint(ifname)
			switch {
			case interfaceGone(ifname):
				s.Repair("")
			case slept:
				s.repair("woke from sleep", false)
				again = time.After(20 * time.Second)
			case nfp != fp:
				time.Sleep(2 * time.Second) // let the new network settle
				s.repair("network changed", false)
			case time.Since(lastCheck) > 5*time.Minute:
				lastCheck = time.Now()
				s.check()
			}
			fp = netFingerprint(s.Interface())
		}
	}
}

// check is the cheap periodic version of Repair: it re-applies routes
// (in case another VPN or the OS dropped them) and only rewrites DNS
// and flushes when the OS lost the configuration.
func (s *System) check() {
	s.mu.Lock()
	domains, searchDomains, active := s.domains, s.searchDomains, s.dnsActive
	s.mu.Unlock()
	if active && !s.cfg.TUN.NoDNS && !s.os.dnsIntact(s.Interface(), domains, searchDomains) {
		log.Printf("tun: DNS configuration was lost; restoring it")
		s.Repair("")
		return
	}
	s.reconcile(true, false)
}

// netFingerprint summarizes the default-route interface and its
// addresses; it changes when the network does. Other interfaces (VM
// bridges, AWDL, other tunnels) come and go on their own, and link-local
// addresses say nothing about the network.
func netFingerprint(skip string) string {
	name, err := netmon.DefaultRouteInterface()
	if err != nil || name == skip {
		return ""
	}
	ifc, err := net.InterfaceByName(name)
	if err != nil {
		return ""
	}
	addrs, _ := ifc.Addrs()
	parts := []string{name}
	for _, a := range addrs {
		if n, ok := a.(*net.IPNet); ok && !n.IP.IsLinkLocalUnicast() {
			parts = append(parts, n.String())
		}
	}
	slices.Sort(parts[1:])
	return strings.Join(parts, ",")
}

// Interface is the current device's name. It changes if the device is
// recreated.
func (s *System) Interface() string {
	return s.state().ifname
}

func (s *System) FakeIPs() *FakeIPs { return s.fake }

func (s *System) requestPrune() {
	select {
	case s.pruneReq <- struct{}{}:
	default: // a pass is already queued
	}
}

// pruneLoop forgets fake addresses of devices their tailnet no longer
// has, after each tailnet change (peers coming and going are changes).
// Checking a name can take a DNS query, so it runs here rather than in
// the change callback.
func (s *System) pruneLoop(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case <-s.pruneReq:
		}
		start := time.Now()
		r := s.m.Router()
		lookup := func(ctx context.Context, name string) error {
			ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
			defer cancel()
			_, err := s.m.Resolve(ctx, name)
			return err
		}
		gone := staleNames(ctx, s.fake.Names(), r.GonePeer, lookup)
		if s.m.Router() != r {
			// The tailnets changed during the lookups (a device may be
			// back), so these results are stale. That change queued a
			// fresh pass.
			continue
		}
		if n := s.fake.Prune(start, func(name string) bool { return gone[name] }); n > 0 {
			log.Printf("tun: dropped %d fake IPs of removed devices", n)
			if err := s.fake.Save(); err != nil {
				log.Printf("tun: save fake IPs: %v", err)
			}
		}
	}
}

// staleNames picks the names to forget: no longer a device of their
// connected tailnet, and the tailnet's DNS has no such name either. The
// DNS check keeps MagicDNS extra records (svc.<suffix>), which were never
// devices but still resolve and may need their fake address.
func staleNames(ctx context.Context, names []string, gonePeer func(string) bool, lookup func(context.Context, string) error) map[string]bool {
	gone := map[string]bool{}
	for _, name := range names {
		if ctx.Err() != nil {
			break
		}
		if gonePeer(name) && mux.IsNotFound(lookup(ctx, name)) {
			gone[name] = true
		}
	}
	return gone
}

// DNSActive reports whether the OS resolver sends tailnet domains here.
func (s *System) DNSActive() bool {
	return s.state().dnsActive
}

func (s *System) state() systemState {
	if st := s.stateNow.Load(); st != nil {
		return *st
	}
	return systemState{}
}

func (s *System) publishState() {
	s.stateNow.Store(&systemState{ifname: s.ifname, dnsActive: s.dnsActive, exit: s.exit, exitV6: s.exitV6})
}

// routed reports whether ip is inside a route sent into the TUN now.
func (s *System) routed(ip netip.Addr) bool {
	rs := s.routedNow.Load()
	return rs != nil && slices.ContainsFunc(*rs, func(p netip.Prefix) bool { return p.Contains(ip) })
}

func (s *System) publishRoutes() {
	rs := make([]netip.Prefix, 0, len(s.routes))
	for p := range s.routes {
		rs = append(rs, p)
	}
	s.routedNow.Store(&rs)
}

// reconcile makes the OS routes and DNS domains match what the running
// tailnets claim. With forceRoutes it re-applies routes even where it
// believes they are already in place, in case the OS dropped them;
// forceDNS does the same for DNS.
func (s *System) reconcile(forceRoutes, forceDNS bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.reconcileLocked(forceRoutes, forceDNS)
}

func (s *System) reconcileLocked(forceRoutes, forceDNS bool) {
	if s.dev == nil {
		return
	}
	ifname := s.ifname
	if forceRoutes {
		clear(s.skipped) // local networks may have changed
	}
	r := s.m.Router()
	prefixes, domains := r.Claims()
	if extra := s.m.DemandDomains(); len(extra) > 0 {
		domains = append(slices.Clone(domains), extra...)
		slices.Sort(domains)
		domains = slices.Compact(domains)
	}
	searchDomains := r.SearchDomains()
	// Devices' own addresses: a name in public DNS pointing at a tailnet
	// device (grafana.example.com -> 100.x) has to land here too. A /32
	// beats the official client's 100.64.0.0/10, so both can coexist.
	if s.cfg.TUN.PeerRoutes == nil || *s.cfg.TUN.PeerRoutes {
		prefixes = append(prefixes, r.PeerAddrs()...)
	}
	if s.cfg.TUN.CGNAT {
		prefixes = append(prefixes, netip.MustParsePrefix("100.64.0.0/10"), netip.MustParsePrefix("fd7a:115c:a1e0::/48"))
	}
	pinned := map[netip.Prefix]bool{}
	for k := range s.cfg.Pins {
		if p, err := netip.ParsePrefix(k); err == nil {
			pinned[p.Masked()] = true
		}
	}
	local := localPrefixes(ifname)
	want := map[netip.Prefix]bool{}
	for _, p := range prefixes {
		if !pinned[p] && overlapsAny(p, local) {
			// Routing your own LAN into the tunnel would cut you off from
			// it. Pin the prefix to force it.
			if !s.skipped[p] {
				log.Printf("tun: not routing %s: overlaps a local network (pin it to override)", p)
				s.skipped[p] = true
			}
			continue
		}
		want[p] = true
	}
	for p := range s.routes {
		if !want[p] {
			if err := s.os.delRoute(ifname, p); err != nil {
				log.Printf("tun: remove route %s: %v", p, err)
			}
			delete(s.routes, p)
		}
	}
	for p := range want {
		if forceRoutes || !s.routes[p] {
			if err := s.os.addRoute(ifname, p); err != nil {
				log.Printf("tun: add route %s: %v", p, err)
				continue
			}
			s.routes[p] = true
		}
	}
	s.publishRoutes()
	// With an exit node everything goes into the TUN (routes no tailnet
	// claims leave through the exit node), and so do all DNS lookups, as
	// when a tailnet overrides local DNS: rootDomain asks the OS to send
	// every name here, where supported.
	exit := s.m.ExitNode() != nil
	if forceRoutes || exit != s.exit {
		v6, err := s.os.setExit(ifname, exit)
		if err != nil {
			log.Printf("tun: exit node routes: %v", err)
		} else if exit != s.exit {
			log.Printf("tun: %s", map[bool]string{true: "routing all traffic through the exit node", false: "exit node off; routing tailnet traffic only"}[exit])
		}
		if exit && !v6 && (exit != s.exit || s.exitV6) {
			log.Printf("tun: exit node: IPv6 is not routed through it; leaving IPv6 addresses out of DNS answers so nothing leaves directly")
		} else if exit && v6 && !s.exitV6 {
			log.Printf("tun: exit node: IPv6 is routed through it too")
		}
		leaked := s.exit && !s.exitV6
		s.exit, s.exitV6 = exit, exit && v6
		s.publishState()
		if exit && !v6 && !leaked {
			// The OS may have cached IPv6 answers from before, which would
			// still send apps out directly: drop them.
			s.os.flushDNS()
		}
	}
	if s.m.TakesAllDNS() {
		domains = append(slices.Clone(domains), rootDomain)
	}
	if s.cfg.TUN.NoDNS || (!forceDNS && slices.Equal(domains, s.domains) && slices.Equal(searchDomains, s.searchDomains)) {
		return
	}
	// On before the OS sends every name here; off once it doesn't.
	allDNS := slices.Contains(domains, rootDomain)
	if allDNS {
		s.useLocalDNS(true)
	}
	ok, err := s.os.setDNS(ifname, domains, searchDomains, s.fake.DNS())
	if err != nil {
		log.Printf("tun: dns: %v", err)
		return
	}
	if !allDNS || !ok {
		s.useLocalDNS(false)
	}
	searchChanged := !slices.Equal(searchDomains, s.searchDomains)
	s.domains, s.searchDomains, s.dnsActive = domains, searchDomains, ok
	s.publishState()
	if ok && searchChanged {
		s.os.flushDNS()
	}
	if ok && len(domains) > 0 {
		log.Printf("tun: resolving %s via %s", strings.Join(domains, ", "), s.fake.DNS())
	}
}

const rootDomain = "."

// localDNSOS can name the local network's nameservers while the OS sends
// every name here.
type localDNSOS interface {
	localDNS(self netip.Addr) []netip.AddrPort
}

func (s *System) useLocalDNS(on bool) {
	var servers func() []netip.AddrPort
	if l, ok := s.os.(localDNSOS); ok && on {
		self := s.fake.DNS()
		servers = func() []netip.AddrPort { return l.localDNS(self) }
	}
	s.m.SetLocalDNS(servers)
}

func (s *System) Close() error {
	s.cancel()
	<-s.done
	if ext, ok := s.os.(*externalOS); ok {
		// close marks the adapter closed before the engine exits. Drain
		// foreign callbacks outside s.mu before the provider releases itself.
		ext.callbacks.Wait()
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.closeErr
}

func localPrefixes(skip string) []netip.Prefix { return mux.LocalPrefixes(skip) }

// ExitActive reports whether all traffic is being routed into the TUN
// for an exit node.
func (s *System) ExitActive() bool {
	return s.state().exit
}

// ExitIPv6 reports whether, with an exit node, IPv6 is routed into the
// TUN too. When it isn't, DNS answers leave IPv6 addresses out.
func (s *System) ExitIPv6() bool {
	return s.state().exitV6
}

// exitLeaksIPv6 reports whether an exit node is in use but IPv6 would
// leave directly: the OS could not route it into the TUN.
func (s *System) exitLeaksIPv6() bool {
	st := s.state()
	return st.exit && !st.exitV6
}

func overlapsAny(p netip.Prefix, list []netip.Prefix) bool {
	for _, l := range list {
		if p.Overlaps(l) {
			return true
		}
	}
	return false
}
