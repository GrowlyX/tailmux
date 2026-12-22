package mux

// Taildrop, like the official client: peers owned by the same user (or
// granted the file-sharing capabilities) can send files to this machine,
// and it can send to them. tsnet leaves the feature out, so without this
// import every file endpoint of the LocalAPI answers 404.
//
// Received files wait in the tailnet's state directory until
// `tailmux cli -profile <tailnet> file get <dir>` fetches them.
import _ "tailscale.com/feature/taildrop"
