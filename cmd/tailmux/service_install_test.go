//go:build linux || windows || darwin

package main

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/GrowlyX/tailmux/internal/mux"
)

func TestSeedSystemConfigKeepsTheUsersLogins(t *testing.T) {
	home, system := t.TempDir(), t.TempDir()
	config, stateDir := filepath.Join(system, "config.json"), filepath.Join(system, "state")
	write := func(path, content string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(home, ".config", "tailmux", "config.json"), `{"tailnets":[{"name":"Work"},{"name":"home"},{"name":"new"}]}`)
	write(filepath.Join(home, ".local", "share", "tailmux", "work", "tailscaled.state"), "user")
	write(filepath.Join(home, ".local", "share", "tailmux", "home", "tailscaled.state"), "user")
	write(filepath.Join(stateDir, "home", "tailscaled.state"), "service")
	write(filepath.Join(stateDir, "work.new", "tailscaled.state"), "left by a failed install")

	if err := seedSystemConfig(config, stateDir, home); err != nil {
		t.Fatal(err)
	}
	for state, want := range map[string]string{"work": "user", "home": "service"} {
		got, err := os.ReadFile(filepath.Join(stateDir, state, "tailscaled.state"))
		if err != nil || string(got) != want {
			t.Errorf("%s: %q, %v; want %q", state, got, err, want)
		}
	}
	c, err := mux.ReadConfig(config)
	if err != nil {
		t.Fatal(err)
	}
	if len(c.Tailnets) != 3 || !c.TUN.Enabled || c.StateDir != "" {
		t.Errorf("config: %+v", c)
	}
}
