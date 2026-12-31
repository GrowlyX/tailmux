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
	"time"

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

// logMemory keeps a record in the log, so that when iOS ends the tunnel for
// using too much, the log shows what led up to it.
func logMemory(ctx context.Context) {
	var rec phone.MemoryRecorder
	tick := time.NewTicker(5 * time.Second)
	defer tick.Stop()
	for {
		if m, ok := phone.ReadMemory(); ok && rec.Worth(time.Now(), m) {
			log.Print(m)
		}
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
	}
}
