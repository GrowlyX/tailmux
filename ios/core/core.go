//go:build ios

// Command core is tailmux built as a C library for the iOS app and its
// packet tunnel. The app sends private messages to the core.
// Build it with ios/scripts/build-core.sh.
package main

/*
#include <stdlib.h>
typedef void (*tailmux_settings_fn)(const char *json, void *ctx);
static void tailmux_call(tailmux_settings_fn f, const char *json, void *ctx) { f(json, ctx); }
*/
import "C"

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strings"
	"sync"
	"unsafe"

	wgtun "github.com/tailscale/wireguard-go/tun"
	"golang.org/x/sys/unix"

	"github.com/GrowlyX/tailmux/internal/mux"
	"github.com/GrowlyX/tailmux/internal/tun"
	"github.com/GrowlyX/tailmux/ios/core/internal/phone"
)

type instance struct {
	workers sync.WaitGroup

	cancel context.CancelFunc
	m      *mux.Mux
	sys    *tun.System
	files  *phone.Files

	ctx      context.Context
	requests sync.WaitGroup
}

var (
	mu      sync.Mutex
	running *instance
)

// TailmuxStart starts tailmux from the config file at configPath. With
// tunFD >= 0 it also runs TUN mode on that packet tunnel, calling fn
// with the routes and DNS as JSON (tun.Settings) whenever they change.
// It returns NULL, or an error the caller frees.
//
//export TailmuxStart
func TailmuxStart(configPath *C.char, tunFD C.int, fn C.tailmux_settings_fn, fnCtx unsafe.Pointer) *C.char {
	mu.Lock()
	defer mu.Unlock()
	if running != nil {
		return C.CString("tailmux is already running")
	}
	if tunFD >= 0 {
		tuneTunnel(tunnelProcs, tunnelGC, tunnelLimitMB)
	}
	inst, err := start(C.GoString(configPath), int(tunFD), func(s tun.Settings) {
		b, _ := json.Marshal(s)
		cs := C.CString(string(b))
		defer C.free(unsafe.Pointer(cs))
		C.tailmux_call(fn, cs, fnCtx)
	})
	if err != nil {
		return C.CString(err.Error())
	}
	running = inst
	return nil
}

// TailmuxStop stops tailmux and waits for its tailnets to close.
//
//export TailmuxStop
func TailmuxStop() {
	mu.Lock()
	defer mu.Unlock()
	if running != nil {
		running.stop()
		running = nil
	}
}

// TailmuxVersion returns the version of tailmux, which the caller frees.
//
//export TailmuxVersion
func TailmuxVersion() *C.char { return C.CString(mux.Version) }

// TailmuxFindTunnelFD returns the packet tunnel's utun descriptor in
// this process, or -1. NEPacketTunnelFlow doesn't expose it.
//
//export TailmuxFindTunnelFD
func TailmuxFindTunnelFD() C.int {
	for fd := 0; fd < 1024; fd++ {
		// SYSPROTO_CONTROL, UTUN_OPT_IFNAME
		if name, err := unix.GetsockoptString(fd, 2, 2); err == nil && strings.HasPrefix(name, "utun") {
			return C.int(fd)
		}
	}
	return -1
}

const (
	// WireGuard starts three workers per Go processor per tailnet.
	tunnelProcs = 2
	// Collect early on small networks. A tight limit alone makes Go
	// collect continuously once large peer maps fill the budget.
	tunnelGC      = 30
	tunnelLimitMB = 42
)

func tuneTunnel(procs, gc int, limitMB int64) {
	runtime.GOMAXPROCS(procs)
	debug.SetGCPercent(gc)
	debug.SetMemoryLimit(limitMB << 20)
}

// openTunnel turns the packet tunnel's descriptor into a device. The memory
// probe has none and replaces it.
var openTunnel = func(fd int) (wgtun.Device, error) {
	// The provider owns the original descriptor for its whole lifetime.
	owned, err := unix.Dup(fd)
	if err != nil {
		return nil, err
	}
	file := os.NewFile(uintptr(owned), "utun")
	// No MTU: iOS refuses to let an app set it. It comes with the
	// tunnel's network settings instead.
	dev, err := wgtun.CreateTUNFromFile(file, 0)
	if err != nil {
		file.Close()
		return nil, fmt.Errorf("packet tunnel: %w", err)
	}
	return dev, nil
}

func start(path string, fd int, apply func(tun.Settings)) (inst *instance, err error) {
	cfg, err := phone.LoadConfig(path)
	if err != nil {
		return nil, err
	}
	f := false
	cfg.Updates.Check = &f // the App Store updates the app

	inst = &instance{}
	starting := inst
	defer func() {
		if err != nil {
			starting.stop()
		}
	}()
	m := mux.New(cfg, mux.Options{ResolveAuthKey: lookupKey, Room: &phone.MemoryRoom{Free: debug.FreeOSMemory}})
	m.ConfigPath = path
	inst.m = m
	if inst.files, err = phone.NewFiles(filepath.Dir(path)); err != nil {
		return nil, fmt.Errorf("file transfers: %w", err)
	}
	if fd >= 0 && nextPolicy != nil {
		if err := m.ConfigureDemand(*nextPolicy); err != nil {
			return nil, err
		}
	}
	if err := m.PinStates(); err != nil {
		log.Printf("config: recording state directories: %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	inst.ctx, inst.cancel = ctx, cancel
	if fd >= 0 {
		dev, err := openTunnel(fd)
		if err != nil {
			return nil, err
		}
		sys, err := tun.StartOn(ctx, m, cfg, dev, apply)
		if err != nil {
			dev.Close()
			return nil, err
		}
		inst.sys = sys
		inst.workers.Go(func() {
			<-sys.Done()
			if err := ctx.Err(); err == nil {
				apply(tun.Settings{}) // invalid gateway signals a lost device
			}
		})
		m.TUNStatus = func() any {
			return map[string]any{"interface": sys.Interface(), "fake_range": sys.FakeIPs().Prefix().String(), "dns": true}
		}
	}
	inst.workers.Go(func() { watchMemory(ctx, m) })
	// Tailnets that need a login keep trying in the background; the app
	// shows their login links from /status.
	inst.workers.Add(1)
	go func() {
		defer inst.workers.Done()
		if err := m.Start(ctx); err != nil && !errors.Is(err, context.Canceled) {
			log.Printf("start: %v", err)
		}
	}()
	return inst, nil
}

func (i *instance) stop() {
	if i.cancel != nil {
		i.cancel()
	}
	i.workers.Wait()
	if i.files != nil {
		i.files.Close()
	}
	if i.sys != nil {
		i.sys.Close()
	}
	i.requests.Wait()
	if i.m != nil {
		i.m.Close()
	}
}

// TailmuxDisableLogUploads keeps the Tailscale nodes' logs off Tailscale's
// servers. It lasts for the process.
//
//export TailmuxDisableLogUploads
func TailmuxDisableLogUploads() {
	mux.DisableLogUploads("log uploads are off. Turn on Settings > Data use > Send logs to Tailscale, then restart tailmux.")
}

// TailmuxIdle is how many seconds nothing has used the tailnets, or 0 while
// tailmux is stopped.
//
//export TailmuxIdle
func TailmuxIdle() C.double {
	mu.Lock()
	defer mu.Unlock()
	if running == nil {
		return 0
	}
	if running.files.Busy() {
		running.m.Touch()
	}
	return C.double(running.m.IdleFor().Seconds())
}

//export TailmuxRepair
func TailmuxRepair() {
	mu.Lock()
	defer mu.Unlock()
	if running != nil && running.sys != nil {
		running.sys.Repair("network changed")
	}
}
