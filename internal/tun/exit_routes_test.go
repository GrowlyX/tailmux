//go:build darwin || windows

package tun

import (
	"errors"
	"net/netip"
	"testing"
)

// TestSetExitRoutes checks which failures count and that the result says
// whether IPv6 goes into the TUN.
func TestSetExitRoutes(t *testing.T) {
	fail := func(bad func(netip.Prefix) bool) func(netip.Prefix) error {
		return func(p netip.Prefix) error {
			if bad(p) {
				return errors.New("no route")
			}
			return nil
		}
	}
	none := func(netip.Prefix) bool { return false }
	is6 := func(p netip.Prefix) bool { return p.Addr().Is6() }
	is4 := func(p netip.Prefix) bool { return p.Addr().Is4() }
	for _, c := range []struct {
		name    string
		on      bool
		add     func(netip.Prefix) bool
		wantV6  bool
		wantErr bool
	}{
		{"all routes", true, none, true, false},
		{"no IPv6 routes", true, is6, false, false},
		{"one IPv6 half", true, func(p netip.Prefix) bool { return p == netip.MustParsePrefix("8000::/1") }, false, false},
		{"no IPv4 routes", true, is4, true, true},
		{"off", false, none, false, false},
	} {
		v6, err := setExitRoutes(c.on, fail(c.add), fail(none))
		if v6 != c.wantV6 || (err != nil) != c.wantErr {
			t.Errorf("%s: v6 %v, err %v; want v6 %v, error %v", c.name, v6, err, c.wantV6, c.wantErr)
		}
	}
}
