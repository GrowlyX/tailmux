package mux

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/netip"
	"slices"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

// Version is the running build, reported in /status.
var Version = "dev"

const mdnsDomain = "local"

// Mux joins every configured tailnet at once and routes each connection
// to the tailnet that owns its destination.
type Mux struct {
	demand *demandState

	cfg      *Config
	opts     Options
	tmu      sync.RWMutex // guards tailnets, byName, ctx
	tailnets []*Tailnet
	byName   map[string]*Tailnet
	ctx      context.Context // set by Start; tailnets added later start with it
	router   atomic.Pointer[Router]
	exitCfg  atomic.Pointer[ExitNodeConfig]
	policyMu sync.Mutex // one SetPolicy at a time

	exitConns exitConns

	localNets localNets

	// ConfigPath, if set, is where tailnet and settings changes made
	// through the API are saved.
	ConfigPath string
	// Restart, if set, restarts the daemon (to apply settings).
	Restart func()
	direct  net.Dialer

	cacheMu  sync.Mutex
	cache    map[string]cacheEntry
	localDNS atomic.Pointer[func() []netip.AddrPort]

	// TUNStatus, if set, adds TUN details to /status.
	TUNStatus func() any
	// UpdateStatus and TriggerUpdate, if set, report on and start an
	// update (/status and POST /update).
	UpdateStatus  func() any
	TriggerUpdate func() error
	// Repair, if set, re-applies OS routes/DNS (POST /repair).
	Repair func()

	listenMu  sync.Mutex
	listeners []func()
	verbose   bool
}

type cacheEntry struct {
	ips []netip.Addr
	exp time.Time
}

type Options struct {
	// ResolveAuthKey expands an opaque credential reference only in the
	// runtime copy, leaving the saved configuration untouched.
	ResolveAuthKey func(string) string
	Verbose        bool
	MemStore       bool
	// StartInTurn starts each tailnet once the one before has connected,
	// not all at once. A node needs the most memory while it takes in its
	// first netmaps, and iOS ends a VPN that uses too much. On Demand
	// starts its tailnets together either way.
	StartInTurn bool
}

func New(cfg *Config, o Options) *Mux {
	m := &Mux{cfg: cfg, opts: o, byName: map[string]*Tailnet{}, cache: map[string]cacheEntry{}, verbose: o.Verbose}
	m.direct.Timeout = 15 * time.Second
	opts := tailnetOpts{stateDir: cfg.StateDir, verbose: o.Verbose, memStore: o.MemStore, pins: cfg.pins()}
	for i, tc := range cfg.Tailnets {
		if o.ResolveAuthKey != nil {
			tc.AuthKey = o.ResolveAuthKey(tc.AuthKey)
		}
		t := newTailnet(tc, i, opts, m.rebuild)
		if e := cfg.ExitNode; e != nil && e.Tailnet == tc.Name {
			t.exitWant = e.Node
		}
		m.tailnets = append(m.tailnets, t)
		m.byName[tc.Name] = t
	}
	if o.StartInTurn {
		// Before anyone can switch them: Start takes a while.
		disabled := m.loadDisabled()
		for _, t := range m.tailnets {
			t.disabled.Store(disabled[t.cfg.State])
			t.queued.Store(true)
		}
	}
	if cfg.ExitNode != nil {
		e := *cfg.ExitNode
		m.exitCfg.Store(&e)
	}
	m.rebuild()
	return m
}

// Start brings up every tailnet concurrently. Tailnets that need an
// interactive login print a URL and keep going in the background.
func (m *Mux) Start(ctx context.Context) error {
	m.tmu.Lock()
	m.ctx = ctx
	m.tmu.Unlock()
	if d := m.demand; d != nil {
		d.Lock()
		defer d.Unlock()
		go m.sampleTraffic(ctx)
		return m.applyDemand()
	}
	list := m.list()
	if m.opts.StartInTurn {
		go m.sampleTraffic(ctx)
		return m.startInTurn(ctx, list)
	}
	var wg sync.WaitGroup
	errs := make([]error, len(list))
	for i, t := range list {
		wg.Add(1)
		go func() {
			defer wg.Done()
			errs[i] = t.start(ctx)
		}()
	}
	wg.Wait()
	disabled := m.loadDisabled()
	for _, t := range list {
		if disabled[t.cfg.State] && t.lc != nil {
			if err := t.setEnabled(ctx, false); err != nil {
				errs = append(errs, err)
			}
		}
	}
	go m.sampleTraffic(ctx)
	return errors.Join(errs...)
}

// startInTurn is Start for Options.StartInTurn. A tailnet that doesn't
// connect holds up the ones after it for startWait at most.
func (m *Mux) startInTurn(ctx context.Context, list []*Tailnet) error {
	var errs []error
	for i, t := range list {
		if ctx.Err() != nil {
			break
		}
		if m.get(t.cfg.Name) != t {
			continue // removed or replaced while the ones before it started
		}
		t.queued.Store(false)
		err := t.start(ctx)
		if errors.Is(err, net.ErrClosed) && m.get(t.cfg.Name) != t {
			continue // removed or replaced just now
		}
		errs = append(errs, err)
		if !t.Enabled() { // as saved, or as switched since
			errs = append(errs, t.setEnabled(ctx, false))
		} else if err == nil && i < len(list)-1 {
			t.settle(ctx)
		}
	}
	return errors.Join(errs...)
}

func (m *Mux) Close() error {
	var errs []error
	for _, t := range m.list() {
		errs = append(errs, t.close())
	}
	return errors.Join(errs...)
}

func (m *Mux) rebuild() {
	list := m.list()
	snaps := make([]Snapshot, 0, len(list))
	for _, t := range list {
		snaps = append(snaps, t.Snapshot())
	}
	m.router.Store(NewRouter(snaps, m.cfg.pins()))
	m.cacheMu.Lock()
	clear(m.cache)
	m.cacheMu.Unlock()
	m.listenMu.Lock()
	ls := slices.Clone(m.listeners)
	m.listenMu.Unlock()
	for _, f := range ls {
		f()
	}
}

// OnChange registers f to run whenever the routing table changes.
func (m *Mux) OnChange(f func()) {
	m.listenMu.Lock()
	m.listeners = append(m.listeners, f)
	m.listenMu.Unlock()
}

func (m *Mux) Router() *Router { return m.router.Load() }

func (m *Mux) Tailnets() []*Tailnet { return m.list() }

func (m *Mux) Tailnet(name string) *Tailnet { return m.get(name) }

func (m *Mux) list() []*Tailnet {
	m.tmu.RLock()
	defer m.tmu.RUnlock()
	return slices.Clone(m.tailnets)
}

func (m *Mux) get(name string) *Tailnet {
	m.tmu.RLock()
	defer m.tmu.RUnlock()
	return m.byName[name]
}

// Target is where a destination ended up: a tailnet (with the decision
// that picked it) or the direct network.
type Target struct {
	Host     string       `json:"host"`
	Tailnet  string       `json:"tailnet,omitempty"` // empty means direct
	Decision Decision     `json:"decision"`
	IPs      []netip.Addr `json:"ips,omitempty"`
}

func (t Target) String() string {
	via := "direct"
	if t.Tailnet != "" {
		via = t.Tailnet
		if t.Decision.Kind != "" {
			via += "/" + string(t.Decision.Kind)
		}
	}
	return fmt.Sprintf("%s -> %v via %s", t.Host, t.IPs, via)
}

// Resolve decides which tailnet carries host and what addresses to dial.
func (m *Mux) Resolve(ctx context.Context, host string) (Target, error) {
	r := m.Router()
	tgt := Target{Host: host}
	d := r.RouteName(host)
	if d.OK() {
		tgt.Tailnet, tgt.Decision = d.Tailnet, d
		for _, s := range d.IPs {
			if ip, err := netip.ParseAddr(s); err == nil {
				tgt.IPs = append(tgt.IPs, ip)
			}
		}
		if ip, err := netip.ParseAddr(normName(host)); err == nil {
			tgt.IPs = []netip.Addr{ip}
		}
		if len(tgt.IPs) == 0 && d.Query != "" {
			tn := m.get(d.Tailnet)
			if tn == nil {
				return tgt, fmt.Errorf("tailnet %s was removed", d.Tailnet)
			}
			ips, err := m.resolveIn(ctx, tn, d.Query)
			if err != nil {
				return tgt, err
			}
			tgt.IPs = ips
			// A split-DNS name can resolve somewhere its tailnet can't
			// reach (a public IP): then it isn't really in the tailnet.
			if !slices.ContainsFunc(ips, tn.owns) {
				tgt.Tailnet = ""
				tgt.Decision.Kind += "-offnet"
			}
		}
		sortV4First(tgt.IPs)
		return tgt, nil
	}
	if ip, err := netip.ParseAddr(normName(host)); err == nil {
		tgt.IPs = []netip.Addr{ip}
		return tgt, nil
	}

	// Nobody claims the name. Resolve it normally (through the exit node,
	// if there is one); the answer may still land inside some tailnet's
	// subnet (internal names in public DNS).
	ips, err := m.lookupUnclaimed(ctx, host)
	if err != nil {
		return tgt, err
	}
	sortV4First(ips)
	for _, ip := range ips {
		if d := r.RouteIP(ip); d.OK() {
			tgt.Tailnet, tgt.Decision = d.Tailnet, d
			tgt.IPs = []netip.Addr{ip}
			return tgt, nil
		}
	}
	tgt.IPs = ips
	return tgt, nil
}

func (m *Mux) resolveIn(ctx context.Context, t *Tailnet, name string) ([]netip.Addr, error) {
	key := t.cfg.Name + "|" + name
	if ips, ok := m.cached(key); ok {
		return ips, nil
	}
	ips, err := t.Resolve(ctx, name)
	if err != nil {
		return nil, err
	}
	m.store(key, ips)
	return ips, nil
}

// lookupUnclaimed resolves a name no tailnet claims: with the exit
// node's resolver when one is set, so lookups don't leak to the local
// network and answers fit where traffic comes out, else, like the
// official client, a tailnet's that overrides local DNS, else the
// system's.
func (m *Mux) lookupUnclaimed(ctx context.Context, host string) ([]netip.Addr, error) {
	if localName(host) {
		return m.lookupSystem(ctx, host)
	}
	t, err := m.UnclaimedTailnet()
	if err != nil {
		return nil, err
	}
	if t == nil {
		return m.lookupSystem(ctx, host)
	}
	return m.resolveIn(ctx, t, host)
}

// UnclaimedTailnet is the tailnet whose resolver answers names no tailnet
// claims; nil for the system's.
func (m *Mux) UnclaimedTailnet() (*Tailnet, error) {
	if m.ExitNode() != nil {
		return m.exitTailnet()
	}
	return m.overrideDNSTailnet(), nil
}

// overrideDNSTailnet is the first tailnet that overrides local DNS.
func (m *Mux) overrideDNSTailnet() *Tailnet {
	for _, t := range m.list() {
		if s := t.Snapshot(); s.active() && s.OverrideDNS {
			return t
		}
	}
	return nil
}

// TakesAllDNS reports whether the OS should send every name here.
func (m *Mux) TakesAllDNS() bool {
	return m.ExitNode() != nil || m.overrideDNSTailnet() != nil
}

// SetLocalDNS names the local network's nameservers, for local names
// while the OS would send them back here; nil hands them to the OS again.
func (m *Mux) SetLocalDNS(servers func() []netip.AddrPort) { m.localDNS.Store(&servers) }

// LocalDNS lists the local network's nameservers; ok is false when the OS
// can answer local names itself.
func (m *Mux) LocalDNS() (servers []netip.AddrPort, ok bool) {
	f := m.localDNS.Load()
	if f == nil || *f == nil {
		return nil, false
	}
	return (*f)(), true
}

// IsLocalName reports whether host belongs to the local network, so never
// goes to a tailnet's resolver.
func IsLocalName(host string) bool { return localName(host) }

// ErrNoLocalDNS means the local network's nameservers are unknown while
// the OS would send local names back here.
var ErrNoLocalDNS = errors.New("no local nameservers")

func (m *Mux) lookupSystem(ctx context.Context, host string) ([]netip.Addr, error) {
	key := "|" + host
	if ips, ok := m.cached(key); ok {
		return ips, nil
	}
	ips, err := m.systemLookup(ctx, host)
	if err != nil {
		return nil, err
	}
	for i := range ips {
		ips[i] = ips[i].Unmap()
	}
	m.store(key, ips)
	return ips, nil
}

// systemLookup skips the OS for local DNS while it would loop; mDNS names
// never come back to tailmux, and only the OS speaks mDNS.
func (m *Mux) systemLookup(ctx context.Context, host string) ([]netip.Addr, error) {
	if hasSuffixDomain(normName(host), mdnsDomain) {
		return net.DefaultResolver.LookupNetIP(ctx, "ip", host)
	}
	servers, ok := m.LocalDNS()
	switch {
	case !ok:
		return net.DefaultResolver.LookupNetIP(ctx, "ip", host)
	case len(servers) == 0:
		return nil, ErrNoLocalDNS
	}
	return lookupVia(ctx, host, servers, DialDirect)
}

// DialFunc dials a nameserver.
type DialFunc func(ctx context.Context, network string, ap netip.AddrPort) (net.Conn, error)

// DialDirect dials a nameserver over the host's network.
func DialDirect(ctx context.Context, network string, ap netip.AddrPort) (net.Conn, error) {
	var d net.Dialer
	return d.DialContext(ctx, network, ap.String())
}

// nameserverWait is how long lookupVia waits for an answer before it
// asks the next nameserver, so a lost UDP packet costs this and not the
// whole lookup.
const nameserverWait = time.Second

// lookupBudget limits a lookup when the caller gives no deadline.
const lookupBudget = 5 * time.Second

type lookupAnswer struct {
	server int
	ips    []netip.Addr
	err    error
}

// lookupVia asks the nameservers in turn, one more each nameserverWait,
// and keeps the earlier questions open. The first addresses to come back
// win. A nameserver that fails without a timeout is not asked again.
func lookupVia(ctx context.Context, name string, servers []netip.AddrPort, dial DialFunc) ([]netip.Addr, error) {
	if _, ok := ctx.Deadline(); !ok {
		var cancelBudget context.CancelFunc
		ctx, cancelBudget = context.WithTimeout(ctx, lookupBudget)
		defer cancelBudget()
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()

	answers := make(chan lookupAnswer)
	failed := make([]bool, len(servers))
	next := 0
	askNext := func() bool {
		for range servers {
			i := next
			next = (next + 1) % len(servers)
			if failed[i] {
				continue
			}
			go func() {
				ips, err := lookupOne(ctx, name, servers[i], dial)
				select {
				case answers <- lookupAnswer{server: i, ips: ips, err: err}:
				case <-ctx.Done():
				}
			}()
			return true
		}
		return false
	}

	var lastErr error
	if !askNext() {
		return nil, lastErr
	}
	tick := time.NewTicker(nameserverWait)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return nil, fmt.Errorf("lookup %s: %w", name, ctx.Err())
		case <-tick.C:
			askNext()
		case a := <-answers:
			if a.err == nil && len(a.ips) > 0 {
				return a.ips, nil
			}
			lastErr = a.err
			if isTimeout(a.err) {
				continue
			}
			failed[a.server] = true
			if !askNext() {
				return nil, lastErr
			}
		}
	}
}

func lookupOne(ctx context.Context, name string, ap netip.AddrPort, dial DialFunc) ([]netip.Addr, error) {
	r := &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
		return dial(ctx, network, ap)
	}}
	ips, err := r.LookupNetIP(ctx, "ip", name)
	for i := range ips {
		ips[i] = ips[i].Unmap()
	}
	return ips, err
}

func isTimeout(err error) bool {
	var de *net.DNSError
	return errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &de) && de.IsTimeout)
}

func (m *Mux) cached(key string) ([]netip.Addr, bool) {
	m.cacheMu.Lock()
	defer m.cacheMu.Unlock()
	e, ok := m.cache[key]
	if !ok || time.Now().After(e.exp) {
		return nil, false
	}
	return e.ips, true
}

func (m *Mux) store(key string, ips []netip.Addr) {
	m.cacheMu.Lock()
	defer m.cacheMu.Unlock()
	m.cache[key] = cacheEntry{ips: ips, exp: time.Now().Add(30 * time.Second)}
}

func sortV4First(ips []netip.Addr) {
	slices.SortStableFunc(ips, func(a, b netip.Addr) int {
		switch {
		case a.Is4() && !b.Is4():
			return -1
		case !a.Is4() && b.Is4():
			return 1
		}
		return 0
	})
}

var ErrDirectDisabled = errors.New("destination is not in any tailnet and direct dialing is disabled")

// Dial connects to addr ("host:port") through whichever tailnet owns it,
// or directly if none does and the config allows it.
func (m *Mux) Dial(ctx context.Context, network, addr string) (net.Conn, Target, error) {
	return m.dial(ctx, network, addr, *m.cfg.Direct)
}

var ErrNotInTailnet = errors.New("destination is not in any tailnet")

// DialTailnet is Dial without the direct fallback (the exit node still
// applies). The TUN device uses it: its traffic was routed here by the
// OS, so dialing it "directly" would loop straight back into the TUN.
func (m *Mux) DialTailnet(ctx context.Context, network, addr string) (net.Conn, Target, error) {
	return m.dial(ctx, network, addr, false)
}

func (m *Mux) dial(ctx context.Context, network, addr string, allowDirect bool) (net.Conn, Target, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, Target{}, err
	}
	if _, err := strconv.ParseUint(port, 10, 16); err != nil {
		return nil, Target{}, fmt.Errorf("bad port %q", port)
	}
	tgt, err := m.Resolve(ctx, host)
	if err != nil {
		return nil, tgt, err
	}
	dial := m.direct.DialContext
	remote := slices.DeleteFunc(slices.Clone(tgt.IPs), m.isLocal)
	var via *ExitNodeConfig
	if tgt.Tailnet != "" {
		tn := m.get(tgt.Tailnet)
		if tn == nil {
			return nil, tgt, fmt.Errorf("tailnet %s was removed", tgt.Tailnet)
		}
		dial = tn.Dial
	} else if e := m.ExitNode(); e != nil && len(remote) > 0 {
		tn, err := m.exitTailnet()
		if err != nil {
			return nil, tgt, err
		}
		dial, via = tn.Dial, e
		tgt.IPs = remote
		tgt.Tailnet = e.Tailnet
		tgt.Decision = Decision{Tailnet: e.Tailnet, Kind: KindExit, Peer: e.Node}
	} else if !allowDirect {
		if !*m.cfg.Direct {
			return nil, tgt, ErrDirectDisabled
		}
		return nil, tgt, ErrNotInTailnet
	}
	var lastErr error
	for _, ip := range tgt.IPs {
		c, err := dial(ctx, network, net.JoinHostPort(ip.String(), port))
		if err == nil && via != nil {
			c, err = m.trackExit(c, via)
		}
		if err == nil {
			return c, tgt, nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("%s: no addresses", host)
	}
	return nil, tgt, lastErr
}

// Ping sends an ICMP echo to host through the tailnet that owns it, or
// through the exit node for anything else, and waits for the answer.
func (m *Mux) Ping(ctx context.Context, host string) error {
	tgt, err := m.Resolve(ctx, host)
	if err != nil {
		return err
	}
	if len(tgt.IPs) == 0 {
		return fmt.Errorf("%s: no addresses", host)
	}
	ip := tgt.IPs[0]
	var t *Tailnet
	switch {
	case tgt.Tailnet != "":
		t = m.get(tgt.Tailnet)
	case m.ExitNode() != nil && !m.isLocal(ip):
		if t, err = m.exitTailnet(); err != nil {
			return err
		}
	}
	if t == nil || !t.Enabled() {
		return ErrNotInTailnet
	}
	return t.Ping(ctx, ip)
}

// LogDial logs a connection the way every frontend does.
func (m *Mux) LogDial(kind string, tgt Target, err error) {
	if err == nil && (tgt.Tailnet == "" || tgt.Decision.Kind == KindExit) && !m.verbose {
		return
	}
	if err != nil {
		log.Printf("%s %s: %v", kind, tgt, err)
		return
	}
	log.Printf("%s %s", kind, tgt)
}
