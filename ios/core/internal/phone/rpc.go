package phone

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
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

// Both onboarding and Settings use TailnetDraft.cleanName. Keep its
// grapheme clusters intact here. The bridge only needs a single literal
// path segment, with no escapes, delimiters, whitespace or controls.
const label = `[^./\\%?#\p{Z}\p{Cc}]+`

var validLabel = regexp.MustCompile("^" + label + "$")
var allowed = regexp.MustCompile(`^(GET (status|stats|peers|exit-nodes|resolve)|PUT exit-node|POST tailnets(/` + label + `/(enable|disable|logout))?|(DELETE|PATCH) tailnets/` + label + `)$`)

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
	if r.Method == "POST" && r.Path == "logs/off" {
		StopLogUploads()
		return reply{200, []byte{}}
	}
	if r.Method == "GET" && r.Path == "memory" {
		m, ok := ReadMemory()
		if !ok {
			return reply{501, []byte("Not available here")}
		}
		b, _ := json.Marshal(m)
		return reply{200, b}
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
		if json.Unmarshal(r.Body, &add) != nil || !validLabel.MatchString(add.Name) || (add.Key != "" && !strings.HasPrefix(add.Key, "keychain:")) {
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
	// Swift decodes body as non-optional Data. A nil slice encodes as null.
	if w.Body.Len() == 0 {
		return reply{w.Code, []byte{}}
	}
	return reply{w.Code, w.Body.Bytes()}
}

// StopLogUploads keeps the nodes' logs off Tailscale's servers from now on,
// in this process.
func StopLogUploads() {
	mux.DisableLogUploads("log uploads are off. Turn on Settings > Data use > Send logs to Tailscale, then restart tailmux.")
}

func fetch(ctx context.Context, m *mux.Mux, raw string) reply {
	tr := &http.Transport{DisableKeepAlives: true, MaxResponseHeaderBytes: 65536, DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
		c, _, err := m.DialTailnet(ctx, network, addr)
		return c, err
	}}
	return preview(ctx, raw, tr)
}

func validURL(u *url.URL) bool {
	return u.Hostname() != "" && u.User == nil && (u.Scheme == "http" || u.Scheme == "https")
}

func preview(ctx context.Context, raw string, tr http.RoundTripper) reply {
	req, err := http.NewRequestWithContext(ctx, "GET", raw, nil)
	if err != nil || !validURL(req.URL) {
		return reply{400, []byte("Enter an HTTP or HTTPS URL")}
	}
	client := http.Client{Transport: tr, CheckRedirect: func(next *http.Request, via []*http.Request) error {
		if len(via) > 5 {
			return errors.New("too many redirects")
		}
		if !validURL(next.URL) {
			return errors.New("invalid redirect destination")
		}
		return nil
	}}
	resp, err := client.Do(req)
	if err != nil {
		return reply{502, []byte("Preview request failed")}
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 4096))
	if err != nil {
		return reply{502, []byte(err.Error())}
	}
	return reply{resp.StatusCode, data}
}
