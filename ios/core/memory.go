//go:build ios

package main

/*
#include <mach/mach.h>
#include <os/proc.h>

// What iOS counts against the process's limit, its highest value so far,
// and how much is left (0 if iOS doesn't say).
static int tailmux_memory(uint64_t *used, uint64_t *peak, uint64_t *left) {
	task_vm_info_data_t info;
	mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
	if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n) != KERN_SUCCESS) return -1;
	*used = info.phys_footprint;
	*peak = info.ledger_phys_footprint_peak > 0 ? info.ledger_phys_footprint_peak : 0;
	*left = os_proc_available_memory();
	return 0;
}
*/
import "C"

import (
	"context"
	"log"
	"runtime/debug"
	"time"

	"github.com/GrowlyX/tailmux/internal/mux"
	"github.com/GrowlyX/tailmux/ios/core/internal/phone"
)

func init() { phone.ProcessMemory = processMemory }

func processMemory() (used, peak, left uint64, ok bool) {
	var u, p, l C.uint64_t
	if C.tailmux_memory(&u, &p, &l) != 0 {
		return 0, 0, 0, false
	}
	return uint64(u), uint64(p), uint64(l), true
}

func memoryRoom() func() bool {
	r := phone.MemoryRoom{Free: debug.FreeOSMemory}
	r.Start()
	return r.More
}

// watchMemory keeps the process below iOS's limit. It also keeps a record in
// the log, so that when iOS ends the tunnel for using too much, the log shows
// what led up to it.
func watchMemory(ctx context.Context, m *mux.Mux) {
	var rec phone.MemoryRecorder
	guard := phone.MemoryGuard{
		Free: debug.FreeOSMemory,
		Pause: func() bool {
			_, ok := m.PauseOne("the VPN was running out of memory")
			return ok
		},
		Left: func() uint64 {
			_, _, left, _ := phone.ProcessMemory()
			return left
		},
	}
	for next := time.Duration(0); ; {
		select {
		case <-ctx.Done():
			return
		case <-time.After(next):
		}
		mem, ok := phone.ReadMemory()
		if !ok {
			return
		}
		if rec.Worth(time.Now(), mem) {
			log.Print(mem)
		}
		next = guard.Check(time.Now(), mem)
	}
}
