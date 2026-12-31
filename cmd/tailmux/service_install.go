//go:build linux || windows || darwin

package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/GrowlyX/tailmux/internal/mux"
)

// seedSystemConfig makes sure the service has a config: the invoking
// user's if they have one (so tailnets set up in `tailmux setup` carry
// over, with their logins), else a starter with TUN mode on.
func seedSystemConfig(path, stateDir, home string) error {
	if _, err := os.Stat(path); err == nil {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	if home != "" {
		userConfig := filepath.Join(home, ".config", "tailmux", "config.json")
		if c, err := mux.ReadConfig(userConfig); err == nil && len(c.Tailnets) > 0 {
			c.PinStates()
			if err := copyLogins(c, home, stateDir); err != nil {
				return fmt.Errorf("copy logins: %w", err)
			}
			c.StateDir = "" // the service keeps its own
			c.TUN.Enabled = true
			fmt.Printf("using the tailnets from %s\n", userConfig)
			return c.Save(path)
		}
	}
	var c mux.Config
	if err := json.Unmarshal([]byte(exampleConfig), &c); err != nil {
		return err
	}
	c.TUN.Enabled = true
	fmt.Printf("wrote a starter config to %s; add your tailnets with `tailmux setup -config %s`\n", path, path)
	return c.Save(path)
}

// copyLogins copies the state of each tailnet in the user's config c. It
// keeps state that the service already has.
func copyLogins(c *mux.Config, home, stateDir string) error {
	from := c.StateDir
	if from == "" {
		from = filepath.Join("~", ".local", "share", "tailmux")
	}
	if rest, ok := strings.CutPrefix(filepath.ToSlash(from), "~/"); ok {
		from = filepath.Join(home, rest)
	}
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return err
	}
	var copied []string
	for _, t := range c.Tailnets {
		if !filepath.IsLocal(t.State) {
			return fmt.Errorf("tailnet %q: state %q must be a single directory name", t.Name, t.State)
		}
		src, dst := filepath.Join(from, t.State), filepath.Join(stateDir, t.State)
		if _, err := os.Stat(src); os.IsNotExist(err) {
			continue
		}
		if _, err := os.Stat(dst); err == nil {
			continue
		}
		tmp := dst + ".new"
		if err := os.RemoveAll(tmp); err != nil {
			return err
		}
		if err := os.CopyFS(tmp, os.DirFS(src)); err != nil {
			return err
		}
		if err := os.Rename(tmp, dst); err != nil {
			return err
		}
		copied = append(copied, t.State)
	}
	return copyDisabled(copied, from, stateDir)
}

// copyDisabled keeps the tailnets with these state directories turned off if
// they were in from. The service's own choices for other tailnets stay.
func copyDisabled(states []string, from, to string) error {
	read := func(dir string) (off []string, err error) {
		b, err := os.ReadFile(filepath.Join(dir, "disabled.json"))
		if os.IsNotExist(err) {
			return nil, nil
		}
		if err != nil {
			return nil, err
		}
		err = json.Unmarshal(b, &off)
		return off, err
	}
	before, err := read(from)
	if err != nil {
		return err
	}
	off, err := read(to)
	if err != nil {
		return err
	}
	n := len(off)
	for _, state := range states {
		if slices.Contains(before, state) && !slices.Contains(off, state) {
			off = append(off, state)
		}
	}
	if len(off) == n {
		return nil
	}
	b, err := json.Marshal(off)
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(to, "disabled.json"), b, 0o600)
}
