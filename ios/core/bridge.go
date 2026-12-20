//go:build ios

package main

/*
#include <stdlib.h>
extern char *TailmuxReadKey(const char *);
*/
import "C"

import (
	"encoding/json"
	"strings"
	"unsafe"

	"github.com/GrowlyX/tailmux/ios/core/internal/phone"
)

func lookupKey(ref string) string {
	id, ok := strings.CutPrefix(ref, "keychain:")
	if !ok {
		return ""
	}
	name := C.CString(id)
	defer C.free(unsafe.Pointer(name))
	key := C.TailmuxReadKey(name)
	if key == nil {
		return ""
	}
	defer C.free(unsafe.Pointer(key))
	return C.GoString(key)
}

//export TailmuxRequest
func TailmuxRequest(message *C.char) *C.char {
	mu.Lock()
	i := running
	if i == nil {
		mu.Unlock()
		return nil
	}
	i.requests.Add(1)
	mu.Unlock()
	defer i.requests.Done()
	b, _ := json.Marshal(phone.Dispatch(i.ctx, i.m, []byte(C.GoString(message))))
	return C.CString(string(b))
}
