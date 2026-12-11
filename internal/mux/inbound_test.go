package mux

import (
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
