//go:build windows

package tun

import (
	"testing"

	"golang.org/x/sys/windows"
)

func TestNRPTRuleNamesAreValidGUIDs(t *testing.T) {
	seen := make(map[string]bool)
	for i := range 3 {
		name := nrptRuleName(i)
		if _, err := windows.GUIDFromString(name); err != nil {
			t.Fatalf("rule %d: %q is not a valid GUID: %v", i, name, err)
		}
		if !isTailmuxNRPTRule(name) {
			t.Fatalf("rule %d: %q is not recognized as Tailmux's", i, name)
		}
		if seen[name] {
			t.Fatalf("rule %d: duplicate name %q", i, name)
		}
		seen[name] = true
	}
	if !isTailmuxNRPTRule("{tailmux-00}") {
		t.Fatal("legacy Tailmux NRPT key is not recognized for cleanup")
	}
	if isTailmuxNRPTRule("{37217669-42DA-4657-A55B-0D995D328250}") {
		t.Fatal("Tailscale's NRPT key is recognized as Tailmux's")
	}
}
