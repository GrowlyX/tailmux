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
		name, config string
		first        bool
		tun          bool
		stateDir     string
	}{
		{"formula in proxy mode", `{"tailnets":[{"name":"work"}],"tun":{"enabled":false}}`, true, true, "/service"},
		{"TUN turned off since", `{"tailnets":[{"name":"work"}],"tun":{"enabled":false}}`, false, false, "/service"},
		{"own state_dir", `{"tailnets":[{"name":"work"}],"state_dir":"/data/tailmux"}`, true, true, "/data/tailmux"},
		{"own state_dir at home", `{"tailnets":[{"name":"work"}],"state_dir":"~/tailmux"}`, false, false, "/Users/me/tailmux"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "config.json")
			if err := os.WriteFile(path, []byte(tc.config), 0o600); err != nil {
				t.Fatal(err)
			}
			stateDir, err := takeOverConfig(path, "/service", "/Users/me", tc.first)
			if err != nil || stateDir != tc.stateDir {
				t.Errorf("state dir %q, %v, want %q", stateDir, err, tc.stateDir)
			}
			c, err := mux.ReadConfig(path)
			if err != nil {
				t.Fatal(err)
			}
			if c.TUN.Enabled != tc.tun || len(c.Tailnets) != 1 {
				t.Errorf("config: %+v, want TUN %v", c, tc.tun)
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
