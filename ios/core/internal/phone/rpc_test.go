package phone

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"tailscale.com/envknob"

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
	for _, msg := range []string{`{"method":"POST","path":"tailnets","body":{"name":"work","auth_key":"literal"}}`, `{"method":"POST","path":"fetch","host":"file:///tmp"}`, strings.Repeat("x", 65537)} {
		if got := Dispatch(t.Context(), nil, []byte(msg)); got.Status != 400 {
			t.Errorf("invalid request returned %d", got.Status)
		}
	}
}

// The app tells a running VPN to stop sending logs.
func TestStopLogUploads(t *testing.T) {
	t.Cleanup(func() { envknob.Setenv("TS_NO_LOGS_NO_SUPPORT", "") })
	if got := Dispatch(t.Context(), nil, []byte(`{"method":"POST","path":"logs/off"}`)); got.Status != 200 || got.Body == nil || !envknob.NoLogsNoSupport() {
		t.Errorf("%+v, uploads off: %v", got, envknob.NoLogsNoSupport())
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

func TestUnicodeActionsAndEmptyReply(t *testing.T) {
	cfg := &mux.Config{StateDir: t.TempDir(), Tailnets: []mux.TailnetConfig{{Name: "home"}, {Name: "café"}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := mux.New(cfg, mux.Options{MemStore: true})
	defer m.Close()
	for _, name := range []string{"café", "cafe\u0301", "東京２"} {
		if !validLabel.MatchString(name) {
			t.Fatal(name)
		}
		for _, action := range []string{"enable", "disable", "logout"} {
			if !allowed.MatchString("POST tailnets/" + name + "/" + action) {
				t.Fatal(name, action)
			}
		}
	}
	for _, action := range []string{"disable", "enable"} {
		msg, _ := json.Marshal(request{Method: "POST", Path: "tailnets/café/" + action})
		if got := Dispatch(t.Context(), m, msg); got.Status != 200 || m.Tailnet("café").Enabled() != (action == "enable") {
			t.Fatal(action, got.Status)
		}
	}
	got := Dispatch(t.Context(), m, []byte(`{"method":"DELETE","path":"tailnets/café"}`))
	wire, err := json.Marshal(got)
	if err != nil || string(wire) != `{"status":204,"body":""}` || m.Tailnet("café") != nil {
		t.Fatalf("removal: %s, %v", wire, err)
	}
}

func TestJoinedLabel(t *testing.T) {
	// Swift treats the consonants, virama and joiner as one letter.
	const name = "क्\u200dष"
	cfg := &mux.Config{StateDir: t.TempDir(), Tailnets: []mux.TailnetConfig{{Name: "home"}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := mux.New(cfg, mux.Options{MemStore: true})
	defer m.Close()
	body, _ := json.Marshal(map[string]string{"name": name})
	for _, tc := range []struct {
		method, path string
		status       int
	}{
		{"POST", "tailnets", http.StatusCreated},
		{"POST", "tailnets/" + name + "/disable", http.StatusOK},
		{"POST", "tailnets/" + name + "/enable", http.StatusOK},
		{"DELETE", "tailnets/" + name, http.StatusNoContent},
	} {
		msg, _ := json.Marshal(request{Method: tc.method, Path: tc.path, Body: body})
		if got := Dispatch(t.Context(), m, msg); got.Status != tc.status {
			t.Fatalf("%s %s: %d", tc.method, tc.path, got.Status)
		}
	}
}

func TestChangePolicy(t *testing.T) {
	cfg := &mux.Config{StateDir: t.TempDir(), Tailnets: []mux.TailnetConfig{{Name: "café", ShieldsUp: true}}}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	path := cfg.StateDir + "/config.json"
	if err := cfg.Save(path); err != nil {
		t.Fatal(err)
	}
	m := mux.New(cfg, mux.Options{MemStore: true})
	defer m.Close()
	m.ConfigPath = path
	if err := m.SetEnabled(t.Context(), "café", false); err != nil {
		t.Fatal(err)
	}
	for body, want := range map[string]int{
		`{"shields_up":false,"peer_only":true}`: http.StatusOK,
		`{"control_url":"https://example.org"}`: http.StatusBadRequest,
	} {
		msg, _ := json.Marshal(request{Method: "PATCH", Path: "tailnets/café", Body: json.RawMessage(body)})
		if got := Dispatch(t.Context(), m, msg); got.Status != want {
			t.Errorf("%s: %d %s", body, got.Status, got.Body)
		}
	}
	saved, err := mux.LoadConfig(path)
	if err != nil {
		t.Fatal(err)
	}
	if tn := saved.Tailnets[0]; tn.ShieldsUp || !tn.PeerOnly || tn.ControlURL != "" {
		t.Errorf("saved %+v", tn)
	}
}

func TestUnsafeLabels(t *testing.T) {
	for _, name := range []string{"", "a.b", "a/b", `a\b`, "a%2fb", "a?b", "a#b", "a b", "a\tb", "a\x00b", "a\u00a0b"} {
		if validLabel.MatchString(name) || allowed.MatchString("DELETE tailnets/"+name) || allowed.MatchString("POST tailnets/"+name+"/enable") {
			t.Errorf("accepted unsafe name %q", name)
		}
	}
}

func TestPreviewRedirects(t *testing.T) {
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/":
			http.Redirect(w, r, "/login", http.StatusFound)
		case "/login":
			w.Write([]byte(strings.Repeat("x", 5000)))
		case "/loop":
			http.Redirect(w, r, "/loop", http.StatusTemporaryRedirect)
		case "/credentials":
			http.Redirect(w, r, "https://user:password@"+r.Host+"/login", http.StatusFound)
		case "/scheme":
			http.Redirect(w, r, "file:///tmp", http.StatusFound)
		}
	}))
	defer srv.Close()
	tr := srv.Client().Transport
	start := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, srv.URL, http.StatusMovedPermanently)
	}))
	defer start.Close()
	got := preview(t.Context(), start.URL, tr)
	if got.Status != 200 || len(got.Body) != 4096 {
		t.Fatal(got.Status, len(got.Body))
	}
	for _, path := range []string{"/loop", "/credentials", "/scheme"} {
		got := preview(t.Context(), srv.URL+path, tr)
		if got.Status != 502 || strings.Contains(string(got.Body), "password") {
			t.Fatal(path, got.Status)
		}
	}
}
