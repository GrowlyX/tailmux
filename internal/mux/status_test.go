package mux

import (
	"bytes"
	"encoding/json"
	"net/netip"
	"reflect"
	"strings"
	"testing"
	"time"

	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tailcfg"
	"tailscale.com/types/key"
	"tailscale.com/types/views"
)

// The reader takes its field names from the JSON, so check it against the
// real type: a field Tailscale renames must fail here, not go missing.
func TestReadStatus(t *testing.T) {
	routes := views.SliceOf([]netip.Prefix{netip.MustParsePrefix("10.0.0.0/24"), netip.MustParsePrefix("0.0.0.0/0")})
	want := map[string]peerStatus{
		"db": {
			ID: "n1", HostName: "DB", DNSName: "db.tail1234.ts.net.", Online: true, OS: "linux",
			TailscaleIPs:  []netip.Addr{netip.MustParseAddr("100.64.0.2"), netip.MustParseAddr("fd7a:115c:a1e0::2")},
			PrimaryRoutes: routes.AsSlice(),
		},
		"exit": {
			ID: "n2", HostName: "exit", DNSName: "exit.mullvad.ts.net.", ExitNodeOption: true,
			OS: "freebsd", LastSeen: time.Date(2026, 12, 31, 10, 0, 0, 0, time.UTC),
			TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.64.0.3")},
			Location:     &tailcfg.Location{Country: "Sweden", CountryCode: "SE", City: "Malmö", CityCode: "MMA", Priority: 7},
		},
	}
	st := &ipnstate.Status{
		Version:        "1.2.3",
		BackendState:   "Running",
		AuthURL:        "https://login.example/a/1",
		TailscaleIPs:   []netip.Addr{netip.MustParseAddr("100.64.0.1")},
		Self:           &ipnstate.PeerStatus{DNSName: "me.tail1234.ts.net.", HostName: "me"},
		ExitNodeStatus: &ipnstate.ExitNodeStatus{ID: "n2", Online: true},
		Health:         []string{"a {warning}", "another ]"},
		CurrentTailnet: &ipnstate.TailnetStatus{Name: "example.com", MagicDNSSuffix: "tail1234.ts.net"},
		CertDomains:    []string{"me.tail1234.ts.net"},
		Peer:           map[key.NodePublic]*ipnstate.PeerStatus{},
		User:           map[tailcfg.UserID]tailcfg.UserProfile{1: {LoginName: "a@example.com"}},
	}
	for _, p := range want {
		ps := &ipnstate.PeerStatus{
			ID: tailcfg.StableNodeID(p.ID), HostName: p.HostName, DNSName: p.DNSName, Online: p.Online,
			TailscaleIPs: p.TailscaleIPs, ExitNodeOption: p.ExitNodeOption, Location: p.Location,
			OS: p.OS, LastSeen: p.LastSeen, Addrs: []string{"192.0.2.1:41641"}, CapMap: tailcfg.NodeCapMap{"cap": nil},
		}
		if p.PrimaryRoutes != nil {
			ps.PrimaryRoutes = &routes
		}
		st.Peer[key.NewNode().Public()] = ps
	}
	encode := func(st *ipnstate.Status) *bytes.Buffer {
		var b bytes.Buffer
		e := json.NewEncoder(&b) // as the local API writes it
		e.SetIndent("", "\t")
		if err := e.Encode(st); err != nil {
			t.Fatal(err)
		}
		return &b
	}

	got := map[string]peerStatus{}
	ns, err := readStatus(encode(st), func(ps *peerStatus) { got[strings.ToLower(ps.HostName)] = *ps })
	if err != nil {
		t.Fatal(err)
	}
	if ns.BackendState != st.BackendState || ns.AuthURL != st.AuthURL || !reflect.DeepEqual(ns.TailscaleIPs, st.TailscaleIPs) {
		t.Errorf("status = %+v", ns)
	}
	if ns.Self == nil || ns.Self.DNSName != st.Self.DNSName {
		t.Errorf("self = %+v", ns.Self)
	}
	if ns.ExitNodeStatus == nil || ns.ExitNodeStatus.ID != "n2" {
		t.Errorf("exit node = %+v", ns.ExitNodeStatus)
	}
	if ns.CurrentTailnet == nil || ns.CurrentTailnet.MagicDNSSuffix != "tail1234.ts.net" {
		t.Errorf("tailnet = %+v", ns.CurrentTailnet)
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("devices = %+v, want %+v", got, want)
	}

	// Without devices, as with ?peers=false and before the first netmap.
	st.Peer, st.Self, st.ExitNodeStatus, st.CurrentTailnet = nil, nil, nil, nil
	for _, peer := range []func(*peerStatus){nil, func(*peerStatus) { t.Error("a device from nowhere") }} {
		ns, err := readStatus(encode(st), peer)
		if err != nil {
			t.Fatal(err)
		}
		if ns.BackendState != "Running" || ns.Self != nil || ns.ExitNodeStatus != nil || ns.CurrentTailnet != nil {
			t.Errorf("status = %+v", ns)
		}
	}

	for _, bad := range []string{``, `[]`, `{"BackendState": "Running"`, `{"Peer": []}`, `{"Peer": {"k": {"Online": 1}}}`} {
		if _, err := readStatus(strings.NewReader(bad), func(*peerStatus) {}); err == nil {
			t.Errorf("%q: no error", bad)
		}
	}
}
