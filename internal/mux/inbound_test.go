package mux

import (
	"io"
	"net"
	"net/netip"
	"testing"
	"time"
)

// A service bound to one LAN address is found whichever address it is,
// not only when it's on the first interface.
func TestDialLANFindsEachAddress(t *testing.T) {
	ips, err := lanAddrs()
	if err != nil {
		t.Skip(err)
	}
	for _, ip := range ips {
		t.Run(ip.String(), func(t *testing.T) {
			ln, err := net.Listen("tcp", netip.AddrPortFrom(ip, 0).String())
			if err != nil {
				t.Fatal(err)
			}
			defer ln.Close()
			go func() {
				if c, err := ln.Accept(); err == nil {
					c.Close()
				}
			}()
			c, err := dialLAN(uint16(ln.Addr().(*net.TCPAddr).Port))
			if err != nil {
				// Some VM bridges allow a bind but cannot route back to
				// themselves. Verify the listener independently before
				// attributing a failure to the address search.
				probe, directErr := net.DialTimeout("tcp", ln.Addr().String(), 5*time.Second)
				if directErr != nil {
					t.Skipf("listener unreachable even by direct dial: %v", directErr)
				}
				probe.Close()
				t.Fatal(err)
			}
			c.Close()
		})
	}
}

func TestDialLANSkipsLoopback(t *testing.T) {
	if _, err := lanAddrs(); err != nil {
		t.Skip(err)
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	if c, err := dialLAN(uint16(ln.Addr().(*net.TCPAddr).Port)); err == nil {
		c.Close()
		t.Error("reached a 127.0.0.1-only service")
	}
}

// A device using a service here counts as use until it hangs up.
func TestForwardInboundCountsAsUse(t *testing.T) {
	ips, err := lanAddrs()
	if err != nil {
		t.Skip(err)
	}
	ln, err := net.Listen("tcp", netip.AddrPortFrom(ips[0], 0).String())
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go func() {
		if c, err := ln.Accept(); err == nil {
			_, _ = io.Copy(c, c)
			c.Close()
		}
	}()
	port := uint16(ln.Addr().(*net.TCPAddr).Port)
	if c, err := net.DialTimeout("tcp", ln.Addr().String(), 5*time.Second); err != nil {
		t.Skipf("listener unreachable even by direct dial: %v", err)
	} else {
		c.Close()
	}
	go func() {
		if c, err := ln.Accept(); err == nil {
			_, _ = io.Copy(c, c)
			c.Close()
		}
	}()

	var tn Tailnet
	handle, ok := tn.forwardInbound(netip.AddrPort{}, netip.AddrPortFrom(netip.MustParseAddr("100.64.0.1"), port))
	if !ok {
		t.Fatal("connection refused")
	}
	device, here := net.Pipe()
	done := make(chan struct{})
	go func() { handle(here); close(done) }()

	_ = device.SetDeadline(time.Now().Add(10 * time.Second))
	if _, err := device.Write([]byte("hi")); err != nil {
		t.Fatal(err)
	}
	if _, err := io.ReadFull(device, make([]byte, 2)); err != nil {
		t.Fatal(err)
	}
	if n := tn.traffic.inbound.Load(); n != 1 {
		t.Errorf("%d connections in use while one is open", n)
	}
	device.Close()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		t.Fatal("still open after the device hung up")
	}
	if n := tn.traffic.inbound.Load(); n != 0 {
		t.Errorf("%d connections in use after the device hung up", n)
	}
	if tn.traffic.used.Load() == 0 {
		t.Error("hanging up did not count as use")
	}
}
