package tun

import (
	"context"
	"io"
	"net"
	"net/http"
	"net/netip"
	"slices"
	"testing"
	"time"

	"github.com/GrowlyX/tailmux/internal/mux"
	"github.com/tailscale/wireguard-go/tun"
	"github.com/tailscale/wireguard-go/tun/tuntest"
	"golang.org/x/net/dns/dnsmessage"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
)

// TestStartOn runs tailmux on a device it doesn't configure, the way the
// iOS packet tunnel does: routes and DNS arrive as Settings, and names
// and traffic work through the device.
func TestStartOn(t *testing.T) {
	if testing.Short() {
		t.Skip("spins up three tailnets")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	m, cfg, _ := startMux(t, ctx)

	got := make(chan Settings, 16)
	ct := tuntest.NewChannelTUN()
	sys, err := StartOn(ctx, m, cfg, ct.TUN(), func(s Settings) { got <- s })
	if err != nil {
		t.Fatal(err)
	}
	defer sys.Close()

	fake := sys.FakeIPs()
	var s Settings
	for s.DNS != fake.DNS() || len(s.Domains) == 0 {
		select {
		case s = <-got:
		case <-ctx.Done():
			t.Fatalf("no settings with DNS; last %+v", s)
		}
	}
	if s.FakeRange != fake.Prefix() || s.Gateway != fake.Gateway() || s.MTU != cfg.TUN.MTU {
		t.Errorf("addressing: %+v", s)
	}
	if !slices.Contains(s.Routes, fake.Prefix()) {
		t.Errorf("routes %v lack the fake range", s.Routes)
	}
	if !slices.ContainsFunc(s.Routes, func(p netip.Prefix) bool {
		return p.Bits() == 32 && p.Addr().Is4() && !fake.Prefix().Contains(p.Addr())
	}) {
		t.Errorf("routes %v lack the devices' own addresses", s.Routes)
	}
	for _, tn := range []string{"alpha", "bravo", "charlie"} {
		if !slices.Contains(s.Domains, tn) {
			t.Errorf("domains %v lack %q", s.Domains, tn)
		}
	}

	os := osStack(t, ctx, ct)
	c, err := gonet.DialUDP(os, nil, &tcpip.FullAddress{Addr: tcpip.AddrFrom4(s.DNS.As4()), Port: 53}, ipv4.ProtocolNumber)
	if err != nil {
		t.Fatal(err)
	}
	ip, rc := dnsQuery(t, c, "web.bravo.")
	// Names nobody claims come here while the OS applies new settings.
	if _, rc := dnsQuery(t, c, "example.com."); rc != dnsmessage.RCodeServerFailure {
		t.Errorf("example.com: %v, want an answer worth retrying", rc)
	}
	c.Close()
	if rc != dnsmessage.RCodeSuccess || !s.FakeRange.Contains(ip) {
		t.Fatalf("web.bravo: %v %v", ip, rc)
	}
	hc := &http.Client{Timeout: 20 * time.Second, Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return gonet.DialContextTCP(ctx, os, full(ip, 80), ipv4.ProtocolNumber)
		},
	}}
	resp, err := hc.Get("http://web.bravo/")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "bravo web" {
		t.Errorf("web.bravo: %q", body)
	}
}

// A failed read must return control to the provider, not start a retry
// loop against an already consumed device.
type lostDevice struct{ tun.Device }

func (lostDevice) Read([]byte, []tun.ReadPacket) (int, error) { return 0, io.ErrClosedPipe }

func TestExternalDeviceLoss(t *testing.T) {
	cfg := &mux.Config{StateDir: t.TempDir(), Tailnets: []mux.TailnetConfig{{Name: "lab"}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := mux.New(cfg, mux.Options{MemStore: true})
	defer m.Close()
	s, err := StartOn(t.Context(), m, cfg, lostDevice{tuntest.NewChannelTUN().TUN()}, func(Settings) {})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	select {
	case <-s.Done():
	case <-time.After(3 * time.Second):
		t.Fatal("device loss never reached owner")
	}
}

func TestExternalCloseDrainsSettings(t *testing.T) {
	e := &externalOS{apply: func(Settings) { t.Error("late settings callback") }, dns: netip.MustParseAddr("198.18.0.53")}
	e.changed()
	e.close("")
	e.flush()
	e.changed()
	if e.timer != nil {
		t.Fatal("timer rearmed after close")
	}
}

// The packet tunnel routes both families while an exit node is on, so
// DNS answers must keep IPv6 addresses then, and Settings must ask for it.
func TestExternalExitCarriesIPv6(t *testing.T) {
	cfg := &mux.Config{StateDir: t.TempDir(), Tailnets: []mux.TailnetConfig{{Name: "lab"}},
		ExitNode: &mux.ExitNodeConfig{Tailnet: "lab", Node: "gw"}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := mux.New(cfg, mux.Options{MemStore: true})
	defer m.Close()
	got := make(chan Settings, 16)
	s, err := StartOn(t.Context(), m, cfg, tuntest.NewChannelTUN().TUN(), func(s Settings) { got <- s })
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	check := func(on bool) {
		t.Helper()
		timeout := time.After(5 * time.Second)
		for {
			select {
			case st := <-got:
				if st.Exit != on {
					continue
				}
			case <-timeout:
				t.Fatalf("no settings with exit %v", on)
			}
			break
		}
		if s.ExitActive() != on || s.ExitIPv6() != on || s.exitLeaksIPv6() {
			t.Errorf("exit %v: active %v, IPv6 %v, leaks %v", on, s.ExitActive(), s.ExitIPv6(), s.exitLeaksIPv6())
		}
	}
	check(true)
	if _, err := m.SetExitNode(t.Context(), "", ""); err != nil {
		t.Fatal(err)
	}
	check(false)
}
