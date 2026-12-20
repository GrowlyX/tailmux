package tun

import (
	"bytes"
	"errors"
	"fmt"
	"log"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"tailscale.com/util/dnsname"

	"github.com/GrowlyX/tailmux/internal/mux"
)

const defaultTUNName = "utun"

// resolverDir holds macOS per-domain resolver files (man 5 resolver).
// mDNSResponder picks up changes on its own.
var resolverDir = "/etc/resolver"

const searchResolverFile = "search.tailmux"

// resolvConfPath is a symlink to /var/run/resolv.conf, which configd
// keeps listing the network's nameservers.
var resolvConfPath = "/etc/resolv.conf"

const resolverMarker = "# managed by tailmux; removed when it stops\n"

// defaultResolverKey sends every name to tailmux: an empty supplemental
// match domain ranks it ahead of the network's own resolver.
const defaultResolverKey = "State:/Network/Service/tailmux/DNS"

const (
	primaryIPv4Key = "State:/Network/Global/IPv4"
	primaryIPv6Key = "State:/Network/Global/IPv6"
)

const dnsPort = 53

const (
	routeExists  = "File exists"
	routeMissing = "not in table"
)

type darwinOS struct {
	resolverPort uint16
	// pinned are the scoped default routes setExit added.
	pinned []scopedDefault
	// rc, if set, points /etc/resolv.conf at tailmux. mDNSResponder
	// ignores that file, but dig, host, nslookup and programs with their
	// own resolver read it.
	rc *resolvConf
}

// scopedDefault is a default route that only sockets bound to ifname use.
type scopedDefault struct {
	family, gateway, ifname string
}

func newOSConfig(cfg mux.TUNConfig) (osConfig, error) {
	d := &darwinOS{resolverPort: cfg.ResolverPort}
	d.removeResolvers() // leftovers from a crash
	runScutil("remove " + defaultResolverKey)
	rc := newResolvConf(resolvConfPath)
	if err := rc.restore(); err != nil {
		log.Printf("tun: restore /etc/resolv.conf: %v", err)
	}
	if cfg.ResolvConf {
		d.rc = rc
	}
	return d, nil
}

// tunIPv6 is the utun's IPv6 address. macOS only routes IPv6 into an
// interface that has one, and an exit node needs ::/1 and 8000::/1 there,
// or IPv6 would leave directly. A unique local address that nothing else
// uses; the stack behind the TUN answers for every destination anyway.
var tunIPv6 = netip.MustParseAddr("fd74:6d78:7475:6e::1")

func (darwinOS) up(ifname string, gw netip.Addr, fake netip.Prefix, mtu int) error {
	if err := run("/sbin/ifconfig", ifname, "inet", gw.String(), gw.String(), "netmask", "255.255.255.255", "mtu", itoa(mtu), "up"); err != nil {
		return err
	}
	// Not fatal: without it only the exit node's IPv6 halves fail, and
	// setExit reports that.
	if err := run("/sbin/ifconfig", ifname, "inet6", tunIPv6.String(), "prefixlen", "128", "alias"); err != nil && !strings.Contains(err.Error(), routeExists) {
		log.Printf("tun: IPv6 address on %s: %v", ifname, err)
	}
	return darwinOS{}.addRoute(ifname, fake)
}

func family(p netip.Prefix) string {
	if p.Addr().Is4() {
		return "-inet"
	}
	return "-inet6"
}

func (darwinOS) addRoute(ifname string, p netip.Prefix) error {
	err := run("/sbin/route", "-q", "-n", "add", family(p), "-net", p.String(), "-interface", ifname)
	if err != nil && strings.Contains(err.Error(), routeExists) {
		// Already there: either ours (re-applying) or the official
		// client's for the same subnet. Point it at us.
		return run("/sbin/route", "-q", "-n", "change", family(p), "-net", p.String(), "-interface", ifname)
	}
	return err
}

func (darwinOS) delRoute(ifname string, p netip.Prefix) error {
	return run("/sbin/route", "-q", "-n", "delete", family(p), "-net", p.String(), "-interface", ifname)
}

// setExit relies on tailscale's netns binding tsnet's sockets to the
// default route's interface (IP_BOUND_IF). Bound sockets ignore the
// halves only if that interface has its own scoped default route, and
// macOS gives one to every interface except the primary.
func (d *darwinOS) setExit(ifname string, on bool) (bool, error) {
	var want []scopedDefault
	if on {
		want = primaryDefaults()
	}
	// The halves go in even if pinning fails, so exit traffic fails
	// instead of leaving directly.
	pinErr := d.pin(want)
	v6, err := setExitRoutes(on,
		func(p netip.Prefix) error { return d.addRoute(ifname, p) },
		func(p netip.Prefix) error { return d.delRoute(ifname, p) })
	return v6, errors.Join(pinErr, err)
}

func primaryDefaults() []scopedDefault {
	var out []scopedDefault
	for _, family := range []string{"-inet", "-inet6"} {
		b, err := exec.Command("/sbin/route", "-n", "get", family, "default").Output()
		if err != nil {
			continue
		}
		if r, ok := parseRouteGet(family, string(b)); ok {
			out = append(out, r)
		}
	}
	return out
}

// parseRouteGet reads the output of `route -n get default`.
func parseRouteGet(family, out string) (scopedDefault, bool) {
	r := scopedDefault{family: family}
	for _, line := range strings.Split(out, "\n") {
		key, val, ok := strings.Cut(strings.TrimSpace(line), ":")
		if !ok {
			continue
		}
		switch key {
		case "gateway":
			r.gateway = strings.TrimSpace(val)
		case "interface":
			r.ifname = strings.TrimSpace(val)
		}
	}
	return r, r.gateway != "" && r.ifname != ""
}

// pin adds the scoped default routes in want and removes the ones it
// added before that aren't. Routes that were already there aren't ours.
// Only IPv4 errors count, as with the halves.
func (d *darwinOS) pin(want []scopedDefault) error {
	var errs []error
	var pinned []scopedDefault
	for _, r := range d.pinned {
		if slices.Contains(want, r) {
			continue
		}
		if err := r.route("delete"); err != nil && !strings.Contains(err.Error(), routeMissing) {
			pinned = append(pinned, r)
			errs = append(errs, err)
		}
	}
	for _, r := range want {
		err := r.route("add")
		if err == nil || slices.Contains(d.pinned, r) {
			pinned = append(pinned, r)
		}
		switch {
		case err == nil, strings.Contains(err.Error(), routeExists):
		case r.family == "-inet":
			errs = append(errs, err)
		default:
			log.Printf("tun: exit node: no IPv6 scoped default route: %v", err)
		}
	}
	d.pinned = pinned
	return errors.Join(errs...)
}

// runRoute is /sbin/route; tests replace it.
var runRoute = func(args ...string) error { return run("/sbin/route", args...) }

func (r scopedDefault) route(cmd string) error {
	return runRoute("-q", "-n", cmd, r.family, "default", r.gateway, "-ifscope", r.ifname)
}

func (d darwinOS) setDNS(ifname string, domains, searchDomains []string, server netip.Addr) (bool, error) {
	if err := os.MkdirAll(resolverDir, 0o755); err != nil {
		return false, err
	}
	searchBody, err := searchResolverBody(searchDomains)
	if err != nil {
		return false, err
	}
	for _, dom := range domains {
		if dom == searchResolverFile {
			return false, fmt.Errorf("DNS domain %q is reserved for search domains", dom)
		}
	}
	want := map[string]bool{}
	if len(searchDomains) > 0 {
		path := filepath.Join(resolverDir, searchResolverFile)
		cur, err := os.ReadFile(path)
		if err != nil && !os.IsNotExist(err) {
			return false, err
		}
		if err == nil && !bytes.HasPrefix(cur, []byte(resolverMarker)) {
			return false, fmt.Errorf("DNS search resolver %s is not owned by tailmux", path)
		}
		// Rewriting an identical file still makes configd announce a
		// network change to every app, so only write what differs.
		if !bytes.Equal(cur, searchBody) {
			if err := os.WriteFile(path, searchBody, 0o644); err != nil {
				return false, err
			}
		}
		want[searchResolverFile] = true
	}
	body := []byte(resolverMarker + "nameserver " + server.String() + "\n")
	if d.resolverPort != 0 {
		body = append(body, []byte("port "+itoa(int(d.resolverPort))+"\n")...)
	}
	for _, dom := range domains {
		// /etc/resolver has no form for the root domain.
		if dom == "" || dom == rootDomain || strings.ContainsAny(dom, "/\\") {
			continue
		}
		want[dom] = true
		path := filepath.Join(resolverDir, dom)
		if cur, err := os.ReadFile(path); err == nil && (bytes.Equal(cur, body) || !bytes.HasPrefix(cur, []byte(resolverMarker))) {
			continue // unchanged, or someone else's file to leave alone
		}
		if err := os.WriteFile(path, body, 0o644); err != nil {
			return false, err
		}
	}
	d.removeResolvers(want)
	allDNS := slices.Contains(domains, rootDomain)
	if !allDNS {
		runScutil("remove " + defaultResolverKey)
	}
	if d.rc != nil {
		if len(domains) == 0 {
			return true, d.rc.restore()
		}
		if err := d.rc.set(server); err != nil {
			return true, err
		}
	}
	if allDNS {
		out := runScutil("d.init", "d.add ServerAddresses * "+server.String(), `d.add SupplementalMatchDomains * ""`, "set "+defaultResolverKey)
		if out != "" {
			return false, fmt.Errorf("scutil set %s: %s", defaultResolverKey, out)
		}
	}
	return true, nil
}

func (d darwinOS) dnsIntact(_ string, domains, searchDomains []string) bool {
	if d.rc != nil && len(domains) > 0 && !d.rc.intact() {
		return false
	}
	for _, dom := range domains {
		if dom == rootDomain {
			if len(scutilServers(runScutil("show "+defaultResolverKey))) == 0 {
				return false
			}
			continue
		}
		b, err := os.ReadFile(filepath.Join(resolverDir, dom))
		if err != nil {
			return false
		}
		if !bytes.HasPrefix(b, []byte(resolverMarker)) {
			continue // someone else's file; setDNS leaves those alone too
		}
	}
	body, err := searchResolverBody(searchDomains)
	if err != nil {
		return false
	}
	b, err := os.ReadFile(filepath.Join(resolverDir, searchResolverFile))
	if len(searchDomains) > 0 {
		return err == nil && bytes.Equal(b, body)
	}
	return os.IsNotExist(err) || (err == nil && !bytes.HasPrefix(b, []byte(resolverMarker)))
}

func searchResolverBody(domains []string) ([]byte, error) {
	for _, dom := range domains {
		if err := dnsname.ValidLabel(dom); err != nil {
			return nil, fmt.Errorf("invalid DNS search domain %q: %w", dom, err)
		}
	}
	return []byte(resolverMarker + "search " + strings.Join(domains, " ") + "\n"), nil
}

// dnsUpstreams are the nameservers to forward other names to while
// /etc/resolv.conf sends every lookup to tailmux.
func (d darwinOS) dnsUpstreams() []netip.AddrPort {
	if d.rc == nil {
		return nil
	}
	return d.rc.dnsUpstreams()
}

// flushDNS clears the system resolver cache, including failures cached
// while tailnets were still reconnecting.
func (darwinOS) flushDNS() {
	exec.Command("/usr/bin/dscacheutil", "-flushcache").Run()
	exec.Command("/usr/bin/killall", "-HUP", "mDNSResponder").Run()
}

// removeResolvers deletes tailmux's resolver files except those in keep.
func (darwinOS) removeResolvers(keep ...map[string]bool) {
	ents, _ := os.ReadDir(resolverDir)
	for _, e := range ents {
		if len(keep) > 0 && keep[0][e.Name()] {
			continue
		}
		path := filepath.Join(resolverDir, e.Name())
		if b, err := os.ReadFile(path); err == nil && bytes.HasPrefix(b, []byte(resolverMarker)) {
			os.Remove(path)
		}
	}
}

// runScutil runs commands through scutil and returns what it prints,
// which is how it reports errors; tests replace it.
var runScutil = func(cmds ...string) string {
	cmd := exec.Command("/usr/sbin/scutil")
	cmd.Stdin = strings.NewReader(strings.Join(cmds, "\n") + "\n")
	out, _ := cmd.CombinedOutput()
	return strings.TrimSpace(string(out))
}

// scutilField is the value of the first "key : value" line in out.
func scutilField(out, key string) string {
	for _, line := range strings.Split(out, "\n") {
		if k, v, ok := strings.Cut(strings.TrimSpace(line), " : "); ok && k == key {
			return v
		}
	}
	return ""
}

// scutilServers are the servers in a DNS dictionary scutil printed.
func scutilServers(out string) []netip.AddrPort {
	_, list, _ := strings.Cut(out, "ServerAddresses")
	list, _, _ = strings.Cut(list, "}")
	var servers []netip.AddrPort
	for _, line := range strings.Split(list, "\n") {
		_, v, _ := strings.Cut(line, " : ")
		if ip, err := netip.ParseAddr(strings.TrimSpace(v)); err == nil {
			servers = append(servers, netip.AddrPortFrom(ip, dnsPort))
		}
	}
	return servers
}

// localDNS lists the primary network service's own DNS servers: set by
// hand (Setup) or else by DHCP (State).
func (darwinOS) localDNS(netip.Addr) []netip.AddrPort {
	service := scutilField(runScutil("show "+primaryIPv4Key), "PrimaryService")
	if service == "" {
		service = scutilField(runScutil("show "+primaryIPv6Key), "PrimaryService")
	}
	if servers := scutilServers(runScutil("show Setup:/Network/Service/" + service + "/DNS")); len(servers) > 0 {
		return servers
	}
	return scutilServers(runScutil("show State:/Network/Service/" + service + "/DNS"))
}

// Routes on a utun disappear with it; the scoped default routes,
// resolver files and default resolver don't.
func (d *darwinOS) close(string) error {
	err := d.pin(nil)
	d.removeResolvers()
	runScutil("remove " + defaultResolverKey)
	if d.rc != nil {
		err = errors.Join(err, d.rc.restore())
	}
	return err
}
