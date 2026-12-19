package phone

import (
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/GrowlyX/tailmux/internal/mux"
)

func TestPrivateAPI(t *testing.T) {
	for _, path := range []string{"logs", "update", "config", "tailnets/a/localapi/status", "../status", "status?x", "http://example.org", "tailnets/a%2fb"} {
		for _, method := range []string{"GET", "POST", "CONNECT", "DELETE"} {
			b, _ := json.Marshal(request{Path: path, Method: method})
			if got := Dispatch(t.Context(), nil, b); got.Status != 403 {
				t.Errorf("%s %s: %d", method, path, got.Status)
			}
		}
	}
	for _, msg := range []string{`{"method":"POST","path":"tailnets","body":{"auth_key":"literal"}}`, `{"method":"POST","path":"fetch","host":"file:///tmp"}`, strings.Repeat("x", 65537)} {
		if got := Dispatch(t.Context(), nil, []byte(msg)); got.Status != 400 {
			t.Errorf("invalid request returned %d", got.Status)
		}
	}
}

func TestKeyReference(t *testing.T) {
	cfg := &mux.Config{StateDir: t.TempDir(), Tailnets: []mux.TailnetConfig{{Name: "home", AuthKey: "keychain:first"}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	path := cfg.StateDir + "/config.json"
	if err := cfg.Save(path); err != nil {
		t.Fatal(err)
	}
	var seen []string
	m := mux.New(cfg, mux.Options{MemStore: true, ResolveAuthKey: func(ref string) string { seen = append(seen, ref); return "runtime-value" }})
	defer m.Close()
	m.ConfigPath = path
	if _, err := m.AddTailnet(mux.TailnetConfig{Name: "work", AuthKey: "keychain:second"}); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil || strings.Contains(string(data), "runtime-value") || !strings.Contains(string(data), "keychain:second") || strings.Join(seen, ",") != "keychain:first,keychain:second" {
		t.Fatal("credential references did not round trip")
	}
	if got := Dispatch(t.Context(), m, []byte(`{"method":"GET","path":"status"}`)); got.Status != 200 || !json.Valid(got.Body) {
		t.Fatal("status failed")
	}
}
