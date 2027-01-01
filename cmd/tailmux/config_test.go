package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestPickConfig(t *testing.T) {
	dir := t.TempDir()
	file := func(name string) string {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte("{}"), 0o600); err != nil {
			t.Fatal(err)
		}
		return path
	}
	user, system, none := file("user.json"), file("system.json"), filepath.Join(dir, "none.json")
	for _, tc := range []struct {
		name, user, system string
		installed          bool
		want               string
	}{
		{"service installed", user, system, true, system},
		{"service removed, its config kept", user, system, false, user},
		{"service's config gone", user, none, true, user},
		{"no personal config", none, system, false, system},
		{"neither", none, none, false, none},
	} {
		if got := pickConfig(tc.user, tc.system, tc.installed); got != tc.want {
			t.Errorf("%s: %s, want %s", tc.name, filepath.Base(got), filepath.Base(tc.want))
		}
	}
}
