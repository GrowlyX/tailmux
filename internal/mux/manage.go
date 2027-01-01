package mux

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Managing tailmux from the desktop apps: add and remove tailnets while
// running, change settings, read recent logs. Every change is saved to
// ConfigPath so the next start agrees with what the app shows.

// validName reports a problem with a tailnet name, or "".
func validName(name string) string {
	if name == "" || strings.ContainsAny(name, ". /\t\\") {
		return "the name must be one word, without dots or spaces"
	}
	return ""
}

// AddTailnet joins a new tailnet now and saves it to the config.
func (m *Mux) AddTailnet(tc TailnetConfig) (*Tailnet, error) {
	tc.Name = strings.ToLower(strings.TrimSpace(tc.Name))
	if msg := validName(tc.Name); msg != "" {
		return nil, errors.New(msg)
	}
	var started *Tailnet
	done := m.takeTurn()
	defer func() { done(started) }()
	defer m.lockNodes()()
	if v, ok := strings.CutPrefix(tc.AuthKey, "env:"); ok {
		tc.AuthKey = os.Getenv(v)
	}
	if tc.Hostname == "" {
		tc.Hostname = m.cfg.Hostname
	}
	rawServe := tc.Serve
	tc.Serve = slices.Clone(tc.Serve)
	if err := normalizeServes(tc.Serve); err != nil {
		return nil, err
	}
	if err := tc.checkInbound(); err != nil {
		return nil, err
	}
	m.tmu.Lock()
	if m.byName[tc.Name] != nil {
		m.tmu.Unlock()
		return nil, fmt.Errorf("a tailnet named %q already exists", tc.Name)
	}
	prio := 0
	inUse := &Config{}
	for _, t := range m.tailnets {
		prio = max(prio, t.priority+1)
		inUse.Tailnets = append(inUse.Tailnets, t.cfg)
	}
	state, err := inUse.NewState(m.cfg.StateDir, tc.Name)
	if err != nil {
		m.tmu.Unlock()
		return nil, err
	}
	tc.State = state
	runtimeConfig := tc
	if m.opts.ResolveAuthKey != nil {
		runtimeConfig.AuthKey = m.opts.ResolveAuthKey(tc.AuthKey)
	}
	t := newTailnet(runtimeConfig, prio, m.tailnetOpts(), m.rebuild)
	m.tailnets = append(m.tailnets, t)
	m.byName[tc.Name] = t
	t.disabled.Store(!m.selected(tc.Name))
	ctx := m.ctx
	m.tmu.Unlock()

	if ctx != nil && t.Enabled() && !m.makeRoom(t) {
		m.fits(t) // pauses it
	}
	if ctx != nil && t.Enabled() {
		if err := t.start(ctx); err != nil {
			m.dropTailnet(tc.Name)
			t.close()
			return nil, err
		}
		started = t
	}
	m.rebuild()
	if err := m.editConfig(func(c *Config) {
		raw := tc
		raw.Hostname = "" // keep the config's own default
		raw.Serve = rawServe
		c.Tailnets = append(c.Tailnets, raw)
	}); err != nil {
		return t, fmt.Errorf("joined, but saving the config failed: %w", err)
	}
	return t, nil
}

// RemoveTailnet leaves a tailnet, removes it from the config and
// forgets its login: the device signs out, and its state directory goes,
// so adding the tailnet back means logging in again.
func (m *Mux) RemoveTailnet(name string) error {
	defer m.lockNodes()()
	t := m.dropTailnet(name)
	if t == nil {
		return os.ErrNotExist
	}
	// A manual override belongs to this login, not its replacement.
	if m.demand != nil {
		delete(m.demand.blocked, name)
	}
	if e := m.ExitNode(); e != nil && e.Tailnet == name {
		m.exitCfg.Store(nil)
	}
	m.rebuild()
	if m.demand == nil {
		m.saveDisabled()
	}
	// Save before the slow sign-out, while the name is still this
	// tailnet's; and by state, so a tailnet added under the same name in
	// the meantime stays.
	err := m.editConfig(func(c *Config) {
		if c.ExitNode != nil && strings.EqualFold(c.ExitNode.Tailnet, name) {
			c.ExitNode = nil
		}
		c.Tailnets = slices.DeleteFunc(c.Tailnets, func(x TailnetConfig) bool { return strings.EqualFold(x.State, t.cfg.State) })
		for k, v := range c.Pins {
			if strings.EqualFold(v, name) {
				delete(c.Pins, k)
			}
		}
	})
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	if m.opts.Room == nil {
		if err := m.startIfOff(t); err != nil {
			t.logf("starting it to log out: %v", err)
		}
	} else if t.lc == nil {
		// It's off. Signing out takes a running node, if it ever logged in.
		if _, err := os.Stat(filepath.Join(t.srv.Dir, "tailscaled.state")); err == nil {
			if !m.hasRoom(t, false) {
				t.logf("log out: not enough memory, so its device stays in the tailnet's list")
			} else if err := t.start(ctx); err != nil {
				t.logf("log out: %v", err)
			}
		}
	}
	if t.lc != nil {
		if err := t.lc.Logout(ctx); err != nil {
			t.logf("log out: %v", err) // the login goes with the directory anyway
		}
	}
	cancel()
	t.close()
	if err := os.RemoveAll(t.srv.Dir); err != nil {
		t.logf("forgetting the login: %v", err)
	}
	return err
}

// Logout signs this device out of a tailnet and starts a new login, for
// switching accounts or recovering a login that went to the wrong one.
func (m *Mux) Logout(ctx context.Context, name string) error {
	if m.opts.Room != nil { // one that is off has no node to sign out
		if err := m.setNode(ctx, name, true); err != nil {
			return err
		}
	}
	defer m.lockNodes()()
	t := m.get(name)
	if t == nil {
		return os.ErrNotExist
	}
	if err := m.startIfOff(t); err != nil {
		return err
	}
	return t.logout(ctx)
}

func (m *Mux) dropTailnet(name string) *Tailnet {
	m.tmu.Lock()
	defer m.tmu.Unlock()
	t := m.byName[name]
	if t == nil {
		return nil
	}
	delete(m.byName, name)
	m.tailnets = slices.DeleteFunc(m.tailnets, func(x *Tailnet) bool { return x == t })
	return t
}

// Settings are the options the apps expose. Nil fields are left alone.
// They apply on the next start; the apps offer to restart.
type Settings struct {
	TUN        *bool   `json:"tun,omitempty"`
	AutoUpdate *bool   `json:"auto_update,omitempty"`
	Hostname   *string `json:"hostname,omitempty"`
}

func (m *Mux) SetSettings(s Settings) error {
	return m.editConfig(func(c *Config) {
		if s.TUN != nil {
			c.TUN.Enabled = *s.TUN
		}
		if s.AutoUpdate != nil {
			if *s.AutoUpdate {
				c.Updates.Auto = nil // default
			} else {
				c.Updates.Auto = s.AutoUpdate
			}
		}
		if s.Hostname != nil {
			c.Hostname = strings.TrimSpace(*s.Hostname)
		}
	})
}

var configMu sync.Mutex

// editConfig applies f to the config file as written (not the running,
// defaults-filled copy) and saves it with its original owner.
func (m *Mux) editConfig(f func(*Config)) error {
	if m.ConfigPath == "" {
		return nil
	}
	configMu.Lock()
	defer configMu.Unlock()
	c, err := ReadConfig(m.ConfigPath)
	if err != nil {
		return err
	}
	c.PinStates()
	f(c)
	return c.Save(m.ConfigPath)
}

// PinStates writes each tailnet's state directory into the config file
// if any is missing, so renaming one by hand later keeps its login.
func (m *Mux) PinStates() error {
	if m.ConfigPath == "" {
		return nil
	}
	c, err := ReadConfig(m.ConfigPath)
	if err != nil {
		return err
	}
	if !slices.ContainsFunc(c.Tailnets, func(t TailnetConfig) bool { return t.State == "" }) {
		return nil
	}
	return m.editConfig(func(*Config) {})
}

// ConfigView is GET /config: the saved config with auth keys hidden,
// plus where things live.
type ConfigView struct {
	Path     string  `json:"path"`
	StateDir string  `json:"state_dir"`
	Config   *Config `json:"config"`
}

func (m *Mux) configView() (ConfigView, error) {
	v := ConfigView{Path: m.ConfigPath, StateDir: m.cfg.StateDir}
	c := &Config{}
	if m.ConfigPath != "" {
		var err error
		if c, err = ReadConfig(m.ConfigPath); err != nil {
			return v, err
		}
	}
	for i := range c.Tailnets {
		if c.Tailnets[i].AuthKey != "" && !strings.HasPrefix(c.Tailnets[i].AuthKey, "env:") {
			c.Tailnets[i].AuthKey = "(hidden)"
		}
	}
	v.Config = c
	return v, nil
}

// --- HTTP ---

// guard enforces the X-Tailmux header on every endpoint that changes
// something, so a web page can't reach them with a cross-site request.
func guard(w http.ResponseWriter, r *http.Request) bool {
	if r.Header.Get("X-Tailmux") == "" {
		http.Error(w, "missing X-Tailmux header", http.StatusForbidden)
		return false
	}
	return true
}

func (m *Mux) serveConfig(w http.ResponseWriter, r *http.Request) {
	v, err := m.configView()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	writeJSON(w, v)
}

func (m *Mux) serveAddTailnet(w http.ResponseWriter, r *http.Request) {
	if !guard(w, r) {
		return
	}
	var tc TailnetConfig
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<16)).Decode(&tc); err != nil {
		http.Error(w, "bad JSON: "+err.Error(), http.StatusBadRequest)
		return
	}
	t, err := m.AddTailnet(tc)
	if err != nil && t == nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	// Give the node a moment to reach control, so the reply carries the
	// login URL when there is one.
	deadline := time.Now().Add(5 * time.Second)
	for t.Enabled() && time.Now().Before(deadline) {
		if st := t.Status(); st.AuthURL != "" || st.State == "Running" {
			break
		}
		time.Sleep(200 * time.Millisecond)
	}
	w.WriteHeader(http.StatusCreated)
	writeJSON(w, t.Status())
}

func (m *Mux) serveRemoveTailnet(w http.ResponseWriter, r *http.Request) {
	if !guard(w, r) {
		return
	}
	if err := m.RemoveTailnet(r.PathValue("name")); err != nil {
		code := http.StatusInternalServerError
		if errors.Is(err, os.ErrNotExist) {
			code = http.StatusNotFound
		}
		http.Error(w, err.Error(), code)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (m *Mux) serveLogout(w http.ResponseWriter, r *http.Request) {
	if !guard(w, r) {
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	defer cancel()
	name := r.PathValue("name")
	if err := m.Logout(ctx, name); err != nil {
		code := http.StatusInternalServerError
		if errors.Is(err, os.ErrNotExist) {
			code = http.StatusNotFound
		}
		http.Error(w, err.Error(), code)
		return
	}
	// As with adding one, wait briefly so the reply carries the login URL.
	t := m.get(name)
	if t == nil {
		http.Error(w, "removed while logging out", http.StatusNotFound)
		return
	}
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if st := t.Status(); st.AuthURL != "" || st.State == "Running" {
			break
		}
		time.Sleep(200 * time.Millisecond)
	}
	writeJSON(w, t.Status())
}

func (m *Mux) serveSettings(w http.ResponseWriter, r *http.Request) {
	if !guard(w, r) {
		return
	}
	var s Settings
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<16)).Decode(&s); err != nil {
		http.Error(w, "bad JSON: "+err.Error(), http.StatusBadRequest)
		return
	}
	if err := m.SetSettings(s); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	writeJSON(w, map[string]bool{"restart_required": true})
}

func (m *Mux) serveRestart(w http.ResponseWriter, r *http.Request) {
	if !guard(w, r) {
		return
	}
	if m.Restart == nil {
		http.Error(w, "restart not supported", http.StatusNotImplemented)
		return
	}
	w.WriteHeader(http.StatusAccepted)
	writeJSON(w, map[string]string{"status": "restarting"})
	go func() {
		time.Sleep(200 * time.Millisecond) // let the reply go out
		m.Restart()
	}()
}

func (m *Mux) serveLogs(w http.ResponseWriter, r *http.Request) {
	n, _ := strconv.Atoi(r.URL.Query().Get("n"))
	if n <= 0 || n > logRingSize {
		n = 200
	}
	writeJSON(w, Logs.Last(n))
}

// --- log ring ---

const logRingSize = 1000

// Logs keeps the daemon's recent log lines for GET /logs. main tees the
// standard logger into it.
var Logs = &LogRing{}

type LogRing struct {
	mu    sync.Mutex
	lines []string
	part  []byte
}

func (l *LogRing) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.part = append(l.part, p...)
	for {
		i := slices.Index(l.part, '\n')
		if i < 0 {
			break
		}
		l.lines = append(l.lines, string(l.part[:i]))
		l.part = l.part[i+1:]
	}
	if over := len(l.lines) - logRingSize; over > 0 {
		l.lines = slices.Delete(l.lines, 0, over)
	}
	return len(p), nil
}

func (l *LogRing) Last(n int) []string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return slices.Clone(l.lines[max(0, len(l.lines)-n):])
}
