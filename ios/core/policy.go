//go:build ios

package main

import "C"

import (
	"encoding/json"

	"github.com/GrowlyX/tailmux/ios/core/internal/phone"
)

// TailmuxEditPolicy needs no running tailmux.
//
//export TailmuxEditPolicy
func TailmuxEditPolicy(text, patch *C.char) *C.char {
	b, _ := json.Marshal(phone.EditPolicy(C.GoString(text), C.GoString(patch)))
	return C.CString(string(b))
}
