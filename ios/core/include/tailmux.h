// The C interface of ios/core (tailmux built with -buildmode=c-archive).
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Receives the routes and DNS the packet tunnel should claim, as JSON.
typedef void (*tailmux_settings_fn)(const char *json, void *ctx);

/// The version of tailmux in this app, also while stopped. The caller frees it.
char *TailmuxVersion(void);

/// Returns a JSON reply the caller frees, or NULL while stopped.
char *TailmuxRequest(char *message);

/// Starts tailmux from the config file at config_path. With tun_fd >= 0
/// it also runs on that packet tunnel and calls fn as settings change.
/// Returns NULL, or an error message the caller frees.
char *TailmuxStart(char *config_path, int tun_fd, tailmux_settings_fn fn, void *ctx);

/// Stops tailmux and waits for its tailnets to close.
void TailmuxStop(void);
void TailmuxRepair(void);

/// How many seconds nothing has used the tailnets. An exit node counts as use,
/// and so does the app while it is open.
double TailmuxIdle(void);

int TailmuxDemand(char *policy);

/// Stops the Tailscale libraries from sending their logs to Tailscale.
/// It lasts until the process ends.
void TailmuxDisableLogUploads(void);

/// Logs to the file at path from now on, with login links and keys taken
/// out. It is kept to two files of 256 KB: path and path.1.
void TailmuxLogTo(char *path);
void TailmuxLog(char *message);

/// Applies a JSON Patch to a policy file and keeps its comments. An empty
/// patch only reads it. Returns {"text", "json", "error"}, which the caller
/// frees.
char *TailmuxEditPolicy(char *text, char *patch);

/// The packet tunnel's utun descriptor in this process, or -1.
int TailmuxFindTunnelFD(void);

#ifdef __cplusplus
}
#endif
