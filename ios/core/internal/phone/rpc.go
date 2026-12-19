package phone

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/GrowlyX/tailmux/internal/mux"
)

type request struct {
	Method string
	Path   string
	Host   string
	Body   json.RawMessage
}

type reply struct {
	Status int    `json:"status"`
	Body   []byte `json:"body"`
}

var allowed = regexp.MustCompile(`^(GET (status|stats|peers|exit-nodes|resolve)|PUT exit-node|POST tailnets(/[a-z0-9-]+/(enable|disable|logout))?|DELETE tailnets/[a-z0-9-]+)$`)

// Reuse the daemon's JSON handlers in memory. Only origin-form requests
// are permitted, so the proxy and LocalAPI are unreachable.
func Dispatch(ctx context.Context, m *mux.Mux, msg []byte) reply {
	var r request
	if len(msg) > 65536 || json.Unmarshal(msg, &r) != nil {
		return reply{400, []byte("Invalid message")}
	}
	ctx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	if r.Method == "POST" && r.Path == "fetch" {
		return fetch(ctx, m, r.Host)
	}
	if !allowed.MatchString(r.Method+" "+r.Path) || strings.Contains(r.Method, " ") {
		return reply{403, []byte("Unsupported operation")}
	}
	if r.Path == "tailnets" {
		var add struct {
			Name    string `json:"name"`
			Control string `json:"control_url,omitempty"`
			Key     string `json:"auth_key,omitempty"`
			Shields bool   `json:"shields_up"`
			Peers   bool   `json:"peer_only"`
		}
		add.Shields = true
		if json.Unmarshal(r.Body, &add) != nil || (add.Key != "" && !strings.HasPrefix(add.Key, "keychain:")) {
			return reply{400, []byte("Invalid tailnet")}
		}
		r.Body, _ = json.Marshal(add)
	}
	req, err := http.NewRequestWithContext(ctx, r.Method, "/"+r.Path, bytes.NewReader(r.Body))
	if err != nil {
		return reply{400, []byte("Invalid request")}
	}
	req.Header.Set("X-Tailmux", "1")
	if r.Path == "resolve" {
		req.URL.RawQuery = url.Values{"host": {r.Host}}.Encode()
	}
	w := httptest.NewRecorder()
	m.HTTPHandler("").ServeHTTP(w, req)
	if w.Body.Len() > 1<<20 {
		return reply{413, []byte("Response too large")}
	}
	return reply{w.Code, w.Body.Bytes()}
}

func fetch(ctx context.Context, m *mux.Mux, raw string) reply {
	req, err := http.NewRequestWithContext(ctx, "GET", raw, nil)
	if err != nil || req.URL.Hostname() == "" || req.URL.User != nil || (req.URL.Scheme != "http" && req.URL.Scheme != "https") {
		return reply{400, []byte("Enter an HTTP or HTTPS URL")}
	}
	tr := &http.Transport{DisableKeepAlives: true, MaxResponseHeaderBytes: 65536, DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
		c, _, err := m.DialTailnet(ctx, network, addr)
		return c, err
	}}
	resp, err := tr.RoundTrip(req)
	if err != nil {
		return reply{502, []byte(err.Error())}
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 4096))
	if err != nil {
		return reply{502, []byte(err.Error())}
	}
	return reply{resp.StatusCode, data}
}
