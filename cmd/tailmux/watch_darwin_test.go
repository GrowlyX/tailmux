package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func TestUpdateServiceBinary(t *testing.T) {
	dir := t.TempDir()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	// Ad-hoc signatures, with the kind of requirement that a certificate
	// gives: one that later builds meet too.
	signed := func(name string, args ...string) string {
		t.Helper()
		path := filepath.Join(dir, name)
		if err := copyFile(exe, path, 0o755); err != nil {
			t.Fatal(err)
		}
		if out, err := exec.Command("codesign", append(append([]string{"--force", "--sign", "-"}, args...), path)...).CombinedOutput(); err != nil {
			t.Fatalf("codesign: %s", out)
		}
		return path
	}
	ours := []string{"--identifier", "tailmux", "--requirements", `=designated => identifier "tailmux"`}
	old := signed("old", ours...)
	update := signed("update", append(ours, "--options", "runtime")...)
	foreign := signed("foreign", "--identifier", "other")
	adHoc := signed("ad-hoc", "--identifier", "tailmux")
	tampered := signed("tampered", ours...)
	f, err := os.OpenFile(tampered, os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	f.WriteAt([]byte("changed"), 1<<20)
	f.Close()

	for _, tc := range []struct {
		name, running, app string
		updated, fails     bool
	}{
		{"an update", old, update, true, false},
		{"the same build", old, old, false, false},
		{"someone else's", old, foreign, false, true},
		{"changed after signing", old, tampered, false, true},
		{"no certificate", adHoc, update, false, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dst := filepath.Join(t.TempDir(), "service")
			if err := copyFile(tc.running, dst, 0o755); err != nil {
				t.Fatal(err)
			}
			updated, err := updateServiceBinary(tc.app, dst)
			if updated != tc.updated || (err != nil) != tc.fails {
				t.Errorf("updated %v, %v", updated, err)
			}
			want := tc.running
			if tc.updated {
				want = tc.app
			}
			if same, err := sameFile(dst, want); !same {
				t.Errorf("the service's binary isn't %s (%v)", filepath.Base(want), err)
			}
			if st, err := os.Stat(dst); err != nil || st.Mode().Perm() != 0o755 {
				t.Errorf("mode %v, %v", st.Mode(), err)
			}
			if left, _ := filepath.Glob(dst + ".*"); len(left) > 0 {
				t.Errorf("left behind: %v", left)
			}
		})
	}
}
