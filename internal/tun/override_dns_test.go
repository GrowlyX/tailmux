package tun

import (
	"context"
	"fmt"
	"net"
	"net/netip"
	"slices"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"
	"tailscale.com/net/netns"

	"github.com/GrowlyX/tailmux/internal/lab"
	"github.com/GrowlyX/tailmux/internal/mux"
)

// TestOverrideLocalDNS sends every name, of every type, to the tailnet's
// global nameserver, as the official client does.
func TestOverrideLocalDNS(t *testing.T) {
	if testing.Short() {
		t.Skip("spins up a tailnet")
	}
	netns.SetEnabled(false)
	t.Cleanup(func() { netns.SetEnabled(true) })
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()

	answer := netip.MustParseAddr("203.0.113.53")
	f := lab.NewTailnet(t, "override")
	const zone = "corp.internal"
	f.GlobalDNS(t, ctx, zone, answer)
	cfg := &mux.Config{StateDir: t.TempDir(), Hostname: "tailmux", Tailnets: []mux.TailnetConfig{{Name: "override", ControlURL: f.URL, Ephemeral: true}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := mux.New(cfg, mux.Options{MemStore: true})
	t.Cleanup(func() { m.Close() })
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}
	e := &Engine{m: m, fake: NewFakeIPs(netip.MustParsePrefix(cfg.TUN.Range), "")}

	const id = 42
	ask := func(name string, qt dnsmessage.Type) ([]dnsmessage.Resource, error) {
		b := dnsmessage.NewBuilder(nil, dnsmessage.Header{ID: id, RecursionDesired: true})
		b.StartQuestions()
		b.Question(dnsmessage.Question{Name: dnsmessage.MustNewName(name), Type: qt, Class: dnsmessage.ClassINET})
		q, _ := b.Finish()
		var p dnsmessage.Parser
		h, err := p.Start(e.answerDNS(q, "udp"))
		if err != nil || h.ID != id {
			return nil, fmt.Errorf("%v: id %d, %v", qt, h.ID, err)
		}
		p.SkipAllQuestions()
		as, _ := p.AllAnswers()
		if len(as) != 1 || as[0].Header.Type != qt {
			return nil, fmt.Errorf("%v: %v, answers %v", qt, h.RCode, as)
		}
		return as, nil
	}
	lab.Eventually(t, "the tailnet's nameserver answers every name", 90*time.Second, func() error {
		as, err := ask("db.corp.internal.", dnsmessage.TypeA)
		if err != nil {
			return err
		}
		if a := as[0].Body.(*dnsmessage.AResource).A; a != answer.As4() {
			return fmt.Errorf("A %v, want %v", a, answer)
		}
		return nil
	})
	txt := func(name string) string {
		t.Helper()
		as, err := ask(name, dnsmessage.TypeTXT)
		if err != nil {
			t.Fatal(err)
		}
		return as[0].Body.(*dnsmessage.TXTResource).TXT[0]
	}
	if got := txt("db.corp.internal."); got != zone {
		t.Errorf("TXT %q, want the tailnet nameserver's", got)
	}
	// An exit node the OS can't route IPv6 to: no IPv6 addresses, so apps
	// use IPv4 through the exit node instead of IPv6 out the real network.
	// A records still come back.
	noV6 := true
	e.noIPv6 = func() bool { return noV6 }
	for _, qt := range []dnsmessage.Type{dnsmessage.TypeAAAA, 64, 65} {
		if as := answersOf(t, e, "db.corp.internal.", qt); len(as) != 0 {
			t.Errorf("%v with IPv6 not carried: %v, want none", qt, as)
		}
	}
	if as := answersOf(t, e, "db.corp.internal.", dnsmessage.TypeA); len(as) != 1 {
		t.Errorf("A with IPv6 not carried: %v, want the tailnet nameserver's", as)
	}
	noV6 = false
	if got := txt("db.corp.internal."); got != zone {
		t.Errorf("TXT %q with IPv6 carried, want the tailnet nameserver's", got)
	}
	// Local names stay on the local network, whatever the record type.
	const lanTXT = "lan"
	lan := serveTXT(t, lanTXT)
	m.SetLocalDNS(func() []netip.AddrPort { return []netip.AddrPort{lan} })
	if got := txt("printer.home.arpa."); got != lanTXT {
		t.Errorf("local name's TXT %q, want the local nameserver's", got)
	}
	// They keep the IPv6 addresses that stay there, even where others are
	// left out.
	aaaa := func() (ips []netip.Addr) {
		for _, a := range answersOf(t, e, "printer.home.arpa.", dnsmessage.TypeAAAA) {
			ips = append(ips, netip.AddrFrom16(a.Body.(*dnsmessage.AAAAResource).AAAA))
		}
		slices.SortFunc(ips, netip.Addr.Compare)
		return ips
	}
	if got := aaaa(); !slices.Equal(got, lanIPv6) {
		t.Errorf("local name's AAAA %v with IPv6 carried, want %v", got, lanIPv6)
	}
	noV6 = true
	if got := aaaa(); !slices.Equal(got, lanIPv6[1:]) {
		t.Errorf("local name's AAAA %v with IPv6 not carried, want only %v", got, lanIPv6[1:])
	}
	// Without the local nameservers, asking the OS would come back here.
	m.SetLocalDNS(nil)
	start := time.Now()
	if as := answersOf(t, e, "scanner.home.arpa.", dnsmessage.TypeAAAA); len(as) != 0 || time.Since(start) > time.Second {
		t.Errorf("local name's AAAA without local nameservers: %v after %v, want none at once", as, time.Since(start))
	}
}

// lanIPv6 is an address that can leave the local network and one that can't.
var lanIPv6 = []netip.Addr{netip.MustParseAddr("2001:db8::5"), netip.MustParseAddr("fd12::5")}

// serveTXT answers every query on a local UDP port with one TXT record, or
// with lanIPv6 when it asks for AAAA.
func serveTXT(t *testing.T, txt string) netip.AddrPort {
	pc, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { pc.Close() })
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
			q, _ := p.Question()
			b := dnsmessage.NewBuilder(nil, dnsmessage.Header{ID: h.ID, Response: true})
			b.StartQuestions()
			b.Question(q)
			b.StartAnswers()
			rh := dnsmessage.ResourceHeader{Name: q.Name, Class: dnsmessage.ClassINET, TTL: 60}
			if q.Type == dnsmessage.TypeAAAA {
				for _, ip := range lanIPv6 {
					b.AAAAResource(rh, dnsmessage.AAAAResource{AAAA: ip.As16()})
				}
			} else {
				b.TXTResource(rh, dnsmessage.TXTResource{TXT: []string{txt}})
			}
			out, _ := b.Finish()
			pc.WriteTo(out, addr)
		}
	}()
	return netip.MustParseAddrPort(pc.LocalAddr().String())
}

// answersOf asks e for name and returns the answers, failing the test
// unless the response is NOERROR.
func answersOf(t *testing.T, e *Engine, name string, qt dnsmessage.Type) []dnsmessage.Resource {
	t.Helper()
	b := dnsmessage.NewBuilder(nil, dnsmessage.Header{ID: 7, RecursionDesired: true})
	b.StartQuestions()
	b.Question(dnsmessage.Question{Name: dnsmessage.MustNewName(name), Type: qt, Class: dnsmessage.ClassINET})
	q, _ := b.Finish()
	var p dnsmessage.Parser
	h, err := p.Start(e.answerDNS(q, "udp"))
	if err != nil {
		t.Fatalf("%v %s: %v", qt, name, err)
	}
	if h.RCode != dnsmessage.RCodeSuccess {
		t.Fatalf("%v %s: %v, want NOERROR", qt, name, h.RCode)
	}
	p.SkipAllQuestions()
	as, _ := p.AllAnswers()
	return as
}
