package mux

import (
	"testing"

	"tailscale.com/ipn"
)

func TestErrStopsTailnet(t *testing.T) {
	stopped := ipn.NewPrefs()
	stopped.WantRunning = false
	stoppedView := stopped.View()
	running := ipn.NewPrefs()
	running.WantRunning = true
	runningView := running.View()

	for _, tc := range []struct {
		name  string
		n     ipn.Notify
		state ipn.State
		want  bool
	}{
		// ipnlocal sends the no-logs error together with WantRunning=false,
		// while the state still says Running.
		{"prefs stop it", ipn.Notify{Prefs: &stoppedView}, ipn.Running, true},
		// A control error or a lagging watcher while the tailnet is up.
		{"running, no prefs", ipn.Notify{}, ipn.Running, false},
		{"running, still wants to run", ipn.Notify{Prefs: &runningView}, ipn.Running, false},
		// Not up (a failing login, say): the error is why.
		{"not running", ipn.Notify{}, ipn.Starting, true},
		{"stopped", ipn.Notify{}, ipn.Stopped, true},
	} {
		if got := errStopsTailnet(&tc.n, tc.state); got != tc.want {
			t.Errorf("%s: errStopsTailnet = %v, want %v", tc.name, got, tc.want)
		}
	}
}
