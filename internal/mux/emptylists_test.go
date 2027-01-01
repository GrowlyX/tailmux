package mux

import (
	"net/http/httptest"
	"strings"
	"testing"
)

// The apps can't decode null where they expect a list, and then keep
// showing the last one they got.
func TestEmptyListsAreNotNull(t *testing.T) {
	m := New(&Config{Tailnets: []TailnetConfig{{Name: "home"}}}, Options{})
	for _, path := range []string{"/peers", "/exit-nodes"} { // home isn't running
		w := httptest.NewRecorder()
		m.HTTPHandler("").ServeHTTP(w, httptest.NewRequest("GET", path, nil))
		if body := w.Body.String(); !strings.Contains(body, "[]") {
			t.Errorf("GET %s: %s", path, body)
		}
	}
	if m.dropTailnet("home"); len(m.list()) != 0 {
		t.Fatal("home is still there")
	}
	for _, path := range []string{"/status", "/stats"} {
		w := httptest.NewRecorder()
		m.HTTPHandler("").ServeHTTP(w, httptest.NewRequest("GET", path, nil))
		if body := w.Body.String(); !strings.Contains(body, `"tailnets": []`) {
			t.Errorf("GET %s: %s", path, body)
		}
	}
}
