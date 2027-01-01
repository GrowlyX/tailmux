package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/GrowlyX/tailmux/internal/mux"
)

func TestTakeOverConfig(t *testing.T) {
	for _, tc := range []struct {
		name       string
		first, tun bool
		state      string // state_dir in the config, below the user's home
		have       string // a login the service has already
		want       string
	}{
		{name: "formula in proxy mode", first: true, tun: true},
		{name: "TUN turned off since"},
		{name: "own state_dir", first: true, tun: true, state: "Work & home", want: "old"},
		{name: "own state_dir, logged in again since", state: "tailmux", have: "new", want: "new"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			home, stateDir := t.TempDir(), t.TempDir()
			login := func(dir, content string) {
				t.Helper()
				if err := os.MkdirAll(filepath.Join(dir, "work"), 0o700); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(dir, "work", "tailscaled.state"), []byte(content), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			c := mux.Config{Tailnets: []mux.TailnetConfig{{Name: "Work"}}}
			if tc.state != "" {
				c.StateDir = "~/" + tc.state
				login(filepath.Join(home, tc.state), "old")
				if err := os.WriteFile(filepath.Join(home, tc.state, "disabled.json"), []byte(`["work"]`), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			if tc.have != "" {
				login(stateDir, tc.have)
			}
			path := filepath.Join(home, "config.json")
			if err := c.Save(path); err != nil {
				t.Fatal(err)
			}
			if err := takeOverConfig(path, stateDir, home, tc.first); err != nil {
				t.Fatal(err)
			}
			got, err := mux.ReadConfig(path)
			if err != nil {
				t.Fatal(err)
			}
			if got.TUN.Enabled != tc.tun || got.StateDir != "" || len(got.Tailnets) != 1 {
				t.Errorf("config: %+v, want TUN %v and no state_dir", got, tc.tun)
			}
			if b, _ := os.ReadFile(filepath.Join(stateDir, "work", "tailscaled.state")); string(b) != tc.want {
				t.Errorf("login %q, want %q", b, tc.want)
			}
			// Only a login that was copied brings its off switch along.
			off := ""
			if tc.want == "old" {
				off = `["work"]`
			}
			if b, _ := os.ReadFile(filepath.Join(stateDir, "disabled.json")); string(b) != off {
				t.Errorf("disabled.json %q, want %q", b, off)
			}
		})
	}
}

func TestLaunchDaemonIsValidPlist(t *testing.T) {
	path := filepath.Join(t.TempDir(), "tailmux.plist")
	plist := launchDaemon("/Applications/tailmux.app/Contents/MacOS/tailmux", "/etc/config.json", "/var/state")
	if err := os.WriteFile(path, []byte(plist), 0o600); err != nil {
		t.Fatal(err)
	}
	if out, err := exec.Command("plutil", "-lint", path).CombinedOutput(); err != nil {
		t.Fatalf("%s", out)
	}
	if got := plistValueAt(t, path, "ProgramArguments.5"); got != "/var/state" {
		t.Errorf("state dir = %q", got)
	}
}

func plistValueAt(t *testing.T, path, key string) string {
	t.Helper()
	out, err := exec.Command("plutil", "-extract", key, "raw", "-n", path).Output()
	if err != nil {
		t.Fatal(err)
	}
	return string(out)
}

func TestCopyDisabledKeepsTheServicesChoices(t *testing.T) {
	from, to := t.TempDir(), t.TempDir()
	for dir, off := range map[string]string{from: `["work","lab"]`, to: `["home"]`} {
		if err := os.WriteFile(filepath.Join(dir, "disabled.json"), []byte(off), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	// The service has had its own login for lab, and turned it on.
	for _, state := range []string{"work", "new"} {
		if err := copyDisabled(state, from, to); err != nil {
			t.Fatal(err)
		}
	}
	if b, _ := os.ReadFile(filepath.Join(to, "disabled.json")); string(b) != `["home","work"]` {
		t.Errorf("disabled.json: %s", b)
	}
}

// An install that failed halfway and runs again keeps what it copied before
// turned off.
func TestCopyLoginsRetry(t *testing.T) {
	from, to := t.TempDir(), t.TempDir()
	for _, state := range []string{"work", "lab"} {
		if err := os.Mkdir(filepath.Join(from, state), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(from, "disabled.json"), []byte(`["work","lab"]`), 0o600); err != nil {
		t.Fatal(err)
	}
	locked := filepath.Join(from, "lab", "tailscaled.state")
	if err := os.WriteFile(locked, nil, 0); err != nil {
		t.Fatal(err)
	}
	c := &mux.Config{StateDir: from, Tailnets: []mux.TailnetConfig{{Name: "work", State: "work"}, {Name: "lab", State: "lab"}}}
	if err := copyLogins(c, "", to); err == nil {
		t.Skip("running as root: the login can be read anyway")
	}
	if err := os.Chmod(locked, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := copyLogins(c, "", to); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(filepath.Join(to, "disabled.json")); string(b) != `["work","lab"]` {
		t.Errorf("disabled.json: %s", b)
	}
}
