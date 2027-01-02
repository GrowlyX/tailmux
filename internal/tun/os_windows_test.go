//go:build windows

package tun

import (
	"testing"

	"golang.org/x/sys/windows"
)

func TestTailmuxWintunIdentityIsNotTailscale(t *testing.T) {
	tailscaleGUID, err := windows.GUIDFromString("{37217669-42da-4657-a55b-0d995d328250}")
	if err != nil {
		t.Fatal(err)
	}
	if tailmuxTUNGUID == tailscaleGUID {
		t.Fatal("Tailmux TUN GUID collides with Tailscale's fixed Wintun GUID")
	}
}
