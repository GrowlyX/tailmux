package main

import (
	"net"
	"testing"

	"github.com/GrowlyX/tailmux/internal/mux"
)

func TestTUNOnly(t *testing.T) {
	occupied, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	addr := occupied.Addr().String()
	cfg := &mux.Config{SOCKS5: addr, HTTP: addr, TUN: mux.TUNConfig{Enabled: true}}
	m := mux.New(cfg, mux.Options{})
	defer m.Close()
	if err := startProxies(m, cfg); err == nil {
		t.Fatal("expected default mode to bind the occupied port")
	}
	cfg.TUN.Only = true
	if err := startProxies(m, cfg); err != nil {
		t.Fatalf("TUN-only mode tried to bind a proxy: %v", err)
	}
	cfg.TUN.Enabled = false
	if err := startProxies(m, cfg); err == nil {
		t.Fatal("accepted tun.only without TUN mode")
	}
}
