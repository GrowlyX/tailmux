package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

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
