//go:build ios

package main

import "C"

import (
	"encoding/json"

	"github.com/GrowlyX/tailmux/internal/mux"
)

// Guarded by mu, like running.
var nextPolicy *mux.Demand

//export TailmuxDemand
func TailmuxDemand(raw *C.char) C.int {
	mu.Lock()
	defer mu.Unlock()
	if raw == nil {
		nextPolicy = nil
		return 0
	}
	var policy mux.Demand
	if json.Unmarshal([]byte(C.GoString(raw)), &policy) != nil {
		return -1
	}
	nextPolicy = &policy
	if running != nil {
		if err := running.m.ConfigureDemand(policy); err != nil {
			return -1
		}
	}
	return 0
}
