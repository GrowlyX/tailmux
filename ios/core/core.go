//go:build ios

// Command core is tailmux built as a C library for the iOS app and its
// packet tunnel. It runs the same daemon as `tailmux up`: the tailnets,
// SOCKS5, and the HTTP proxy and API the app talks to. Given the packet
// tunnel's file descriptor it also runs TUN mode on it, and reports the
// routes and DNS the tunnel should claim through a callback.
//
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
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime/debug"
	"strings"
	"sync"
	"unsafe"

	wgtun "github.com/tailscale/wireguard-go/tun"
	"golang.org/x/sys/unix"

	"github.com/GrowlyX/tailmux/internal/mux"
	"github.com/GrowlyX/tailmux/internal/tun"
)

func main() {}

type instance struct {
	workers sync.WaitGroup

	cancel context.CancelFunc
	m      *mux.Mux
	sys    *tun.System
	lns    []io.Closer
	logf   *os.File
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

// TailmuxSetMemoryLimit caps the Go heap, in bytes. Packet tunnels are
// killed above about 50 MB.
//
//export TailmuxSetMemoryLimit
func TailmuxSetMemoryLimit(bytes C.longlong) {
	debug.SetMemoryLimit(int64(bytes))
}

func start(path string, fd int, apply func(tun.Settings)) (inst *instance, err error) {
	cfg, err := mux.LoadConfig(path)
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
	if lf, err := os.OpenFile(filepath.Join(cfg.StateDir, "tailmux.log"), os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600); err == nil {
		inst.logf = lf
		log.SetOutput(io.MultiWriter(lf, mux.Logs))
	} else {
		log.SetOutput(mux.Logs)
	}

	m := mux.New(cfg, mux.Options{})
	m.ConfigPath = path
	inst.m = m
	if fd >= 0 && nextPolicy != nil {
		if err := m.ConfigureDemand(*nextPolicy); err != nil {
			return nil, err
		}
	}
	if err := m.PinStates(); err != nil {
		log.Printf("config: recording state directories: %v", err)
	}

	socksLn, err := net.Listen("tcp", cfg.SOCKS5)
	if err != nil {
		return nil, err
	}
	inst.lns = append(inst.lns, socksLn)
	httpLn, err := net.Listen("tcp", cfg.HTTP)
	if err != nil {
		return nil, err
	}
	inst.lns = append(inst.lns, httpLn)
	go m.ServeSOCKS5(socksLn)
	go (&http.Server{Handler: m.HTTPHandler(cfg.SOCKS5)}).Serve(httpLn)

	ctx, cancel := context.WithCancel(context.Background())
	inst.cancel = cancel
	if fd >= 0 {
		// The provider owns the original descriptor for its whole lifetime.
		owned, err := unix.Dup(fd)
		if err != nil {
			return nil, err
		}
		file := os.NewFile(uintptr(owned), "utun")
		dev, err := wgtun.CreateTUNFromFile(file, cfg.TUN.MTU)
		if err != nil {
			file.Close()
			return nil, fmt.Errorf("packet tunnel: %w", err)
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
	// Tailnets that need a login keep trying in the background; the app
	// shows their login links from /status.
	inst.workers.Add(1)
	go func() {
		defer inst.workers.Done()
		if err := m.Start(ctx); err != nil && !errors.Is(err, context.Canceled) {
			log.Printf("start: %v", err)
		}
	}()
	log.Printf("tailmux %s on iOS: http %s, socks5 %s, tun %v", mux.Version, cfg.HTTP, cfg.SOCKS5, fd >= 0)
	return inst, nil
}

func (i *instance) stop() {
	if i.cancel != nil {
		i.cancel()
	}
	i.workers.Wait()
	if i.sys != nil {
		i.sys.Close()
	}
	for _, l := range i.lns {
		l.Close()
	}
	if i.m != nil {
		i.m.Close()
	}
	if i.logf != nil {
		log.SetOutput(io.Discard)
		i.logf.Close()
	}
}

//export TailmuxRepair
func TailmuxRepair() {
	mu.Lock()
	defer mu.Unlock()
	if running != nil && running.sys != nil {
		running.sys.Repair("network changed")
	}
}
