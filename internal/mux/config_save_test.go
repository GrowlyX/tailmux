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
	if err := CanSave(path); err != nil {
		t.Errorf("CanSave: %v", err)
	}
	if err := (&Config{Hostname: "after"}).Save(path); err != nil {
		t.Fatal(err)
	}
	c, err := ReadConfig(path)
	if err != nil || c.Hostname != "after" {
		t.Errorf("%+v, %v", c, err)
	}
	for _, name := range []string{"new.json", "new/new.json"} {
		path := filepath.Join(dir, name)
		if err := CanSave(path); !os.IsPermission(err) {
			t.Errorf("CanSave %s: %v, want a permission error", name, err)
		}
		if err := (&Config{}).Save(path); !os.IsPermission(err) {
			t.Errorf("Save %s: %v, want a permission error", name, err)
		}
	}
	if err := os.Chmod(path, 0o400); err != nil {
		t.Fatal(err)
	}
	if err := CanSave(path); !os.IsPermission(err) {
		t.Errorf("read-only file: %v, want a permission error", err)
	}

	// Where Save can replace the file, its own mode doesn't matter.
	if err := os.Chmod(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{path, filepath.Join(dir, "new", "new.json")} {
		if err := CanSave(path); err != nil {
			t.Errorf("CanSave %s: %v", path, err)
		}
	}
	if left, _ := os.ReadDir(dir); len(left) != 1 {
		t.Errorf("CanSave left files behind: %v", left)
	}
	if err := (&Config{}).Save(path); err != nil {
		t.Error(err)
	}
}
