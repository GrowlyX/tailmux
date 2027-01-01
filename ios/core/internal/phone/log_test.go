package phone

import (
	"bytes"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestLogRedactsSecrets(t *testing.T) {
	secret := strings.Repeat("a1b2", 5)
	for _, line := range []string{
		"[home] login required: https://login.tailscale.com/a/" + secret,
		"[home] login required: HTTPS://headscale.example.com:8443/register/" + secret,
		"[lab] login required: http://127.0.0.1:41641/auth?id=" + secret,
		"[lab] login required: https://[fd7a::1]/register/nodekey:" + secret,
		`error: Get "https://user:` + secret + `@control.example.com/key?v=1": EOF`,
		`{"auth_url":"https:\/\/login.tailscale.com\/a\/` + secret + `"}`,
		"open login.tailscale.com/a/" + secret + " to sign in",
		"start: invalid key tskey-auth-" + secret + "-" + secret,
		"start: invalid key hskey-auth-" + secret,
		"privkey:" + secret,
		"auth_key=" + secret,
		`"auth_key": "` + secret + `"`,
		"Authorization: Bearer " + secret,
	} {
		if got := string(redact([]byte(line))); strings.Contains(got, secret) {
			t.Errorf("%s\n -> %s", line, got)
		}
	}
	for _, line := range []string{
		"tun: not routing 10.0.0.0/8: overlaps a local network (pin it to override)",
		"tun: resolving alpha, tail1234.ts.net via 198.18.0.53",
		"tcp web.home:80 -> [100.64.0.3] via home/peer",
		"[home] exit node: gw.tail1234.ts.net.",
		"tunnel: stopped (reason 1)",
	} {
		if got := string(redact([]byte(line))); got != line {
			t.Errorf("changed %q to %q", line, got)
		}
	}
	got := string(redact([]byte("login required: https://login.tailscale.com/a/" + secret + "\n")))
	if want := "login required: https://login.tailscale.com/[redacted]\n"; got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

func TestLogIsBounded(t *testing.T) {
	path := filepath.Join(t.TempDir(), "log")
	const limit = 1000
	l, err := openLog(path, limit)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	lg := log.New(l, "", 0)
	for i := range 200 {
		lg.Printf("entry %03d", i)
	}
	lg.Print(strings.Repeat("x", 3*limit))
	lg.Print("last")
	both := []byte{}
	for _, p := range []string{path + ".1", path} {
		b, err := os.ReadFile(p)
		if err != nil || len(b) > limit {
			t.Errorf("%s: %d bytes, %v", p, len(b), err)
		}
		both = append(both, b...)
	}
	if !bytes.HasSuffix(both, []byte("xx\nlast\n")) {
		t.Errorf("ends with %q", both[max(0, len(both)-20):])
	}
	if entries, _ := os.ReadDir(filepath.Dir(path)); len(entries) != 2 {
		t.Errorf("%d files", len(entries))
	}
}

// The app clears the log by truncating it while the tunnel has it open.
func TestLogSurvivesClearing(t *testing.T) {
	path := filepath.Join(t.TempDir(), "log")
	l, err := openLog(path, 1000)
	if err != nil {
		t.Fatal(err)
	}
	fmt.Fprintln(l, "before")
	if err := os.Truncate(path, 0); err != nil {
		t.Fatal(err)
	}
	fmt.Fprintln(l, "after")
	l.Close()
	fmt.Fprintln(l, "closed")
	if b, _ := os.ReadFile(path); string(b) != "after\n" {
		t.Errorf("log is %q", b)
	}
}
