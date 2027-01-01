// Package lab runs complete tailnets in-process for tests: each has
// Tailscale's own test control server, a DERP relay and a few nodes.
package lab

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"
	"tailscale.com/client/local"
	"tailscale.com/ipn"
	"tailscale.com/ipn/store/mem"
	"tailscale.com/tailcfg"
	"tailscale.com/tailcfg/nodecap"
	"tailscale.com/tailcfg/peercap"
	"tailscale.com/tka"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/dnstype"
	"tailscale.com/types/key"
	"tailscale.com/types/logger"
)

// Tailnet is a complete tailnet in-process: its own control server,
// DERP relay and a few nodes.
type Tailnet struct {
	Name    string
	Domain  string
	Control *testcontrol.Server
	URL     string

	signer *local.Client // set by Lock
}

// Host is the address the control servers and relays listen on. A phone
// can join when it's one of this machine's LAN addresses.
var Host = "127.0.0.1"

func NewTailnet(t *testing.T, name string) *Tailnet {
	derpMap := integration.RunDERPAndSTUN(t, logger.Discard, Host)
	f := &Tailnet{Name: name, Domain: name + ".example.ts.net"}
	f.Control = &testcontrol.Server{
		DERPMap:        derpMap,
		DNSConfig:      &tailcfg.DNSConfig{Proxied: true},
		MagicDNSDomain: f.Domain,
		Logf:           logger.Discard,
	}
	f.Control.HTTPTestServer = httptest.NewUnstartedServer(knownPaths(f.Control))
	if Host != "127.0.0.1" {
		ln, err := net.Listen("tcp", net.JoinHostPort(Host, "0"))
		if err != nil {
			t.Fatal(err)
		}
		f.Control.HTTPTestServer.Listener.Close()
		f.Control.HTTPTestServer.Listener = ln
	}
	f.Control.HTTPTestServer.Start()
	t.Cleanup(f.Control.HTTPTestServer.Close)
	f.URL = f.Control.HTTPTestServer.URL
	return f
}

// knownPaths keeps browsers from ending the lab: the control server panics
// on a path it doesn't know, such as the icon Safari asks every site for.
func knownPaths(control http.Handler) http.Handler {
	mux := http.NewServeMux()
	for _, p := range []string{"/key", "/generate_204", "/ts2021", "/machine/", "/c2n/"} {
		mux.Handle(p, control)
	}
	return mux
}

func (f *Tailnet) Node(t *testing.T, ctx context.Context, host string) (*tsnet.Server, netip.Addr) {
	t.Helper()
	dir := filepath.Join(t.TempDir(), f.Name, host)
	os.MkdirAll(dir, 0o755)
	s := &tsnet.Server{Dir: dir, ControlURL: f.URL, Hostname: host, Store: new(mem.Store), Ephemeral: true, Logf: logger.Discard}
	t.Cleanup(func() { s.Close() })
	st, err := s.Up(ctx)
	if err != nil {
		t.Fatalf("%s/%s up: %v", f.Name, host, err)
	}
	return s, st.TailscaleIPs[0]
}

// AddIdlePeers lists n more devices in the tailnet that don't really exist,
// to see what a large netmap costs.
func (f *Tailnet) AddIdlePeers(n int) {
	for i := range n {
		k := key.NewNode().Public()
		addr := netip.PrefixFrom(netip.AddrFrom4([4]byte{100, 100, byte(i >> 8), byte(i)}), 32)
		f.Control.UpdateNode(&tailcfg.Node{
			ID: tailcfg.NodeID(1_000_000 + i), StableID: tailcfg.StableNodeID(fmt.Sprintf("idle%d", i)),
			Name: fmt.Sprintf("idle-%d.%s.", i, f.Domain), User: tailcfg.UserID(1_000_000 + i),
			Key: k, Machine: key.NewMachine().Public(), DiscoKey: key.NewDisco().Public(), MachineAuthorized: true,
			Addresses: []netip.Prefix{addr}, AllowedIPs: []netip.Prefix{addr},
			Hostinfo: (&tailcfg.Hostinfo{Hostname: fmt.Sprintf("idle-%d", i), OS: "linux"}).View(),
		})
	}
}

// webNode serves "<tailnet> web" over HTTP on :80.
func (f *Tailnet) WebNode(t *testing.T, ctx context.Context) netip.Addr {
	s, ip := f.Node(t, ctx, "web")
	ln, err := s.Listen("tcp", ":80")
	if err != nil {
		t.Fatal(err)
	}
	go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// ?bytes=N serves N bytes, for throughput demos.
		if n, err := strconv.Atoi(r.URL.Query().Get("bytes")); err == nil && n > 0 {
			w.Write(bytes.Repeat([]byte{'x'}, min(n, 64<<20)))
			return
		}
		fmt.Fprintf(w, "%s web", f.Name)
	}))
	return ip
}

// gateway advertises subnet routes and answers any TCP connection into
// them with "<tailnet> gw <dst>".
func (f *Tailnet) Gateway(t *testing.T, ctx context.Context, routes ...string) {
	s, _ := f.Node(t, ctx, "gw")
	var pfxs []netip.Prefix
	for _, r := range routes {
		pfxs = append(pfxs, netip.MustParsePrefix(r))
	}
	s.RegisterFallbackTCPHandler(func(src, dst netip.AddrPort) (func(net.Conn), bool) {
		return func(c net.Conn) {
			fmt.Fprintf(c, "%s gw %s\n", f.Name, dst)
			c.Close()
		}, true
	})
	lc, _ := s.LocalClient()
	if _, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{Prefs: ipn.Prefs{AdvertiseRoutes: pfxs}, AdvertiseRoutesSet: true}); err != nil {
		t.Fatal(err)
	}
	st, _ := lc.Status(ctx)
	f.Control.SetSubnetRoutes(st.Self.PublicKey, pfxs)
}

// ExitNode adds an exit node named host. Traffic through it never
// reaches the internet: it answers any TCP connection with
// "<tailnet> <host> <dst>", so tests can tell which exit carried it, and
// keeps it open until the client closes it.
func (f *Tailnet) ExitNode(t *testing.T, ctx context.Context, host string) {
	s, _ := f.Node(t, ctx, host)
	s.RegisterFallbackTCPHandler(func(src, dst netip.AddrPort) (func(net.Conn), bool) {
		return func(c net.Conn) {
			defer c.Close()
			fmt.Fprintf(c, "%s %s %s\n", f.Name, host, dst)
			io.Copy(io.Discard, c)
		}, true
	})
	exit := []netip.Prefix{netip.MustParsePrefix("0.0.0.0/0"), netip.MustParsePrefix("::/0")}
	lc, _ := s.LocalClient()
	if _, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{Prefs: ipn.Prefs{AdvertiseRoutes: exit}, AdvertiseRoutesSet: true}); err != nil {
		t.Fatal(err)
	}
	st, _ := lc.Status(ctx)
	f.Control.SetSubnetRoutes(st.Self.PublicKey, exit)
}

// AllowLock lets this tailnet's nodes turn on Tailnet Lock. Call it
// before any node joins.
func (f *Tailnet) AllowLock() {
	f.Control.DefaultNodeCapabilities = &tailcfg.NodeCapMap{nodecap.TailnetLock: nil}
}

// Lock turns on Tailnet Lock with a new "signer" node holding the only
// trusted key. Nodes already in the tailnet are signed; later ones stay
// locked out until Sign.
func (f *Tailnet) Lock(t *testing.T, ctx context.Context) {
	s, _ := f.Node(t, ctx, "signer")
	lc, _ := s.LocalClient()
	st, err := lc.TailnetLockStatus(ctx)
	if err != nil {
		t.Fatal(err)
	}
	keys := []tka.Key{{Kind: tka.Key25519, Public: st.PublicKey.Verifier(), Votes: 2}}
	secret := bytes.Repeat([]byte{0xa5}, 32)
	if _, err := lc.TailnetLockInit(ctx, keys, [][]byte{tka.DisablementKDF(secret)}, nil); err != nil {
		t.Fatalf("%s: lock init: %v", f.Name, err)
	}
	f.signer = lc
	f.wake()
}

// Sign does what `tailscale lock sign <nodekey> <tlpub>` does on the
// signer node.
func (f *Tailnet) Sign(ctx context.Context, nodeKey, tlpub string) error {
	var nk key.NodePublic
	var rot key.TLPublic
	if err := nk.UnmarshalText([]byte(nodeKey)); err != nil {
		return err
	}
	if err := rot.UnmarshalText([]byte(tlpub)); err != nil {
		return err
	}
	if err := f.signer.TailnetLockSign(ctx, nk, []byte(rot.Verifier())); err != nil {
		return err
	}
	f.wake()
	return nil
}

// wake re-sends every node its netmap: testcontrol stores new signatures
// without pushing them.
func (f *Tailnet) wake() {
	for _, n := range f.Control.AllNodes() {
		f.Control.UpdateNode(n)
	}
}

// NASIPv6 is what a resolver here answers for nas.<zone>, a device outside the
// tailnet without IPv4: an address on the internet and one on its local network.
var NASIPv6 = []netip.Addr{netip.MustParseAddr("2001:db8::5"), netip.MustParseAddr("fd12::5")}

// SplitDNS runs a resolver node answering *.<zone> with answer, and
// tells control to route that zone to it.
func (f *Tailnet) SplitDNS(t *testing.T, ctx context.Context, zone string, answer netip.Addr) {
	f.resolver(t, ctx, zone, answer, func(r []*dnstype.Resolver) *tailcfg.DNSConfig {
		// Real tailnets also carry a "ts.net" route; it must not make
		// tailmux think this tailnet owns every *.ts.net name.
		return &tailcfg.DNSConfig{Proxied: true, Routes: map[string][]*dnstype.Resolver{zone: r, "ts.net": r}}
	})
}

// GlobalDNS is SplitDNS with the resolver as the tailnet's global
// nameserver (local DNS overridden) instead of zone's.
func (f *Tailnet) GlobalDNS(t *testing.T, ctx context.Context, zone string, answer netip.Addr) {
	f.resolver(t, ctx, zone, answer, func(r []*dnstype.Resolver) *tailcfg.DNSConfig {
		return &tailcfg.DNSConfig{Proxied: true, Resolvers: r}
	})
}

// resolver runs a resolver node answering *.<zone> with answer, under the
// DNS config cfg makes for it.
//
// It must run before any other node joins: testcontrol's DNSConfig has
// no lock, so it's set up front with the address control hands the
// first node, and checked afterwards.
func (f *Tailnet) resolver(t *testing.T, ctx context.Context, zone string, answer netip.Addr, cfg func([]*dnstype.Resolver) *tailcfg.DNSConfig) {
	want := netip.MustParseAddr("100.64.0.1")
	f.Control.DNSConfig = cfg([]*dnstype.Resolver{{Addr: want.String()}})
	s, ip := f.Node(t, ctx, "resolver")
	if ip != want {
		t.Fatalf("resolver got %v, want %v", ip, want)
	}
	pc, err := s.ListenPacket("udp", netip.AddrPortFrom(ip, 53).String())
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		buf := make([]byte, 1500)
		for {
			n, addr, err := pc.ReadFrom(buf)
			if err != nil {
				return
			}
			var p dnsmessage.Parser
			h, err := p.Start(buf[:n])
			if err != nil {
				continue
			}
			q, err := p.Question()
			if err != nil {
				continue
			}
			b := dnsmessage.NewBuilder(nil, dnsmessage.Header{ID: h.ID, Response: true, Authoritative: true})
			b.StartQuestions()
			b.Question(q)
			b.StartAnswers()
			nas := q.Name.String() == "nas."+zone+"."
			if q.Type == dnsmessage.TypeA && !nas && strings.HasSuffix(q.Name.String(), "."+zone+".") {
				a := answer.As4()
				if strings.HasPrefix(q.Name.String(), "public.") {
					a = [4]byte{127, 0, 0, 1} // a split-DNS name that lives outside the tailnet
				}
				b.AResource(dnsmessage.ResourceHeader{Name: q.Name, Class: dnsmessage.ClassINET, TTL: 60}, dnsmessage.AResource{A: a})
			}
			if q.Type == dnsmessage.TypeAAAA && nas {
				for _, ip := range NASIPv6 {
					b.AAAAResource(dnsmessage.ResourceHeader{Name: q.Name, Class: dnsmessage.ClassINET, TTL: 60}, dnsmessage.AAAAResource{AAAA: ip.As16()})
				}
			}
			if q.Type == dnsmessage.TypeTXT {
				b.TXTResource(dnsmessage.ResourceHeader{Name: q.Name, Class: dnsmessage.ClassINET, TTL: 60}, dnsmessage.TXTResource{TXT: []string{zone}})
			}
			out, _ := b.Finish()
			pc.WriteTo(out, addr)
		}
	}()
}

// Start brings up three tailnets that deliberately collide: every
// "web" node gets 100.64.0.1, alpha and bravo both route 192.0.2.0/24,
// and charlie serves corp.internal over split DNS.
func Start(t *testing.T, ctx context.Context) (alpha, bravo, charlie *Tailnet, webIPs map[string]netip.Addr) {
	alpha, bravo, charlie = NewTailnet(t, "alpha"), NewTailnet(t, "bravo"), NewTailnet(t, "charlie")
	charlie.SplitDNS(t, ctx, "corp.internal", netip.MustParseAddr("203.0.113.200"))
	webIPs = map[string]netip.Addr{}
	for _, f := range []*Tailnet{alpha, bravo, charlie} {
		webIPs[f.Name] = f.WebNode(t, ctx)
	}
	// alpha and bravo both claim 192.0.2.0/24, like two homelabs on the
	// same default router subnet. Everything uses documentation ranges
	// (RFC 5737) so it never overlaps a real local network.
	alpha.Gateway(t, ctx, "192.0.2.0/24", "198.51.100.0/25")
	bravo.Gateway(t, ctx, "192.0.2.0/24", "198.51.100.128/25")
	charlie.Gateway(t, ctx, "203.0.113.0/25", "203.0.113.128/25")
	t.Logf("web IPs: %v (same-IP collisions across tailnets are expected)", webIPs)

	return
}

func Eventually(t *testing.T, what string, timeout time.Duration, f func() error) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	var err error
	for time.Now().Before(deadline) {
		if err = f(); err == nil {
			return
		}
		time.Sleep(200 * time.Millisecond)
	}
	t.Fatalf("%s: %v", what, err)
}

// WarmUp waits until every lab tailnet is reachable end to end through
// dial: the first WireGuard handshakes can take a while on a loaded CI
// machine, and tests shouldn't spend their own timeouts on that.
func WarmUp(t *testing.T, dial func(ctx context.Context, network, addr string) (net.Conn, error)) {
	t.Helper()
	for _, addr := range []string{"web.alpha:80", "web.bravo:80", "web.charlie:80", "198.51.100.3:22", "198.51.100.137:22", "203.0.113.9:22"} {
		Eventually(t, "warm up "+addr, 3*time.Minute, func() error {
			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			defer cancel()
			c, err := dial(ctx, "tcp", addr)
			if err != nil {
				return err
			}
			return c.Close()
		})
	}
}

// ShareFiles turns Taildrop on in the tailnet and adds a "laptop" that sends
// hello.txt and .env to every device named phone, whatever it adds to that name.
// Lab nodes each have their own user, so the grants stand in for "same owner".
func (f *Tailnet) ShareFiles(t *testing.T, ctx context.Context, phone string) {
	f.Control.SetGlobalAppCaps(tailcfg.PeerCapMap{peercap.FileSharingTarget: nil, peercap.FileSharingSend: nil})
	s, _ := f.Node(t, ctx, "laptop")
	lc, err := s.LocalClient()
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		sent := map[tailcfg.StableNodeID]bool{}
		for ; ctx.Err() == nil; time.Sleep(time.Second) {
			fts, _ := lc.FileTargets(ctx)
			for _, ft := range fts {
				if id := ft.Node.StableID; strings.HasPrefix(ft.Node.Name, phone) && !sent[id] {
					msg, ok := "hello from "+f.Name, true
					for _, name := range []string{"hello.txt", ".env"} {
						ok = lc.PushFile(ctx, id, int64(len(msg)), name, strings.NewReader(msg)) == nil && ok
					}
					sent[id] = ok
				}
			}
		}
	}()
}
