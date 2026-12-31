package mux

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

// The macOS service's config belongs to the user in a directory of root's.
func TestSaveInReadOnlyDirectory(t *testing.T) {
	if runtime.GOOS == "windows" || os.Geteuid() == 0 {
		t.Skip("needs a directory this user can't write to")
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "config.json")
	if err := (&Config{Hostname: "a-long-name-before"}).Save(path); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(dir, 0o500); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(dir, 0o700)
	if err := (&Config{Hostname: "after"}).Save(path); err != nil {
		t.Fatal(err)
	}
	c, err := ReadConfig(path)
	if err != nil || c.Hostname != "after" {
		t.Errorf("%+v, %v", c, err)
	}
	if err := (&Config{}).Save(filepath.Join(dir, "new.json")); !os.IsPermission(err) {
		t.Errorf("new file: %v, want a permission error", err)
	}
}
