package mux

import (
	"log"
	"strings"
	"sync/atomic"

	"tailscale.com/envknob"
	"tailscale.com/logtail"
)

// Tailscale's no-logs mode is process-wide, and so is shared by every
// tailnet in tailmux. A control server can turn it on at runtime:
// Headscale with logtail.enabled: false sends Debug.DisableLogTail, and
// the client then calls logtail.Disable and envknob.SetNoLogsNoSupport.
// Neither can be undone in-process. A tailnet whose netmap carries the
// DataPlaneAuditLogs cap (network flow logs) then refuses to run and sets
// WantRunning to false, so one Headscale tailnet stops another tailnet.
// tailmux can't keep the two apart, but it can say what happened.

// noLogsFix is how to turn log uploads back on when the environment or
// tailmux itself turned them off. Without it, a control server did.
var noLogsFix atomic.Pointer[string]

var noLogsEnvFix = "TS_NO_LOGS_NO_SUPPORT is set for tailmux. Unset it and restart tailmux."

func init() {
	if envknob.NoLogsNoSupport() {
		noLogsFix.Store(&noLogsEnvFix)
	}
}

// DisableLogUploads stops the Tailscale nodes in this process from sending
// their logs to Tailscale, which they otherwise do whatever the control
// server. It works at any time, also for running nodes, and can't be undone
// in-process. fix tells the user of a tailnet that requires logging what to
// change.
func DisableLogUploads(fix string) {
	noLogsFix.Store(&fix)
	envknob.SetNoLogsNoSupport()
	logtail.Disable()
}

var noLogsNoted atomic.Bool

// noLogsFromControl reports whether a control server turned on no-logs
// mode for this process.
func noLogsFromControl() bool {
	return noLogsFix.Load() == nil && envknob.NoLogsNoSupport()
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
	if fix := noLogsFix.Load(); fix != nil {
		return "This tailnet requires logging, but " + *fix
	}
	return msg
}
