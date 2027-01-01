//go:build ios

package main

import "C"

import (
	"io"
	"log"

	"github.com/GrowlyX/tailmux/ios/core/internal/phone"
)

// Guarded by mu, like running.
var logFile *phone.Log

func init() { log.SetOutput(io.Discard) } // until TailmuxLogTo

// TailmuxLogTo sends the log to the file at path, without login links and
// keys. Calling it again reopens the file, in case it was deleted.
//
//export TailmuxLogTo
func TailmuxLogTo(path *C.char) {
	mu.Lock()
	defer mu.Unlock()
	next, err := phone.OpenLog(C.GoString(path))
	if err != nil {
		log.SetOutput(io.Discard)
	} else {
		log.SetOutput(next)
	}
	if logFile != nil {
		logFile.Close()
	}
	logFile = next
}

// TailmuxLog adds a line to the log.
//
//export TailmuxLog
func TailmuxLog(message *C.char) { log.Print(C.GoString(message)) }
