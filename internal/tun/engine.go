// Package tun is tailmux's proxy-free mode: the OS routes tailnet
// destinations into a TUN device, a userspace TCP/IP stack (gVisor)
// terminates each flow, and the flow is re-dialed through whichever
// tailnet owns it.
package tun

import (
	"context"
	"errors"
	"io"
	"log"
	"net"
	"net/netip"
	"os"
	"slices"
	"strconv"
	"sync"
	"syscall"
	"time"

	wgtun "github.com/tailscale/wireguard-go/tun"
	"golang.org/x/net/dns/dnsmessage"
	"gvisor.dev/gvisor/pkg/buffer"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"gvisor.dev/gvisor/pkg/tcpip/link/channel"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv6"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
	"gvisor.dev/gvisor/pkg/tcpip/transport/udp"
	"gvisor.dev/gvisor/pkg/waiter"

	"github.com/GrowlyX/tailmux/internal/mux"
)

// offset leaves room in front of each packet for the headers some TUN
// drivers want (4-byte AF header on macOS, virtio header on Linux).
const offset = 16

type Engine struct {
	resolverPort uint16
	m            *mux.Mux
	dev          wgtun.Device
	fake         *FakeIPs
	// routed, if set, reports whether ip is routed into the TUN; tailnet
	// names whose real addresses are, and that no other tailnet claims,
	// are answered with those instead of a fake IP. Nil: always fake.
	routed func(ip netip.Addr) bool
	// upstreams, if set, lists the nameservers for names no tailnet
	// claims, when the OS sends every lookup here (/etc/resolv.conf).
	upstreams func() []netip.AddrPort
	// retryUnclaimed: names no tailnet claims come here only while the OS
	// is still switching to settings that send them elsewhere (an iOS
	// packet tunnel). They get an answer worth retrying, not NXDOMAIN.
	retryUnclaimed bool
	// noIPv6, if set, reports whether IPv6 to names outside the tailnets
	// would leave directly (an exit node the OS can't route IPv6 to).
	// Their IPv6 addresses are then left out of answers, so apps use
	// IPv4, which goes through the exit node.
	noIPv6 func() bool
	mtu    int

	s  *stack.Stack
	ep *channel.Endpoint
}

func NewEngine(m *mux.Mux, dev wgtun.Device, fake *FakeIPs, mtu int) (*Engine, error) {
	e := &Engine{m: m, dev: dev, fake: fake, mtu: mtu}
	e.s = stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol, ipv6.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol, udp.NewProtocol},
	})
	sack := tcpip.TCPSACKEnabled(true)
	e.s.SetTransportProtocolOption(tcp.ProtocolNumber, &sack)

	e.ep = channel.New(1024, uint32(mtu), "")
	if err := e.s.CreateNIC(1, e.ep); err != nil {
		return nil, errors.New(err.String())
	}
	// Accept packets for any destination and answer from any source:
	// the stack impersonates every host behind the TUN.
	e.s.SetPromiscuousMode(1, true)
	e.s.SetSpoofing(1, true)
	e.s.SetRouteTable([]tcpip.Route{
		{Destination: header.IPv4EmptySubnet, NIC: 1},
		{Destination: header.IPv6EmptySubnet, NIC: 1},
	})
	e.s.SetTransportProtocolHandler(tcp.ProtocolNumber, tcp.NewForwarder(e.s, 0, 4096, e.acceptTCP).HandlePacket)
	e.s.SetTransportProtocolHandler(udp.ProtocolNumber, udp.NewForwarder(e.s, e.acceptUDP).HandlePacket)
	return e, nil
}

// Run pumps packets between the device and the stack until ctx ends or
// the device fails. Transient errors (see transient) don't count as
// failing: closing the device would destroy the interface along with
// every route through it.
func (e *Engine) Run(ctx context.Context) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	errc := make(chan error, 2)
	go func() { errc <- e.fromDevice() }()
	go func() { errc <- e.toDevice(ctx) }()
	select {
	case <-ctx.Done():
		e.close()
		return nil
	case err := <-errc:
		e.close()
		return err
	}
}

func (e *Engine) close() {
	e.dev.Close()
	e.ep.Close()
	e.s.Close()
	e.fake.Save()
}

func (e *Engine) fromDevice() error {
	n := e.dev.BatchSize()
	// One slab for the whole batch; the device spaces packets out in it.
	slab := make([]byte, n*(65535+wgtun.ReadPacketSpacing)+wgtun.ReadPacketSpacing)
	packets := make([]wgtun.ReadPacket, n)
	var lim logLimiter
	var backoff time.Duration
	for {
		count, err := e.dev.Read(slab, packets)
		// Packets read before an error are still valid.
		for _, p := range packets[:count] {
			e.inject(slab[p.Offset : p.Offset+p.Size])
		}
		if err != nil {
			if errors.Is(err, wgtun.ErrTooManySegments) {
				continue
			}
			if !transient(err) {
				return err
			}
			// wireguard-go on macOS also reports its route-socket
			// listener's errors through Read, e.g. "route ip+net: no
			// buffer space available" while the network churns. The
			// device itself is fine; keep reading.
			lim.printf("tun read: %v (ignored)", err)
			backoff = min(max(2*backoff, 10*time.Millisecond), time.Second)
			time.Sleep(backoff)
			continue
		}
		backoff = 0
	}
}

// inject hands one packet from the device to the stack (or answers a
// ping itself).
func (e *Engine) inject(pkt []byte) {
	if len(pkt) == 0 {
		return
	}
	if isEcho4(pkt) {
		go e.handlePing(append([]byte(nil), pkt...))
		return
	}
	var proto tcpip.NetworkProtocolNumber
	switch pkt[0] >> 4 {
	case 4:
		proto = header.IPv4ProtocolNumber
	case 6:
		proto = header.IPv6ProtocolNumber
	default:
		return
	}
	pb := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(pkt)})
	e.ep.InjectInbound(proto, pb)
	pb.DecRef()
}

func (e *Engine) toDevice(ctx context.Context) error {
	var lim logLimiter
	for {
		pkt := e.ep.ReadContext(ctx)
		if pkt == nil {
			return ctx.Err()
		}
		v := pkt.ToView()
		pkt.DecRef()
		buf := make([]byte, offset+v.Size())
		copy(buf[offset:], v.AsSlice())
		v.Release()
		if _, err := e.dev.Write([][]byte{buf}, offset); err != nil {
			if errors.Is(err, net.ErrClosed) || errors.Is(err, os.ErrClosed) {
				return err
			}
			// ENOBUFS and friends: the kernel queue is full. Drop the
			// packet like a congested link would; TCP retransmits.
			lim.printf("tun write: %v (packet dropped)", err)
		}
	}
}

// transient reports whether a device error is momentary resource
// pressure rather than the device going away.
func transient(err error) bool {
	for _, e := range []syscall.Errno{syscall.ENOBUFS, syscall.ENOMEM, syscall.EAGAIN, syscall.EINTR} {
		if errors.Is(err, e) {
			return true
		}
	}
	return false
}

// logLimiter keeps a burst of identical errors from flooding the log.
type logLimiter struct {
	mu         sync.Mutex
	last       time.Time
	suppressed int
}

func (l *logLimiter) printf(format string, args ...any) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if time.Since(l.last) < 10*time.Second {
		l.suppressed++
		return
	}
	if l.suppressed > 0 {
		format += " (and %d more since the last report)"
		args = append(args, l.suppressed)
	}
	log.Printf(format, args...)
	l.last, l.suppressed = time.Now(), 0
}

func addrOf(a tcpip.Address) netip.Addr {
	ip, _ := netip.AddrFromSlice(a.AsSlice())
	return ip.Unmap()
}

// target turns a destination the OS sent us into something the mux can
// dial: fake addresses become the name they were handed out for.
func (e *Engine) target(dst netip.Addr, port uint16) (string, bool) {
	p := strconv.Itoa(int(port))
	if e.fake.Prefix().Contains(dst) {
		name, ok := e.fake.Name(dst)
		if !ok {
			return "", false
		}
		return net.JoinHostPort(name, p), true
	}
	return net.JoinHostPort(dst.String(), p), true
}

// Keep port 53 for resolvers that cannot specify a port, including resolv.conf.
func (e *Engine) isDNS(dst netip.Addr, port uint16) bool {
	return dst == e.fake.DNS() && (port == 53 || (e.resolverPort != 0 && port == e.resolverPort))
}

func (e *Engine) acceptTCP(r *tcp.ForwarderRequest) {
	id := r.ID()
	if e.isDNS(addrOf(id.LocalAddress), id.LocalPort) {
		// Resolvers retry over TCP when an answer is truncated.
		var wq waiter.Queue
		ep, terr := r.CreateEndpoint(&wq)
		if terr != nil {
			r.Complete(true)
			return
		}
		r.Complete(false)
		e.serveDNSTCP(gonet.NewTCPConn(&wq, ep))
		return
	}
	addr, ok := e.target(addrOf(id.LocalAddress), id.LocalPort)
	if !ok {
		r.Complete(true)
		return
	}
	// Dial first so a dead destination surfaces as a refused connection
	// rather than an accepted one that hangs.
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	up, tgt, err := e.m.DialTailnet(ctx, "tcp", addr)
	cancel()
	e.m.LogDial("tun", tgt, err)
	if err != nil {
		r.Complete(true)
		return
	}
	var wq waiter.Queue
	ep, terr := r.CreateEndpoint(&wq)
	if terr != nil {
		r.Complete(true)
		up.Close()
		return
	}
	r.Complete(false)
	ep.SocketOptions().SetKeepAlive(true)
	c := gonet.NewTCPConn(&wq, ep)
	defer c.Close()
	defer up.Close()
	pipe(c, up)
}

func (e *Engine) acceptUDP(r *udp.ForwarderRequest) bool {
	id := r.ID()
	dst := addrOf(id.LocalAddress)
	var wq waiter.Queue
	ep, terr := r.CreateEndpoint(&wq)
	if terr != nil {
		return true
	}
	c := gonet.NewUDPConn(&wq, ep)
	if e.isDNS(dst, id.LocalPort) {
		go e.serveDNS(c)
		return true
	}
	addr, ok := e.target(dst, id.LocalPort)
	if !ok {
		c.Close()
		return true
	}
	go e.proxyUDP(c, addr)
	return true
}

const udpIdle = 2 * time.Minute

func (e *Engine) proxyUDP(c *gonet.UDPConn, addr string) {
	defer c.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	up, tgt, err := e.m.DialTailnet(ctx, "udp", addr)
	cancel()
	e.m.LogDial("tun/udp", tgt, err)
	if err != nil {
		return
	}
	defer up.Close()
	done := make(chan struct{}, 2)
	cp := func(dst, src net.Conn) {
		buf := make([]byte, 65535)
		for {
			src.SetReadDeadline(time.Now().Add(udpIdle))
			n, err := src.Read(buf)
			if err != nil {
				break
			}
			if _, err := dst.Write(buf[:n]); err != nil {
				break
			}
		}
		done <- struct{}{}
	}
	go cp(up, c)
	go cp(c, up)
	<-done
}

func (e *Engine) serveDNS(c *gonet.UDPConn) {
	defer c.Close()
	buf := make([]byte, 1500)
	for {
		c.SetReadDeadline(time.Now().Add(30 * time.Second))
		n, err := c.Read(buf)
		if err != nil {
			return
		}
		if resp := e.answerDNS(buf[:n], "udp"); resp != nil {
			c.Write(resp)
		}
	}
}

// serveDNSTCP answers length-prefixed queries on one connection.
func (e *Engine) serveDNSTCP(c net.Conn) {
	defer c.Close()
	for {
		c.SetDeadline(time.Now().Add(30 * time.Second))
		q, err := readDNSTCP(c)
		if err != nil {
			return
		}
		resp := e.answerDNS(q, "tcp")
		if resp == nil || writeDNSTCP(c, resp) != nil {
			return
		}
	}
}

func readDNSTCP(r io.Reader) ([]byte, error) {
	var n [2]byte
	if _, err := io.ReadFull(r, n[:]); err != nil {
		return nil, err
	}
	b := make([]byte, int(n[0])<<8|int(n[1]))
	_, err := io.ReadFull(r, b)
	return b, err
}

func writeDNSTCP(w io.Writer, msg []byte) error {
	_, err := w.Write(append([]byte{byte(len(msg) >> 8), byte(len(msg))}, msg...))
	return err
}

// maxUDPDNS is the most a DNS answer over UDP may carry without EDNS.
const maxUDPDNS = 512

// dnsIDLen is the length of the ID that starts every DNS message.
const dnsIDLen = 2

var errNoDNSAnswer = errors.New("no DNS answer")

// queryUnclaimed asks the resolver Resolve would use for a name no
// tailnet claims.
func (e *Engine) queryUnclaimed(ctx context.Context, query []byte, network string, q dnsmessage.Question) ([]byte, error) {
	name := q.Name.String()
	if mux.IsLocalName(name) {
		servers, _ := e.m.LocalDNS()
		if len(servers) == 0 {
			return nil, mux.ErrNoLocalDNS
		}
		return forwardOrFail(query, network, servers, mux.DialDirect)
	}
	t, err := e.m.UnclaimedTailnet()
	if err != nil {
		return nil, err
	}
	if t == nil {
		return nil, errNoDNSAnswer
	}
	if servers := t.Resolvers(name); len(servers) > 0 {
		return forwardOrFail(query, network, servers, t.DialResolver)
	}
	resp, err := t.QueryDNS(ctx, name, q.Type)
	if err != nil {
		return nil, err
	}
	if len(resp) < dnsIDLen {
		return nil, errNoDNSAnswer
	}
	copy(resp, query[:dnsIDLen]) // answer with the client's ID
	return resp, nil
}

func forwardOrFail(query []byte, network string, servers []netip.AddrPort, dial mux.DialFunc) ([]byte, error) {
	if resp := forwardDNS(query, network, servers, dial); resp != nil {
		return resp, nil
	}
	return nil, errNoDNSAnswer
}

// forwardDNS passes a query unchanged to the first upstream that
// answers, over network ("udp" or "tcp"). A truncated UDP answer goes
// back as it is; the client then asks again over TCP.
func forwardDNS(query []byte, network string, upstreams []netip.AddrPort, dial mux.DialFunc) []byte {
	if len(query) < 2 {
		return nil
	}
	for _, up := range upstreams {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		c, err := dial(ctx, network, up)
		cancel()
		if err != nil {
			continue
		}
		c.SetDeadline(time.Now().Add(4 * time.Second))
		var resp []byte
		if network == "tcp" {
			if err = writeDNSTCP(c, query); err == nil {
				resp, err = readDNSTCP(c)
			}
		} else if _, err = c.Write(query); err == nil {
			buf := make([]byte, 65535)
			for {
				var n int
				if n, err = c.Read(buf); err != nil {
					break
				}
				if n >= 2 && buf[0] == query[0] && buf[1] == query[1] { // same ID
					resp = buf[:n]
					break
				}
			}
		}
		c.Close()
		if err == nil {
			return resp
		}
	}
	return nil
}

// failureTTL is how many seconds a resolver may keep a SERVFAIL from here.
const failureTTL = 1

// answerDNS answers tailnet names with their real addresses when those
// are unambiguous, else with a fake address (see addrsFor). Names that
// don't exist get NXDOMAIN, checked against the owning tailnet's own
// resolver. With an exit node, other names get their real addresses;
// when the OS sends every lookup here, other names go to its upstream
// nameservers.
func (e *Engine) answerDNS(query []byte, network string) []byte {
	var p dnsmessage.Parser
	h, err := p.Start(query)
	if err != nil {
		return nil
	}
	q, err := p.Question()
	if err != nil {
		return nil
	}
	rh := dnsmessage.Header{ID: h.ID, Response: true, Authoritative: true, RecursionDesired: h.RecursionDesired, RecursionAvailable: true, RCode: dnsmessage.RCodeNameError}
	name := q.Name.String()
	var answers []netip.Addr
	ttl := uint32(60)
	if e.m.WakeName(name) {
		rh.RCode = dnsmessage.RCodeServerFailure
	} else if d := e.m.Router().RouteName(name); d.OK() {
		if len(d.IPs) > 0 {
			rh.RCode = dnsmessage.RCodeSuccess
			var ips []netip.Addr
			for _, s := range d.IPs {
				if ip, err := netip.ParseAddr(s); err == nil {
					ips = append(ips, ip)
				}
			}
			answers, ttl = e.addrsFor(name, d.Tailnet, ips)
		} else {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			tgt, err := e.m.Resolve(ctx, name)
			cancel()
			switch {
			case err != nil && !mux.IsNotFound(err):
				// A lookup that failed rather than came back empty (say the
				// tailnet is reconnecting after sleep): SERVFAIL, which
				// resolvers retry, not NXDOMAIN, which they cache.
				rh.RCode = dnsmessage.RCodeServerFailure
			case err != nil:
				// NXDOMAIN
			case tgt.Tailnet == "":
				// Split DNS pointed outside the tailnet: hand back the real
				// addresses so the OS connects directly (through the exit
				// node, if there is one).
				rh.RCode = dnsmessage.RCodeSuccess
				answers = tgt.IPs
				if e.noIPv6 != nil && e.noIPv6() {
					answers = withoutLeaks(answers)
				}
			default:
				rh.RCode = dnsmessage.RCodeSuccess
				answers, ttl = e.addrsFor(name, tgt.Tailnet, tgt.IPs)
			}
		}
	} else if e.m.TakesAllDNS() {
		// The OS may send every name here ("~." on Linux, "." on Windows,
		// a default resolver on macOS): answer from the exit node's or the
		// overriding tailnet's resolver, with real addresses.
		rh.Authoritative = false
		rh.RCode = dnsmessage.RCodeSuccess
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		noV6 := e.noIPv6 != nil && e.noIPv6()
		if noV6 && hidesIPv6(q.Type) && (q.Type != dnsmessage.TypeAAAA || !e.asksLocalDNS(name)) {
			// An empty answer, not NXDOMAIN: the name's A records stand.
		} else if q.Type == dnsmessage.TypeA || q.Type == dnsmessage.TypeAAAA {
			tgt, err := e.m.Resolve(ctx, name)
			switch {
			case err != nil && mux.IsNotFound(err):
				rh.RCode = dnsmessage.RCodeNameError
			case err != nil:
				rh.RCode = dnsmessage.RCodeServerFailure
			default:
				answers = tgt.IPs
				if noV6 && q.Type == dnsmessage.TypeAAAA {
					answers = withoutLeaks(answers)
				}
			}
		} else if resp, err := e.queryUnclaimed(ctx, query, network, q); err == nil {
			if network == "tcp" || len(resp) <= maxUDPDNS {
				return resp
			}
			rh.Truncated = true
		} else if !errors.Is(err, mux.ErrUnsupportedQuery) {
			rh.RCode = dnsmessage.RCodeServerFailure
		}
		// Types the resolver can't look up get an empty answer: not
		// NXDOMAIN, which resolvers would apply to the name's A records too.
	} else if e.upstreams != nil {
		if ups := e.upstreams(); len(ups) > 0 {
			if resp := forwardDNS(query, network, ups, mux.DialDirect); resp != nil {
				return resp
			}
			rh.Authoritative = false
			rh.RCode = dnsmessage.RCodeServerFailure
		}
	} else if e.retryUnclaimed {
		rh.Authoritative = false
		rh.RCode = dnsmessage.RCodeServerFailure
	}
	b := dnsmessage.NewBuilder(nil, rh)
	b.EnableCompression()
	b.StartQuestions()
	b.Question(q)
	b.StartAnswers()
	rr := dnsmessage.ResourceHeader{Name: q.Name, Class: dnsmessage.ClassINET, TTL: ttl}
	for _, ip := range answers {
		switch {
		case q.Type == dnsmessage.TypeA && ip.Is4():
			b.AResource(rr, dnsmessage.AResource{A: ip.As4()})
		case q.Type == dnsmessage.TypeAAAA && ip.Is6() && !e.fake.Prefix().Contains(ip):
			b.AAAAResource(rr, dnsmessage.AAAAResource{AAAA: ip.As16()})
		}
	}
	if rh.RCode == dnsmessage.RCodeServerFailure {
		// A resolver reads how long to keep a failure from this SOA record.
		root := dnsmessage.MustNewName(".")
		b.StartAuthorities()
		b.SOAResource(
			dnsmessage.ResourceHeader{Name: root, Class: dnsmessage.ClassINET, TTL: failureTTL},
			dnsmessage.SOAResource{NS: root, MBox: root, MinTTL: failureTTL},
		)
	}
	out, _ := b.Finish()
	return out
}

// addrsFor picks the answer for a tailnet name: its real IPv4 addresses
// if each is routed into the TUN and reaches the same tailnet with no
// other tailnet claiming it, so `ping db.home` shows 100.x as it does with
// the official client. Otherwise (two tailnets numbering devices alike,
// or an address the TUN doesn't carry) a fake address unique to the
// name. Real answers get a short TTL: a collision can appear later.
func (e *Engine) addrsFor(name, tailnet string, ips []netip.Addr) ([]netip.Addr, uint32) {
	if e.routed != nil {
		r := e.m.Router()
		var addrs []netip.Addr
		for _, ip := range ips {
			if !ip.Is4() || !e.routed(ip) {
				continue
			}
			if d := r.RouteIP(ip); d.Tailnet != tailnet || len(d.Contested) > 0 {
				addrs = nil
				break
			}
			addrs = append(addrs, ip)
		}
		if len(addrs) > 0 {
			return addrs, 10
		}
	}
	return []netip.Addr{e.fake.For(name)}, 60
}

// asksLocalDNS reports whether name is one of the local network's and its
// nameservers are known. Without them (on Windows) the OS would send the
// lookup back here.
func (e *Engine) asksLocalDNS(name string) bool {
	if !mux.IsLocalName(name) {
		return false
	}
	servers, _ := e.m.LocalDNS()
	return len(servers) > 0
}

// withoutLeaks leaves out the IPv6 addresses that would bypass the exit
// node. Those of the local network stay on it either way.
func withoutLeaks(ips []netip.Addr) []netip.Addr {
	return slices.DeleteFunc(slices.Clone(ips), func(ip netip.Addr) bool { return ip.Is6() && !onLink(ip) })
}

// onLink reports whether ip is on a network this machine is directly
// connected to, or can't be on the internet at all.
func onLink(ip netip.Addr) bool {
	if ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLoopback() {
		return true
	}
	addrs, err := net.InterfaceAddrs()
	if err != nil {
		return false
	}
	return slices.ContainsFunc(addrs, func(a net.Addr) bool {
		n, ok := a.(*net.IPNet)
		return ok && n.Contains(ip.AsSlice())
	})
}

// hidesIPv6 reports whether answers of type t can carry IPv6 addresses
// for apps to connect to: AAAA, and the ipv6hint of SVCB and HTTPS
// records (types 64 and 65, which dnsmessage has no names for).
func hidesIPv6(t dnsmessage.Type) bool {
	return t == dnsmessage.TypeAAAA || t == 64 || t == 65
}

func pipe(a, b net.Conn) {
	done := make(chan struct{}, 2)
	cp := func(dst, src net.Conn) {
		io.Copy(dst, src)
		if cw, ok := dst.(interface{ CloseWrite() error }); ok {
			cw.CloseWrite()
		} else {
			dst.Close()
		}
		done <- struct{}{}
	}
	go cp(a, b)
	go cp(b, a)
	<-done
	<-done
}
