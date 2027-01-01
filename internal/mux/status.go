package mux

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/netip"
	"strings"
	"time"

	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/tailcfg"
)

// nodeStatus is what refresh uses of a node's status (ipnstate.Status).
type nodeStatus struct {
	BackendState   string
	AuthURL        string
	TailscaleIPs   []netip.Addr
	Self           *struct{ DNSName string }
	ExitNodeStatus *struct{ ID tailcfg.StableNodeID }
	CurrentTailnet *struct{ MagicDNSSuffix string }
}

// peerStatus is what refresh uses of one device (ipnstate.PeerStatus).
type peerStatus struct {
	ID             string
	HostName       string
	DNSName        string
	TailscaleIPs   []netip.Addr
	PrimaryRoutes  []netip.Prefix
	Online         bool
	OS             string
	LastSeen       time.Time
	ExitNodeOption bool
	Location       *tailcfg.Location
}

// status asks the node for its status, as local.Client.Status does, and
// hands each device to peer. That call reads the whole answer and decodes
// every field, megabytes for a large tailnet, each time. This one decodes
// the answer as it arrives and keeps only what refresh uses. A nil peer
// asks for the status without the devices.
func (t *Tailnet) status(ctx context.Context, peer func(*peerStatus)) (*nodeStatus, error) {
	url := "http://" + apitype.LocalAPIHost + "/localapi/v0/status"
	if peer == nil {
		url += "?peers=false"
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	// The devices fill the in-memory connection's buffer, 256 KB, and the
	// client would keep the idle connection, buffer and all, for good.
	req.Close = peer != nil
	res, err := t.lc.DoLocalRequest(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		msg, _ := io.ReadAll(io.LimitReader(res.Body, 1<<10))
		return nil, fmt.Errorf("status: %s: %s", res.Status, strings.TrimSpace(string(msg)))
	}
	st, err := readStatus(res.Body, peer)
	if err != nil {
		return nil, fmt.Errorf("status: %w", err)
	}
	return st, nil
}

// readStatus decodes a status one field and one device at a time.
func readStatus(r io.Reader, peer func(*peerStatus)) (*nodeStatus, error) {
	dec := json.NewDecoder(r)
	if err := openObject(dec); err != nil {
		return nil, err
	}
	st := &nodeStatus{}
	for dec.More() {
		key, err := dec.Token()
		if err != nil {
			return nil, err
		}
		var into any
		switch key {
		case "BackendState":
			into = &st.BackendState
		case "AuthURL":
			into = &st.AuthURL
		case "TailscaleIPs":
			into = &st.TailscaleIPs
		case "Self":
			into = &st.Self
		case "ExitNodeStatus":
			into = &st.ExitNodeStatus
		case "CurrentTailnet":
			into = &st.CurrentTailnet
		case "Peer":
			err = readPeers(dec, peer)
		default:
			err = skipValue(dec)
		}
		if into != nil {
			err = dec.Decode(into)
		}
		if err != nil {
			return nil, err
		}
	}
	_, err := dec.Token() // the closing brace
	return st, err
}

// readPeers decodes the devices, a JSON object keyed by node key or null.
func readPeers(dec *json.Decoder, peer func(*peerStatus)) error {
	if peer == nil {
		return skipValue(dec)
	}
	tok, err := dec.Token()
	if err != nil || tok == nil {
		return err
	}
	if tok != json.Delim('{') {
		return fmt.Errorf("devices: unexpected %v", tok)
	}
	for dec.More() {
		if _, err := dec.Token(); err != nil { // the node key
			return err
		}
		var ps peerStatus
		if err := dec.Decode(&ps); err != nil {
			return err
		}
		peer(&ps)
	}
	_, err = dec.Token()
	return err
}

func openObject(dec *json.Decoder) error {
	tok, err := dec.Token()
	if err != nil {
		return err
	}
	if tok != json.Delim('{') {
		return fmt.Errorf("unexpected %v", tok)
	}
	return nil
}

// skipValue reads past one value without keeping it.
func skipValue(dec *json.Decoder) error {
	for depth := 0; ; {
		tok, err := dec.Token()
		if err != nil {
			return err
		}
		switch tok {
		case json.Delim('{'), json.Delim('['):
			depth++
		case json.Delim('}'), json.Delim(']'):
			depth--
		}
		if depth == 0 {
			return nil
		}
	}
}
