package mux

import (
	"context"
	"net"
	"net/netip"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

// The TUN's DNS handler gives a lookup this long before it answers SERVFAIL.
const tunLookupBudget = 5 * time.Second

type serverReply int

const (
	replyNone serverReply = iota
	replyAddress
	replyNameError
)

func udpServer(t *testing.T, reply serverReply, delay time.Duration) netip.AddrPort {
	t.Helper()
	pc, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { pc.Close() })
	go func() {
		buf := make([]byte, 1500)
		for {
			n, from, err := pc.ReadFrom(buf)
			if err != nil {
				return
			}
			if reply == replyNone {
				continue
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
			rh := dnsmessage.Header{ID: h.ID, Response: true, RecursionAvailable: true}
			if reply == replyNameError {
				rh.RCode = dnsmessage.RCodeNameError
			}
			b := dnsmessage.NewBuilder(nil, rh)
			b.StartQuestions()
			b.Question(q)
			b.StartAnswers()
			if reply == replyAddress && q.Type == dnsmessage.TypeA {
				b.AResource(dnsmessage.ResourceHeader{Name: q.Name, Class: dnsmessage.ClassINET, TTL: 60}, dnsmessage.AResource{A: [4]byte{192, 0, 2, 1}})
			}
			msg, _ := b.Finish()
			time.AfterFunc(delay, func() { pc.WriteTo(msg, from) })
		}
	}()
	return netip.MustParseAddrPort(pc.LocalAddr().String())
}

func dialLoopback(ctx context.Context, network string, ap netip.AddrPort) (net.Conn, error) {
	var d net.Dialer
	return d.DialContext(ctx, network, ap.String())
}

func TestLookupViaUsesNextServerWhenFirstDropsQuery(t *testing.T) {
	silent := udpServer(t, replyNone, 0)
	working := udpServer(t, replyAddress, 0)

	ctx, cancel := context.WithTimeout(context.Background(), tunLookupBudget)
	defer cancel()
	start := time.Now()
	ips, err := lookupVia(ctx, "github.com", []netip.AddrPort{silent, working}, dialLoopback)
	if err != nil {
		t.Fatalf("lookup failed after %v: %v", time.Since(start).Round(time.Millisecond), err)
	}
	if want := netip.MustParseAddr("192.0.2.1"); len(ips) != 1 || ips[0] != want {
		t.Fatalf("got %v, want [%v]", ips, want)
	}
}

func TestLookupViaStopsAtDeadlineWhenNoServerAnswers(t *testing.T) {
	servers := []netip.AddrPort{udpServer(t, replyNone, 0), udpServer(t, replyNone, 0)}

	ctx, cancel := context.WithTimeout(context.Background(), tunLookupBudget)
	defer cancel()
	start := time.Now()
	if _, err := lookupVia(ctx, "github.com", servers, dialLoopback); err == nil {
		t.Fatal("lookup succeeded with no server answering")
	}
	if d := time.Since(start); d > tunLookupBudget+time.Second {
		t.Fatalf("lookup took %v, want about %v", d, tunLookupBudget)
	}
}

func TestLookupViaKeepsSlowAnswerWhileAskingOthers(t *testing.T) {
	const slowReply = 2500 * time.Millisecond
	servers := []netip.AddrPort{udpServer(t, replyAddress, slowReply), udpServer(t, replyNone, 0)}

	ctx, cancel := context.WithTimeout(context.Background(), tunLookupBudget)
	defer cancel()
	start := time.Now()
	if _, err := lookupVia(ctx, "github.com", servers, dialLoopback); err != nil {
		t.Fatalf("lookup failed after %v: %v", time.Since(start).Round(time.Millisecond), err)
	}
	if d := time.Since(start); d > slowReply+500*time.Millisecond {
		t.Fatalf("lookup took %v, want the first answer at about %v", d, slowReply)
	}
}

func TestLookupViaStopsWithoutCallerDeadline(t *testing.T) {
	servers := []netip.AddrPort{udpServer(t, replyNone, 0), udpServer(t, replyNone, 0)}

	start := time.Now()
	if _, err := lookupVia(context.Background(), "github.com", servers, dialLoopback); err == nil {
		t.Fatal("lookup succeeded with no server answering")
	}
	if d := time.Since(start); d > lookupBudget+time.Second {
		t.Fatalf("lookup took %v, want about %v", d, lookupBudget)
	}
}

func TestLookupViaReportsTimeoutWhenOneServerSaysNoSuchName(t *testing.T) {
	servers := []netip.AddrPort{udpServer(t, replyNameError, 0), udpServer(t, replyNone, 0)}

	ctx, cancel := context.WithTimeout(context.Background(), tunLookupBudget)
	defer cancel()
	_, err := lookupVia(ctx, "github.com", servers, dialLoopback)
	if err == nil || IsNotFound(err) {
		t.Fatalf("got %v, want a timeout so the TUN answers SERVFAIL and not NXDOMAIN", err)
	}
}
