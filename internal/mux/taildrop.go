//go:build !windows

package mux

// Taildrop, like the official client: peers owned by the same user (or
// granted the file-sharing capabilities) can send files to this machine,
// and it can send to them. tsnet leaves the feature out, so without this
// import every file endpoint of the LocalAPI answers 404. Shields-up
// tailnets can't send here (blockPeerAPI).
//
// Received files wait in the tailnet's state directory until
// `tailmux cli -profile <tailnet> file get <dir>` fetches them.
//
// Not on Windows: each tailnet's node would rewrite the shared
// "Send with Tailscale" Explorer entry (osshare), and take it from the
// official client.
import _ "tailscale.com/feature/taildrop"
