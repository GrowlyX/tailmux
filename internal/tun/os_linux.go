package tun

import (
	"errors"
	"log"
	"net/netip"
	"os"
	"os/exec"
	"strconv"
	"strings"

	"github.com/GrowlyX/tailmux/internal/mux"
)

const defaultTUNName = "tailmux0"

type linuxOS struct {
	// rc, if set, points /etc/resolv.conf at tailmux when
	// systemd-resolved isn't running.
	rc *resolvConf
}

func newOSConfig(cfg mux.TUNConfig) (osConfig, error) {
	rc := newResolvConf("/etc/resolv.conf")
	if err := rc.restore(); err != nil { // left over from a crash
		log.Printf("tun: restore /etc/resolv.conf: %v", err)
	}
	if !cfg.ResolvConf {
		rc = nil
	}
	return linuxOS{rc: rc}, nil
}

func (l linuxOS) up(ifname string, gw netip.Addr, fake netip.Prefix, mtu int) error {
	l.clearExit() // left over from a crash
	l.clearBypass()
	if err := run("ip", "link", "set", "dev", ifname, "mtu", itoa(mtu), "up"); err != nil {
		return err
	}
	l.setBypass(ifname)
	if err := run("ip", "addr", "replace", gw.String()+"/32", "dev", ifname); err != nil {
		return err
	}
	return linuxOS{}.addRoute(ifname, fake)
}

func ipCmd(p netip.Prefix, args ...string) []string {
	if p.Addr().Is6() {
		return append([]string{"-6"}, args...)
	}
	return args
}

func (linuxOS) addRoute(ifname string, p netip.Prefix) error {
	return run("ip", ipCmd(p, "route", "replace", p.String(), "dev", ifname)...)
}

func (linuxOS) delRoute(ifname string, p netip.Prefix) error {
	return run("ip", ipCmd(p, "route", "del", p.String(), "dev", ifname)...)
}

// tsnet marks its own sockets (SO_MARK 0x80000), but a route in the main
// table doesn't look at the mark. Without more, a subnet route into the
// TUN also catches tsnet's WireGuard packets for a peer's LAN endpoint
// (a subnet router advertising its own 192.168.x.y): they enter the TUN,
// are dialed back through the same tailnet, and come out as new WireGuard
// packets for the same endpoint, over and over.
//
// Marked traffic is therefore looked up in main as usual, but a result
// through the TUN (its interface group) is skipped, and what is left of it
// is unreachable, as in tailscaled's own rules. The prefs sit before
// tailscaled's 5210, whose marked lookup of main would send it to the TUN.
const (
	prefBypass     = "5205"
	prefBypassDeny = "5206"
	tunGroup       = "7280"
)

// bypassRules are the two rules setBypass adds, spelled out in full so
// clearBypass deletes only ours, not another program's rule at the same
// pref.
var bypassRules = [][]string{
	{"pref", prefBypass, "fwmark", bypassMark, "lookup", "main", "suppress_ifgroup", tunGroup},
	{"pref", prefBypassDeny, "fwmark", bypassMark, "unreachable"},
}

// setBypass keeps marked sockets out of the TUN. If the kernel or iproute2
// lack suppress_ifgroup, the loop above can come back; nothing else breaks.
func (l linuxOS) setBypass(ifname string) {
	if err := run("ip", "link", "set", "dev", ifname, "group", tunGroup); err != nil {
		log.Printf("tun: interface group: %v", err)
		return
	}
	for _, fam := range []string{"-4", "-6"} {
		var errs []error
		for _, r := range bypassRules {
			errs = append(errs, run("ip", append([]string{fam, "rule", "add"}, r...)...))
		}
		if err := errors.Join(errs...); err != nil {
			log.Printf("tun: keeping tsnet sockets out of the TUN%s: %v", map[string]string{"-4": "", "-6": " (IPv6)"}[fam], err)
			l.clearBypassFam(fam)
		}
	}
}

func (l linuxOS) clearBypass() {
	l.clearBypassFam("-4")
	l.clearBypassFam("-6")
}

func (linuxOS) clearBypassFam(fam string) {
	for _, r := range bypassRules {
		args := append([]string{fam, "rule", "del"}, r...)
		for i := 0; i < 8 && exec.Command("ip", args...).Run() == nil; i++ {
		}
	}
}

// Exit node routing on Linux is policy routing, like tailscaled's:
// tailscale's netns marks tsnet's sockets (SO_MARK 0x80000), and only
// unmarked traffic is sent to our table, whose default route is the TUN.
// Everything in the main table except its default route (the LAN,
// tailnet subnets on the TUN, docker bridges) is looked up first. The
// rule numbers come after tailscaled's 5210-5270, so both can coexist.
const (
	exitTable      = "5280"
	prefMainNoDflt = "5280"
	prefExit       = "5290"
	bypassMark     = "0x80000/0xff0000"
)

func (l linuxOS) setExit(ifname string, on bool) (bool, error) {
	if !on {
		l.clearExit()
		return false, nil
	}
	if l.exitRulesPresent() {
		// Re-applying (after a network change): replace the route in place
		// rather than dropping the rules, which would let traffic out
		// directly for a moment.
		v6 := run("ip", "-6", "route", "replace", "default", "dev", ifname, "table", exitTable) == nil && l.exitRulesPresentFam("-6")
		return v6, run("ip", "-4", "route", "replace", "default", "dev", ifname, "table", exitTable)
	}
	l.clearExit()
	var errs []error
	v6 := true
	for _, fam := range []string{"-4", "-6"} {
		err := errors.Join(
			run("ip", fam, "route", "replace", "default", "dev", ifname, "table", exitTable),
			run("ip", fam, "rule", "add", "pref", prefMainNoDflt, "lookup", "main", "suppress_prefixlength", "0"),
			run("ip", fam, "rule", "add", "pref", prefExit, "not", "fwmark", bypassMark, "lookup", exitTable),
		)
		if err != nil && fam == "-6" {
			log.Printf("tun: exit node: no IPv6 routing: %v", err)
			v6 = false
			continue
		}
		errs = append(errs, err)
	}
	if err := errors.Join(errs...); err != nil {
		l.clearExit()
		return false, err
	}
	if b, _ := os.ReadFile("/proc/sys/net/ipv4/conf/all/rp_filter"); strings.TrimSpace(string(b)) == "1" {
		log.Printf("tun: exit node: strict reverse path filtering (net.ipv4.conf.all.rp_filter=1) can drop replies; set it to 2")
	}
	return v6, nil
}

// exitRulesPresent reports whether both IPv4 rules are in place.
func (l linuxOS) exitRulesPresent() bool { return l.exitRulesPresentFam("-4") }

// exitRulesPresentFam reports whether both rules of family fam ("-4" or
// "-6") are in place.
func (linuxOS) exitRulesPresentFam(fam string) bool {
	for _, pref := range []string{prefMainNoDflt, prefExit} {
		out, err := exec.Command("ip", fam, "rule", "show", "pref", pref).Output()
		if err != nil || len(strings.TrimSpace(string(out))) == 0 {
			return false
		}
	}
	return true
}

func (linuxOS) clearExit() {
	for _, fam := range []string{"-4", "-6"} {
		for _, pref := range []string{prefMainNoDflt, prefExit} {
			for i := 0; i < 8 && exec.Command("ip", fam, "rule", "del", "pref", pref).Run() == nil; i++ {
			}
		}
		exec.Command("ip", fam, "route", "flush", "table", exitTable).Run()
	}
}

// setDNS uses systemd-resolved's per-link routing domains ("~dom"), so
// only tailnet names come here (every name, "~.", with an exit node).
// Without resolved there is no standard per-domain mechanism: tailmux
// leaves /etc/resolv.conf alone unless told to take it over (resolvConf).
func (l linuxOS) setDNS(ifname string, domains, _ []string, server netip.Addr) (bool, error) {
	if !resolvedRunning() {
		if l.rc == nil {
			return false, nil
		}
		if len(domains) == 0 {
			return false, l.rc.restore()
		}
		return true, l.rc.set(server)
	}
	if l.rc != nil {
		l.rc.restore() // resolved started since
	}
	if err := run("resolvectl", "dns", ifname, server.String()); err != nil {
		return false, err
	}
	args := []string{"domain", ifname}
	all := false
	for _, d := range domains {
		args = append(args, "~"+d)
		all = all || d == "."
	}
	if len(domains) == 0 {
		args = append(args, "")
	}
	if err := run("resolvectl", args...); err != nil {
		return false, err
	}
	// "~." makes this link the resolver for every name (exit node).
	run("resolvectl", "default-route", ifname, strconv.FormatBool(all))
	return true, nil
}

func (l linuxOS) dnsIntact(ifname string, domains, _ []string) bool {
	if len(domains) == 0 {
		return true
	}
	if !resolvedRunning() {
		return l.rc == nil || l.rc.intact()
	}
	out, err := exec.Command("resolvectl", "domain", ifname).CombinedOutput()
	return err == nil && strings.Contains(string(out), "~"+domains[0])
}

// dnsUpstreams are the nameservers to forward other names to while
// /etc/resolv.conf sends every lookup to tailmux.
func (l linuxOS) dnsUpstreams() []netip.AddrPort {
	if l.rc == nil {
		return nil
	}
	return l.rc.dnsUpstreams()
}

// resolvedConf lists the nameservers systemd-resolved sends names to,
// tailmux's among them.
var resolvedConf = "/run/systemd/resolve/resolv.conf"

// localDNS lists the network's own nameservers: the ones /etc/resolv.conf
// had before tailmux took it over, or else resolved's.
func (l linuxOS) localDNS(self netip.Addr) []netip.AddrPort {
	if ups := l.dnsUpstreams(); len(ups) > 0 {
		return ups
	}
	b, _ := os.ReadFile(resolvedConf)
	ups, _ := parseResolvConf(b, self)
	return ups
}

func (linuxOS) flushDNS() {
	if resolvedRunning() {
		exec.Command("resolvectl", "flush-caches").Run()
	}
}

func resolvedRunning() bool {
	if _, err := exec.LookPath("resolvectl"); err != nil {
		return false
	}
	out, err := exec.Command("resolvectl", "status").CombinedOutput()
	return err == nil && !strings.Contains(string(out), "Failed")
}

// The link and everything attached to it (routes, resolved settings) go
// away when the TUN closes; the policy rules don't.
func (l linuxOS) close(ifname string) error {
	l.clearExit()
	l.clearBypass()
	if resolvedRunning() {
		exec.Command("resolvectl", "revert", ifname).Run()
	}
	if l.rc != nil {
		return l.rc.restore()
	}
	return nil
}
