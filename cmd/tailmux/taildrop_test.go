//go:build !windows

package main

import (
	"testing"

	"tailscale.com/ipn/ipnext"
)

// The mux end-to-end test can't catch a missing Taildrop: the lab's test
// packages link it in on their own. This package's tests don't, so it
// checks what the shipped binary registers.
func TestTaildropBuiltIn(t *testing.T) {
	for d := range ipnext.Extensions() {
		if d.Name() == "taildrop" {
			return
		}
	}
	t.Fatal("taildrop is not linked in: tailscale file cp/get would get 404s")
}
