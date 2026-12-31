//go:build ios && memprobe

package main

/*
// The app's keychain lookup, which the lab's tailnets don't use.
char *TailmuxReadKey(const char *ref) { return 0; }
*/
import "C"

import (
	"context"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"runtime"
	"runtime/pprof"
	"time"

	wgtun "github.com/tailscale/wireguard-go/tun"
	"github.com/tailscale/wireguard-go/tun/tuntest"
	"golang.org/x/sys/unix"

	"github.com/GrowlyX/tailmux/internal/tun"
	"github.com/GrowlyX/tailmux/ios/core/internal/phone"
)

// The core as a program that measures itself in the simulator against the
// lab. Use it to compare builds: only a real iPhone gives the real numbers.
// See ios/scripts/memprobe.sh.
func main() {
	config := flag.String("config", "", "config of the lab (TAILMUX_LAB)")
	idle := flag.Duration("idle", 30*time.Second, "how long to idle before and after the downloads")
	downloads := flag.Int("downloads", 3, "how many times to load 50 MB from each tailnet")
	ceiling := flag.Float64("ceiling", 0, "pretend iOS ends the process at this many MB; the simulator has no limit")
	limit := flag.Int64("limit", tunnelLimitMB, "Go memory limit in MiB")
	gc := flag.Int("gc", tunnelGC, "GOGC percentage")
	procs := flag.Int("procs", tunnelProcs, "GOMAXPROCS (0 keeps the runtime default)")
	profile := flag.String("profile", "", "write <this>.heap and <this>.goroutine at the end")
	flag.Parse()
	log.SetOutput(os.Stdout)

	openTunnel = func(int) (wgtun.Device, error) { return tuntest.NewChannelTUN().TUN(), nil }
	tuneTunnel(*procs, *gc, *limit)
	if *ceiling > 0 {
		read, most := phone.ProcessMemory, uint64(*ceiling*(1<<20))
		phone.ProcessMemory = func() (used, peak, left uint64, ok bool) {
			used, peak, _, ok = read()
			if peak > most {
				log.Fatalf("iOS would have ended the VPN: %.1f MB", float64(peak)/(1<<20))
			}
			return used, peak, most - used, ok
		}
	}
	base, _ := phone.ReadMemory()
	fmt.Println("start    ", base)
	inst, err := start(*config, 0, func(tun.Settings) {})
	if err != nil {
		log.Fatal(err)
	}
	begun := time.Now()
	for ready := false; !ready; time.Sleep(100 * time.Millisecond) {
		ready = true
		for _, t := range inst.m.Status().Tailnets {
			ready = ready && (t.Paused != "" || t.State == "Running" && t.Peers > 0)
		}
		if time.Since(begun) > time.Minute {
			log.Fatal("the tailnets didn't connect")
		}
	}
	say := func(phase string) {
		if m, ok := phone.ReadMemory(); ok {
			fmt.Println(phase, m)
		}
	}
	say("connected")
	average("idle     ", *idle)
	reportCPU()

	c := &http.Client{Transport: &http.Transport{DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
		conn, _, err := inst.m.Dial(ctx, network, addr)
		return conn, err
	}}}
	var downloaded int64
	started := time.Now()
	for range *downloads {
		for _, t := range inst.m.Status().Tailnets {
			if t.Paused != "" {
				continue
			}
			resp, err := c.Get("http://web." + t.Name + "/?bytes=50000000")
			if err != nil {
				log.Fatal(err)
			}
			n, err := io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
			if err != nil || n != 50_000_000 {
				log.Fatalf("%s: %d bytes, %v", t.Name, n, err)
			}
			downloaded += n
		}
	}
	if downloaded > 0 {
		fmt.Printf("downloads: %.1f MB/s\n", float64(downloaded)/1e6/time.Since(started).Seconds())
	}
	c.CloseIdleConnections()
	say("loaded   ")
	average("idle     ", *idle)
	reportCPU()

	if *profile != "" {
		runtime.GC()
		for _, kind := range []string{"heap", "goroutine"} {
			f, err := os.Create(*profile + "." + kind)
			if err != nil {
				log.Fatal(err)
			}
			pprof.Lookup(kind).WriteTo(f, 0)
			f.Close()
		}
		var m runtime.MemStats
		runtime.ReadMemStats(&m)
		const mb = 1 << 20
		fmt.Printf("go: heap in use %.1f, idle %.1f (%.1f given back), stacks %.1f, other %.1f MB, %d collections\n",
			float64(m.HeapInuse)/mb, float64(m.HeapIdle)/mb, float64(m.HeapReleased)/mb, float64(m.StackSys)/mb,
			float64(m.MSpanSys+m.MCacheSys+m.BuckHashSys+m.GCSys+m.OtherSys)/mb, m.NumGC)
	}
}

// Measure the probe itself, excluding the lab, simctl and profile collection.
func reportCPU() {
	var usage unix.Rusage
	if err := unix.Getrusage(unix.RUSAGE_SELF, &usage); err != nil {
		log.Fatal(err)
	}
	var m runtime.MemStats
	runtime.ReadMemStats(&m)
	fmt.Printf("cpu so far: %.2f s user, %.2f s system, %d collections\n",
		time.Duration(usage.Utime.Nano()).Seconds(), time.Duration(usage.Stime.Nano()).Seconds(), m.NumGC)
}

// average reads the memory every half second for d and prints the mean of
// the second half, since single readings depend on the last collection.
func average(phase string, d time.Duration) {
	time.Sleep(d / 2)
	var sum uint64
	n := uint64(0)
	var last phone.Memory
	for end := time.Now().Add(d / 2); time.Now().Before(end); time.Sleep(500 * time.Millisecond) {
		if m, ok := phone.ReadMemory(); ok {
			last = m
			sum += m.Used
			n++
		}
	}
	if n > 0 {
		last.Used = sum / n
		fmt.Println(phase, last)
	}
}
