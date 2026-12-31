package mux

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/GrowlyX/tailmux/internal/lab"
	"tailscale.com/envknob"
	"tailscale.com/ipn"
	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tailcfg/nodecap"
)

func resetNoLogs() {
	envknob.Setenv("TS_NO_LOGS_NO_SUPPORT", "")
	noLogsNoted.Store(false)
}

func TestExplainErrMessage(t *testing.T) {
	t.Cleanup(resetNoLogs)
	const raw = "tailnet requires logging to be enabled. Remove --no-logs-no-support from tailscaled command line."
	if got := explainErrMessage("something else"); got != "something else" {
		t.Errorf("unrelated message changed: %q", got)
	}
	envknob.Setenv("TS_NO_LOGS_NO_SUPPORT", "true")
	if got := explainErrMessage(raw); !strings.Contains(got, "logtail.enabled") {
		t.Errorf("control-set no-logs: got %q, want the Headscale fix", got)
	}
	noLogsAtStart = true
	t.Cleanup(func() { noLogsAtStart = false })
	if got := explainErrMessage(raw); !strings.Contains(got, "TS_NO_LOGS_NO_SUPPORT") {
		t.Errorf("env-set no-logs: got %q, want the env var named", got)
	}
}

func TestDisableLogUploads(t *testing.T) {
	t.Cleanup(resetNoLogs)
	fix := noLogsFix
	t.Cleanup(func() { noLogsAtStart, noLogsFix = false, fix })
	DisableLogUploads("uploads are off in Settings.")
	if !envknob.NoLogsNoSupport() || noLogsFromControl() {
		t.Error("uploads still on, or blamed on a control server")
	}
	if got, want := explainErrMessage("tailnet requires logging to be enabled"), "This tailnet requires logging, but uploads are off in Settings."; got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

// One tailnet's control server sending DisableLogTail (as Headscale does
// with logtail.enabled: false) stops another tailnet that requires
// logging. tailmux can't prevent that, but it has to say so.
func TestNoLogsFromOtherControl(t *testing.T) {
	if testing.Short() {
		t.Skip("spins up two tailnets")
	}
	netns.SetEnabled(false)
	t.Cleanup(func() { netns.SetEnabled(true) })
	t.Cleanup(resetNoLogs)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()

	head := lab.NewTailnet(t, "head")
	work := lab.NewTailnet(t, "work")
	work.Control.DefaultNodeCapabilities = &tailcfg.NodeCapMap{nodecap.DataPlaneAuditLogs: nil}

	cfg := &Config{
		StateDir: t.TempDir(),
		Hostname: "tailmux",
		Tailnets: []TailnetConfig{
			{Name: "head", ControlURL: head.URL, Ephemeral: true},
			{Name: "work", ControlURL: work.URL, Ephemeral: true},
		},
	}
	if err := cfg.Normalize(); err != nil {
		t.Fatal(err)
	}
	m := New(cfg, Options{MemStore: true})
	t.Cleanup(func() { m.Close() })
	if err := m.Start(ctx); err != nil {
		t.Fatal(err)
	}
	lab.Eventually(t, "both tailnets running", time.Minute, func() error {
		for _, tn := range m.Tailnets() {
			if st := tn.Status(); st.State != ipn.Running.String() {
				return fmt.Errorf("%s is %q", st.Name, st.State)
			}
		}
		return nil
	})

	st, err := m.get("head").lc.Status(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if !head.Control.AddRawMapResponse(st.Self.PublicKey, &tailcfg.MapResponse{Debug: &tailcfg.Debug{DisableLogTail: true}}) {
		t.Fatal("head's node isn't polling")
	}
	lab.Eventually(t, "no-logs mode", 30*time.Second, func() error {
		if !envknob.NoLogsNoSupport() {
			return fmt.Errorf("not on yet")
		}
		return nil
	})
	// Any new netmap for work now trips the logging requirement.
	lab.Eventually(t, "work stopped with a reason", time.Minute, func() error {
		for _, n := range work.Control.AllNodes() {
			work.Control.UpdateNode(n)
		}
		if st := m.get("work").Status(); !strings.Contains(st.Error, "logtail.enabled") {
			return fmt.Errorf("error %q", st.Error)
		}
		return nil
	})
	if p, err := m.get("work").lc.GetPrefs(ctx); err != nil || p.WantRunning {
		t.Errorf("work prefs: WantRunning still on (%v)", err)
	}
	if st := m.get("head").Status(); st.Error != "" {
		t.Errorf("head error = %q, want none", st.Error)
	}

	// Once the cause is gone and the tailnet is back up through a fresh
	// login (not the switch), the old reason goes away.
	resetNoLogs()
	work.Control.DefaultNodeCapabilities = nil
	if err := m.get("work").logout(ctx); err != nil {
		t.Fatal(err)
	}
	lab.Eventually(t, "work running again without the error", time.Minute, func() error {
		st := m.get("work").Status()
		if st.State != ipn.Running.String() || st.Error != "" {
			return fmt.Errorf("state %q, error %q", st.State, st.Error)
		}
		return nil
	})
}
