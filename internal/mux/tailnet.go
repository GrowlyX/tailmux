package mux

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

	"golang.org/x/net/dns/dnsmessage"
	"tailscale.com/client/local"
	"tailscale.com/ipn"
	"tailscale.com/ipn/store/mem"
	"tailscale.com/net/tsaddr"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
	"tailscale.com/types/logger"
)

// Tailnet is one userspace Tailscale node joined to one tailnet. Many of
// them live in one process, which is what the official client can't do.
type Tailnet struct {
	cfg          TailnetConfig
	priority     int
	acceptRoutes bool
	srv          *tsnet.Server
	lc           *local.Client
	onChange     func()
	traffic      traffic
	disabled     atomic.Bool
	paused       atomic.Pointer[string] // why Mux.PauseOne shut it down; nil when it didn't

	startMu   sync.Mutex  // serializes initialization and cleanup
	started   bool        // tsnet cleans up its own failed Start
	up        atomic.Bool // start finished; before that srv.Dial would start the node itself
	closed    bool        // it must not start any more: another node may have its login
	stopWatch context.CancelFunc
	refreshMu sync.Mutex // serializes refresh so stale snapshots cannot overwrite newer state

	// The devices are read again only when they may have changed: see
	// refreshLocked.
	watching   atomic.Bool // the IPN bus is connected
	peersStale atomic.Bool // it said something since the devices were read
	peersRead  time.Time   // when they were read; guarded by refreshMu
	peerReads  int         // how often, for tests; guarded by refreshMu

	mu      sync.Mutex
	snap    Snapshot
	state   string
	authURL string
	selfIPs []netip.Addr
	err     string
	// stopErr is why the backend last stopped itself (an IPN ErrMessage,
	// such as a tailnet that requires logging), explained for people.
	// Cleared when the tailnet comes back up or is switched.
	stopErr string
	// lastErr is the last IPN ErrMessage seen, stopping or not, so
	// repeats aren't logged again.
	lastErr string
	// split-DNS domain -> resolver addresses, for names we resolve
	// ourselves; globalResolvers holds the OverrideDNS nameservers
	splitRes map[string][]netip.AddrPort
	// extraRecs holds the control server's ExtraRecords (name -> addresses),
	// which MagicDNS answers before forwarding to any nameserver.
	extraRecs map[string][]netip.Addr

	lock *LockStatus // nil until known, or when Tailnet Lock is off

	exitWant string               // exit node to use, as configured; "" for none
	exitID   tailcfg.StableNodeID // exit node the node is set to use
	exitErr  string               // why exitWant isn't in use

	serveMu   sync.Mutex // serializes serve config writes
	serveHost string     // MagicDNS name the configured serves were applied for
	serveErr  string     // why the configured serves aren't applied
}

type tailnetOpts struct {
	pins     Pins
	stateDir string
	verbose  bool
	memStore bool // tests: keep node state in memory
}

func newTailnet(cfg TailnetConfig, priority int, o tailnetOpts, onChange func()) *Tailnet {
	if cfg.State == "" {
		cfg.State = cfg.Name
	}
	t := &Tailnet{cfg: cfg, priority: priority, onChange: onChange, acceptRoutes: !cfg.PeerOnly}
	// tsnet needs the advertised route to dial a pinned IP or subnet.
	// PeerOnly still keeps the full advertisement out of the router snapshot.
	for _, name := range o.pins.Prefixes {
		if name == cfg.Name {
			t.acceptRoutes = true
			break
		}
	}
	t.snap = Snapshot{Name: cfg.Name, Priority: priority}
	t.srv = &tsnet.Server{
		Dir:        filepath.Join(o.stateDir, cfg.State),
		Hostname:   cfg.Hostname,
		AuthKey:    cfg.AuthKey,
		ControlURL: cfg.ControlURL,
		Ephemeral:  cfg.Ephemeral,
		UserLogf:   t.logf,
		Logf:       logger.Discard,
	}
	if o.verbose {
		t.srv.Logf = t.logf
	}
	if o.memStore {
		t.srv.Store = new(mem.Store)
	}
	// With shields up nothing may come in, so don't hand connections to
	// local services at all. That also covers the moment between Start
	// and start's EditPrefs, before shields-up is in force.
	if !cfg.ShieldsUp {
		t.srv.RegisterFallbackTCPHandler(t.forwardInbound)
	}
	return t
}

func (t *Tailnet) logf(format string, args ...any) {
	log.Printf("["+t.cfg.Name+"] "+format, args...)
}

func (t *Tailnet) start(ctx context.Context) error {
	t.startMu.Lock()
	defer t.startMu.Unlock()
	if t.closed {
		return fmt.Errorf("%s: %w", t.cfg.Name, net.ErrClosed)
	}
	if t.up.Load() {
		return nil
	}
	if err := t.srv.Start(); err != nil {
		return fmt.Errorf("%s: %w", t.cfg.Name, err)
	}
	t.started = true
	if t.cfg.ShieldsUp {
		if err := blockPeerAPI(t.srv); err != nil {
			return fmt.Errorf("%s: %w", t.cfg.Name, err)
		}
	}
	lc, err := t.srv.LocalClient()
	if err != nil {
		return err
	}
	t.lc = lc
	// tsnet starts with default preferences. Reapply the route and
	// inbound policies on every start.
	prefs := &ipn.MaskedPrefs{
		Prefs:       ipn.Prefs{RouteAll: t.acceptRoutes},
		RouteAllSet: true,
	}
	if t.cfg.ShieldsUp {
		prefs.ShieldsUp = true
		prefs.ShieldsUpSet = true
	}
	if _, err := lc.EditPrefs(ctx, prefs); err != nil {
		return fmt.Errorf("%s: set prefs: %w", t.cfg.Name, err)
	}
	t.up.Store(true)
	ctx, t.stopWatch = context.WithCancel(ctx)
	go t.watch(ctx)
	return nil
}

// peersEvery is how often refresh reads the devices when the IPN bus has
// been quiet, in case a change to them ever comes without a message.
const peersEvery = 30 * time.Second

// startWait is how long a tailnet may take to connect before the next one
// starts anyway (Options.Room), and settleWait how long the next
// one waits after that, for the netmaps that follow the first.
const (
	startWait  = 5 * time.Second
	settleWait = 500 * time.Millisecond
)

// settle waits until the node has connected and taken in its first
// netmaps. It doesn't wait for a node that waits for someone (a login, an
// approval, a Tailnet Lock signature) or is off, nor longer than startWait.
func (t *Tailnet) settle(ctx context.Context) {
	ctx, cancel := context.WithTimeout(ctx, startWait)
	defer cancel()
	tick := time.NewTicker(50 * time.Millisecond)
	defer tick.Stop()
	for !t.Snapshot().Running {
		t.mu.Lock()
		waits := t.authURL != "" || t.state == ipn.NeedsMachineAuth.String() || t.stopErr != "" || t.lock.needsSignature()
		t.mu.Unlock()
		if waits || !t.Enabled() {
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
	}
	select {
	case <-ctx.Done():
	case <-time.After(settleWait):
	}
}

// client is the node's local API, or nil if the node hasn't started. It
// waits for a start in progress.
func (t *Tailnet) client() *local.Client {
	t.startMu.Lock()
	defer t.startMu.Unlock()
	return t.lc
}

// watch refreshes the snapshot whenever the IPN bus says something
// changed, and every few seconds regardless.
func (t *Tailnet) watch(ctx context.Context) {
	kick := make(chan struct{}, 1)
	go func() {
		for ctx.Err() == nil {
			w, err := t.lc.WatchIPNBus(ctx, ipn.NotifyInitialState)
			if err != nil {
				time.Sleep(time.Second)
				continue
			}
			// The backend state as of the latest Notify. The bus sends every
			// transition, starting with the current state.
			var state ipn.State
			for {
				n, err := w.Next()
				if err != nil {
					t.watching.Store(false)
					break
				}
				// Whatever it says, the devices may have changed. Before
				// watching, so that a refresh in between reads them.
				t.peersStale.Store(true)
				t.watching.Store(true)
				if n.BrowseToURL != nil && *n.BrowseToURL != "" {
					t.logf("login required: %s", *n.BrowseToURL)
				}
				if n.State != nil {
					state = *n.State
				}
				//nolint:staticcheck // Its replacement only reports files that have arrived.
				if len(n.IncomingFiles) > 0 {
					t.traffic.touch() // said every second while one comes in
				}
				if n.State != nil && *n.State == ipn.Running {
					// Came back up. The bus reports every transition,
					// which a poll of the status can miss.
					t.mu.Lock()
					t.stopErr, t.lastErr = "", ""
					t.mu.Unlock()
				}
				if n.ErrMessage != nil && *n.ErrMessage != "" {
					// The backend repeats it on every netmap.
					msg := explainErrMessage(*n.ErrMessage)
					t.mu.Lock()
					stops := errStopsTailnet(&n, state)
					fresh := msg != t.lastErr
					t.lastErr = msg
					if stops {
						t.stopErr = msg
					}
					t.mu.Unlock()
					switch {
					case !fresh:
					case stops:
						t.logf("stopped: %s", msg)
					default:
						t.logf("error: %s", msg)
					}
				}
				select {
				case kick <- struct{}{}:
				default:
				}
			}
			w.Close()
		}
	}()
	tick := time.NewTicker(5 * time.Second)
	defer tick.Stop()
	for {
		t.update(ctx, false)
		select {
		case <-ctx.Done():
			return
		case <-kick:
			time.Sleep(100 * time.Millisecond) // coalesce bursts
		case <-tick.C:
		}
	}
}

// refresh reads the node's state again, devices included.
func (t *Tailnet) refresh(ctx context.Context) { t.update(ctx, true) }

// update is refresh that, without readPeers, reads the devices only if
// they may have changed.
func (t *Tailnet) update(ctx context.Context, readPeers bool) {
	t.refreshMu.Lock()
	changed := t.refreshLocked(ctx, readPeers)
	t.refreshMu.Unlock()
	if changed && t.onChange != nil {
		t.onChange()
	}
}

// peersGate lets one tailnet at a time read its devices. While a node
// answers, it holds every device's status three times: as structs, as JSON
// and as indented JSON, about 5 MB for 1000 devices. Tailnets connect
// together, so without the gate their reads coincided, and that sum was
// the most memory the process ever used.
var peersGate sync.Mutex

// refreshLocked reads the node's state. The devices are most of it: for a
// large tailnet the node writes megabytes of JSON to list them. So unless
// readPeers asks, it keeps the devices it has while the IPN bus is
// connected and quiet, the backend state is the one it knew, and they were
// read less than peersEvery ago. The bus sends a message for every netmap,
// for each device that joins, leaves or changes, and when one goes online
// or offline.
func (t *Tailnet) refreshLocked(ctx context.Context, readPeers bool) bool {
	// Cleared before reading: a message that comes meanwhile counts for
	// the next refresh.
	stale := t.peersStale.Swap(false)
	age := time.Since(t.peersRead)
	readPeers = readPeers || stale || !t.watching.Load() || age < 0 || age >= peersEvery
	if readPeers {
		peersGate.Lock() // before the timeout starts: waiting isn't the node being slow
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	t.mu.Lock()
	known, state := t.snap.Peers, t.state
	t.mu.Unlock()
	var peers []Peer
	read := func() (*nodeStatus, error) {
		peers = make([]Peer, 0, len(known))
		return t.status(ctx, func(ps *peerStatus) { peers = append(peers, t.peer(ps)) })
	}
	var st *nodeStatus
	var err error
	if readPeers {
		st, err = read()
		peersGate.Unlock()
	} else if st, err = t.status(ctx, nil); err == nil && st.BackendState != state {
		// The state changed and the bus hasn't said so yet.
		readPeers = true
		peersGate.Lock()
		st, err = read()
		peersGate.Unlock()
	}
	if err != nil {
		if readPeers {
			t.peersStale.Store(true)
		}
		t.mu.Lock()
		t.err = err.Error()
		t.mu.Unlock()
		return false
	}
	if readPeers {
		// The wall clock: the other one stops while the machine sleeps.
		t.peersRead = time.Now().Round(0)
		t.peerReads++
		slices.SortFunc(peers, func(a, b Peer) int { return strings.Compare(a.FQDN, b.FQDN) })
	} else {
		peers = known // shared with the router: not to be changed
	}
	noteNoLogsFromControl()
	snap := Snapshot{PeerOnly: t.cfg.PeerOnly, Name: t.cfg.Name, Priority: t.priority, Running: st.BackendState == ipn.Running.String() && t.Enabled()}
	// With Tailnet Lock on, a device nobody has signed yet is logged in
	// and "Running", but every other device drops its traffic. Don't claim
	// anything for it until it's signed.
	var lock *LockStatus
	if st.BackendState == ipn.Running.String() {
		var err error
		if lock, err = t.lockStatus(ctx); err != nil {
			// Keep what we knew: a slow read mustn't hand an unsigned
			// device its routes back.
			t.mu.Lock()
			lock = t.lock
			t.mu.Unlock()
		}
		if lock.needsSignature() {
			snap.Running = false
		}
	}
	// Starting after having been Running is a reconnect (sleep, network
	// change), not a logout: keep claiming.
	t.mu.Lock()
	wasActive := t.snap.Running || t.snap.Reconnecting
	t.mu.Unlock()
	snap.Reconnecting = !snap.Running && t.Enabled() && wasActive && (st.BackendState == ipn.Starting.String() || st.BackendState == ipn.NoState.String())
	if st.CurrentTailnet != nil {
		snap.Suffix = strings.Trim(st.CurrentTailnet.MagicDNSSuffix, ".")
	}
	if len(peers) > 0 {
		snap.Peers = peers
	}
	splitRes := map[string][]netip.AddrPort{}
	extraRecs := map[string][]netip.Addr{}
	dnsOK := t.cfg.PeerOnly
	if snap.Running && !t.cfg.PeerOnly {
		if dc, err := t.lc.DNSConfig(ctx); err == nil && dc != nil {
			dnsOK = true
			snap.OverrideDNS = len(dc.Resolvers) > 0 && !t.cfg.NoDNSOverride
			for _, r := range dc.Resolvers {
				if ap, ok := r.IPPort(); ok {
					splitRes[globalResolvers] = append(splitRes[globalResolvers], ap)
				}
			}
			for _, rec := range dc.ExtraRecords {
				if rec.Type != "" && rec.Type != "A" && rec.Type != "AAAA" {
					continue
				}
				if ip, err := netip.ParseAddr(rec.Value); err == nil {
					n := normName(rec.Name)
					extraRecs[n] = append(extraRecs[n], ip)
				}
			}
			for dom, res := range dc.Routes {
				dom = normName(dom)
				if len(res) == 0 || !usefulSplitDomain(dom, snap.Suffix) {
					continue
				}
				snap.SplitDNS = append(snap.SplitDNS, dom)
				for _, r := range res {
					if ap, ok := r.IPPort(); ok {
						splitRes[dom] = append(splitRes[dom], ap)
					}
				}
			}
		}
	}

	slices.Sort(snap.SplitDNS)

	t.mu.Lock()
	if snap.Running && !dnsOK || snap.Reconnecting {
		// Neither a slow DNS-config fetch nor a reconnect should drop
		// split-DNS routing; keep the last known config until the next refresh.
		snap.SplitDNS, splitRes, extraRecs = t.snap.SplitDNS, t.splitRes, t.extraRecs
		snap.OverrideDNS = t.snap.OverrideDNS
	}
	if snap.Reconnecting && len(snap.Peers) == 0 {
		// A new node (SetPolicy) has no netmap yet.
		snap.Peers, snap.Suffix = t.snap.Peers, t.snap.Suffix
	}
	changed := !snapEqual(t.snap, snap)
	t.snap = snap
	t.state = st.BackendState
	t.authURL = st.AuthURL
	t.selfIPs = st.TailscaleIPs
	t.splitRes = splitRes
	t.extraRecs = extraRecs
	t.err = ""
	if lock.needsSignature() && !t.lock.needsSignature() {
		t.logf("Tailnet Lock: this device needs a signature; on a signing device run: %s", lock.SignCommand)
	}
	t.lock = lock
	if st.ExitNodeStatus != nil {
		t.exitID = st.ExitNodeStatus.ID
	} else {
		t.exitID = ""
	}
	t.mu.Unlock()
	if t.syncExitNode(ctx, snap) {
		changed = true
	}
	if snap.Running && st.Self != nil {
		t.syncServe(ctx, strings.TrimSuffix(st.Self.DNSName, "."))
	}
	return changed
}

// peer is one device of the status as the router sees it.
func (t *Tailnet) peer(ps *peerStatus) Peer {
	p := Peer{
		FQDN:   strings.TrimSuffix(ps.DNSName, "."),
		IPs:    ps.TailscaleIPs,
		Online: ps.Online,
		ID:     ps.ID,
		Exit:   ps.ExitNodeOption,
		OS:     ps.OS,
	}
	p.Name, _, _ = strings.Cut(p.FQDN, ".")
	if p.Name == "" {
		p.Name = strings.ToLower(ps.HostName)
	}
	// Mullvad's nodes don't report presence, and there are hundreds.
	if !p.Online && !p.IsMullvad() {
		p.LastSeen = ps.LastSeen
	}
	if l := ps.Location; l != nil {
		p.Location = Location{Country: l.Country, CountryCode: l.CountryCode, City: l.City, CityCode: l.CityCode, Priority: l.Priority}
	}
	if !t.cfg.PeerOnly {
		for _, r := range ps.PrimaryRoutes {
			if r.Bits() > 0 { // skip exit-node default routes
				p.Routes = append(p.Routes, r)
			}
		}
	}
	return p
}

// syncExitNode points the node's exit node preference at exitWant (or
// clears it), and reports whether that changed anything.
func (t *Tailnet) syncExitNode(ctx context.Context, snap Snapshot) bool {
	t.mu.Lock()
	want, cur := t.exitWant, t.exitID
	t.mu.Unlock()
	var id tailcfg.StableNodeID
	var why string
	if want != "" {
		switch p := findPeer(snap.Peers, want); {
		case p == nil && !snap.Running:
			why = "tailnet " + t.cfg.Name + " is not running"
		case p == nil:
			why = fmt.Sprintf("no device %q in tailnet %s", want, t.cfg.Name)
		case !p.Exit:
			why = fmt.Sprintf("%s does not offer itself as an exit node", p.Name)
		default:
			// Not refused when it looks offline: Mullvad's nodes don't
			// report presence. The status shows it either way.
			id = tailcfg.StableNodeID(p.ID)
		}
	}
	t.mu.Lock()
	t.exitErr = why
	t.mu.Unlock()
	if id == cur || (id == "" && want != "" && !snap.Running) {
		// Nothing to do, or not running yet: keep what's there until we
		// know which node the name means.
		return false
	}
	if _, err := t.lc.EditPrefs(ctx, &ipn.MaskedPrefs{
		Prefs:         ipn.Prefs{ExitNodeID: id},
		ExitNodeIDSet: true,
		ExitNodeIPSet: true, // clears any exit node set by IP
	}); err != nil {
		t.mu.Lock()
		t.exitErr = "set exit node: " + err.Error()
		t.mu.Unlock()
		return false
	}
	t.mu.Lock()
	t.exitID = id
	t.mu.Unlock()
	if id != "" {
		t.logf("exit node: %s", want)
	} else {
		t.logf("exit node: none")
	}
	return true
}

// findPeer finds a device by stable ID, MagicDNS name, short name or
// Tailscale IP.
func findPeer(peers []Peer, spec string) *Peer {
	spec = normName(spec)
	for i := range peers {
		p := &peers[i]
		if strings.EqualFold(p.ID, spec) || strings.EqualFold(p.FQDN, spec) || strings.EqualFold(p.Name, spec) {
			return p
		}
		for _, ip := range p.IPs {
			if ip.String() == spec {
				return p
			}
		}
	}
	return nil
}

// setExitNode makes this tailnet use spec as its exit node ("" for none)
// and applies it right away.
func (t *Tailnet) setExitNode(ctx context.Context, spec string) {
	t.mu.Lock()
	t.exitWant = spec
	t.mu.Unlock()
	if t.client() != nil {
		t.refresh(ctx)
	}
}

// exitReady reports whether traffic sent to this tailnet's Dial with a
// non-tailnet destination leaves through the configured exit node.
func (t *Tailnet) exitReady() (bool, string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.exitWant == "" {
		return false, "no exit node"
	}
	if !t.snap.Running || !t.Enabled() {
		return false, "tailnet " + t.cfg.Name + " is not running"
	}
	if t.exitErr != "" {
		return false, t.exitErr
	}
	if t.exitID == "" {
		return false, "exit node not set yet"
	}
	return true, ""
}

// snapEqual and peerEqual compare every field: TestSnapEqual fails for one
// they miss.
func snapEqual(a, b Snapshot) bool {
	return a.PeerOnly == b.PeerOnly && a.Name == b.Name && a.Priority == b.Priority && a.Suffix == b.Suffix &&
		a.Running == b.Running && a.OverrideDNS == b.OverrideDNS && a.Reconnecting == b.Reconnecting &&
		slices.Equal(a.SplitDNS, b.SplitDNS) && slices.EqualFunc(a.Peers, b.Peers, peerEqual)
}

func peerEqual(a, b Peer) bool {
	return a.Name == b.Name && a.FQDN == b.FQDN && a.Online == b.Online && a.ID == b.ID && a.Exit == b.Exit &&
		a.OS == b.OS && a.LastSeen.Equal(b.LastSeen) && a.Location == b.Location &&
		slices.Equal(a.IPs, b.IPs) && slices.Equal(a.Routes, b.Routes)
}

// errStopsTailnet reports whether an IPN ErrMessage in n comes with the
// backend stopping, so it explains why the tailnet is down. The backend
// also sends ErrMessages while it keeps running (some control errors, a
// watcher falling behind); those mustn't mark a running tailnet as failed.
func errStopsTailnet(n *ipn.Notify, state ipn.State) bool {
	if n.Prefs != nil && n.Prefs.Valid() && !n.Prefs.WantRunning() {
		return true // e.g. a tailnet that requires logging, in no-logs mode
	}
	return state != ipn.Running
}

func (t *Tailnet) Snapshot() Snapshot {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.snap
}

func (t *Tailnet) Dial(ctx context.Context, network, addr string) (net.Conn, error) {
	if err := t.pausedErr(); err != nil {
		return nil, err
	}
	if !t.Enabled() {
		return nil, fmt.Errorf("tailnet %s is disabled", t.cfg.Name)
	}
	if err := t.notUp(); err != nil {
		return nil, err
	}
	t.traffic.touch()
	c, err := t.srv.Dial(ctx, network, addr)
	if err != nil {
		return nil, err
	}
	t.traffic.conns.Add(1)
	return &countingConn{Conn: c, tr: &t.traffic}, nil
}

// Ping sends an ICMP echo through the tailnet (to a peer or anything
// behind a subnet router) and waits for the answer.
func (t *Tailnet) Ping(ctx context.Context, ip netip.Addr) error {
	if err := t.notUp(); err != nil {
		return err
	}
	t.traffic.touch()
	res, err := t.lc.Ping(ctx, ip, tailcfg.PingICMP)
	if err != nil {
		return err
	}
	if res.Err != "" {
		return errors.New(res.Err)
	}
	return nil
}

func (t *Tailnet) Enabled() bool { return !t.disabled.Load() }

// notUp is the error for using the node before start has finished. Names and
// pings can come before that: a tailnet's alias is routed to it whatever its
// state.
func (t *Tailnet) notUp() error {
	if err := t.pausedErr(); err != nil {
		return err
	}
	if t.up.Load() {
		return nil
	}
	return fmt.Errorf("tailnet %s is not running", t.cfg.Name)
}

func (t *Tailnet) setEnabled(ctx context.Context, on bool) error {
	t.disabled.Store(!on)
	t.mu.Lock()
	t.stopErr, t.lastErr = "", "" // if it stops again, the backend says why again
	t.mu.Unlock()
	if lc := t.client(); lc != nil {
		if _, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{
			Prefs:          ipn.Prefs{WantRunning: on},
			WantRunningSet: true,
		}); err != nil {
			return err
		}
		t.refresh(ctx)
	}
	if t.onChange != nil {
		t.onChange()
	}
	t.logf("%s", map[bool]string{true: "enabled", false: "disabled"}[on])
	return nil
}

// logout signs this device out of the tailnet, which forgets the login,
// and starts a new one: with the auth key if there is one, else through
// a fresh login URL in the status.
func (t *Tailnet) logout(ctx context.Context) error {
	if t.lc == nil {
		return fmt.Errorf("tailnet %s is not running", t.cfg.Name)
	}
	if err := t.lc.Logout(ctx); err != nil {
		return fmt.Errorf("%s: log out: %w", t.cfg.Name, err)
	}
	t.logf("logged out")
	// Logging out deletes the node's profile, prefs and all; without
	// them the next login would go to Tailscale even for a Headscale
	// tailnet. Start over with the ones tsnet and start set.
	prefs := ipn.NewPrefs()
	prefs.ControlURL = t.srv.ControlURL
	prefs.Hostname = t.cfg.Hostname
	prefs.WantRunning = t.Enabled()
	prefs.RouteAll = t.acceptRoutes
	prefs.ShieldsUp = t.cfg.ShieldsUp
	if err := t.lc.Start(ctx, ipn.Options{UpdatePrefs: prefs, AuthKey: t.cfg.AuthKey}); err != nil {
		return fmt.Errorf("%s: log in again: %w", t.cfg.Name, err)
	}
	if t.cfg.AuthKey == "" {
		if err := t.lc.StartLoginInteractive(ctx); err != nil {
			return fmt.Errorf("%s: log in again: %w", t.cfg.Name, err)
		}
	}
	t.refresh(ctx)
	if t.onChange != nil {
		t.onChange()
	}
	return nil
}

// Resolve looks name up the way this tailnet's own client would.
// Split-DNS names, and with local DNS overridden all other names, go
// straight to the tailnet's resolvers, dialed through this node: tsnet's
// built-in forwarder sends UDP over the host network, which can't reach
// a resolver that only exists inside the tailnet.
// Everything else (MagicDNS, ExtraRecords) uses the node's resolver.
func (t *Tailnet) Resolve(ctx context.Context, name string) ([]netip.Addr, error) {
	if err := t.pausedErr(); err != nil {
		return nil, err
	}
	if ips := t.extraRecord(name); len(ips) > 0 {
		return ips, nil
	}
	if res := t.Resolvers(name); len(res) > 0 {
		return t.resolveVia(ctx, name, res)
	}
	if err := t.notUp(); err != nil {
		return nil, err
	}
	var out []netip.Addr
	var firstErr error
	for _, qt := range []string{"A", "AAAA"} {
		b, _, err := t.lc.QueryDNS(ctx, name, qt)
		if err != nil {
			firstErr = cmpErr(firstErr, err)
			continue
		}
		ips, err := parseDNSAddrs(b)
		if err != nil {
			firstErr = cmpErr(firstErr, err)
			continue
		}
		out = append(out, ips...)
	}
	if len(out) == 0 {
		if firstErr == nil {
			firstErr = fmt.Errorf("%s: %w in tailnet %s", name, ErrNoSuchHost, t.cfg.Name)
		}
		return nil, firstErr
	}
	return out, nil
}

// extraRecord returns the control server's ExtraRecords for name, the way
// MagicDNS answers them ahead of split DNS and global nameservers: with
// "override local DNS" on (Headscale's default), Resolvers would
// otherwise send the name to the upstream nameservers, which return its
// public address instead of the tailnet one.
func (t *Tailnet) extraRecord(name string) []netip.Addr {
	t.mu.Lock()
	defer t.mu.Unlock()
	return slices.Clone(t.extraRecs[normName(name)])
}

// ownName reports whether name is under this tailnet's MagicDNS suffix;
// those always go to MagicDNS, whatever split routes cover a parent.
func (t *Tailnet) ownName(name string) bool {
	suf := t.Snapshot().Suffix
	return suf != "" && hasSuffixDomain(normName(name), suf)
}

// usefulSplitDomain filters a tailnet's DNS routes down to the ones that
// mean "this tailnet owns these names". Dropped: empty (MagicDNS-internal
// ExtraRecords), reverse zones, the MagicDNS suffix itself, and the
// "ts.net" route Tailscale adds for its public names, which every tailnet
// has and none owns. A parent of the suffix that isn't one of those, like
// "example.com" for "ts.example.com", is a real split domain: names under
// the suffix still go to MagicDNS (see ownName).
func usefulSplitDomain(dom, suffix string) bool {
	switch {
	case dom == "" || strings.HasSuffix(dom, ".arpa"):
		return false
	case suffix != "" && dom == suffix:
		return false
	case dom == "ts.net" || dom == "beta.tailscale.net":
		return false
	}
	return true
}

// globalResolvers keys the OverrideDNS nameservers in splitRes.
const globalResolvers = ""

// Resolvers are the nameservers Resolve sends name to; none when the
// node's own resolver answers, as it does names with an exit node set.
func (t *Tailnet) Resolvers(name string) []netip.AddrPort {
	if t.ownName(name) {
		return nil
	}
	name = normName(name)
	t.mu.Lock()
	defer t.mu.Unlock()
	best := globalResolvers
	for _, dom := range t.snap.SplitDNS {
		if hasSuffixDomain(name, dom) && len(dom) > len(best) {
			best = dom
		}
	}
	if best == globalResolvers && t.exitWant != "" {
		return nil
	}
	return t.splitRes[best]
}

func (t *Tailnet) resolveVia(ctx context.Context, name string, resolvers []netip.AddrPort) ([]netip.Addr, error) {
	ips, err := lookupVia(ctx, name, resolvers, t.DialResolver)
	if err != nil {
		return nil, fmt.Errorf("%s via %s split DNS: %w", name, t.cfg.Name, err)
	}
	return ips, nil
}

// DialResolver dials a nameserver, through this node if it's inside the
// tailnet.
func (t *Tailnet) DialResolver(ctx context.Context, network string, ap netip.AddrPort) (net.Conn, error) {
	if t.owns(ap.Addr()) {
		if err := t.notUp(); err != nil {
			return nil, err
		}
		return t.srv.Dial(ctx, network, ap.String())
	}
	return DialDirect(ctx, network, ap)
}

// queryDNSTypes are the record types the node's resolver takes, beyond
// addresses, as tailscale's local API names them.
var queryDNSTypes = map[dnsmessage.Type]string{
	dnsmessage.TypeCNAME: "CNAME",
	dnsmessage.TypeMX:    "MX",
	dnsmessage.TypeNS:    "NS",
	dnsmessage.TypePTR:   "PTR",
	dnsmessage.TypeSOA:   "SOA",
	dnsmessage.TypeSRV:   "SRV",
	dnsmessage.TypeTXT:   "TXT",
}

// ErrUnsupportedQuery means the node's resolver can't look up a record
// type.
var ErrUnsupportedQuery = errors.New("record type not supported")

// QueryDNS asks the node's own resolver, returning its raw answer.
func (t *Tailnet) QueryDNS(ctx context.Context, name string, qt dnsmessage.Type) ([]byte, error) {
	s, ok := queryDNSTypes[qt]
	if !ok {
		return nil, ErrUnsupportedQuery
	}
	if err := t.notUp(); err != nil {
		return nil, err
	}
	b, _, err := t.lc.QueryDNS(ctx, name, s)
	return b, err
}

// Owns reports whether ip is reachable through this tailnet.
func (t *Tailnet) Owns(ip netip.Addr) bool { return t.owns(ip) }

func (t *Tailnet) owns(ip netip.Addr) bool {
	d := NewRouter([]Snapshot{t.Snapshot()}, Pins{}).RouteIP(ip)
	return d.OK() || tsaddr.IsTailscaleIP(ip)
}

// ErrNoSuchHost is a definite "this name doesn't exist" from a tailnet's
// DNS, as opposed to a lookup that failed (tailnet reconnecting, resolver
// unreachable), which is worth retrying.
var ErrNoSuchHost = errors.New("no such host")

// IsNotFound reports whether err means the name definitely doesn't exist.
func IsNotFound(err error) bool {
	if errors.Is(err, ErrNoSuchHost) {
		return true
	}
	var de *net.DNSError
	return errors.As(err, &de) && de.IsNotFound
}

func cmpErr(a, b error) error {
	if a != nil {
		return a
	}
	return b
}

func parseDNSAddrs(b []byte) ([]netip.Addr, error) {
	var p dnsmessage.Parser
	h, err := p.Start(b)
	if err != nil {
		return nil, err
	}
	if h.RCode != dnsmessage.RCodeSuccess {
		if h.RCode == dnsmessage.RCodeNameError {
			return nil, fmt.Errorf("dns: %w", ErrNoSuchHost)
		}
		return nil, fmt.Errorf("dns: %v", h.RCode)
	}
	if err := p.SkipAllQuestions(); err != nil {
		return nil, err
	}
	var out []netip.Addr
	for {
		ah, err := p.AnswerHeader()
		if err == dnsmessage.ErrSectionDone {
			return out, nil
		}
		if err != nil {
			return out, err
		}
		switch ah.Type {
		case dnsmessage.TypeA:
			r, err := p.AResource()
			if err != nil {
				return out, err
			}
			out = append(out, netip.AddrFrom4(r.A))
		case dnsmessage.TypeAAAA:
			r, err := p.AAAAResource()
			if err != nil {
				return out, err
			}
			out = append(out, netip.AddrFrom16(r.AAAA))
		default:
			if err := p.SkipAnswer(); err != nil {
				return out, err
			}
		}
	}
}

type TailnetStatus struct {
	Name     string   `json:"name"`
	Enabled  bool     `json:"enabled"`
	State    string   `json:"state"`
	AuthURL  string   `json:"auth_url,omitempty"`
	Suffix   string   `json:"suffix,omitempty"`
	SelfIPs  []string `json:"self_ips,omitempty"`
	Peers    int      `json:"peers"`
	Online   int      `json:"online"`
	Routes   []string `json:"routes,omitempty"`
	SplitDNS []string `json:"split_dns,omitempty"`
	Error    string   `json:"error,omitempty"`
	// Lock is set when the tailnet uses Tailnet Lock.
	Lock *LockStatus `json:"lock,omitempty"`
	// ServeError says why the config's serve entries aren't applied.
	ServeError string `json:"serve_error,omitempty"`
	// Paused says why tailmux shut the tailnet down by itself. Enabling
	// it starts it again.
	Paused string `json:"paused,omitempty"`
}

func (t *Tailnet) Status() TailnetStatus {
	t.mu.Lock()
	defer t.mu.Unlock()
	s := TailnetStatus{Name: t.cfg.Name, Enabled: t.Enabled(), State: t.state, AuthURL: t.authURL, Suffix: t.snap.Suffix, SplitDNS: t.snap.SplitDNS, Error: t.err, Lock: t.lock, ServeError: t.serveErr}
	if why := t.paused.Load(); why != nil {
		s.Paused = *why
	}
	if s.Error == "" {
		// The backend can say Running for a while after it has decided
		// to stop, so show this whatever the state.
		s.Error = t.stopErr
	}
	for _, ip := range t.selfIPs {
		s.SelfIPs = append(s.SelfIPs, ip.String())
	}
	for _, p := range t.snap.Peers {
		if p.IsMullvad() {
			continue
		}
		s.Peers++
		if p.Online {
			s.Online++
		}
		for _, r := range p.Routes {
			s.Routes = append(s.Routes, r.String()+" via "+p.Name)
		}
	}
	return s
}

func (t *Tailnet) close() error {
	t.startMu.Lock()
	defer t.startMu.Unlock()
	t.closed = true
	if !t.started {
		return nil
	}
	if t.stopWatch != nil {
		t.stopWatch() // or it would keep the closed node in memory
	}
	return t.srv.Close()
}
