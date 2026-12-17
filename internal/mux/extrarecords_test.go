package mux

import (
	"net/netip"
	"slices"
	"testing"
	"time"
)

// A tailnet that overrides local DNS (Headscale's default once nameservers
// are set) must still answer its ExtraRecords itself, as MagicDNS does,
// instead of asking the global nameservers, which return the public address.
func TestResolveExtraRecordsBeforeGlobalResolvers(t *testing.T) {
	want := netip.MustParseAddr("100.64.0.28")
	tn := &Tailnet{
		cfg: TailnetConfig{Name: "work"},
		// Unreachable (TEST-NET-1): reaching it means the record was skipped.
		splitRes:  map[string][]netip.AddrPort{globalResolvers: {netip.MustParseAddrPort("192.0.2.1:53")}},
		extraRecs: map[string][]netip.Addr{"gitlab.example.io": {want}},
	}
	ctx := t.Context()
	start := time.Now()
	for _, name := range []string{"gitlab.example.io", "GitLab.Example.io."} {
		ips, err := tn.Resolve(ctx, name)
		if err != nil {
			t.Fatalf("Resolve(%q): %v", name, err)
		}
		if !slices.Equal(ips, []netip.Addr{want}) {
			t.Fatalf("Resolve(%q) = %v, want [%v]", name, ips, want)
		}
	}
	if d := time.Since(start); d > time.Second {
		t.Fatalf("Resolve took %v; it should not have asked a nameserver", d)
	}
	if got := tn.extraRecord("other.example.io"); got != nil {
		t.Fatalf("extraRecord(other) = %v, want nil", got)
	}
}
