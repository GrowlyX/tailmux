package mux

import (
	"log"
	"strings"
	"sync/atomic"

	"tailscale.com/envknob"
)

// Tailscale's no-logs mode is process-wide, and so is shared by every
// tailnet in tailmux. A control server can turn it on at runtime:
// Headscale with logtail.enabled: false sends Debug.DisableLogTail, and
// the client then calls logtail.Disable and envknob.SetNoLogsNoSupport.
// Neither can be undone in-process. A tailnet whose netmap carries the
// DataPlaneAuditLogs cap (network flow logs) then refuses to run and sets
// WantRunning to false, so one Headscale tailnet stops another tailnet.
// tailmux can't keep the two apart, but it can say what happened.

// noLogsAtStart is whether no-logs mode came from the environment rather
// than from a control server.
var noLogsAtStart = envknob.NoLogsNoSupport()

var noLogsNoted atomic.Bool

// noLogsFromControl reports whether a control server turned on no-logs
// mode for this process.
func noLogsFromControl() bool {
	return !noLogsAtStart && envknob.NoLogsNoSupport()
}

// noteNoLogsFromControl logs, once, that a control server turned off log
// uploads for every tailnet.
func noteNoLogsFromControl() {
	if noLogsFromControl() && noLogsNoted.CompareAndSwap(false, true) {
		log.Printf("a control server turned off log uploads for all of tailmux (Headscale does this when logtail.enabled is false); tailnets that require logging will stop until tailmux restarts")
	}
}

// explainErrMessage turns an IPN ErrMessage into something that says
// what to do about it in tailmux, where there's no tailscaled command line.
func explainErrMessage(msg string) string {
	if !strings.Contains(msg, "requires logging") {
		return msg
	}
	if noLogsFromControl() {
		return "This tailnet requires logging, but another tailnet's control server turned off log uploads for all of tailmux. " +
			"Headscale does this when logtail.enabled is false: set it to true, restart Headscale, then restart tailmux."
	}
	if envknob.NoLogsNoSupport() {
		return "This tailnet requires logging, but TS_NO_LOGS_NO_SUPPORT is set for tailmux. Unset it and restart tailmux."
	}
	return msg
}
