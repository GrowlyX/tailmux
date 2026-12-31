package phone

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/GrowlyX/tailmux/internal/mux"
)

// Removing every tailnet must leave a config tailmux starts from again,
// and lists the app can decode, or there is no way to add a new one.
func TestRemoveEveryTailnet(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "config.json")
	// What PhoneConfig.create writes, with a second tailnet and an exit
	// node and pin that go with the tailnets.
	config, _ := json.Marshal(map[string]any{
		"state_dir": filepath.Join(dir, "state"),
		"hostname":  "iphone",
		"tailnets":  []map[string]any{{"name": "home"}, {"name": "work"}},
		"exit_node": map[string]string{"tailnet": "work", "node": "gw"},
		"pins":      map[string]string{"10.0.0.0/8": "home"},
		"tun":       map[string]bool{"cgnat": true},
	})
	if err := os.WriteFile(path, config, 0o600); err != nil {
		t.Fatal(err)
	}
	start := func() *mux.Mux {
		t.Helper()
		cfg, err := LoadConfig(path)
		if err != nil {
			t.Fatal(err)
		}
		m := mux.New(cfg, mux.Options{MemStore: true})
		t.Cleanup(func() { m.Close() })
		m.ConfigPath = path
		return m
	}
	send := func(m *mux.Mux, method, path, body string, want int) []byte {
		t.Helper()
		msg, _ := json.Marshal(request{Method: method, Path: path, Body: json.RawMessage(body)})
		got := Dispatch(t.Context(), m, msg)
		if got.Status != want {
			t.Fatalf("%s %s: %d %s", method, path, got.Status, got.Body)
		}
		return got.Body
	}
	checkEmptyLists := func(m *mux.Mux) {
		t.Helper()
		if b := strings.TrimSpace(string(send(m, "GET", "peers", "null", http.StatusOK))); b != "[]" {
			t.Errorf("peers: %s, want []", b)
		}
		for path, key := range map[string]string{"status": "tailnets", "stats": "tailnets", "exit-nodes": "nodes"} {
			var got map[string]json.RawMessage
			if err := json.Unmarshal(send(m, "GET", path, "null", http.StatusOK), &got); err != nil {
				t.Fatal(err)
			}
			if string(got[key]) != "[]" {
				t.Errorf("%s: %q is %s, want []", path, key, got[key])
			}
		}
	}

	m := start()
	for _, name := range []string{"home", "work"} {
		send(m, "DELETE", "tailnets/"+name, "null", http.StatusNoContent)
	}
	checkEmptyLists(m)

	m = start()
	if m.ExitNode() != nil {
		t.Error("the exit node outlived its tailnet")
	}
	checkEmptyLists(m)
	send(m, "POST", "tailnets", `{"name":"new"}`, http.StatusCreated)

	if m = start(); m.Tailnet("new") == nil || len(m.Tailnets()) != 1 {
		t.Errorf("after adding one and restarting: %d tailnets", len(m.Tailnets()))
	}
}

func TestLoadConfigStillRejectsBadConfigs(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.json")
	for _, config := range []string{
		`{"tailnets":[{"name":"a.b"}]}`,
		`{"tailnets":[],"exit_node":{"tailnet":"gone","node":"gw"}}`,
		`{"tailnets":`,
	} {
		if err := os.WriteFile(path, []byte(config), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := LoadConfig(path); err == nil {
			t.Errorf("accepted %s", config)
		}
	}
	if _, err := LoadConfig(path + ".missing"); err == nil {
		t.Error("accepted a missing file")
	}
}
