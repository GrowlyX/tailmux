package update

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/user"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestNewer(t *testing.T) {
	for _, c := range []struct {
		cur, latest string
		want        bool
	}{
		{"0.1.0", "0.1.1", true},
		{"v0.1.0", "v0.2.0", true},
		{"0.1.1", "0.1.1", false},
		{"0.2.0", "0.1.9", false},
		{"dev", "0.9.0", false},
		{"0.1.0", "garbage", false},
		{"0.1.0", "0.1.1-rc.1", true},
		{"0.1.1-rc.1", "0.1.1", true},
		{"0.0.0-ci", "0.1.6", false}, // CI/local builds stay put
		{"0.0.0", "0.1.6", false},
	} {
		if got := Newer(c.cur, c.latest); got != c.want {
			t.Errorf("Newer(%q, %q) = %v", c.cur, c.latest, got)
		}
	}
}

func TestDetect(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Homebrew paths and symlinks")
	}
	prefix := t.TempDir()
	os.MkdirAll(filepath.Join(prefix, "bin"), 0o755)
	os.WriteFile(filepath.Join(prefix, "bin", "brew"), nil, 0o755)
	exe := filepath.Join(prefix, "Cellar", "tailmux", "0.1.0", "bin", "tailmux")
	if m, brew := Detect(exe); m != MethodBrew || brew != filepath.Join(prefix, "bin", "brew") {
		t.Errorf("brew: %v %q", m, brew)
	}
	if m, _ := Detect(ServiceBinary); m != MethodApp {
		t.Errorf("the app's service: %s", m)
	}
	if m, _ := Detect("/Applications/tailmux.app/Contents/MacOS/tailmux"); m != MethodApp {
		t.Errorf("app bundle: %v", m)
	}
	if m, _ := Detect("/usr/local/bin/tailmux"); m != MethodBinary {
		t.Errorf("binary: %v", m)
	}
	if m, _ := Detect("/private/var/folders/x/go-build123/b001/exe/tailmux"); m != MethodNone {
		t.Errorf("go run: %v", m)
	}
}

// fakeRelease serves a latest-release JSON, a tar.gz holding a
// "tailmux" file with body, and checksums.txt (optionally wrong).
func fakeRelease(t *testing.T, version string, body []byte, badSum bool) *httptest.Server {
	t.Helper()
	// What GoReleaser publishes: a .zip with tailmux.exe on Windows, a
	// .tar.gz with tailmux elsewhere.
	var buf bytes.Buffer
	ext := "tar.gz"
	if runtime.GOOS == "windows" {
		ext = "zip"
		zw := zip.NewWriter(&buf)
		w, _ := zw.Create("README.md")
		w.Write([]byte("hi"))
		w, _ = zw.Create("tailmux.exe")
		w.Write(body)
		zw.Close()
	} else {
		zw := gzip.NewWriter(&buf)
		tw := tar.NewWriter(zw)
		for _, f := range []struct {
			name string
			data []byte
		}{{"README.md", []byte("hi")}, {"tailmux", body}} {
			tw.WriteHeader(&tar.Header{Name: f.name, Mode: 0o755, Size: int64(len(f.data)), Typeflag: tar.TypeReg})
			tw.Write(f.data)
		}
		tw.Close()
		zw.Close()
	}
	archive := buf.Bytes()
	name := fmt.Sprintf("tailmux_%s_%s_%s.%s", version, runtime.GOOS, runtime.GOARCH, ext)
	sum := sha256.Sum256(archive)
	sumHex := hex.EncodeToString(sum[:])
	if badSum {
		sumHex = hex.EncodeToString(make([]byte, 32))
	}
	mux := http.NewServeMux()
	var srv *httptest.Server
	mux.HandleFunc("/latest", func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(Release{Tag: "v" + version, URL: "https://example/v" + version, Assets: []Asset{
			{Name: name, URL: srv.URL + "/archive"},
			{Name: "checksums.txt", URL: srv.URL + "/sums"},
		}})
	})
	mux.HandleFunc("/archive", func(w http.ResponseWriter, r *http.Request) { w.Write(archive) })
	mux.HandleFunc("/sums", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, "deadbeef  other.tar.gz\n%s  %s\n", sumHex, name)
	})
	srv = httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	old := ReleasesAPI
	ReleasesAPI = srv.URL + "/latest"
	t.Cleanup(func() { ReleasesAPI = old })
	return srv
}

func TestInstallBinary(t *testing.T) {
	ctx := context.Background()
	exe := filepath.Join(t.TempDir(), "tailmux")
	os.WriteFile(exe, []byte("OLD"), 0o755)

	fakeRelease(t, "9.9.9", []byte("NEW"), true)
	rel, err := Latest(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if err := Install(ctx, rel, exe, t.Logf); err == nil {
		t.Fatal("bad checksum must be rejected")
	}
	if b, _ := os.ReadFile(exe); string(b) != "OLD" {
		t.Fatal("exe changed despite bad checksum")
	}

	fakeRelease(t, "9.9.9", []byte("NEW"), false)
	rel, _ = Latest(ctx)
	if err := Install(ctx, rel, exe, t.Logf); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(exe); string(b) != "NEW" {
		t.Fatalf("exe = %q", b)
	}
	if st, _ := os.Stat(exe); runtime.GOOS != "windows" && st.Mode().Perm()&0o111 == 0 {
		t.Fatal("not executable") // Windows has no executable bit
	}
}

func TestManager(t *testing.T) {
	fakeRelease(t, "0.2.0", []byte("NEW"), false)
	exe := filepath.Join(t.TempDir(), "tailmux")
	os.WriteFile(exe, []byte("OLD"), 0o755)
	m := NewManager("0.1.0", true)
	m.Exe = exe
	st, err := m.Check(context.Background())
	if err != nil || !st.Available || st.Latest != "0.2.0" {
		t.Fatalf("%+v %v", st, err)
	}
	if err := m.Install(context.Background()); err != nil {
		t.Fatal(err)
	}
	if m.Status().State != "installed" {
		t.Fatalf("%+v", m.Status())
	}
	if up := NewManager("0.2.0", true); func() bool { s, _ := up.Check(context.Background()); return s.Available }() {
		t.Fatal("same version should not be available")
	}
}

func TestWatchExecutable(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Homebrew paths and symlinks")
	}
	dir := t.TempDir()
	a, b := filepath.Join(dir, "a"), filepath.Join(dir, "b")
	os.WriteFile(a, []byte("a"), 0o755)
	os.WriteFile(b, []byte("bb"), 0o755)
	link := filepath.Join(dir, "tailmux")
	os.Symlink(a, link)
	fired := make(chan struct{})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go WatchExecutable(ctx, link, 20*time.Millisecond, func() { close(fired) })
	time.Sleep(100 * time.Millisecond)
	select {
	case <-fired:
		t.Fatal("fired without a change")
	default:
	}
	os.Remove(link)
	os.Symlink(b, link) // what `brew upgrade` does to opt/tailmux
	select {
	case <-fired:
	case <-time.After(5 * time.Second):
		t.Fatal("did not notice the new binary")
	}
}

// A release published after the last check must still be installed when
// an update is requested (the Update button right after a release).
func TestInstallRechecks(t *testing.T) {
	exe := filepath.Join(t.TempDir(), "tailmux")
	os.WriteFile(exe, []byte("OLD"), 0o755)
	fakeRelease(t, "0.1.0", []byte("SAME"), false)
	m := NewManager("0.1.0", true)
	m.Exe = exe
	if st, _ := m.Check(context.Background()); st.Available {
		t.Fatal("nothing newer yet")
	}
	fakeRelease(t, "0.1.1", []byte("NEW"), false) // released after that check
	if err := m.Install(context.Background()); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(exe); string(b) != "NEW" {
		t.Fatalf("stale check: exe = %q", b)
	}
}

func TestExtractZip(t *testing.T) {
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	w, _ := zw.Create("README.md")
	w.Write([]byte("hi"))
	w, _ = zw.Create("tailmux.exe")
	w.Write([]byte("EXE"))
	zw.Close()
	got, err := extract(buf.Bytes(), "tailmux.exe")
	if err != nil || string(got) != "EXE" {
		t.Fatalf("%q %v", got, err)
	}
}

func TestBrewErrorSkipsSupportTierNotice(t *testing.T) {
	out := `==> Upgrading growlyx/tap/tailmux
Error: the real reason

This is a Tier 3 configuration:
  https://docs.brew.sh/Support-Tiers#tier-3
Report issues to the upstream Nix project, not to Homebrew/* repositories!
  https://github.com/zhaofengli/nix-homebrew/issues
Read the above document before opening any issues or PRs.
`
	if got := lastLines(withoutSupportTier(out), 1); got != "Error: the real reason" {
		t.Errorf("got %q", got)
	}
	plain := "Error: no notice\n"
	if got := withoutSupportTier(plain); got != plain {
		t.Errorf("got %q", got)
	}
}

func TestBrewErrorKeepsErrorLineBeforeFooter(t *testing.T) {
	out := `==> Upgrading growlyx/tap/tailmux
Error: growlyx/tap/tailmux: An exception occurred within a child process:
  RuntimeError: Will not overwrite /opt/homebrew/Cellar/tailmux/1.9.1/share/tailmux/config.example.json
Do not report this issue to Homebrew/brew or Homebrew/homebrew-core!
These open issues may also help:
  https://github.com/growlyx/homebrew-tap/issues
If reporting this issue please do so at (not Homebrew/* repositories):
  https://github.com/growlyx/homebrew-tap/issues

Warning: Your Homebrew installation is managed by Nix.
Homebrew does not support Nix-managed installations.
`
	want := `Error: growlyx/tap/tailmux: An exception occurred within a child process:
  RuntimeError: Will not overwrite /opt/homebrew/Cellar/tailmux/1.9.1/share/tailmux/config.example.json`
	if got := brewError(out); got != want {
		t.Errorf("got %q", got)
	}
	download := `==> Fetching growlyx/tap/tailmux
Error: tailmux: Failed to download resource "tailmux"
Download failed: https://example.com/tailmux.tar.gz
==> Cleanup
`
	if got := brewError(download); got != "Error: tailmux: Failed to download resource \"tailmux\"\nDownload failed: https://example.com/tailmux.tar.gz" {
		t.Errorf("download: got %q", got)
	}
	checksum := `Error: tailmux: SHA256 mismatch
Expected: aaaa
  Actual: bbbb
    File: /Users/x/Library/Caches/Homebrew/downloads/tailmux.tar.gz
To retry an incomplete download, remove the file above.

Warning: Your Homebrew installation is managed by Nix.
`
	if got := brewError(checksum); got != strings.TrimSpace(strings.SplitN(checksum, "\n\n", 2)[0]) {
		t.Errorf("checksum: got %q", got)
	}
	if got := brewError("a\nb\n"); got != "a\nb" {
		t.Errorf("without an Error: line, got %q", got)
	}
}

func TestBrewAsUserJoinsUserSessionOnMacOS(t *testing.T) {
	u := &user.User{Uid: "501", Username: "alice"}
	name, argv := brewAsUser(u, "/opt/homebrew/bin/brew", "upgrade", Formula)
	got := strings.Join(append([]string{name}, argv...), " ")
	sudo := "sudo -u alice -H -- env " + strings.Join(brewEnv, " ") + " /opt/homebrew/bin/brew upgrade " + Formula
	want := sudo
	if runtime.GOOS == "darwin" {
		want = "launchctl asuser 501 " + sudo
	}
	if got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}
