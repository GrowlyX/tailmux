package tun

import (
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/GrowlyX/tailmux/internal/mux"
)

// fakeRouteTable stands in for /sbin/route, keyed by everything after
// the add/delete command.
type fakeRouteTable struct {
	routes map[string]bool
	fail   error
}

func (f *fakeRouteTable) run(args ...string) error {
	if f.fail != nil {
		return f.fail
	}
	cmd, key := args[2], strings.Join(args[3:], " ")
	switch {
	case cmd == "add" && f.routes[key]:
		return errors.New("route: writing to routing socket: " + routeExists)
	case cmd == "delete" && !f.routes[key]:
		return errors.New("route: writing to routing socket: " + routeMissing)
	}
	f.routes[key] = cmd == "add"
	return nil
}

func (f *fakeRouteTable) has(r scopedDefault) bool {
	return f.routes[strings.Join([]string{r.family, "default", r.gateway, "-ifscope", r.ifname}, " ")]
}

func TestDarwinPin(t *testing.T) {
	table := &fakeRouteTable{routes: map[string]bool{}}
	old := runRoute
	runRoute = table.run
	oldDir := resolverDir
	resolverDir = t.TempDir()
	t.Cleanup(func() { runRoute, resolverDir = old, oldDir })
	useFakeDynamicStore(t)

	wired := scopedDefault{family: "-inet", gateway: "192.168.50.1", ifname: "en15"}
	wifi := scopedDefault{family: "-inet", gateway: "10.244.0.1", ifname: "en0"}
	foreign := scopedDefault{family: "-inet", gateway: "10.0.0.1", ifname: "en7"}
	table.routes["-inet default 10.0.0.1 -ifscope en7"] = true
	d := &darwinOS{}

	if err := d.pin([]scopedDefault{wired, foreign}); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(d.pinned, []scopedDefault{wired}) {
		t.Fatalf("pinned = %v; want only the route tailmux added", d.pinned)
	}

	delete(table.routes, "-inet default 192.168.50.1 -ifscope en15")
	if err := d.pin([]scopedDefault{wired}); err != nil || !table.has(wired) {
		t.Fatalf("route flushed by the OS not restored: %v", err)
	}
	if !slices.Equal(d.pinned, []scopedDefault{wired}) {
		t.Fatalf("pinned = %v; restored route lost ownership", d.pinned)
	}

	if err := d.pin([]scopedDefault{wifi}); err != nil || table.has(wired) || !table.has(wifi) {
		t.Fatalf("primary change: wired=%v wifi=%v err=%v", table.has(wired), table.has(wifi), err)
	}

	table.fail = errors.New("route: permission denied")
	if err := d.pin([]scopedDefault{wifi}); err == nil {
		t.Fatal("failed repair not reported")
	}
	if !slices.Equal(d.pinned, []scopedDefault{wifi}) {
		t.Fatalf("pinned = %v; failed repair lost ownership", d.pinned)
	}
	if err := d.pin(nil); err == nil {
		t.Fatal("failed removal not reported")
	}
	if !slices.Equal(d.pinned, []scopedDefault{wifi}) {
		t.Fatalf("pinned = %v; failed removal lost ownership", d.pinned)
	}
	if err := d.pin([]scopedDefault{{family: "-inet6", gateway: "fe80::1%en15", ifname: "en15"}}); !errors.Is(err, table.fail) || strings.Contains(err.Error(), "fe80") {
		t.Fatalf("pin = %v; want only the IPv4 removal error", err)
	}

	table.fail = nil
	if err := d.close("utun9"); err != nil || table.has(wifi) {
		t.Fatalf("close left the route behind: %v", err)
	}
	if !table.has(foreign) {
		t.Fatal("close removed another program's route")
	}
}

func TestDarwinSearchDomains(t *testing.T) {
	old, oldRC := resolverDir, resolvConfPath
	resolverDir = t.TempDir()
	resolvConfPath = filepath.Join(t.TempDir(), "resolv.conf")
	t.Cleanup(func() { resolverDir, resolvConfPath = old, oldRC })
	useFakeDynamicStore(t)
	d := darwinOS{}
	server := netip.MustParseAddr("198.18.0.53")
	path := filepath.Join(resolverDir, searchResolverFile)
	foreign := filepath.Join(resolverDir, "search.tailscale")
	foreignBody := "# owned by another VPN\nsearch other.ts.net\n"
	if err := os.WriteFile(foreign, []byte(foreignBody), 0o644); err != nil {
		t.Fatal(err)
	}

	set := func(domains, search []string) {
		t.Helper()
		if ok, err := d.setDNS("utun9", domains, search, server); !ok || err != nil {
			t.Fatalf("setDNS = %v, %v", ok, err)
		}
		if !d.dnsIntact("utun9", domains, search) {
			t.Fatal("DNS configuration not intact")
		}
	}
	check := func(want string) {
		t.Helper()
		b, err := os.ReadFile(path)
		if err != nil || string(b) != resolverMarker+want {
			t.Fatalf("search file = %q, %v", b, err)
		}
	}
	set([]string{"home", "work"}, []string{"work", "home"})
	check("search work home\n")
	for _, port := range []uint16{10531, 0} {
		d.resolverPort = port
		set([]string{"home", "work"}, []string{"work", "home"})
		want := resolverMarker + "nameserver 198.18.0.53\n"
		if port != 0 {
			want += "port 10531\n"
		}
		if got, err := os.ReadFile(filepath.Join(resolverDir, "work")); err != nil || string(got) != want {
			t.Fatalf("resolver port %d: %q, %v", port, got, err)
		}
	}
	// Reordering search domains must not depend on alphabetically sorted claims.
	set([]string{"home", "work"}, []string{"home", "work"})
	check("search home work\n")
	if d.dnsIntact("utun9", []string{"home", "work"}, []string{"work", "home"}) {
		t.Fatal("stale search order accepted")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if d.dnsIntact("utun9", []string{"home", "work"}, []string{"home", "work"}) {
		t.Fatal("missing search file accepted")
	}
	set([]string{"home"}, []string{"home"})
	check("search home\n")
	if _, err := os.Stat(filepath.Join(resolverDir, "work")); !os.IsNotExist(err) {
		t.Fatal("disabled tailnet resolver left behind")
	}
	set(nil, nil)
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("empty search list left behind")
	}
	set([]string{"work"}, []string{"work"})
	if err := d.close("utun9"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("search file left behind on close")
	}
	set([]string{"work"}, []string{"work"})
	if _, err := newOSConfig(mux.TUNConfig{}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("search file left behind after crash cleanup")
	}
	b, err := os.ReadFile(foreign)
	if err != nil || string(b) != foreignBody {
		t.Fatal("another VPN's resolver changed")
	}
	// Never overwrite or delete a foreign file, even at our reserved filename.
	if err := os.WriteFile(path, []byte(foreignBody), 0o644); err != nil {
		t.Fatal(err)
	}
	if ok, err := d.setDNS("utun9", []string{"work"}, []string{"work"}, server); ok || err == nil {
		t.Fatal("foreign search file accepted")
	}
	d.close("utun9")
	b, err = os.ReadFile(path)
	if err != nil || string(b) != foreignBody {
		t.Fatal("foreign search file changed")
	}
	for _, search := range []string{"", "work\nsearch attacker", "../work", "work home"} {
		if _, err := d.setDNS("utun9", nil, []string{search}, server); err == nil {
			t.Fatalf("accepted unsafe search suffix %q", search)
		}
	}
}

// TestDarwinResolvConf takes over a symlinked /etc/resolv.conf, as
// macOS has it, and puts the symlink back.
func TestDarwinResolvConf(t *testing.T) {
	old, oldRC := resolverDir, resolvConfPath
	resolverDir = t.TempDir()
	etc, run := t.TempDir(), t.TempDir()
	resolvConfPath = filepath.Join(etc, "resolv.conf")
	t.Cleanup(func() { resolverDir, resolvConfPath = old, oldRC })
	useFakeDynamicStore(t)
	target := filepath.Join(run, "resolv.conf")
	if err := os.WriteFile(target, []byte("search lan\nnameserver 192.168.1.1\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, resolvConfPath); err != nil {
		t.Fatal(err)
	}
	server := netip.MustParseAddr("198.18.0.53")
	domains := []string{"home", "ts.net"}

	o, err := newOSConfig(mux.TUNConfig{ResolvConf: true})
	if err != nil {
		t.Fatal(err)
	}
	d := o.(*darwinOS)
	if ok, err := d.setDNS("utun9", domains, nil, server); !ok || err != nil {
		t.Fatalf("setDNS = %v, %v", ok, err)
	}
	b, err := os.ReadFile(resolvConfPath)
	if err != nil || !strings.Contains(string(b), "\nnameserver 198.18.0.53\n") || !strings.Contains(string(b), "\nsearch lan\n") {
		t.Fatalf("resolv.conf = %q, %v", b, err)
	}
	if _, err := os.Stat(filepath.Join(resolverDir, "home")); err != nil {
		t.Fatalf("per-domain resolver missing: %v", err)
	}
	want := []netip.AddrPort{netip.MustParseAddrPort("192.168.1.1:53")}
	if ups := d.dnsUpstreams(); !slices.Equal(ups, want) {
		t.Fatalf("upstreams = %v, want %v", ups, want)
	}
	if !d.dnsIntact("utun9", domains, nil) {
		t.Fatal("DNS configuration not intact")
	}
	// configd follows the network through the symlink, now the backup.
	if err := os.WriteFile(target, []byte("nameserver 10.0.0.1\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	d.setDNS("utun9", domains, nil, server)
	want = []netip.AddrPort{netip.MustParseAddrPort("10.0.0.1:53")}
	if ups := d.dnsUpstreams(); !slices.Equal(ups, want) {
		t.Fatalf("upstreams after a network change = %v, want %v", ups, want)
	}
	// configd lists only tailmux while it is the default resolver, and
	// may not have caught up when that ends.
	d.setDNS("utun9", append(domains, rootDomain), nil, server)
	if err := os.WriteFile(target, []byte("nameserver 198.18.0.53\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	d.setDNS("utun9", domains, nil, server)
	if ups := d.dnsUpstreams(); !slices.Equal(ups, want) {
		t.Fatalf("upstreams while configd lists only tailmux = %v, want %v", ups, want)
	}

	restored := func(when string) {
		t.Helper()
		if dst, err := os.Readlink(resolvConfPath); err != nil || dst != target {
			t.Fatalf("%s: resolv.conf -> %q, %v; want the symlink back", when, dst, err)
		}
		if d.dnsUpstreams() != nil {
			t.Fatalf("%s: still forwarding", when)
		}
	}
	if _, err := d.setDNS("utun9", nil, nil, server); err != nil {
		t.Fatal(err)
	}
	restored("no tailnet domains")
	d.setDNS("utun9", domains, nil, server)
	if err := d.close("utun9"); err != nil {
		t.Fatal(err)
	}
	restored("close")
	d.setDNS("utun9", domains, nil, server)
	if _, err := newOSConfig(mux.TUNConfig{}); err != nil { // after a crash
		t.Fatal(err)
	}
	if dst, err := os.Readlink(resolvConfPath); err != nil || dst != target {
		t.Fatalf("after a crash: resolv.conf -> %q, %v", dst, err)
	}

	// Off by default.
	o, _ = newOSConfig(mux.TUNConfig{})
	o.setDNS("utun9", domains, nil, server)
	if dst, err := os.Readlink(resolvConfPath); err != nil || dst != target {
		t.Fatalf("taken over without resolv_conf: %q, %v", dst, err)
	}
}

// fakeDynamicStore stands in for scutil, keeping what is set as scutil
// prints it.
type fakeDynamicStore map[string]string

func (s fakeDynamicStore) run(cmds ...string) string {
	var dict string
	for _, c := range cmds {
		cmd, arg, _ := strings.Cut(c, " ")
		key, val, _ := strings.Cut(arg, " * ")
		switch cmd {
		case "d.add":
			dict += key + " : <array> {\n  0 : " + val + "\n}\n"
		case "set":
			s[arg] = dict
		case "remove":
			delete(s, arg)
		case "show":
			return s[arg]
		}
	}
	return ""
}

func useFakeDynamicStore(t *testing.T) fakeDynamicStore {
	store := fakeDynamicStore{}
	old := runScutil
	runScutil = store.run
	t.Cleanup(func() { runScutil = old })
	return store
}

func TestDarwinDefaultResolver(t *testing.T) {
	old := resolverDir
	resolverDir = t.TempDir()
	t.Cleanup(func() { resolverDir = old })
	store := useFakeDynamicStore(t)
	d := darwinOS{}
	server := netip.MustParseAddr("198.18.0.53")
	all := []string{"work", rootDomain}

	if ok, err := d.setDNS("utun9", all, nil, server); !ok || err != nil || !slices.Equal(scutilServers(store[defaultResolverKey]), []netip.AddrPort{netip.AddrPortFrom(server, dnsPort)}) {
		t.Fatalf("setDNS = %v, %v; default resolver %q", ok, err, store[defaultResolverKey])
	}
	if !strings.Contains(store[defaultResolverKey], `SupplementalMatchDomains : <array> {
  0 : ""`) || !d.dnsIntact("utun9", all, nil) {
		t.Fatalf("default resolver doesn't match every name: %q", store[defaultResolverKey])
	}
	delete(store, defaultResolverKey)
	if d.dnsIntact("utun9", all, nil) {
		t.Fatal("lost default resolver accepted")
	}
	d.setDNS("utun9", all, nil, server)
	if d.setDNS("utun9", []string{"work"}, nil, server); store[defaultResolverKey] != "" {
		t.Fatal("default resolver left behind without an exit node")
	}
	d.setDNS("utun9", all, nil, server)
	if d.close("utun9"); store[defaultResolverKey] != "" {
		t.Fatal("default resolver left behind on close")
	}
}

func TestDarwinLocalDNS(t *testing.T) {
	store := useFakeDynamicStore(t)
	d := darwinOS{}
	self := netip.MustParseAddr("198.18.0.53")
	servers := func(addrs ...string) []netip.AddrPort {
		var out []netip.AddrPort
		for _, a := range addrs {
			out = append(out, netip.AddrPortFrom(netip.MustParseAddr(a), dnsPort))
		}
		return out
	}
	// An IPv6-only network has no IPv4 primary service.
	store[primaryIPv6Key] = "<dictionary> {\n  PrimaryInterface : en0\n  PrimaryService : B6F2\n}"
	store["State:/Network/Service/B6F2/DNS"] = "SearchDomains : <array> {\n  0 : localdomain\n}\nServerAddresses : <array> {\n  0 : 2001:db8::53\n  1 : 2001:db8::54\n}"
	// With tailmux as the default resolver, the global entry is tailmux.
	store["State:/Network/Global/DNS"] = "ServerAddresses : <array> {\n  0 : 198.18.0.53\n}"
	if got := d.localDNS(self); !slices.Equal(got, servers("2001:db8::53", "2001:db8::54")) {
		t.Fatalf("localDNS = %v; want the primary service's", got)
	}
	store["Setup:/Network/Service/B6F2/DNS"] = "ServerAddresses : <array> {\n  0 : 9.9.9.9\n}"
	if got := d.localDNS(self); !slices.Equal(got, servers("9.9.9.9")) {
		t.Fatalf("localDNS = %v; want the one set by hand", got)
	}
}

func TestParseRouteGet(t *testing.T) {
	out := `   route to: default
destination: default
       mask: default
    gateway: 192.168.50.1
  interface: en15
      flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
 recvpipe  sendpipe  ssthresh  rtt,msec    rttvar  hopcount      mtu     expire
       0         0         0         0         0         0      1500         0
`
	got, ok := parseRouteGet("-inet", out)
	want := scopedDefault{family: "-inet", gateway: "192.168.50.1", ifname: "en15"}
	if !ok || got != want {
		t.Fatalf("parseRouteGet = %+v, %v; want %+v", got, ok, want)
	}
	if _, ok := parseRouteGet("-inet", "   route to: default\n  interface: ppp0\n"); ok {
		t.Fatal("route without a gateway accepted")
	}
}

func TestDarwinSetDNSSkipsUnchangedFiles(t *testing.T) {
	old, oldRC := resolverDir, resolvConfPath
	resolverDir = t.TempDir()
	resolvConfPath = filepath.Join(t.TempDir(), "resolv.conf")
	t.Cleanup(func() { resolverDir, resolvConfPath = old, oldRC })
	useFakeDynamicStore(t)

	d := darwinOS{}
	server := netip.MustParseAddr("198.18.0.53")
	domains := []string{"home", "work"}
	search := []string{"work", "home"}
	if ok, err := d.setDNS("utun9", domains, search, server); !ok || err != nil {
		t.Fatalf("initial setDNS = %v, %v", ok, err)
	}

	past := time.Date(2020, 1, 2, 3, 4, 5, 0, time.UTC)
	files := []string{
		filepath.Join(resolverDir, searchResolverFile),
		filepath.Join(resolverDir, "home"),
		filepath.Join(resolverDir, "work"),
	}
	for _, f := range files {
		if err := os.Chtimes(f, past, past); err != nil {
			t.Fatal(err)
		}
	}

	if ok, err := d.setDNS("utun9", domains, search, server); !ok || err != nil {
		t.Fatalf("repeat setDNS = %v, %v", ok, err)
	}
	for _, f := range files {
		fi, err := os.Stat(f)
		if err != nil {
			t.Fatal(err)
		}
		if !fi.ModTime().Equal(past) {
			t.Fatalf("unchanged resolver file %s was rewritten (mtime=%v, want %v)", filepath.Base(f), fi.ModTime(), past)
		}
	}
}
